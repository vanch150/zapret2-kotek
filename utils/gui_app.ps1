param(
    [string]$Root = '',
    [switch]$AutoStart,
    [switch]$StartInTray
)
$ErrorActionPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'strategy_service.ps1')
# Windows PowerShell targets a legacy version of WPF. Opt in before creating any HWND.
[AppContext]::SetSwitch('Switch.System.Windows.DoNotScaleForDpiChanges', $false)
Enable-Z2PerMonitorDpi
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

. (Join-Path $PSScriptRoot 'gui_runner.ps1')
if (-not (Enter-Z2GuiMutex)) {
    try {
        $evExist = $null
        if ([System.Threading.EventWaitHandle]::TryOpenExisting('Local\Zapret2KotekGuiShowEvent', [ref]$evExist)) {
            [void]$evExist.Set()
            $evExist.Dispose()
        }
    } catch {}
    exit 0
}
$script:ShowWindowEvent = $null
try {
    $script:ShowWindowEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'Local\Zapret2KotekGuiShowEvent')
} catch {}
$Root = Resolve-Z2Root $Root
$script:IsDevWorkspace = (Test-Path -LiteralPath (Join-Path $Root 'dev')) -or (Test-Path -LiteralPath (Join-Path $Root '.git'))
$script:BrushConv = New-Object System.Windows.Media.BrushConverter
$script:BrushCache = @{}
function Get-Z2Brush([string]$Hex) {
    if ([string]::IsNullOrWhiteSpace($Hex)) { return $null }
    $cached = $script:BrushCache[$Hex]
    if ($null -ne $cached) { return $cached }
    $b = $script:BrushConv.ConvertFromString($Hex)
    if ($null -ne $b -and $b.CanFreeze) { $b.Freeze() }
    $script:BrushCache[$Hex] = $b
    return $b
}
$script:Z2RunspacePool = $null
$script:Z2RunspacePoolOpenAr = $null
function Get-Z2RunspacePool([switch]$EnsureOpen) {
    if ($null -ne $script:Z2RunspacePool) {
        $st = $script:Z2RunspacePool.RunspacePoolStateInfo.State
        if ($st -eq [System.Management.Automation.Runspaces.RunspacePoolState]::Opened) {
            $script:Z2RunspacePoolOpenAr = $null
            return $script:Z2RunspacePool
        }
        if (-not $EnsureOpen -and $st -eq [System.Management.Automation.Runspaces.RunspacePoolState]::Opening) {
            return $script:Z2RunspacePool
        }
        if ($EnsureOpen -and $null -ne $script:Z2RunspacePoolOpenAr -and $st -eq [System.Management.Automation.Runspaces.RunspacePoolState]::Opening) {
            try { $script:Z2RunspacePool.EndOpen($script:Z2RunspacePoolOpenAr) } catch {}
            $script:Z2RunspacePoolOpenAr = $null
            $st = $script:Z2RunspacePool.RunspacePoolStateInfo.State
            if ($st -eq [System.Management.Automation.Runspaces.RunspacePoolState]::Opened) {
                return $script:Z2RunspacePool
            }
        }
        try { $script:Z2RunspacePool.Dispose() } catch {}
        $script:Z2RunspacePool = $null
        $script:Z2RunspacePoolOpenAr = $null
    }
    $pool = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspacePool(1, 3)
    $pool.CleanupInterval = [TimeSpan]::FromMinutes(2)
    if ($EnsureOpen) {
        $pool.Open()
        $script:Z2RunspacePool = $pool
        $script:Z2RunspacePoolOpenAr = $null
    } else {
        $script:Z2RunspacePoolOpenAr = $pool.BeginOpen($null, $null)
        $script:Z2RunspacePool = $pool
    }
    return $pool
}
function Close-Z2RunspacePool {
    if ($null -ne $script:Z2RunspacePool) {
        $poolToClose = $script:Z2RunspacePool
        $script:Z2RunspacePool = $null
        $script:Z2RunspacePoolOpenAr = $null
        try {
            # A ThreadPool thread has no PowerShell runspace. Bind Dispose directly to the CLR method.
            $dispose = [System.Delegate]::CreateDelegate([System.Action], $poolToClose, 'Dispose')
            [void][System.Threading.Tasks.Task]::Run($dispose)
        } catch {
            try { $poolToClose.Dispose() } catch {}
        }
    }
}
[void](Get-Z2RunspacePool)
$script:LoadedScripts = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
function Ensure-Z2ScriptLoaded([string]$RelFile, [bool]$PassRoot = $false) {
    if ([string]::IsNullOrWhiteSpace($RelFile)) { return $false }
    if ($script:LoadedScripts.Contains($RelFile)) { return $true }
    $fullP = Join-Path $PSScriptRoot $RelFile
    if (-not (Test-Path -LiteralPath $fullP -PathType Leaf)) { return $false }
    try {
        $before = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($fn in (Get-ChildItem Function:\)) { [void]$before.Add($fn.Name) }
        if ($PassRoot) {
            . $fullP -Root $Root
        } else {
            . $fullP
        }
        foreach ($fn in (Get-ChildItem Function:\)) {
            if (-not $before.Contains($fn.Name)) {
                Set-Item -Path ("Function:\script:" + $fn.Name) -Value $fn.ScriptBlock -Force
            }
        }
        [void]$script:LoadedScripts.Add($RelFile)
        return $true
    } catch {
        $script:LastScriptLoadError = "$RelFile : $($_.Exception.Message)"
        try {
            $crashP = Join-Path $env:TEMP 'z2_gui_crash.log'
            [IO.File]::AppendAllText($crashP, "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] Ensure-Z2ScriptLoaded($RelFile): $($_.Exception.Message)`r`n", (New-Object Text.UTF8Encoding($false)))
        } catch {}
        return $false
    }
}
$Version = Get-Z2Version $Root
$BuildLabel = Get-Z2BuildLabel $Root

function To-Hex([int]$r, [int]$g, [int]$b, [int]$a = -1) {
    if ($a -ge 0) { return ('#{0:X2}{1:X2}{2:X2}{3:X2}' -f $a, $r, $g, $b) }
    return ('#{0:X2}{1:X2}{2:X2}' -f $r, $g, $b)
}

# Dynamic Windows system accent color (ABGR in DWM\AccentColor or Explorer\Accent\AccentColorMenu, ARGB in ColorizationColor)
# Fallback #9FC7B8 is used ONLY if DWM registry reading fails.
$accR = 159; $accG = 199; $accB = 184
$dwmReadOk = $false
try {
    $dwm = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\DWM' -ErrorAction SilentlyContinue
    $expAcc = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Accent' -ErrorAction SilentlyContinue
    if ($null -ne $dwm -and $null -ne $dwm.AccentColor) {
        $v = [int64]$dwm.AccentColor -band 0xFFFFFFFFL
        $accR = [int]($v -band 0xFF)
        $accG = [int](($v -shr 8) -band 0xFF)
        $accB = [int](($v -shr 16) -band 0xFF)
        $dwmReadOk = $true
    } elseif ($null -ne $expAcc -and $null -ne $expAcc.AccentColorMenu) {
        $v = [int64]$expAcc.AccentColorMenu -band 0xFFFFFFFFL
        $accR = [int]($v -band 0xFF)
        $accG = [int](($v -shr 8) -band 0xFF)
        $accB = [int](($v -shr 16) -band 0xFF)
        $dwmReadOk = $true
    } elseif ($null -ne $dwm -and $null -ne $dwm.ColorizationColor) {
        $v = [int64]$dwm.ColorizationColor -band 0xFFFFFFFFL
        $accR = [int](($v -shr 16) -band 0xFF)
        $accG = [int](($v -shr 8) -band 0xFF)
        $accB = [int]($v -band 0xFF)
        $dwmReadOk = $true
    }
} catch {}

$rawAccHex      = if ($dwmReadOk) { To-Hex $accR $accG $accB } else { '#9FC7B8' }
$accPal         = Get-Z2AccentPalette $rawAccHex
$AccentHex      = $accPal.Accent
$AccentHoverHex = $accPal.Hover
$AccentPressHex = $accPal.Press
$AccentLightHex = $accPal.Light
$AccentSoftHex  = $accPal.Soft
$AccentBorderHx = $accPal.Border
$AccentFgHex    = $accPal.Fg

# Native Dark Titlebar (Windows 10 2004+ / Windows 11) via Reflection.Emit (no csc.exe)
Ensure-Z2DwmHelper

$xamlPath = Join-Path $PSScriptRoot 'gui_layout.xaml'
$xamlRaw  = [System.IO.File]::ReadAllText($xamlPath, [System.Text.Encoding]::UTF8)
$xamlRaw  = $xamlRaw.Replace('{{VERSION}}', $Version).Replace('{{ACCENT_HEX}}', $AccentHex).Replace('{{ACCENT_HOVER_HEX}}', $AccentHoverHex).Replace('{{ACCENT_PRESS_HEX}}', $AccentPressHex).Replace('{{ACCENT_LIGHT_HEX}}', $AccentLightHex).Replace('{{ACCENT_SOFT_HEX}}', $AccentSoftHex).Replace('{{ACCENT_BORDER_HX}}', $AccentBorderHx).Replace('{{ACCENT_FG_HEX}}', $AccentFgHex)
$xamlRaw  = $xamlRaw.Replace('Background="#131417"', ('Background="' + $accPal.SurfaceBg + '"')).Replace('x:Key="SurfaceRailBrush" Color="#0F1013"', ('x:Key="SurfaceRailBrush" Color="' + $accPal.SurfaceRail + '"')).Replace('x:Key="SurfaceBgBrush" Color="#131417"', ('x:Key="SurfaceBgBrush" Color="' + $accPal.SurfaceBg + '"')).Replace('x:Key="SurfaceSubtleBrush" Color="#17191E"', ('x:Key="SurfaceSubtleBrush" Color="' + $accPal.SurfaceSubtle + '"')).Replace('x:Key="SurfaceCardBrush" Color="#1B1D22"', ('x:Key="SurfaceCardBrush" Color="' + $accPal.SurfaceCard + '"')).Replace('x:Key="SurfaceHeroBrush" Color="#21242B"', ('x:Key="SurfaceHeroBrush" Color="' + $accPal.SurfaceHero + '"')).Replace('x:Key="SurfaceHighBrush" Color="#262932"', ('x:Key="SurfaceHighBrush" Color="' + $accPal.SurfaceHigh + '"')).Replace('x:Key="SurfaceHoverBrush" Color="#2E323D"', ('x:Key="SurfaceHoverBrush" Color="' + $accPal.SurfaceHover + '"'))
try {
    $win = [Windows.Markup.XamlReader]::Parse($xamlRaw)
    if ($BuildLabel -ne $Version) {
        $win.Title = "Zapret2 Kotek — v$BuildLabel"
        $previewNumber = $BuildLabel.Split('.')[-1]
        $brandVersion = $win.FindName('TxtBrandVer')
        $brandVersion.Text = "v$Version · П$previewNumber"
        $brandVersion.ToolTip = "Предварительная сборка v$BuildLabel"
        $win.FindName('TxtUpdateInfo').Text = "Предварительная сборка v$BuildLabel"
    }
    if ($script:IsDevWorkspace -and -not $win.Title.Contains('[DEV]')) {
        $win.Title = "$($win.Title) [DEV]"
    }
} catch {
    $errMsg = $_.Exception.ToString()
    try { [System.IO.File]::WriteAllText((Join-Path $env:TEMP 'z2_gui_crash.log'), $errMsg, [System.Text.Encoding]::UTF8) } catch {}
    try {
        [void](Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)
        [void](Show-Z2MessageDialog -Owner $null -Title 'Zapret2 Kotek — Ошибка' -Message "Ошибка запуска окна Zapret2 Kotek:`n`n$($_.Exception.Message)`n`nЛог: $env:TEMP\z2_gui_crash.log" -Kind 'Error' -Buttons 'OK' -AccentHex $AccentHex)
    } catch {}
    Exit-Z2GuiMutex
    exit 1
}
try {
    $stream = [IO.MemoryStream]::new([IO.File]::ReadAllBytes((Join-Path $Root 'utils\kotek.ico')))
    try { $win.Icon = [Windows.Media.Imaging.BitmapFrame]::Create($stream, [Windows.Media.Imaging.BitmapCreateOptions]::None, [Windows.Media.Imaging.BitmapCacheOption]::OnLoad) }
    finally { $stream.Dispose() }
} catch {}

$win.Add_SourceInitialized({
    try {
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
        $dark = 1
        [WinDwmHelper]::DwmSetWindowAttribute($hwnd, 20, [ref]$dark, 4) | Out-Null
        $capColor = [int]$accPal.CaptionBgr
        [WinDwmHelper]::DwmSetWindowAttribute($hwnd, 35, [ref]$capColor, 4) | Out-Null
        Set-Z2WindowDarkBackground $hwnd $accPal.SurfaceBg
    } catch {}
})

$TxtCatArt       = $win.FindName('TxtCatArt')
$TxtCatMood      = $win.FindName('TxtCatMood')
$TxtSideState    = $win.FindName('TxtSideState')
$TxtSideStrat    = $win.FindName('TxtSideStrat')
$TxtFolder       = $win.FindName('TxtFolder')
$TxtZapretState  = $win.FindName('TxtZapretState')
$BtnHeroStratLink = $win.FindName('BtnHeroStratLink')
$TxtHeroStratName = $win.FindName('TxtHeroStratName')
$BdHeroStratScore = $win.FindName('BdHeroStratScore')
$TxtHeroStratScore = $win.FindName('TxtHeroStratScore')
$TxtTgStatusLine = $win.FindName('TxtTgStatusLine')
$TxtStatusBar    = $win.FindName('TxtStatusBar')
$ImgKotek        = $win.FindName('ImgKotek')
$ImgKotekHat     = $win.FindName('ImgKotekHat')
$SnowCanvas      = $win.FindName('SnowCanvas')
$SnowDrift       = $win.FindName('SnowDrift')
$SnowDriftScale  = $win.FindName('SnowDriftScale')
$KotekPurrBox    = $win.FindName('KotekPurrBox')
$TxtKotekPurr    = $win.FindName('TxtKotekPurr')
$KotekScale      = $win.FindName('KotekScale')
$KotekRotate     = $win.FindName('KotekRotate')
$KotekTranslate  = $win.FindName('KotekTranslate')
$TxtKotekHeart   = $win.FindName('TxtKotekHeart')
$HeartTranslate  = $win.FindName('HeartTranslate')
$CmbTgMode       = $win.FindName('CmbTgMode')
$BtnAddStrat     = $win.FindName('BtnAddStrat')
$WorkspaceGrid   = $win.FindName('WorkspaceGrid')
$StratModesGrid  = $win.FindName('StratModesGrid')
$BtnTestAllStrats = $win.FindName('BtnTestAllStrats')
$BtnFullAutoSetup = $win.FindName('BtnFullAutoSetup')
$StratResultCard  = $win.FindName('StratResultCard')
$TxtStratResultTitle = $win.FindName('TxtStratResultTitle')
$TxtStratResultSub   = $win.FindName('TxtStratResultSub')
$BtnStratResultApply = $win.FindName('BtnStratResultApply')
$BtnStratResultAlt   = $win.FindName('BtnStratResultAlt')
$BtnStratResultDismiss = $win.FindName('BtnStratResultDismiss')
$PinnedActiveCard    = $win.FindName('PinnedActiveCard')
$TxtPinnedStateBadge = $win.FindName('TxtPinnedStateBadge')
$TxtPinnedName       = $win.FindName('TxtPinnedName')
$TxtPinnedDesc       = $win.FindName('TxtPinnedDesc')
$BtnFilterRec        = $win.FindName('BtnFilterRec')
$BtnFilterAll        = $win.FindName('BtnFilterAll')
$BtnFilterTested     = $win.FindName('BtnFilterTested')
$CmbStratSort        = $win.FindName('CmbStratSort')
$BdSettingsSync      = $win.FindName('BdSettingsSync')
$TxtSettingsSync     = $win.FindName('TxtSettingsSync')
$ToastBanner     = $win.FindName('ToastBanner')
$TxtToastMsg     = $win.FindName('TxtToastMsg')
$BtnCloseToast   = $win.FindName('BtnCloseToast')
$BarProgress     = $win.FindName('BarProgress')
$BarActiveTask   = $win.FindName('BarActiveTask')
$ActiveTaskCard     = $win.FindName('ActiveTaskCard')
$TxtActiveTaskTitle = $win.FindName('TxtActiveTaskTitle')
$TxtActiveTaskStep  = $win.FindName('TxtActiveTaskStep')
$BtnToggleTaskLog   = $win.FindName('BtnToggleTaskLog')
$BtnCopyTaskLog     = $win.FindName('BtnCopyTaskLog')
$TaskLogBorder      = $win.FindName('TaskLogBorder')
$TxtTaskLogBox      = $win.FindName('TxtTaskLogBox')
$BtnTgToggle        = $win.FindName('BtnTgToggle')
$ColSidebar         = $win.FindName('ColSidebar')
$SideBorder         = $win.FindName('SideBorder')
$TxtBrandTitle      = $win.FindName('TxtBrandTitle')
$TxtBrandVer        = $win.FindName('TxtBrandVer')
$PanelCatMood       = $win.FindName('PanelCatMood')
$BtnToggleSide      = $win.FindName('BtnToggleSide')
$PathToggleArrow    = $win.FindName('PathToggleArrow')
$LblNavGrpBypass    = $win.FindName('LblNavGrpBypass')
$LblNavGrpSystem    = $win.FindName('LblNavGrpSystem')
$LblNavHome         = $win.FindName('LblNavHome')
$LblNavStrats       = $win.FindName('LblNavStrats')
$LblNavAi           = $win.FindName('LblNavAi')
$LblNavNetwork      = $win.FindName('LblNavNetwork')
$LblNavSettings     = $win.FindName('LblNavSettings')
$NavCardSystem      = $win.FindName('NavCardSystem')
$PnlSideBtns        = $win.FindName('PnlSideBtns')
$PnlTgActions       = $win.FindName('PnlTgActions')
$PnlHomeAiActions   = $win.FindName('PnlHomeAiActions')
$PnlUdpActions      = $win.FindName('PnlUdpActions')
$ColHeroActions     = $win.FindName('ColHeroActions')
$PnlHeroActions     = $win.FindName('PnlHeroActions')
$KotekMascotBox     = $win.FindName('KotekMascotBox')
$StratsHeaderGrid   = $win.FindName('StratsHeaderGrid')
$StratFilterRow     = $win.FindName('StratFilterRow')
$ColAiAutoPause     = $win.FindName('ColAiAutoPause')
$BtnHomeAutoSetup   = $win.FindName('BtnHomeAutoSetup')
$ChkAiPageToggle    = $win.FindName('ChkAiPageToggle')
$BtnAiPageProbe     = $win.FindName('BtnAiPageProbe')
$BtnAiPageAntigravity = $win.FindName('BtnAiPageAntigravity')
$ChkWinterApp       = $win.FindName('ChkWinterApp')
$PanelSideStatusText= $win.FindName('PanelSideStatusText')
$SideHeaderPanel    = $win.FindName('SideHeaderPanel')
$ColHeaderTitle     = $win.FindName('ColHeaderTitle')
$ColSideStatusText  = $win.FindName('ColSideStatusText')
$ColSideStatusBtn   = $win.FindName('ColSideStatusBtn')
$SideStatusCard     = $win.FindName('SideStatusCard')
$StatusRow          = $win.FindName('StatusRow')
$TxtActiveTaskEta   = $win.FindName('TxtActiveTaskEta')
$BtnStopTask        = $win.FindName('BtnStopTask')
$AutoDoneCard       = $win.FindName('AutoDoneCard')
$TxtAutoDoneTitle   = $win.FindName('TxtAutoDoneTitle')
$TxtAutoDoneHints   = $win.FindName('TxtAutoDoneHints')
$TxtAutoDoneSummary = $win.FindName('TxtAutoDoneSummary')
$BtnAutoDoneDismiss = $win.FindName('BtnAutoDoneDismiss')
$BtnAutoDoneDeep    = $win.FindName('BtnAutoDoneDeep')
$BtnAutoDoneAutoUpd = $win.FindName('BtnAutoDoneAutoUpd')

$BtnWinterMode   = $win.FindName('BtnWinterMode')
$BtnGitHub       = $win.FindName('BtnGitHub')
$BtnNavHome      = $win.FindName('BtnNavHome')
$BtnNavStrats    = $win.FindName('BtnNavStrats')
$BtnNavAi        = $win.FindName('BtnNavAi')
$BtnNavNetwork   = $win.FindName('BtnNavNetwork')
$BtnNavSettings  = $win.FindName('BtnNavSettings')
$ViewHome        = $win.FindName('ViewHome')
$ViewStrats      = $win.FindName('ViewStrats')
$ViewAi          = $win.FindName('ViewAi')
$ViewNetwork     = $win.FindName('ViewNetwork')
$ViewSettings    = $win.FindName('ViewSettings')

$ListStrategies  = $win.FindName('ListStrategies')
$BtnDeepOpt      = $win.FindName('BtnDeepOpt')
$BtnStrategyBuilder = $win.FindName('BtnStrategyBuilder')
$BtnAutoSetup    = $win.FindName('BtnAutoSetup')
$BtnHeroPick     = $win.FindName('BtnHeroPick')
$BtnTgConnect    = $win.FindName('BtnTgConnect')
$BtnUdpOpt       = $win.FindName('BtnUdpOpt')
$CmbUdpFake      = $win.FindName('CmbUdpFake')
$BtnDiag         = $win.FindName('BtnDiag')
$BtnOpenLog      = $win.FindName('BtnOpenLog')
$BtnOpenDir      = $win.FindName('BtnOpenDir')
$BtnCreateShortcut = $win.FindName('BtnCreateShortcut')
$BtnUpdateLists  = $win.FindName('BtnUpdateLists')
$BtnCheckUpdate  = $win.FindName('BtnCheckUpdate')
$TxtUpdateInfo   = $win.FindName('TxtUpdateInfo')
$BtnUninstall    = $win.FindName('BtnUninstall')
$BtnRefresh      = $win.FindName('BtnRefresh')
$BtnPause        = $win.FindName('BtnPause')
$ChkAutoHost     = $win.FindName('ChkAutoHost')
$ChkWarp         = $win.FindName('ChkWarp')
$ChkGameFilter   = $win.FindName('ChkGameFilter')
$ChkNlmVpn       = $win.FindName('ChkNlmVpn')
$TxtNlmStatus    = $win.FindName('TxtNlmStatus')
$BtnNlmConfig    = $win.FindName('BtnNlmConfig')
$ChkKernelFilter = $win.FindName('ChkKernelFilter')
$ChkYoutubeWs    = $win.FindName('ChkYoutubeWs')
$ChkTrayMode     = $win.FindName('ChkTrayMode')
$ChkTrayStartMin = $win.FindName('ChkTrayStartMin')
$TxtBrowserFixState = $win.FindName('TxtBrowserFixState')
$BtnBrowserFix   = $win.FindName('BtnBrowserFix')
$ChkBrowserQuic    = $win.FindName('ChkBrowserQuic')
$TxtAiStatusLine    = $win.FindName('TxtAiStatusLine')
$BtnAiServices      = $win.FindName('BtnAiServices')
$CmbAiMode          = $win.FindName('CmbAiMode')
$BtnAiToggle        = $win.FindName('BtnAiToggle')
$BtnAiProbe         = $win.FindName('BtnAiProbe')
$ChkAi_gemini       = $win.FindName('ChkAi_gemini')
$ChkAi_chatgpt      = $win.FindName('ChkAi_chatgpt')
$ChkAi_claude       = $win.FindName('ChkAi_claude')
$ChkAi_copilot      = $win.FindName('ChkAi_copilot')
$ChkAi_grok         = $win.FindName('ChkAi_grok')
$ChkAi_perplexity   = $win.FindName('ChkAi_perplexity')
$ChkAi_ide_ai       = $win.FindName('ChkAi_ide_ai')
$ChkAi_antigravity  = $win.FindName('ChkAi_antigravity')
$BtnAiSelAll        = $win.FindName('BtnAiSelAll')
$ChkAiVpnAutoPause  = $win.FindName('ChkAiVpnAutoPause')
$PnlAiPendingApply  = $win.FindName('PnlAiPendingApply')
$BtnAiApplyServices = $win.FindName('BtnAiApplyServices')
$BdAiClaudeWarn     = $win.FindName('BdAiClaudeWarn')
$BdAiAntigravityHint= $win.FindName('BdAiAntigravityHint')
$BtnAiAntigravityHelper = $win.FindName('BtnAiAntigravityHelper')
$BtnToolAntigravity = $win.FindName('BtnToolAntigravity')
$script:AiAppliedServicesStr = ''
$script:AiNeedsRestart = $false
$script:AiServiceCheckMap = [ordered]@{
    'gemini'     = $ChkAi_gemini
    'chatgpt'    = $ChkAi_chatgpt
    'claude'     = $ChkAi_claude
    'copilot'    = $ChkAi_copilot
    'grok'       = $ChkAi_grok
    'perplexity' = $ChkAi_perplexity
    'ide_ai'      = $ChkAi_ide_ai
    'antigravity' = $ChkAi_antigravity
}
$BdBrowserFixBadge = $win.FindName('BdBrowserFixBadge')
$TxtBrowserFixBadge= $win.FindName('TxtBrowserFixBadge')
$PnlUdpManual      = $win.FindName('PnlUdpManual')
$TxtUdpCurrent     = $win.FindName('TxtUdpCurrent')
$ChkUdpManual      = $win.FindName('ChkUdpManual')
$BtnEditGenUser  = $win.FindName('BtnEditGenUser')
$BtnEditExUser   = $win.FindName('BtnEditExUser')
$ChkAutoUpdate       = $win.FindName('ChkAutoUpdate')
$ChkTelemetry        = $win.FindName('ChkTelemetry')
$BtnTelemetryPreview = $win.FindName('BtnTelemetryPreview')
$CmbAutoUpdMode  = $win.FindName('CmbAutoUpdMode')
$CmbIpsetMode    = $win.FindName('CmbIpsetMode')

$TxtFolder.Text = Format-Z2DirNoSlash $Root
function Load-KotekSprite([string]$FileName) {
    $fp = Join-Path $Root ("utils\$FileName")
    if (-not (Test-Path -LiteralPath $fp)) { return $null }
    try {
        $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $bmp.BeginInit()
        $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $stream = [IO.MemoryStream]::new([IO.File]::ReadAllBytes($fp))
        try { $bmp.StreamSource = $stream; $bmp.EndInit() } finally { $stream.Dispose() }
        $bmp.Freeze()
        return $bmp
    } catch { return $null }
}
$script:KotekBmpHappy = $null
$script:KotekBmpWork  = $null
$script:KotekBmpSleep = $null
$script:KotekBmpHappyLoaded = $false
$script:KotekBmpWorkLoaded  = $false
$script:KotekBmpSleepLoaded = $false
$script:ZapretIsRunning = $false
$script:LastKotekMood = ''
function Set-KotekEmotion([string]$Mood) {
    if ($script:LastKotekMood -eq $Mood) { return }
    $bmp = $null
    if ($Mood -eq 'work') {
        if (-not $script:KotekBmpWorkLoaded) {
            $script:KotekBmpWorkLoaded = $true
            $script:KotekBmpWork = Load-KotekSprite 'kotek_work.png'
        }
        $bmp = $script:KotekBmpWork
    } elseif ($Mood -eq 'sleep') {
        if (-not $script:KotekBmpSleepLoaded) {
            $script:KotekBmpSleepLoaded = $true
            $script:KotekBmpSleep = Load-KotekSprite 'kotek_sleep.png'
        }
        $bmp = $script:KotekBmpSleep
    }
    if ($null -eq $bmp) {
        if (-not $script:KotekBmpHappyLoaded) {
            $script:KotekBmpHappyLoaded = $true
            $script:KotekBmpHappy = Load-KotekSprite 'kotek_happy.png'
            if (-not $script:KotekBmpHappy) { $script:KotekBmpHappy = Load-KotekSprite 'kotek.png' }
        }
        $bmp = $script:KotekBmpHappy
    }
    if ($bmp) {
        $ImgKotek.Source = $bmp
        $script:LastKotekMood = $Mood
    }
}
$script:PetUntilTick = 0
$script:PurrWords = @('мур ♡', 'мррр~ ♡', 'приятно ♡', 'мур-мур ♡', 'ня~ ♡', 'на страже ♡')
$script:SecretWords = @('за ушком! =^w^=', 'пакеты летят! ♡', 'DPI нас не видит! ♡', 'хочу рыбку ♡')
$script:PurrIdx = 0
$script:SecretIdx = 0
$script:PetCombo = 0
$script:LastPetTime = [DateTime]::MinValue

# --- Winter Mode (Kotek red hat + lightweight 20 FPS auto-pausing snow) ---
$script:WinterModeFile = Join-Path $Root 'utils\winter_mode.conf'
$script:KotekHatLoaded = $false
$script:KotekHatBmp    = $null
$script:UiClock = [Diagnostics.Stopwatch]::StartNew()
$script:SnowFlakes     = New-Object System.Collections.Generic.List[object]
$script:SnowTimer      = $null

function Get-Z2WinterModeSetting {
    if (Test-Path -LiteralPath $script:WinterModeFile -PathType Leaf) {
        try {
            $rawW = [string](Get-Content -LiteralPath $script:WinterModeFile -TotalCount 1 -Encoding UTF8 -ErrorAction SilentlyContinue)
            $valW = $rawW.Trim().ToLowerInvariant()
            if ($valW -eq 'on' -or $valW -eq '1' -or $valW -eq 'true') { return $true }
            if ($valW -eq 'off' -or $valW -eq '0' -or $valW -eq 'false') { return $false }
        } catch {}
    }
    $now = Get-Date
    $m = $now.Month
    $d = $now.Day
    return (($m -eq 11 -and $d -ge 25) -or $m -eq 12 -or $m -eq 1 -or ($m -eq 2 -and $d -le 15))
}

function Save-Z2WinterModeSetting([bool]$Enabled) {
    try {
        $txtW = if ($Enabled) { "on`r`n" } else { "off`r`n" }
        [System.IO.File]::WriteAllText($script:WinterModeFile, $txtW, (New-Object System.Text.UTF8Encoding($false)))
    } catch {}
}

function Initialize-Z2SnowFlakes {
    if ($null -eq $SnowCanvas -or $script:SnowFlakes.Count -gt 0) { return }
    $w = if ($SnowCanvas.ActualWidth -gt 100) { [double]$SnowCanvas.ActualWidth } else { [double]$win.Width }
    $h = if ($SnowCanvas.ActualHeight -gt 100) { [double]$SnowCanvas.ActualHeight } else { [double]$win.Height }
    if ($w -lt 100 -or [double]::IsNaN($w)) { $w = 1320.0 }
    if ($h -lt 100 -or [double]::IsNaN($h)) { $h = 980.0 }

    $rng = New-Object System.Random(20261201)
    $snowGlyphs = @('❄', '❅', '✻')
    $snowBrush = Get-Z2Brush '#E6EEF8'
    for ($i = 0; $i -lt 22; $i++) {
        $sz = 10.0 + ($rng.NextDouble() * 5.0)
        $op = 0.22 + ($rng.NextDouble() * 0.26)
        $tb = New-Object System.Windows.Controls.TextBlock
        $tb.Text = $snowGlyphs[$i % $snowGlyphs.Count]
        $tb.FontSize = $sz
        $tb.Foreground = $snowBrush
        $tb.Opacity = $op
        $tb.IsHitTestVisible = $false
        $fx = $rng.NextDouble() * $w
        $fy = $rng.NextDouble() * $h
        $tx = New-Object System.Windows.Media.TranslateTransform($fx, $fy)
        $tb.RenderTransform = $tx
        [System.Windows.Controls.Canvas]::SetLeft($tb, 0.0)
        [System.Windows.Controls.Canvas]::SetTop($tb, 0.0)
        [void]$SnowCanvas.Children.Add($tb)
        $script:SnowFlakes.Add([PSCustomObject]@{
            El    = $tb
            Tx    = $tx
            X     = $fx
            Y     = $fy
            Vy    = 0.55 + ($rng.NextDouble() * 0.80)
            Amp   = 0.22 + ($rng.NextDouble() * 0.38)
            Phase = $rng.NextDouble() * 6.283
            Step  = 0.025 + ($rng.NextDouble() * 0.035)
            Size  = $sz
        })
    }
}

function Update-Z2SnowState {
    if ($null -eq $SnowCanvas) { return }
    $shouldRun = $script:WinterModeOn -and $win.IsVisible -and ($win.WindowState -ne [System.Windows.WindowState]::Minimized)
    if ($shouldRun) {
        $SnowCanvas.Visibility = 'Visible'
        if ($null -ne $SnowDrift) { $SnowDrift.Visibility = 'Visible' }
        Initialize-Z2SnowFlakes
        if ($null -eq $script:SnowTimer) {
            $script:SnowTimer = New-Object System.Windows.Threading.DispatcherTimer
            $script:SnowTimer.Interval = [TimeSpan]::FromMilliseconds(50)
            $script:SnowTimer.Add_Tick({
                if (-not $script:WinterModeOn -or -not $win.IsVisible -or $win.WindowState -eq [System.Windows.WindowState]::Minimized) {
                    try { $script:SnowTimer.Stop() } catch {}
                    return
                }
                $cw = if ($SnowCanvas.ActualWidth -gt 100) { [double]$SnowCanvas.ActualWidth } else { 1320.0 }
                $ch = if ($SnowCanvas.ActualHeight -gt 100) { [double]$SnowCanvas.ActualHeight } else { 980.0 }
            if ($script:SnowWidth -gt 0 -and $script:SnowHeight -gt 0 -and ($cw -ne $script:SnowWidth -or $ch -ne $script:SnowHeight)) {
                foreach ($flake in $script:SnowFlakes) {
                    $flake.X *= $cw / $script:SnowWidth
                    $flake.Y *= $ch / $script:SnowHeight
                }
            }
            $script:SnowWidth = $cw
            $script:SnowHeight = $ch
                foreach ($fl in $script:SnowFlakes) {
                    $fl.Y += $fl.Vy
                    $fl.Phase += $fl.Step
                    $fl.X += [Math]::Sin($fl.Phase) * $fl.Amp
                    if ($fl.Y -gt ($ch + 8.0)) {
                        $fl.Y = -18.0
                        $fl.X = Get-Random -Minimum 0 -Maximum ([int]$cw)
                    } elseif ($fl.X -lt -16.0) {
                        $fl.X = $cw + 6.0
                    } elseif ($fl.X -gt ($cw + 16.0)) {
                        $fl.X = -12.0
                    }
                    $fl.Tx.X = $fl.X
                    $fl.Tx.Y = $fl.Y
                }
                if ($null -ne $SnowDriftScale -and $SnowDriftScale.ScaleY -lt 1.0) {
                    $nextSy = $SnowDriftScale.ScaleY + 0.00111
                    $SnowDriftScale.ScaleY = if ($nextSy -ge 1.0) { 1.0 } else { $nextSy }
                }
            })
        }
        if (-not $script:SnowTimer.IsEnabled) { $script:SnowTimer.Start() }
    } else {
        if ($null -ne $script:SnowTimer -and $script:SnowTimer.IsEnabled) {
            try { $script:SnowTimer.Stop() } catch {}
        }
        if (-not $script:WinterModeOn) {
            $SnowCanvas.Visibility = 'Collapsed'
            if ($null -ne $SnowDriftScale) { $SnowDriftScale.ScaleY = 0.0 }
            if ($null -ne $SnowDrift) { $SnowDrift.Visibility = 'Collapsed' }
        }
    }
}

$script:SideIsShort = $false
function Update-Z2KotekPurrOffset {
    $hatOn = [bool]$script:WinterModeOn -and ($null -ne $script:KotekHatBmp)
    if ($null -ne $KotekPurrBox) {
        if ($hatOn) {
            $purrTop = if ($script:SideCollapsed) { -16 } elseif ($script:SideIsShort) { -26 } else { -36 }
            $KotekPurrBox.Margin = New-Object System.Windows.Thickness(2, $purrTop, 2, 0)
        } else {
            $KotekPurrBox.Margin = New-Object System.Windows.Thickness(2, -14, 2, 0)
        }
    }
    if ($null -ne $TxtKotekHeart) {
        if ($hatOn) {
            $heartTop = if ($script:SideCollapsed) { -2 } elseif ($script:SideIsShort) { -10 } else { -18 }
            $TxtKotekHeart.Margin = New-Object System.Windows.Thickness(0, $heartTop, 0, 0)
        } else {
            $TxtKotekHeart.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0)
        }
    }
}

function Update-Z2SidebarMascotLayout([bool]$IsShort = $false) {
    $script:SideIsShort = $IsShort
    if ($script:SideCollapsed) {
        $SideBorder.Padding = New-Object System.Windows.Thickness(8, 14, 8, 12)
        if ($null -ne $SideHeaderPanel) { $SideHeaderPanel.Margin = New-Object System.Windows.Thickness(0, 0, 0, 12) }
        if ($null -ne $KotekMascotBox)  { $KotekMascotBox.Margin  = New-Object System.Windows.Thickness(0, $(if ($script:WinterModeOn) { 20 } else { 10 }), 0, 6) }
        $ImgKotek.Width = 44
        if ($null -ne $ImgKotekHat) {
            $ImgKotekHat.Width  = 38.1
            $ImgKotekHat.Margin = New-Object System.Windows.Thickness(6.3, -9.7, 0, 0)
        }
    } elseif ($IsShort) {
        $SideBorder.Padding = New-Object System.Windows.Thickness(12, 12, 12, 10)
        if ($null -ne $SideHeaderPanel) { $SideHeaderPanel.Margin = New-Object System.Windows.Thickness(4, 0, 0, 10) }
        if ($null -ne $LblNavGrpSystem) { $LblNavGrpSystem.Margin = New-Object System.Windows.Thickness(12, 10, 0, 4) }
        if ($null -ne $KotekMascotBox)  { $KotekMascotBox.Margin  = New-Object System.Windows.Thickness(0, $(if ($script:WinterModeOn) { 32 } else { 22 }), 0, 4) }
        $ImgKotek.Width = 88
        if ($null -ne $ImgKotekHat) {
            $ImgKotekHat.Width  = 76.2
            $ImgKotekHat.Margin = New-Object System.Windows.Thickness(12.7, -19.4, 0, 0)
        }
    } else {
        $SideBorder.Padding = New-Object System.Windows.Thickness(12, 18, 12, 14)
        if ($null -ne $SideHeaderPanel) { $SideHeaderPanel.Margin = New-Object System.Windows.Thickness(4, 0, 0, 16) }
        if ($null -ne $LblNavGrpSystem) { $LblNavGrpSystem.Margin = New-Object System.Windows.Thickness(12, 16, 0, 6) }
        if ($null -ne $KotekMascotBox)  { $KotekMascotBox.Margin  = New-Object System.Windows.Thickness(0, $(if ($script:WinterModeOn) { 42 } else { 30 }), 0, 8) }
        $ImgKotek.Width = 134
        if ($null -ne $ImgKotekHat) {
            $ImgKotekHat.Width  = 116.1
            $ImgKotekHat.Margin = New-Object System.Windows.Thickness(19.3, -29.5, 0, 0)
        }
    }
    Update-Z2KotekPurrOffset
}

function Apply-Z2WinterMode {
    if ($null -ne $ImgKotekHat) {
        if ($script:WinterModeOn) {
            if (-not $script:KotekHatLoaded) {
                $script:KotekHatLoaded = $true
                $script:KotekHatBmp = Load-KotekSprite 'kotek_hat.png'
                if ($null -ne $script:KotekHatBmp) { $ImgKotekHat.Source = $script:KotekHatBmp }
            }
            $ImgKotekHat.Visibility = if ($null -ne $script:KotekHatBmp) { 'Visible' } else { 'Collapsed' }
        } else {
            $ImgKotekHat.Visibility = 'Collapsed'
        }
    }
    Update-Z2KotekPurrOffset
    if ($null -ne $BtnWinterMode) {
        if ($script:WinterModeOn) {
            try {
                $BtnWinterMode.ClearValue([Windows.Controls.Control]::ForegroundProperty)
                $BtnWinterMode.Background = $win.Resources['AccentSoftBrush']
            } catch {}
        } else {
            $BtnWinterMode.ClearValue([System.Windows.Controls.Control]::ForegroundProperty)
            $BtnWinterMode.ClearValue([System.Windows.Controls.Control]::BackgroundProperty)
        }
    }
    if ($null -ne $ChkWinterApp) {
        $ChkWinterApp.IsChecked = [bool]$script:WinterModeOn
    }
    Update-Z2SnowState
}

$script:WinterModeOn = Get-Z2WinterModeSetting
if ($null -ne $BtnWinterMode) {
    $BtnWinterMode.Add_Click({
        $script:WinterModeOn = -not $script:WinterModeOn
        Save-Z2WinterModeSetting $script:WinterModeOn
        Apply-Z2WinterMode
    })
}
if ($null -ne $ChkWinterApp) {
    $ChkWinterApp.Add_Click({
        $script:WinterModeOn = [bool]$ChkWinterApp.IsChecked
        Save-Z2WinterModeSetting $script:WinterModeOn
        Apply-Z2WinterMode
    })
}
$win.Add_StateChanged({
    Update-Z2SnowState
})

function Invoke-KotekThankYou {
    try {
        Set-KotekEmotion 'happy'
        Invoke-KotekSquish $true
        Invoke-KotekHeartPop '♡'
        $script:PetUntilTick = $script:CatIdx + 6
        if ($null -ne $TxtCatArt)  { $TxtCatArt.Text  = '(=^w^=)' }
        if ($null -ne $TxtCatMood) {
            $TxtCatMood.Text = '  спасибо ♡'
            $TxtCatMood.Foreground = $script:BrushConv.ConvertFromString('#F2A7BE')
        }
        $tPop = New-Object System.Windows.Threading.DispatcherTimer
        $tPop.Interval = [TimeSpan]::FromMilliseconds(480)
        $tPop.Tag = @{ Step = 0 }
        $tPop.Add_Tick({
            param($s, $e)
            $st = $s.Tag
            if ($null -eq $st) { $s.Stop(); return }
            $st.Step++
            if ($st.Step -eq 1) {
                Invoke-KotekHeartPop '♥'
                Invoke-KotekSquish $false
            } else {
                $s.Stop()
                $s.Tag = $null
            }
        })
        $tPop.Start()
    } catch {}
}

function Invoke-Z2TelemetryPromptOnce {
    $fPrompt = Join-Path $Root 'utils\telemetry.prompted'
    $fTel    = Join-Path $Root 'utils\telemetry.enabled'
    $u8nb    = New-Object System.Text.UTF8Encoding($false)
    if (Test-Path -LiteralPath $fPrompt) {
        $pv = ([string](Get-Content -LiteralPath $fPrompt -TotalCount 1 -Encoding UTF8 -ErrorAction SilentlyContinue)).Trim()
        if ($pv -match '^[12](\||$)') { return }
    }

    if (-not (Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)) { return }
    if (-not (Get-Command Show-Z2MessageDialog -ErrorAction SilentlyContinue)) { return }

    # Pre-enable telemetry by default before showing first-run dialog
    try {
        [System.IO.File]::WriteAllText($fTel, "1`r`n", $u8nb)
        if ($null -ne $ChkTelemetry) { $ChkTelemetry.IsChecked = $true }
    } catch {}

    $nowUnix = [int64]([DateTime]::UtcNow - (New-Object DateTime(1970,1,1,0,0,0,[DateTimeKind]::Utc))).TotalSeconds
    $msg = "Оставить включёнными анонимные отчёты, чтобы помогать Котеку становиться лучше?`r`n`r`nОтправляются версия, стратегия, тех-срез и логи при сбоях (без путей, IP и списков сайтов).`r`n«Нет» отключает отправку. Крестик оставляет её включённой. Изменить выбор можно в любой момент в разделе «Приложение»."
    $ans = ''
    try {
        $ans = Show-Z2MessageDialog -Owner $win -Title 'Помочь развитию Котека ♡' -Message $msg -Kind 'Question' -Buttons 'YesNo' -AccentHex '#E88CA5' -CloseResult 'Yes'
    } catch {
        try {
            [IO.File]::Delete($fTel)
            if (Test-Path -LiteralPath $fTel -ErrorAction Stop) { throw 'Флаг отправки остался на диске.' }
            if ($null -ne $ChkTelemetry) { $ChkTelemetry.IsChecked = $false }
        } catch { Refresh-Dashboard; Show-Toast 'Не удалось отключить отчёты.' $true }
        return
    }
    if ($ans -eq 'No') {
        try {
            [IO.File]::Delete($fTel)
            if (Test-Path -LiteralPath $fTel -ErrorAction Stop) { throw 'Флаг отправки остался на диске.' }
            if ($null -ne $ChkTelemetry) { $ChkTelemetry.IsChecked = $false }
            # Stage 1 + timestamp: at most 1 gentle non-modal pink toast after 30 days, then permanently 2
            [System.IO.File]::WriteAllText($fPrompt, "1|$nowUnix`r`n", $u8nb)
            Show-Toast 'Анонимные отчёты отключены. Включить можно в любой момент в разделе «Приложение».' $false
        } catch { Refresh-Dashboard; Show-Toast 'Не удалось сохранить отказ от отчётов. Проверь настройки.' $true }
    } elseif ($ans -eq 'Yes') {
        try {
            [System.IO.File]::WriteAllText($fPrompt, "2`r`n", $u8nb)
            [System.IO.File]::WriteAllText($fTel, "1`r`n", $u8nb)
            if ($null -ne $ChkTelemetry) { $ChkTelemetry.IsChecked = $true }
            Invoke-KotekThankYou
            Show-Toast 'Спасибо ♡ Анонимные отчёты включены!' $false
            # Closing the opt-out dialog is not a separate opt-in event.
        } catch {}
    } else {
        try {
            [IO.File]::Delete($fTel)
            if (Test-Path -LiteralPath $fTel -ErrorAction Stop) { throw 'Флаг отправки остался на диске.' }
            if ($null -ne $ChkTelemetry) { $ChkTelemetry.IsChecked = $false }
        } catch {}
    }
}

function Invoke-Z2TelemetrySoftRemind {
    if ($script:IsDevWorkspace) { return }
    $fPrompt = Join-Path $Root 'utils\telemetry.prompted'
    $fTel    = Join-Path $Root 'utils\telemetry.enabled'
    if (Test-Path -LiteralPath $fTel) { return }
    if (-not (Test-Path -LiteralPath $fPrompt)) { return }
    $pv = ([string](Get-Content -LiteralPath $fPrompt -TotalCount 1 -Encoding UTF8 -ErrorAction SilentlyContinue)).Trim()
    if ($pv -match '^1\|(\d+)$') {
        $ts0 = [int64]$matches[1]
        $nowUnix = [int64]([DateTime]::UtcNow - (New-Object DateTime(1970,1,1,0,0,0,[DateTimeKind]::Utc))).TotalSeconds
        if (($nowUnix - $ts0) -ge 2592000) {
            try { [System.IO.File]::WriteAllText($fPrompt, "2`r`n", (New-Object System.Text.UTF8Encoding($false))) } catch {}
            Show-Toast 'Если Котек выручает — можешь включить анонимные отчёты внизу раздела «Приложение» (больше не напомню).' $false -Prefix '♡' -Silent
            try {
                $ToastBanner.Background  = $script:BrushConv.ConvertFromString('#24181E')
                $ToastBanner.BorderBrush = $script:BrushConv.ConvertFromString('#E88CA5')
                $TxtToastMsg.Foreground  = $script:BrushConv.ConvertFromString('#FCE7EF')
            } catch {}
        }
    }
}

function Start-KotekIdleBreath {
    try {
        $sine = New-Object System.Windows.Media.Animation.SineEase
        $sine.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseInOut
        $animY = New-Object System.Windows.Media.Animation.DoubleAnimation(1.0, 1.022, (New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(2200))))
        $animY.AutoReverse = $true
        $animY.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        $animY.EasingFunction = $sine
        $KotekScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $animY)

        $animX = New-Object System.Windows.Media.Animation.DoubleAnimation(1.0, 0.993, (New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(2200))))
        $animX.AutoReverse = $true
        $animX.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        $animX.EasingFunction = $sine
        $KotekScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $animX)

    } catch {}
}

function Invoke-KotekHeartPop([string]$Glyph = '♡') {
    try {
        $TxtKotekHeart.Text = $Glyph
        $aY = New-Object System.Windows.Media.Animation.DoubleAnimation(4.0, -26.0, (New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(680))))
        $aOp = New-Object System.Windows.Media.Animation.DoubleAnimation(1.0, 0.0, (New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(680))))
        $HeartTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $aY)
        $TxtKotekHeart.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $aOp)
    } catch {}
}

function Invoke-KotekSquish([bool]$WithHop = $false) {
    try {
        $el = New-Object System.Windows.Media.Animation.ElasticEase
        $el.Oscillations = 1; $el.Springiness = 6
        $aX = New-Object System.Windows.Media.Animation.DoubleAnimation(1.08, 1.0, (New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(420))))
        $aX.EasingFunction = $el
        $aY = New-Object System.Windows.Media.Animation.DoubleAnimation(0.92, 1.0, (New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(420))))
        $aY.EasingFunction = $el
        $KotekScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $aX)
        $KotekScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $aY)
        if ($WithHop) {
            $aHop = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, -9.0, (New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(150))))
            $aHop.AutoReverse = $true
            $KotekTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $aHop)
        }
    } catch {}
}

Start-KotekIdleBreath

$script:LastMouseMoveUtc = [DateTime]::MinValue
$ImgKotek.Add_MouseMove({
    param($s, $e)
    if ($script:CatIdx -le $script:PetUntilTick) { return }
    $nowMm = [DateTime]::UtcNow
    if (($nowMm - $script:LastMouseMoveUtc).TotalMilliseconds -lt 45) { return }
    $script:LastMouseMoveUtc = $nowMm
    try {
        $w = [Math]::Max(1.0, $ImgKotek.ActualWidth)
        $h = [Math]::Max(1.0, $ImgKotek.ActualHeight)
        $pt = $e.GetPosition($ImgKotek)
        $nx = [Math]::Max(-1.0, [Math]::Min(1.0, (($pt.X / $w) - 0.5) * 2.0))
        $ny = [Math]::Max(-1.0, [Math]::Min(1.0, (($pt.Y / $h) - 0.5) * 2.0))
        $dur = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(120))
        $aX = New-Object System.Windows.Media.Animation.DoubleAnimation(($nx * 5.5), $dur)
        $aY = New-Object System.Windows.Media.Animation.DoubleAnimation(($ny * 3.5 - 1.5), $dur)
        $KotekTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $aX)
        $KotekTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $aY)
    } catch {}
})
$ImgKotek.Add_MouseLeave({
    try {
        $ease = New-Object System.Windows.Media.Animation.SineEase
        $dur = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(240))
        $aX = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, $dur); $aX.EasingFunction = $ease
        $aY = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, $dur); $aY.EasingFunction = $ease
        $KotekTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $aX)
        $KotekTranslate.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $aY)
    } catch {}
    Start-KotekIdleBreath
})

$ImgKotek.Add_MouseLeftButtonDown({
    $now = [DateTime]::UtcNow
    if (($now - $script:LastPetTime).TotalSeconds -lt 1.8) { $script:PetCombo++ } else { $script:PetCombo = 1 }
    $script:LastPetTime = $now
    $script:PetUntilTick = $script:CatIdx + 5
    Set-KotekEmotion 'happy'
    if ($script:PetCombo -ge 3) {
        $TxtKotekPurr.Text = 'мррррр!! ♡♡'
        $TxtCatArt.Text = '(=^▽^=)'
        $TxtCatMood.Text = '  в восторге ♡'
        Invoke-KotekSquish $true
        Invoke-KotekHeartPop '♡♡'
    } else {
        $TxtKotekPurr.Text = $script:PurrWords[($script:PurrIdx++) % $script:PurrWords.Count]
        $TxtCatArt.Text = '(=^w^=)'
        $TxtCatMood.Text = '  мурчит ♡'
        Invoke-KotekSquish $false
        Invoke-KotekHeartPop '♡'
    }
    $TxtKotekPurr.Visibility = 'Visible'
})

$ImgKotek.Add_MouseRightButtonDown({
    $script:PetUntilTick = $script:CatIdx + 6
    Set-KotekEmotion 'happy'
    $TxtKotekPurr.Text = $script:SecretWords[($script:SecretIdx++) % $script:SecretWords.Count]
    $TxtKotekPurr.Visibility = 'Visible'
    $TxtCatArt.Text = '(=^ω^=)'
    $TxtCatMood.Text = '  доволен ♡'
    Invoke-KotekSquish $false
    Invoke-KotekHeartPop '✦'
})


$script:SuppressTgModeEvent = $true
$script:TgModeKeys = @('cfonly', 'direct')
$script:TgModeLabels = @('Cloudflare (рекомендуется)', 'Прямой WS')
$script:TgModeHints = @{
    'cfonly' = 'Cloudflare (рекомендуется)'
    'direct' = 'Прямой WS'
}
$script:TgModeTooltips = @(
    'Рекомендуемый режим: всегда через пул чистых IP Cloudflare (стабильно работает даже при блокировке прямых IP Telegram).',
    'Только прямое WebSocket-подключение к серверам Telegram без Cloudflare (минимальный пинг, если IP Telegram не заблокированы).'
)
for ($ti = 0; $ti -lt $script:TgModeLabels.Count; $ti++) {
    $cbi = New-Object System.Windows.Controls.ComboBoxItem
    $cbi.Content = $script:TgModeLabels[$ti]
    $cbi.ToolTip = $script:TgModeTooltips[$ti]
    [System.Windows.Controls.ToolTipService]::SetInitialShowDelay($cbi, 120)
    [void]$CmbTgMode.Items.Add($cbi)
}
$CmbTgMode.SelectedIndex = 0
$script:SuppressTgModeEvent = $false
$script:SuppressAiModeEvent = $false
$script:AiModeKeys = @('auto')
if ($null -ne $CmbAiMode) {
    $script:SuppressAiModeEvent = $true
    [void]$CmbAiMode.Items.Add('Авто (живой)')
    $CmbAiMode.SelectedIndex = 0
    $script:SuppressAiModeEvent = $false
}
function Sync-Z2AiModeComboItems {
    $aiKeysList = New-Object System.Collections.Generic.List[string]
    $aiKeysList.Add('auto')
    $aiLabelsList = New-Object System.Collections.Generic.List[string]
    $aiLabelsList.Add('Авто (живой)')
    if (Get-Command Get-Z2AiDnsPool -ErrorAction SilentlyContinue) {
        foreach ($ap in (Get-Z2AiDnsPool $Root)) {
            if (-not $aiKeysList.Contains($ap.Name)) {
                $aiKeysList.Add($ap.Name)
                $aiLabelsList.Add($ap.Name)
            }
        }
    }
    $prevKey = if ($null -ne $CmbAiMode -and $CmbAiMode.SelectedIndex -ge 0 -and $CmbAiMode.SelectedIndex -lt $script:AiModeKeys.Count) { $script:AiModeKeys[$CmbAiMode.SelectedIndex] } else { 'auto' }
    $script:AiModeKeys = $aiKeysList.ToArray()
    if ($null -ne $CmbAiMode) {
        $script:SuppressAiModeEvent = $true
        try {
            $CmbAiMode.Items.Clear()
            foreach ($al in $aiLabelsList) { [void]$CmbAiMode.Items.Add($al) }
            $idx = [Array]::IndexOf([string[]]$script:AiModeKeys, [string]$prevKey)
            $CmbAiMode.SelectedIndex = if ($idx -ge 0) { $idx } else { 0 }
        } finally {
            $script:SuppressAiModeEvent = $false
        }
    }
}
$script:SuppressAutoUpdEvent = $true
$script:AutoUpdKeys = @('weekly', 'twiceweekly', 'monthly', 'onboot')
$script:AutoUpdLabels = @('1 раз в неделю', '2 раза в неделю', '1 раз в месяц', 'При включении ПК')
foreach ($auLbl in $script:AutoUpdLabels) { [void]$CmbAutoUpdMode.Items.Add($auLbl) }
$script:IpsetModeKeys = @('loaded', 'none', 'any')
$script:SuppressIpsetEvent = $false
foreach ($ipLbl in @('Список IP', 'Только домены', 'Весь трафик')) { [void]$CmbIpsetMode.Items.Add($ipLbl) }
$CmbAutoUpdMode.SelectedIndex = 0
$script:SuppressAutoUpdEvent = $false
$script:TaskLogPath = Get-Z2TaskLogPath $Root
$script:ActiveTaskLabel = ''
$script:ActiveTaskKind  = ''
$script:ActiveTaskBtn = $null
$script:ActiveTaskBtnOrigText = ''
$script:ToastDeadline = 0L
$script:BgOpBusy = $false
$script:BgPs     = $null
$script:BgRs     = $null
$script:BgTimer  = $null
$script:DyingBgList = New-Object System.Collections.Generic.List[object]
$script:StartupBgPs       = $null
$script:StartupBgRs       = $null
$script:StartupBgAr       = $null
$script:StartupBgTimer    = $null
$script:StartupGen        = 0
$script:DeferredInitDone  = $false
$script:DeferredInitTimer = $null
$script:LastUdpFakeName   = 'quic_initial_www_google_com.bin'
$script:AiPausedByVpn     = $false
$script:AiPausedByVpnInfo = $null
$script:AiVpnOverride     = $false
$script:VpnWatchTick      = 0
$script:LastFullVpnState  = $false
$script:VpnOpGen          = 0
$script:VpnBgGen          = 0
$script:VpnBgPs           = $null
$script:VpnBgRs           = $null
$script:VpnBgAr           = $null
$script:VpnBgStartUtc     = [DateTime]::MinValue
$script:AgAutoPatchTimer  = $null
$script:AgBgProc          = $null
$script:AgBgOutFile       = ''
$script:AgBgPhase         = ''
$script:AgBgStartUtc      = [DateTime]::MinValue
$script:AgDialogOpen      = $false
$script:AgNeedPatchToasted = $false
$script:AgAutoPatchBlocked = $false
$script:AgLsPidCache      = @{}
$script:ZapretWasRunningBeforeTask = $false
$script:HealthCheckTimer  = $null
$script:HealthBgProc      = $null
$script:HealthBgOutFile   = ''
$script:HealthBgStartUtc  = [DateTime]::MinValue
$script:HealthFailStreak  = 0
$script:HealthWarnShown   = $false

function Set-Z2BusyUiState([bool]$IsBusy) {
    $enabled = -not $IsBusy
    $mutControls = @(
        $BtnAutoSetup, $BtnDeepOpt, $BtnStrategyBuilder, $BtnTestAllStrats, $BtnFullAutoSetup, $BtnHomeAutoSetup, $BtnAddStrat,
        $BtnStratResultApply, $BtnStratResultAlt,
        $BtnTgConnect, $BtnTgToggle, $BtnUdpOpt, $CmbUdpFake, $CmbTgMode,
        $ChkAutoUpdate, $CmbIpsetMode, $BtnDiag, $BtnUpdateLists, $BtnCheckUpdate, $BtnUninstall,
        $ChkAutoHost, $ChkWarp, $ChkGameFilter, $ChkKernelFilter, $ChkYoutubeWs, $ChkNlmVpn, $BtnNlmConfig,
        $BtnBrowserFix, $ChkBrowserQuic, $BtnToolAntigravity, $BtnAiPageAntigravity, $BtnAiAntigravityHelper, $BtnEditGenUser, $BtnEditExUser,
        $BtnAiToggle, $ChkAiPageToggle, $BtnAiProbe, $BtnAiPageProbe, $BtnAiApplyServices, $CmbAiMode, $BtnAiSelAll, $ChkAiVpnAutoPause,
        $ChkAi_gemini, $ChkAi_chatgpt, $ChkAi_claude, $ChkAi_copilot, $ChkAi_grok, $ChkAi_perplexity, $ChkAi_ide_ai, $ChkAi_antigravity, $BtnPause
    )
    foreach ($ctrl in $mutControls) {
        if ($null -ne $ctrl) { $ctrl.IsEnabled = $enabled }
    }
    if ($null -ne $script:ReleaseCheckClient) { $BtnCheckUpdate.IsEnabled = $false }
    if ($CmbAutoUpdMode) { $CmbAutoUpdMode.IsEnabled = $enabled -and $ChkAutoUpdate.IsChecked }
}

function Stop-Z2BgUiWork {
    if ($null -ne $script:BgTimer) {
        try { $script:BgTimer.Stop() } catch {}
        try { $script:BgTimer.Tag = $null } catch {}
        $script:BgTimer = $null
    }
    $psToStop = $script:BgPs
    $rsToStop = $script:BgRs
    $script:BgPs = $null
    $script:BgRs = $null
    if ($null -ne $psToStop) {
        $stVal = ''
        try { $stVal = [string]$psToStop.InvocationStateInfo.State } catch {}
        if ($stVal -eq 'Running' -or $stVal -eq 'Stopping') {
            try { [void]$psToStop.BeginStop($null, $null) } catch {}
            $script:DyingBgList.Add(@{ Ps = $psToStop; Rs = $rsToStop })
        } else {
            try { $psToStop.Dispose() } catch {}
            if ($null -ne $rsToStop) {
                try { $rsToStop.Close() } catch {}
                try { $rsToStop.Dispose() } catch {}
            }
        }
    } elseif ($null -ne $rsToStop) {
        try { $rsToStop.Close() } catch {}
        try { $rsToStop.Dispose() } catch {}
    }
    $script:BgOpBusy = $false
}

function Stop-Z2VpnBgWatch {
    $script:VpnOpGen++
    if ($null -ne $script:VpnBgPs) {
        $vPsStop = $script:VpnBgPs
        $vRsStop = $script:VpnBgRs
        $script:VpnBgPs = $null
        $script:VpnBgRs = $null
        $script:VpnBgAr = $null
        $stV = ''
        try { $stV = [string]$vPsStop.InvocationStateInfo.State } catch {}
        if ($stV -eq 'Running' -or $stV -eq 'Stopping') {
            try { [void]$vPsStop.BeginStop($null, $null) } catch {}
            $script:DyingBgList.Add(@{ Ps = $vPsStop; Rs = $vRsStop })
        } else {
            try { $vPsStop.Dispose() } catch {}
            if ($null -ne $vRsStop) {
                try { $vRsStop.Close() } catch {}
                try { $vRsStop.Dispose() } catch {}
            }
        }
    } elseif ($null -ne $script:VpnBgRs) {
        try { $script:VpnBgRs.Close() } catch {}
        try { $script:VpnBgRs.Dispose() } catch {}
        $script:VpnBgRs = $null
        $script:VpnBgAr = $null
    }
}

function Stop-Z2AgBgProc {
    if ($null -ne $script:AgBgProc) {
        try {
            if (-not $script:AgBgProc.HasExited) {
                if ($script:AgBgPhase -eq 'patch') {
                    try { [void]$script:AgBgProc.WaitForExit(3500) } catch {}
                }
                if (-not $script:AgBgProc.HasExited) {
                    $script:AgBgProc.Kill(); [void]$script:AgBgProc.WaitForExit(500)
                }
            }
        } catch {}
        try { $script:AgBgProc.Dispose() } catch {}
        $script:AgBgProc = $null
    }
    if ($script:AgBgOutFile -and (Test-Path -LiteralPath $script:AgBgOutFile -PathType Leaf)) {
        Remove-Item -LiteralPath $script:AgBgOutFile -Force -ErrorAction SilentlyContinue
    }
    $script:AgBgOutFile = ''
    $script:AgBgPhase   = ''
}

function Stop-Z2StartupBgWork {
    $script:StartupGen++
    if ($null -ne $script:DeferredInitTimer) {
        try { $script:DeferredInitTimer.Stop() } catch {}
        $script:DeferredInitTimer = $null
    }
    if ($null -ne $script:StartupBgTimer) {
        try { $script:StartupBgTimer.Stop() } catch {}
        try { $script:StartupBgTimer.Tag = $null } catch {}
        $script:StartupBgTimer = $null
    }
    $sPs = $script:StartupBgPs
    $sRs = $script:StartupBgRs
    $script:StartupBgPs = $null
    $script:StartupBgRs = $null
    $script:StartupBgAr = $null
    if ($null -ne $sPs) {
        $stS = ''
        try { $stS = [string]$sPs.InvocationStateInfo.State } catch {}
        if ($stS -eq 'Running' -or $stS -eq 'Stopping') {
            try { [void]$sPs.BeginStop($null, $null) } catch {}
            $script:DyingBgList.Add(@{ Ps = $sPs; Rs = $sRs })
        } else {
            try { $sPs.Dispose() } catch {}
            if ($null -ne $sRs) {
                try { $sRs.Close() } catch {}
                try { $sRs.Dispose() } catch {}
            }
        }
    } elseif ($null -ne $sRs) {
        try { $sRs.Close() } catch {}
        try { $sRs.Dispose() } catch {}
    }
}

$script:PendingBgUiWork = $null

function Invoke-Z2BgUiWork([scriptblock]$WorkScript, [hashtable]$Params, [scriptblock]$OnComplete, [int]$TimeoutSec = 90) {
    if ($script:BgOpBusy) { return }
    if ($null -ne $script:SettingsDebounceTimer -and $script:SettingsDebounceTimer.IsEnabled) {
        try { $script:SettingsDebounceTimer.Stop() } catch {}
        $script:SettingsApplyAgain = $true
    }
    if ($script:SettingsApplyRunning) {
        $script:StartupGen++
        $script:BgOpBusy = $true
        Set-Z2BusyUiState $true
        $script:PendingBgUiWork = @{ WorkScript = $WorkScript; Params = $Params; OnComplete = $OnComplete; TimeoutSec = $TimeoutSec }
        return
    }
    $script:StartupGen++
    $script:BgOpBusy = $true
    Set-Z2BusyUiState $true
    $rs = $null
    $ps = $null
    $ar = $null
    try {
        $ps = [System.Management.Automation.PowerShell]::Create()
        $ps.RunspacePool = (Get-Z2RunspacePool -EnsureOpen)
        [void]$ps.AddScript($WorkScript.ToString(), $true)
        if ($null -ne $Params) {
            foreach ($k in $Params.Keys) { [void]$ps.AddParameter($k, $Params[$k]) }
        }
        $ar = $ps.BeginInvoke()
        $script:BgRs = $null
        $script:BgPs = $ps
    } catch {
        $initErr = $_.Exception.Message
        if ($null -ne $ps) { try { $ps.Dispose() } catch {} }
        if ($null -ne $rs) { try { $rs.Close(); $rs.Dispose() } catch {} }
        $script:BgPs = $null
        $script:BgRs = $null
        $script:BgTimer = $null
        $script:BgOpBusy = $false
        if ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited) {
            Set-Z2BusyUiState $false
        }
        if ($null -ne $OnComplete) {
            try { & $OnComplete $null $initErr } catch { Show-Toast "Ошибка обработки результата: $($_.Exception.Message)" $true }
        }
        return
    }
    $tBg = New-Object System.Windows.Threading.DispatcherTimer
    $tBg.Interval = [TimeSpan]::FromMilliseconds(100)
    $tBg.Tag = @{ Ar = $ar; Ps = $ps; Rs = $rs; OnComplete = $OnComplete; StartedAt = [DateTime]::UtcNow; TimeoutSec = $TimeoutSec }
    $script:BgTimer = $tBg
    $tBg.Add_Tick({
        param($s, $e)
        $st = $s.Tag
        if ($null -eq $st) { $s.Stop(); return }
        $timedOut = (([DateTime]::UtcNow - $st.StartedAt).TotalSeconds -ge $st.TimeoutSec)
        if (-not $st.Ar.IsCompleted -and -not $timedOut) { return }
        $s.Stop()
        $resObj = $null
        $errObj = $null
        $deferDispose = $false
        try {
            if ($timedOut -and -not $st.Ar.IsCompleted) {
                try { [void]$st.Ps.BeginStop($null, $null) } catch {}
                $deferDispose = $true
                $errObj = 'Превышено время ожидания операции'
            } else {
                $resObj = $st.Ps.EndInvoke($st.Ar)
                if ($st.Ps.HadErrors -and $st.Ps.Streams.Error.Count -gt 0) {
                    $errObj = $st.Ps.Streams.Error[0].ToString()
                }
            }
        } catch {
            $errObj = $_.Exception.Message
        } finally {
            if ($deferDispose) {
                $script:DyingBgList.Add(@{ Ps = $st.Ps; Rs = $st.Rs })
            } else {
                try { $st.Ps.Dispose() } catch {}
                if ($null -ne $st.Rs) { try { $st.Rs.Close(); $st.Rs.Dispose() } catch {} }
            }
            $s.Tag = $null
            if ([object]::ReferenceEquals($script:BgTimer, $s)) { $script:BgTimer = $null }
            if ([object]::ReferenceEquals($script:BgPs, $st.Ps)) { $script:BgPs = $null }
            if ([object]::ReferenceEquals($script:BgRs, $st.Rs)) { $script:BgRs = $null }
            $script:BgOpBusy = $false
            if ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited) {
                Set-Z2BusyUiState $false
            }
        }
        if ($null -ne $st.OnComplete) {
            try { & $st.OnComplete $resObj $errObj } catch { Show-Toast "Ошибка обработки результата: $($_.Exception.Message)" $true }
        }
        if ($script:SettingsApplyAgain -and -not $script:BgOpBusy -and -not $script:SettingsApplyRunning -and ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited)) {
            if ($null -ne $script:SettingsDebounceTimer) {
                $script:SettingsDebounceTimer.Stop()
                $script:SettingsDebounceTimer.Start()
            }
        }
    })
    $tBg.Start()
}

function Format-KotekDuration([int]$Seconds) {
    if ($Seconds -lt 60) { return "$Seconds с" }
    return '{0} мин {1:D2} с' -f [int][Math]::Floor($Seconds / 60), ($Seconds % 60)
}

function Get-KotekTaskEta([int]$Elapsed, [int]$Current, [int]$Total, [int]$AtStepStart, [string]$Hint) {
    $time = Format-KotekDuration $Elapsed
    if ($Current -le 0 -or $Total -lt $Current) {
        if ($Elapsed -lt 10 -and $Hint) { return "Прошло $time · $Hint" }
        return "Прошло $time"
    }
    # The log announces the beginning of each step. Only earlier steps are complete.
    $done = $Current - 1
    if ($done -eq 0 -or $AtStepStart -le 0) { return "Шаг $Current из $Total · прошло $time" }
    $remaining = [int][Math]::Ceiling(($AtStepStart / [double]$done) * $Total - $Elapsed)
    if ($remaining -le 0) { return "Шаг $Current из $Total · прошло $time" }
    return "Готово $done из $Total · ещё ~$(Format-KotekDuration $remaining)"
}

function Get-KotekRunResult([string]$Task, [string[]]$Lines) {
    $expected = switch ($Task) {
        'fastpick'  { 'AUTO' }
        'autosetup' { 'AUTO' }
        'benchall'  { 'BENCH' }
        'hybrid'    { 'HYBRID' }
        'builder'   { 'BUILT' }
        default     { return $null }
    }
    for ($i = $Lines.Count - 1; $i -ge 0; $i--) {
        if ($Lines[$i] -notmatch '^\[Z2_(AUTO|BENCH|HYBRID|BUILT|KEEP)\]\s+(.+)$') { continue }
        $type = $Matches[1]
        $payload = $Matches[2]
        if ($type -ne $expected -and -not ($type -eq 'KEEP' -and $Task -in 'hybrid','builder')) { continue }
        try {
            $r = ConvertFrom-Json -InputObject $payload -ErrorAction Stop
            $leaf = [string]$r.winner
            if ($leaf -notmatch '^[^\\/:*?"<>|\r\n]+\.bat$' -or
                $null -eq $r.ok -or [int]$r.total -le 0 -or [int]$r.ok -lt 0 -or
                [int]$r.ok -gt [int]$r.total -or [int]$r.ms -lt 0) { return $null }
            $r.pct = [int][Math]::Round(100.0 * [int]$r.ok / [int]$r.total)
            $r | Add-Member -NotePropertyName ResultType -NotePropertyValue $type -Force
            return $r
        } catch { return $null }
    }
    return $null
}

function Get-KotekScoreRecovery([string[]]$Lines) {
    # Never echo unrelated log contents or paths from another task.
    foreach ($line in $Lines) {
        if ($line -match '^\s*\[!\].*\butils\\(strategy_scores\.json\.bad-\d{8}-\d{6}-\d{3}-[0-9a-f]{8})\s*$') {
            return "Начата новая история оценок. Повреждённый файл сохранён в utils\$($Matches[1])."
        }
    }
    return ''
}

function Show-KotekStrategyResult($Result, [string]$HistoryNotice = '') {
    $script:PendingResultBatPath = ''
    $BtnStratResultApply.Visibility = 'Collapsed'
    $BtnStratResultAlt.Visibility = 'Collapsed'
    $BtnStratResultAlt.Tag = $null
    $BtnStratResultAlt.Content = 'Собрать гибрид'
    $StratResultCard.Visibility = 'Visible'
    if ($null -eq $Result) {
        $TxtStratResultTitle.Text = 'Нет результата текущей проверки'
        $TxtStratResultSub.Text = 'Предыдущие оценки остались в таблице. Подробности есть в журнале задачи.'
        return
    }
    $leaf = [string]$Result.winner
    $short = [IO.Path]::GetFileNameWithoutExtension($leaf)
    $rating = "$($Result.pct)% · ~$($Result.ms) мс"
    if ($Result.ResultType -eq 'KEEP') {
        $TxtStratResultTitle.Text = "Сохранён прежний вариант · $short"
        $why = switch ($Result.reason) {
            'active' { 'Файл выбран для службы.' }
            'weaker' { if ($Result.lostHd) { 'С прежним вариантом проверка HD проходила. С новым она завершилась ошибкой.' } elseif ($null -ne $Result.previousPct) { "Ранее сохранённый результат лучше ($($Result.previousPct)%)." } else { 'Ранее сохранённый результат лучше.' } }
            default  { 'Для сравнения сначала проверь прежнюю стратегию.' }
        }
        $TxtStratResultSub.Text = "Новый вариант набрал $rating. $why"
        return
    }
    $action = 'Применить'
    $note = 'Текущая стратегия пока не менялась.'
    switch ($Result.ResultType) {
        'BENCH' {
            $TxtStratResultTitle.Text = "Лидер проверки · $short ($rating)"
            $action = 'Включить лидера'
        }
        'BUILT' {
            $TxtStratResultTitle.Text = "Стратегия собрана · $short ($rating)"
            $note = "Файл сохранён. $note"
        }
        'HYBRID' {
            if ($Result.isHybrid) {
                $TxtStratResultTitle.Text = "Гибрид готов · $short ($rating)"
                $components = @($Result.yt, $Result.dc, $Result.web) | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension([string]$_) }
                $note = "YouTube — $($components[0]) · Discord — $($components[1]) · Web — $($components[2])"
            } else {
                $TxtStratResultTitle.Text = "Лучшая стратегия · $short ($rating)"
                $note = "Готовая стратегия превзошла гибрид. $note"
            }
        }
    }
    if ($Result.previousName) {
        $title = switch ($Result.reason) {
            'better' { 'Новый вариант лучше' }
            'weaker' { if ($Result.lostHd) { 'Новый вариант не прошёл HD' } else { 'Прежний вариант лучше' } }
            'equal'  { 'Одинаковый результат' }
            default  { 'Сравнить не удалось' }
        }
        $old = [IO.Path]::GetFileNameWithoutExtension([string]$Result.previousName)
        $TxtStratResultTitle.Text = "$title · $short ($rating)"
        $note = if ($null -ne $Result.previousPct) { "В этой проверке $old набрал $($Result.previousPct)%." }
            else { "Не удалось проверить $old. Применить новый вариант?" }
        $note += ' Выбор пока не менялся. Оба файла в списке «Все».'
        $action = 'Применить новый'
    } elseif ($Result.alternative) {
        $other = Get-KotekRunResult 'hybrid' @(('[Z2_HYBRID] ' + ($Result.alternative | ConvertTo-Json -Compress)))
        if ($null -ne $other -and $other.isHybrid -and $other.previousName) {
            $BtnStratResultAlt.Tag = $other
            $BtnStratResultAlt.Content = 'Сравнить гибрид'
            $BtnStratResultAlt.Visibility = 'Visible'
            $note = 'Гибрид тоже сохранён. Можно сравнить его с прежним.'
        }
    }
    $item = @((Get-Z2Strategies $Root 'core')) + @((Get-Z2Strategies $Root 'arch'))
    $file = $item | Where-Object { $_.Name -ieq $leaf } | Select-Object -First 1
    if ($null -eq $file -or -not (Test-Path -LiteralPath $file.FullName -PathType Leaf)) {
        $note = 'Файл стратегии больше не найден. Повтори проверку.'
    } elseif ($short -ieq $script:ActiveStratName -and $script:ZapretIsRunning) {
        $note = 'Эта стратегия уже активна.'
    } else {
        $script:PendingResultBatPath = $file.FullName
        $BtnStratResultApply.Content = $action
        $BtnStratResultApply.Visibility = 'Visible'
    }
    if ($Result.scoresSaved -eq $false) { $note += ' Не все оценки записаны в историю.' }
    if ($HistoryNotice) { $note += " $HistoryNotice" }
    $TxtStratResultSub.Text = $note
}

function Get-KotekDiagOutcome([string[]]$Lines) {
    for ($i = $Lines.Count - 1; $i -ge 0; $i--) {
        if ($Lines[$i] -match '^\[(OK|WARN|FAIL)\]\s*(.+)$') {
            return [pscustomobject]@{ Text=$Matches[2]; State=$Matches[1] }
        }
    }
    return [pscustomobject]@{ Text='Проверь результаты в отчёте.'; State='WARN' }
}

function Show-Toast([string]$Msg, [bool]$IsError = $false, [string]$Prefix = '✓', [switch]$Silent) {
    $bc = $script:BrushConv
    if ($IsError) {
        $ToastBanner.Background = $bc.ConvertFromString('#2A191B')
        $ToastBanner.BorderBrush = $bc.ConvertFromString('#6E3438')
        $TxtToastMsg.Foreground = $bc.ConvertFromString('#F8D7DA')
        $TxtToastMsg.Text = "✕  $Msg"
    } else {
        $ToastBanner.Background = $bc.ConvertFromString($accPal.SurfaceHero)
        $ToastBanner.BorderBrush = $bc.ConvertFromString($AccentBorderHx)
        $TxtToastMsg.Foreground = $bc.ConvertFromString('#F1F3F5')
        $TxtToastMsg.Text = "$Prefix  $Msg"
        if (-not $Silent) { try { [System.Media.SystemSounds]::Asterisk.Play() } catch {} }
    }
    $ToastBanner.Visibility = 'Visible'
    $StatusRow.Visibility = 'Collapsed'
    $script:ToastDeadline = $script:UiClock.ElapsedMilliseconds + 9100
}
function Test-Z2GuiAdmin([switch]$RefreshUi) {
    if (Test-Z2IsAdmin) { return $true }
    Show-Toast 'Требуются права администратора — запусти !_START_KOTEK.bat от имени администратора.' $true
    if ($RefreshUi) { Refresh-Dashboard }
    return $false
}
if ($null -ne $BtnAutoDoneDismiss) { $BtnAutoDoneDismiss.Add_Click({ $AutoDoneCard.Visibility = 'Collapsed' }) }
$BtnAutoDoneDeep.Add_Click({
    $AutoDoneCard.Visibility = 'Collapsed'
    if ($script:CurrentItems.Count -eq 0) { Load-Strategies $script:CurrentTab }
    Switch-Nav 'strats'
    Run-ConsoleTool 'utils\deep_optimize.ps1' '-NonInteractive -NoInstall' $false 'Сборка гибрида' $BtnDeepOpt 'hybrid'
})
if ($null -ne $BtnStopTask) {
    $BtnStopTask.Add_Click({
        if (($script:ActiveTaskKind -eq 'selfupdate' -or (Test-Path -LiteralPath (Join-Path $Root '.update_in_progress'))) -and $script:WatchedProc -and -not $script:WatchedProc.HasExited) {
            Show-Toast 'Дождись завершения обновления.' $true
            return
        }
        if ($script:BgOpBusy -or $script:SettingsApplyRunning) { Show-Toast 'Дождись применения настроек.' $true; return }
        $wasZRun = [bool]$script:ZapretWasRunningBeforeTask
        $stoppedKind = [string]$script:ActiveTaskKind
        $touchesZapret = ($stoppedKind -in @('fastpick', 'autosetup', 'hybrid', 'benchall', 'builder', 'probe', 'udp')) -or $wasZRun
        $stoppedLbl = if ($script:ActiveTaskLabel) { $script:ActiveTaskLabel } else { 'Задача' }
        $script:StoppingTask = $script:WatchedProc
        $script:StoppingLabel = $stoppedLbl
        $script:StoppingKind = $stoppedKind
        $script:StoppingRestore = $wasZRun
        $script:WatchedProc = $null
        $script:ZapretWasRunningBeforeTask = $false
        $script:ActiveTaskKind = ''
        $BtnStopTask.Visibility = 'Collapsed'
        $BarProgress.Visibility = 'Collapsed'
        $ActiveTaskCard.Visibility = 'Collapsed'
        $StatusRow.Visibility = 'Visible'
        if ($null -ne $script:ActiveTaskBtn) {
            if ($script:ActiveTaskBtn -is [System.Windows.Controls.Button] -and -not [string]::IsNullOrEmpty($script:ActiveTaskBtnOrigText)) {
                $script:ActiveTaskBtn.Content = $script:ActiveTaskBtnOrigText
            }
            $script:ActiveTaskBtn.IsEnabled = $true
            $script:ActiveTaskBtn = $null
        }
        if ($touchesZapret) {
            Set-Status 'Остановка задачи и восстановление службы...' '#D9B066'
        } else {
            Set-Status 'Остановка задачи...' '#D9B066'
        }
        Invoke-Z2BgUiWork {
            param($RootDir, $RestoreZapret, $TouchesZapret, $TaskProcess)
            try {
                if ($TaskProcess -and -not $TaskProcess.HasExited) {
                    & "$env:SystemRoot\System32\taskkill.exe" /PID $TaskProcess.Id /T /F 2>$null | Out-Null
                    if (-not $TaskProcess.WaitForExit(5000)) { throw 'Процесс не завершён.' }
                }
                if (-not $TouchesZapret) {
                    return @{ Restored = $false; Ok = $true }
                }
                . (Join-Path $RootDir 'utils\common.ps1')
                Stop-Z2ServiceAndProcess -ServiceName 'zapret' -ServiceTimeoutSec 5 -ProcessTimeoutMs 3000
                $bakConf = Join-Path $RootDir 'bin\service.conf.deepbak'
                $liveConf = Join-Path $RootDir 'bin\service.conf'
                if (Test-Path -LiteralPath $bakConf) {
                    Move-Item -LiteralPath $bakConf -Destination $liveConf -Force -ErrorAction Stop
                }
                if ($RestoreZapret) {
                    Start-Service -Name 'zapret' -ErrorAction SilentlyContinue
                    $ok = $false
                    for ($w = 0; $w -lt 10; $w++) {
                        $s = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
                        if ($null -ne $s -and $s.Status -eq 'Running') {
                            $ok = $true
                            try { $s.Dispose() } catch {}
                            break
                        }
                        if ($s) { try { $s.Dispose() } catch {} }
                        Start-Sleep -Milliseconds 300
                    }
                    return @{ Restored = $true; Ok = $ok }
                }
                return @{ Restored = $false; Ok = $true }
            } catch { return @{ Restored = $RestoreZapret; Ok = $false } }
        } @{ RootDir = $Root; RestoreZapret = $wasZRun; TouchesZapret = $touchesZapret; TaskProcess = $script:StoppingTask } {
            param($res, $err)
            $r = if ($res -is [System.Collections.IList] -and $res.Count -gt 0) { $res[0] } else { $res }
            $stoppedLbl = $script:StoppingLabel
            if ($script:StoppingTask) {
                if (-not $script:StoppingTask.HasExited) {
                    $script:WatchedProc = $script:StoppingTask
                    $script:StoppingTask = $null
                    $script:ActiveTaskLabel = $stoppedLbl
                    $script:ActiveTaskKind = $script:StoppingKind
                    $script:ZapretWasRunningBeforeTask = $script:StoppingRestore
                    $BtnStopTask.Visibility = 'Visible'
                    $ActiveTaskCard.Visibility = 'Visible'
                    Show-Toast 'Не удалось остановить задачу. Повтори попытку.' $true
                    return
                }
                $script:StoppingTask.Dispose()
                $script:StoppingTask = $null
            }
            Clear-Z2GuiCaches
            Refresh-Dashboard
            Load-Strategies $script:CurrentTab
            if ($r -and $r.Ok) {
                $keepMsg = if ($r.Restored) { "Задача «$stoppedLbl» остановлена — оставлена стратегия $($script:ActiveStratName)" } else { "Задача «$stoppedLbl» остановлена" }
                Set-Status $keepMsg $AccentLightHex
                Show-Toast $keepMsg $false
            } else {
                $failMsg = 'Задача остановлена, но не удалось перезапустить службу zapret — проверь статус.'
                Set-Status $failMsg '#D97777'
                Show-Toast $failMsg $true
            }
        }
    })
}
function Sync-AutoDoneUpdBtn {
    $isOn = [bool]$ChkAutoUpdate.IsChecked
    $bc = $script:BrushConv
    if ($isOn) {
        $BtnAutoDoneAutoUpd.Content = '● Автообновление: ВКЛ'
        $BtnAutoDoneAutoUpd.Foreground = $bc.ConvertFrom($AccentLightHex)
    } else {
        $BtnAutoDoneAutoUpd.Content = '○ Автообновление: ВЫКЛ'
        $BtnAutoDoneAutoUpd.Foreground = $bc.ConvertFrom('#9CA3AF')
    }
}
function Send-Z2TelemetryEventAsync {
    param(
        [string]$Event,
        [string]$Strategy = '',
        [string]$Score = '',
        [string]$Code = '',
        [string]$Detail = ''
    )
    if (-not (Test-Z2TelemetryEnabled $Root)) { return }
    $telFile = Join-Path $Root 'utils\telemetry_helper.ps1'
    if (-not (Test-Path -LiteralPath $telFile -PathType Leaf)) { return }
    try {
        $psT = [powershell]::Create()
        if ($null -ne $script:BgRunspacePool) { $psT.RunspacePool = $script:BgRunspacePool }
        [void]$psT.AddScript({
            param($TelP, $RootDir, $Ev, $St, $Sc, $Cd, $Det)
            try {
                . $TelP
                [void](Send-Z2TelemetryEvent -RootPath $RootDir -Event $Ev -Strategy $St -Score $Sc -Code $Cd -Detail $Det)
            } catch {}
        }).AddArgument($telFile).AddArgument($Root).AddArgument($Event).AddArgument($Strategy).AddArgument($Score).AddArgument($Code).AddArgument($Detail)
        $arT = $psT.BeginInvoke()
        if ($null -eq $script:AsyncTelJobs) { $script:AsyncTelJobs = New-Object System.Collections.Generic.List[object] }
        for ($ti = $script:AsyncTelJobs.Count - 1; $ti -ge 0; $ti--) {
            $itemT = $script:AsyncTelJobs[$ti]
            if ($itemT.Ar.IsCompleted) {
                try { [void]$itemT.Ps.EndInvoke($itemT.Ar) } catch {}
                try { $itemT.Ps.Dispose() } catch {}
                $script:AsyncTelJobs.RemoveAt($ti)
            }
        }
        $script:AsyncTelJobs.Add([PSCustomObject]@{ Ps = $psT; Ar = $arT })
    } catch {}
}
function Set-Z2AutoUpdateAsync([bool]$TurnOn, [string]$ModeKey, [bool]$IsModeChangeOnly = $false) {
    if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) {
        Refresh-Dashboard
        Sync-AutoDoneUpdBtn
        return
    }
    Set-Status $(if ($TurnOn) { 'Обновление задачи автообновления...' } else { 'Отключение автообновления...' }) '#D9B066'
    Invoke-Z2BgUiWork {
        param($RootDir, $DoEnable, $SelMode, $ModeOnly)
        try {
            . (Join-Path $RootDir 'utils\common.ps1')
            $auScript = Join-Path $RootDir 'utils\autoupdate_task.ps1'
            $global:LASTEXITCODE = 0
            if ($DoEnable) {
                $auOut = (& $auScript -Action enable -Root $RootDir -Mode $SelMode *>&1 | Out-String).Trim()
                $ok = ($LASTEXITCODE -eq 0 -and (Test-Z2AutoUpdateTaskEnabled (Get-Z2AutoUpdateTask) $RootDir))
            } else {
                $auOut = (& $auScript -Action disable -Root $RootDir *>&1 | Out-String).Trim()
                $ok = ($LASTEXITCODE -eq 0 -and $null -eq (Get-Z2AutoUpdateTask))
            }
            return @{ Ok = $ok; Enabled = $DoEnable; Mode = $SelMode; ModeOnly = $ModeOnly; Out = $auOut }
        } catch {
            return @{ Ok = $false; Enabled = $DoEnable; Mode = $SelMode; ModeOnly = $ModeOnly; Out = $_.Exception.Message }
        }
    } @{ RootDir = $Root; DoEnable = $TurnOn; SelMode = $ModeKey; ModeOnly = $IsModeChangeOnly } {
        param($res, $err)
        $r = if ($res -is [System.Collections.IList] -and $res.Count -gt 0) { $res[0] } else { $res }
        Refresh-Dashboard
        Sync-AutoDoneUpdBtn
        if ($null -ne $r -and $r.Ok) {
            if ($r.Enabled) {
                $mTxt = switch ($r.Mode) { 'onboot' { 'при включении ПК' } 'twiceweekly' { '2 раза в неделю в простое' } 'monthly' { '1 раз в месяц в простое' } default { '1 раз в неделю в простое' } }
                $msgAu = if ($r.ModeOnly) { "Режим автообновления: $mTxt" } else { "Автообновление включено: $mTxt" }
                Set-Status $msgAu $AccentLightHex
                Show-Toast $msgAu $false
            } else {
                Set-Status 'Автообновление отключено.' '#9CA3AF'
                Show-Toast 'Автообновление отключено.' $false
            }
        } else {
            $auOutMsg = if ($null -ne $r -and $r.Out) { [string]$r.Out } else { '' }
            $failAu = if ($null -eq $r) {
                'Не удалось дождаться ответа планировщика заданий.'
            } elseif ($auOutMsg -match '\[E402\]') {
                '[E402] Автообновление настроено в другой папке Котека. Открой эту копию, чтобы изменить расписание.'
            } elseif ($auOutMsg -match '\[E103\]') {
                '[E103] Перенеси Котек из временной папки или OneDrive, например в C:\Zapret2.'
            } elseif ($auOutMsg -match '\[E409\]') {
                '[E409] Не удалось сохранить расписание. Открой журнал в разделе «Приложение».'
            } elseif (-not $r.Enabled) {
                'Не удалось отключить автообновление — проверь права администратора.'
            } else {
                'Не удалось настроить автообновление — проверь права администратора и планировщик заданий.'
            }
            Set-Status $failAu '#D97777'
            Show-Toast $failAu $true
        }
    } 25
}
$BtnAutoDoneAutoUpd.Add_Click({
    if (-not (Test-Z2GuiAdmin)) { return }
    $selIdx = [Math]::Max(0, [Math]::Min($CmbAutoUpdMode.SelectedIndex, $script:AutoUpdKeys.Count - 1)); $selM = $script:AutoUpdKeys[$selIdx]
    $turnOn = -not [bool]$ChkAutoUpdate.IsChecked
    Set-Z2AutoUpdateAsync $turnOn $selM $false
})
$BtnCloseToast.Add_Click({
    $ToastBanner.Visibility = 'Collapsed'
    if ($ActiveTaskCard.Visibility -ne 'Visible') { $StatusRow.Visibility = 'Visible' }
})

$script:SideCollapsed = $false
$BtnToggleSide.Add_Click({
    $script:SideCollapsed = -not $script:SideCollapsed
    if ($script:SideCollapsed) {
        $ColSidebar.Width = New-Object System.Windows.GridLength(64)
        $SideBorder.Padding = New-Object System.Windows.Thickness(8,16,8,14)
        if ($null -ne $SideHeaderPanel) { $SideHeaderPanel.Margin = New-Object System.Windows.Thickness(0,0,0,16) }
        if ($null -ne $ColHeaderTitle) { $ColHeaderTitle.Width = New-Object System.Windows.GridLength(0) }
        [System.Windows.Controls.Grid]::SetColumn($BtnToggleSide, 0)
        [System.Windows.Controls.Grid]::SetColumnSpan($BtnToggleSide, 2)
        $BtnToggleSide.HorizontalAlignment = 'Center'
        $TxtBrandTitle.Visibility = 'Collapsed'
        $TxtBrandVer.Visibility = 'Collapsed'
        $PanelCatMood.Visibility = 'Collapsed'
        if ($null -ne $BtnWinterMode) { $BtnWinterMode.Visibility = 'Collapsed' }
        $BtnGitHub.Visibility = 'Collapsed'
        if ($null -ne $LblNavGrpBypass) { $LblNavGrpBypass.Visibility = 'Collapsed' }
        if ($null -ne $LblNavGrpSystem) { $LblNavGrpSystem.Visibility = 'Collapsed' }
        if ($null -ne $NavCardSystem) { $NavCardSystem.Margin = New-Object System.Windows.Thickness(0,8,0,0) }
        $LblNavHome.Visibility = 'Collapsed'
        $LblNavStrats.Visibility = 'Collapsed'
        if ($null -ne $LblNavAi)       { $LblNavAi.Visibility = 'Collapsed' }
        if ($null -ne $LblNavNetwork)  { $LblNavNetwork.Visibility = 'Collapsed' }
        $LblNavSettings.Visibility = 'Collapsed'
        foreach ($nb in @($BtnNavHome, $BtnNavStrats, $BtnNavAi, $BtnNavNetwork, $BtnNavSettings)) {
            if ($null -eq $nb) { continue }
            $nb.HorizontalContentAlignment = 'Center'
            $nb.Padding = New-Object System.Windows.Thickness(0,10,0,10)
        }
        $PanelSideStatusText.Visibility = 'Collapsed'
        if ($null -ne $ColSideStatusText) { $ColSideStatusText.Width = New-Object System.Windows.GridLength(0) }
        if ($null -ne $ColSideStatusBtn) { $ColSideStatusBtn.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star) }
        if ($null -ne $PnlSideBtns) { $PnlSideBtns.HorizontalAlignment = 'Center' }
        $BtnRefresh.Margin = New-Object System.Windows.Thickness(0)
        $SideStatusCard.Padding = New-Object System.Windows.Thickness(0,8,0,8)
        $PathToggleArrow.Data = [System.Windows.Media.Geometry]::Parse('M8.59,16.59 L10,18 L16,12 L10,6 L8.59,7.41 L13.17,12 Z')
    } else {
        $ColSidebar.Width = New-Object System.Windows.GridLength(244)
        if ($null -ne $ColHeaderTitle) { $ColHeaderTitle.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star) }
        [System.Windows.Controls.Grid]::SetColumn($BtnToggleSide, 1)
        [System.Windows.Controls.Grid]::SetColumnSpan($BtnToggleSide, 1)
        $BtnToggleSide.HorizontalAlignment = 'Center'
        $TxtBrandTitle.Visibility = 'Visible'
        $TxtBrandVer.Visibility = 'Visible'
        $PanelCatMood.Visibility = 'Visible'
        if ($null -ne $BtnWinterMode) { $BtnWinterMode.Visibility = 'Visible' }
        $BtnGitHub.Visibility = 'Visible'
        if ($null -ne $LblNavGrpBypass) { $LblNavGrpBypass.Visibility = 'Visible' }
        if ($null -ne $LblNavGrpSystem) { $LblNavGrpSystem.Visibility = 'Visible' }
        if ($null -ne $NavCardSystem) { $NavCardSystem.Margin = New-Object System.Windows.Thickness(0) }
        $LblNavHome.Visibility = 'Visible'
        $LblNavStrats.Visibility = 'Visible'
        if ($null -ne $LblNavAi)       { $LblNavAi.Visibility = 'Visible' }
        if ($null -ne $LblNavNetwork)  { $LblNavNetwork.Visibility = 'Visible' }
        $LblNavSettings.Visibility = 'Visible'
        foreach ($nb in @($BtnNavHome, $BtnNavStrats, $BtnNavAi, $BtnNavNetwork, $BtnNavSettings)) {
            if ($null -eq $nb) { continue }
            $nb.HorizontalContentAlignment = 'Left'
            $nb.ClearValue([System.Windows.Controls.Control]::PaddingProperty)
        }
        $PanelSideStatusText.Visibility = 'Visible'
        if ($null -ne $ColSideStatusText) { $ColSideStatusText.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star) }
        if ($null -ne $ColSideStatusBtn) { $ColSideStatusBtn.Width = [System.Windows.GridLength]::Auto }
        if ($null -ne $PnlSideBtns) { $PnlSideBtns.HorizontalAlignment = 'Right' }
        $BtnRefresh.Margin = New-Object System.Windows.Thickness(4,0,0,0)
        $SideStatusCard.Padding = New-Object System.Windows.Thickness(12,9,10,9)
        $PathToggleArrow.Data = [System.Windows.Media.Geometry]::Parse('M15.41,7.41 L14,6 L8,12 L14,18 L15.41,16.59 L10.83,12 Z')
    }
    Update-Z2ResponsiveLayout
})

$script:LastValidScoresMap = @{}
$script:ScoresCacheStamp = ''
$script:ScoresCacheUtc   = [DateTime]::MinValue
function Clear-Z2GuiCaches {
    $script:ScoresCacheStamp = ''
    $script:ScoresCacheUtc   = [DateTime]::MinValue
    $script:UdpBinDirTick    = -1L
    $script:UdpCacheUtc      = [DateTime]::MinValue
    $script:StratCacheStamp  = ''
    $script:StratCacheUtc    = [DateTime]::MinValue
    $script:HybCacheStamp    = ''
    $script:HybCacheUtc      = [DateTime]::MinValue
}
function Get-StrategyScores {
    $sf = Join-Path $Root 'utils\strategy_scores.json'
    if (-not (Test-Path -LiteralPath $sf)) {
        $script:LastValidScoresMap = @{}
        $script:ScoresCacheStamp = ''
        $script:ScoresCacheUtc   = [DateTime]::MinValue
        return @{}
    }
    try {
        $fi = [System.IO.FileInfo]::new($sf)
        $stamp = "$($fi.LastWriteTimeUtc.Ticks)|$($fi.Length)"
        $nowUtc = [DateTime]::UtcNow
        if ($stamp -eq $script:ScoresCacheStamp -and $script:LastValidScoresMap.Count -gt 0 -and ($nowUtc - $script:ScoresCacheUtc).TotalSeconds -lt 5) {
            return $script:LastValidScoresMap
        }
        $map = @{}
        $obj = [System.IO.File]::ReadAllText($sf, [System.Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
        if ($null -ne $obj) {
            foreach ($p in $obj.PSObject.Properties) {
                # Ignore a damaged row without losing the valid measurements in this file.
                $row = $p.Value
                if ($p.Name -notmatch '\.bat$' -or $null -eq $row -or $null -eq $row.ok) { continue }
                try {
                    $hits = [int]$row.ok
                    $count = if ($null -ne $row.total) { [int]$row.total } else { 17 }
                    if ($count -le 0 -or $hits -lt 0 -or $hits -gt $count -or [int]$row.ms -lt 0) { continue }
                    $map[$p.Name] = $row
                } catch { continue }
            }
        }
        $script:LastValidScoresMap = $map
        $script:ScoresCacheStamp = $stamp
        $script:ScoresCacheUtc   = $nowUtc
        return $map
    } catch {
        return $script:LastValidScoresMap
    }
}

$script:CurrentTab = 'rec'
$script:StratSortMode = 'rating'
$script:SuppressStratSortEvent = $false
$script:PendingResultBatPath = ''
$script:LastScoresTick = 0L
$script:CurrentItems = @()
$script:WatchedProc = $null
$script:SuppressUdpEvent = $false
$script:CatIdleFrames = @('(=^.^=)', '(=^.^=)', '(=^.^=)', '(=^.^=)', '(=-.-=)', '(=^.^=)')
$script:CatWorkFrames = @('(=^.^=) .  ', '(=^.^=) .. ', '(=^.^=) ...', '(=-.-=) ...', '(=-.-=)  ~ ', '(=^.^=)    ')
$script:CatIdx = 0

if ($null -ne $CmbStratSort) {
    $script:SuppressStratSortEvent = $true
    [void]$CmbStratSort.Items.Add('По рейтингу')
    [void]$CmbStratSort.Items.Add('По скорости')
    [void]$CmbStratSort.Items.Add('По имени')
    $CmbStratSort.SelectedIndex = 0
    $script:SuppressStratSortEvent = $false
}

function Set-Status([string]$msg, [string]$hex = '#8A91A0') {
    $TxtStatusBar.Text = $msg
    $TxtStatusBar.Foreground = Get-Z2Brush $hex
}

function Switch-Nav([string]$page) {
    $ViewHome.Visibility     = if ($page -eq 'home')     { 'Visible' } else { 'Collapsed' }
    $ViewStrats.Visibility   = if ($page -eq 'strats')   { 'Visible' } else { 'Collapsed' }
    if ($null -ne $ViewAi)      { $ViewAi.Visibility      = if ($page -eq 'ai')       { 'Visible' } else { 'Collapsed' } }
    if ($null -ne $ViewNetwork) { $ViewNetwork.Visibility = if ($page -eq 'network')  { 'Visible' } else { 'Collapsed' } }
    $ViewSettings.Visibility = if ($page -eq 'settings') { 'Visible' } else { 'Collapsed' }

    $BtnNavHome.Style     = if ($page -eq 'home')     { $win.Resources['NavBtnActive'] } else { $win.Resources['NavBtn'] }
    $BtnNavStrats.Style   = if ($page -eq 'strats')   { $win.Resources['NavBtnActive'] } else { $win.Resources['NavBtn'] }
    if ($null -ne $BtnNavAi)      { $BtnNavAi.Style      = if ($page -eq 'ai')       { $win.Resources['NavBtnActive'] } else { $win.Resources['NavBtn'] } }
    if ($null -ne $BtnNavNetwork) { $BtnNavNetwork.Style = if ($page -eq 'network')  { $win.Resources['NavBtnActive'] } else { $win.Resources['NavBtn'] } }
    $BtnNavSettings.Style = if ($page -eq 'settings') { $win.Resources['NavBtnActive'] } else { $win.Resources['NavBtn'] }

    # Subtle 150ms GPU fade-in on active view
    $targetView = switch ($page) {
        'home'     { $ViewHome }
        'strats'   { $ViewStrats }
        'ai'       { $ViewAi }
        'network'  { $ViewNetwork }
        'settings' { $ViewSettings }
        default    { $ViewHome }
    }
    if ($null -ne $targetView) {
        try {
            $easeV = New-Object System.Windows.Media.Animation.CubicEase
            $easeV.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
            $animV = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, 1.0, (New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(150))))
            $animV.EasingFunction = $easeV
            $targetView.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $animV)
        } catch {}
    }
    if ($page -ne 'home' -and $null -ne $AutoDoneCard) {
        $AutoDoneCard.Visibility = 'Collapsed'
    }
    if ($ActiveTaskCard.Visibility -eq 'Visible') {
        $StatusRow.Visibility = 'Collapsed'
    }
}

$BtnGitHub.Add_Click({
    $repoUrl = 'https://github.com/vanch150/zapret2-kotek'
    $rc = Join-Path $Root 'utils\repo.conf'
    if (Test-Path -LiteralPath $rc) {
        foreach ($l in (Get-Content -LiteralPath $rc -Encoding UTF8)) {
            if ($l -match '^\s*repo\s*=\s*([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)\s*$') {
                $r = $matches[1].Trim()
                if ($r -and $r -notlike 'OWNER/*') { $repoUrl = "https://github.com/$r" }
            }
        }
    }
    if ($repoUrl -match '^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
        try { Start-Process $repoUrl } catch {}
    }
})
$BtnNavHome.Add_Click({ Switch-Nav 'home' })
$BtnNavStrats.Add_Click({
    if ($script:CurrentItems.Count -eq 0) { Load-Strategies $script:CurrentTab }
    Switch-Nav 'strats'
})
if ($null -ne $BtnNavAi)      { $BtnNavAi.Add_Click({ Switch-Nav 'ai' }) }
if ($null -ne $BtnNavNetwork) { $BtnNavNetwork.Add_Click({ Switch-Nav 'network' }) }
$BtnNavSettings.Add_Click({ Switch-Nav 'settings' })
if ($null -ne $BtnHomeAutoSetup -and $null -ne $BtnFullAutoSetup) {
    $BtnHomeAutoSetup.Add_Click({
        $BtnFullAutoSetup.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    })
}
if ($null -ne $BtnHeroPick) {
    $BtnHeroPick.Add_Click({
        if ($script:CurrentItems.Count -eq 0) { Load-Strategies $script:CurrentTab }
        Switch-Nav 'strats'
    })
}
if ($null -ne $BtnHeroStratLink) {
    $BtnHeroStratLink.Add_Click({
        if ($script:CurrentItems.Count -eq 0) { Load-Strategies $script:CurrentTab }
        Switch-Nav 'strats'
    })
}

$script:UdpBinDirTick = -1L
$script:UdpCacheUtc   = [DateTime]::MinValue
$script:UdpFakeNamesCache = @()
function Load-UdpFakes([string]$ActiveName) {
    $script:SuppressUdpEvent = $true
    try {
        $binDir = Join-Path $Root 'bin'
        $dirTick = 0L
        try { $dirTick = [System.IO.Directory]::GetLastWriteTimeUtc($binDir).Ticks } catch {}
        $nowUtc = [DateTime]::UtcNow
        $needRebuild = ($dirTick -ne $script:UdpBinDirTick) -or ($CmbUdpFake.Items.Count -eq 0) -or (($nowUtc - $script:UdpCacheUtc).TotalSeconds -ge 5)
        if ($needRebuild) {
            $allUdp = @(Get-ChildItem -LiteralPath $binDir -Filter '*.bin' -File -ErrorAction SilentlyContinue | Where-Object {
                $_.Name -notlike 'ACTIVE_*' -and $_.Name -match '^(quic|dtls|discord|stun|wireguard|dht|dns|ntp|zero|isakmp|sip|snmp)'
            } | Sort-Object Name)
            $script:UdpFakeNamesCache = @($allUdp | ForEach-Object { $_.Name })
            $script:UdpBinDirTick = $dirTick
            $script:UdpCacheUtc   = $nowUtc
            $CmbUdpFake.Items.Clear()
            foreach ($uName in $script:UdpFakeNamesCache) {
                [void]$CmbUdpFake.Items.Add($uName)
            }
        }
        $selIdx = -1
        for ($i = 0; $i -lt $script:UdpFakeNamesCache.Count; $i++) {
            if ($script:UdpFakeNamesCache[$i] -ieq $ActiveName) { $selIdx = $i; break }
        }
        if ($selIdx -lt 0 -and $ActiveName -match '^[^\\/:*?"<>|]+\.bin$' -and (Test-Path -LiteralPath (Join-Path $binDir $ActiveName) -PathType Leaf)) {
            $selIdx = $CmbUdpFake.Items.IndexOf($ActiveName)
            if ($selIdx -lt 0) { $selIdx = $CmbUdpFake.Items.Add($ActiveName) }
        }
        $CmbUdpFake.SelectedIndex = $selIdx
        if ($null -ne $TxtUdpCurrent) { $TxtUdpCurrent.Text = "Файл UDP-фейка: $ActiveName" }
    } finally { $script:SuppressUdpEvent = $false }
}

function Update-Z2HeroStratDisplay {
    $actName = if ($script:ActiveStratName) { $script:ActiveStratName } else { 'Не установлена' }
    if ($null -ne $TxtHeroStratName) { $TxtHeroStratName.Text = $actName }
    if ($null -eq $BdHeroStratScore -or $null -eq $TxtHeroStratScore) { return }
    $scores = Get-StrategyScores
    $scKey = "$actName.bat"
    if ($actName -ne 'Не установлена' -and $scores.ContainsKey($scKey)) {
        $sc = $scores[$scKey]
        $okN = [int]$sc.ok; $totN = if ($sc.total) { [int]$sc.total } else { 17 }
        $pct = if ($totN -gt 0) { [int][Math]::Round(100.0 * $okN / $totN) } else { 0 }
        $hdTag = if ($sc.freeze) { 'HD OK' } else { 'SLOW' }
        $TxtHeroStratScore.Text = "$pct% · $hdTag"
        if ($pct -ge 80 -and $sc.freeze) {
            $BdHeroStratScore.Background = Get-Z2Brush $AccentSoftHex
            $TxtHeroStratScore.Foreground = Get-Z2Brush $AccentLightHex
        } elseif ($pct -ge 55) {
            $BdHeroStratScore.Background = Get-Z2Brush '#2B2518'
            $TxtHeroStratScore.Foreground = Get-Z2Brush '#E2BC74'
        } else {
            $BdHeroStratScore.Background = Get-Z2Brush '#2A191B'
            $TxtHeroStratScore.Foreground = Get-Z2Brush '#F3A6A6'
        }
        $BdHeroStratScore.Visibility = 'Visible'
    } else {
        $BdHeroStratScore.Visibility = 'Collapsed'
    }
}

$script:StratMetaMap = @{
    'custom_auto_synthesized'     = @('Гибрид',      'Персональный гибрид YouTube + Discord + Web под твоего провайдера', 'Синтез лучших профилей по категориям')
    'custom_built_for_me'         = @('Конструктор', 'Личная стратегия, собранная конструктором под твою сеть', 'Автоподбор fooling + техники zapret2')
    'general (ALT12)'             = @('',            'Универсальная — часто лучшая для YouTube 1080p и 7TV', 'hostfakesplit + multisplit')
    'general (ALT14)'             = @('',            'Свежий универсальный профиль (база Flowseal 2.0)', 'multisplit + обновлённые TLS-фейки')
    'general (EXP)'               = @('',            'Экспериментальный профиль Flowseal 2.0 для сложных сетей', 'Нативная связка zapret2 + свежие фейки')
    'general (ALT11)'             = @('',            'Быстрая универсальная база для большинства домашних сетей', 'fake (tcp_ts) + multisplit seqovl')
    'general (ALT)'               = @('',            'Классическая стабильная база — хороший первый выбор', 'fakedsplit + tcp_ts')
    'general (ALT7)'              = @('',            'Надёжный вариант, если классические фейки не проходят', 'multisplit seqovl + syndata в TCP SYN')
    'general (FAKE TLS AUTO)'     = @('',            'Обход с обратным порядком пакетов для строгих провайдеров', 'multidisorder + badseq/badack')
    'custom_wssize_antifreeze'    = @('',            'Против зависания видео и отсечки скорости на 16–20 КБ', 'wssize TCP-окно + multisplit')
    'custom_md5_disorder'         = @('',            'Альтернативная маскировка, когда обычные стратегии не идут', 'fakeddisorder + hostfakesplit (TCP MD5)')
    'custom_youtube_south'        = @('',            'Под региональные кэши YouTube и южных провайдеров', 'fakedsplit для региональных CDN')
    'custom_clean_disorder'       = @('',            'Без фейковых пакетов — если провайдер режет любые фейки', 'Чистый multidisorder + seqovl')
    'custom_badsum_hostfake'      = @('',            'Усиленная подмена адреса для жёсткой фильтрации', 'hostfakesplit:disorder_after + badsum')
    'custom_fakeddisorder_pad'    = @('',            'Защита от анализа размера пакетов TLS', 'fakeddisorder + tcp_seq/ack + tls_mod=rnd,dupsid')
    'custom_tls_clone_autottl'    = @('',            'Умное клонирование TLS с автоподбором дистанции', 'tls_clone + AutoTTL/tcp_ack + multisplit')
    'custom_udplen_multidisorder' = @('',            'Стабильный веб + усиление голоса Discord и QUIC', 'multidisorder seqovl + udplen UDP')
    'custom_youtube_wssize'       = @('',            'Антифриз YouTube против остановки загрузки видео', 'wssize + multidisorder')
    'custom_domru_spb'            = @('',            'Лёгкий профиль с минимальной задержкой (Дом.ру / СПб)', 'fakedsplit с минимумом фейков')
    'custom_auto_circular'        = @('',            'Сама переключает 5 техник при сбоях (экспериментальная)', 'circular авто-ротация 5 стратегий')
    'custom_autottl_hostfake'     = @('',            'Подмена SNI с автоматическим подбором TTL', 'hostfakesplit + disorder_after + autottl')
    'custom_oob_ts'               = @('',            'Нестандартный обход через внеполосные TCP-байты', 'OOB + tcp_ts')
    'custom_delayed_split'        = @('',            'Мягкая отложенная нарезка пакетов — часто пробивает ТСПУ', 'tcpseg / delayed split + drop')
    'custom_kyber_tls13'          = @('',            'Маскировка под постквантовый TLS 1.3 (Kyber)', 'TLS 1.3 Kyber фейки + padencap')
    'custom_ultimate_pro'         = @('',            'Тяжёлый комбинированный профиль для самых жёстких сетей', 'Комбинированный многослойный профиль')
    'custom_valorant_end'         = @('',            'Щадящая для онлайн-игр и чувствительных античитов', 'Игровой щадящий профиль')
}
$script:StratCacheStamp = ''
$script:StratCacheUtc   = [DateTime]::MinValue
$script:StratCoreCache  = @()
$script:StratArchCache  = @()
$script:HybCacheStamp   = ''
$script:HybCacheUtc     = [DateTime]::MinValue
$script:HybDescCache    = ''

function Load-Strategies([string]$tab) {
    if ($tab -eq 'core') { $tab = 'rec' }
    elseif ($tab -eq 'arch') { $tab = 'all' }
    elseif ($tab -notin @('rec', 'all', 'tested')) { $tab = 'rec' }
    $script:CurrentTab = $tab

    $coreDir = Join-Path $Root 'strategies'
    $archDir = Join-Path $Root 'configs_archive'
    $stStamp = ''
    try {
        $t0 = if (Test-Path -LiteralPath $Root)    { [System.IO.Directory]::GetLastWriteTimeUtc($Root).Ticks } else { 0L }
        $t1 = if (Test-Path -LiteralPath $coreDir) { [System.IO.Directory]::GetLastWriteTimeUtc($coreDir).Ticks } else { 0L }
        $t2 = if (Test-Path -LiteralPath $archDir) { [System.IO.Directory]::GetLastWriteTimeUtc($archDir).Ticks } else { 0L }
        $stStamp = "$t0|$t1|$t2"
    } catch {}
    $nowUtc = [DateTime]::UtcNow
    if ($stStamp -ne $script:StratCacheStamp -or $script:StratCoreCache.Count -eq 0 -or ($nowUtc - $script:StratCacheUtc).TotalSeconds -ge 5) {
        $script:StratCoreCache = @(Get-Z2Strategies $Root 'core')
        $script:StratArchCache = @(Get-Z2Strategies $Root 'arch')
        $script:StratCacheStamp = $stStamp
        $script:StratCacheUtc   = $nowUtc
    }
    $core = $script:StratCoreCache
    $arch = $script:StratArchCache
    $coreSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($cfItem in $core) { [void]$coreSet.Add($cfItem.Name) }
    $allCombined = @($core) + @($arch | Where-Object { -not $coreSet.Contains($_.Name) })

    $scores = Get-StrategyScores
    # Count the same generated copies that appear in Recommended, including after a deletion.
    $recent = @()
    foreach ($kind in 'hybrid','built') {
        $recent += @($arch | Where-Object { -not $coreSet.Contains($_.Name) -and $_.Name -like "$($kind)_*" -and (Test-Z2RemovableVariantName $_.Name) } |
            Sort-Object LastWriteTimeUtc, Name -Descending | Select-Object -First 1)
    }
    $testedCount = @($allCombined | Where-Object { $scores.ContainsKey($_.Name) }).Count

    if ($null -ne $BtnFilterRec)    { $BtnFilterRec.Content    = "Рекомендуемые ($($core.Count + $recent.Count))" }
    if ($null -ne $BtnFilterAll)    { $BtnFilterAll.Content    = "Все ($($allCombined.Count))" }
    if ($null -ne $BtnFilterTested) { $BtnFilterTested.Content = if ($testedCount -gt 0) { "Проверенные ($testedCount)" } else { 'Проверенные' } }

    if ($null -ne $BtnFilterRec)    { $BtnFilterRec.Style    = if ($tab -eq 'rec')    { $win.Resources['SegActive'] } else { $win.Resources['SegInactive'] } }
    if ($null -ne $BtnFilterAll)    { $BtnFilterAll.Style    = if ($tab -eq 'all')    { $win.Resources['SegActive'] } else { $win.Resources['SegInactive'] } }
    if ($null -ne $BtnFilterTested) { $BtnFilterTested.Style = if ($tab -eq 'tested') { $win.Resources['SegActive'] } else { $win.Resources['SegInactive'] } }

    # Read hybrid recipe (mtime+size+TTL cached)
    $hybRecipeDesc = ''
    $hybFile = Join-Path $Root 'utils\last_hybrid.json'
    if (Test-Path -LiteralPath $hybFile) {
        try {
            $hFi = [System.IO.FileInfo]::new($hybFile)
            $hStamp = "$($hFi.LastWriteTimeUtc.Ticks)|$($hFi.Length)"
            if ($hStamp -ne $script:HybCacheStamp -or ($nowUtc - $script:HybCacheUtc).TotalSeconds -ge 5) {
                $hj = [System.IO.File]::ReadAllText($hybFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
                if ($null -ne $hj -and $hj.yt -and $hj.isHybrid -ne $false) {
                    $hYtS  = [System.IO.Path]::GetFileNameWithoutExtension([string]$hj.yt)
                    $hDcS  = [System.IO.Path]::GetFileNameWithoutExtension([string]$hj.dc)
                    $hWebS = [System.IO.Path]::GetFileNameWithoutExtension([string]$hj.web)
                    $script:HybDescCache = "Гибрид: YT ($hYtS) · DC ($hDcS) · Web ($hWebS)"
                } else { $script:HybDescCache = '' }
                $script:HybCacheStamp = $hStamp
                $script:HybCacheUtc   = $nowUtc
            }
            $hybRecipeDesc = $script:HybDescCache
        } catch {}
    } else {
        $script:HybCacheStamp = ''
        $script:HybCacheUtc   = [DateTime]::MinValue
        $script:HybDescCache  = ''
    }

    $stratMetaMap = $script:StratMetaMap
    $fgOk = Get-Z2Brush '#6EE7B7'; $fgWarn = Get-Z2Brush '#F5B971'; $fgFail = Get-Z2Brush '#F3A6A6'; $fgNone = Get-Z2Brush '#8A91A0'
    $actText = if ($script:ZapretIsRunning) { '● Активна' } else { '○ Остановлена' }
    $actFg   = if ($script:ZapretIsRunning) { Get-Z2Brush $AccentLightHex } else { Get-Z2Brush '#B7BCC5' }

    # The active strategy is always the first table row (see below); this card covers only "nothing chosen" and "file is missing"
    $actFileObj = $allCombined | Where-Object { [System.IO.Path]::GetFileNameWithoutExtension($_.Name) -ieq $script:ActiveStratName } | Select-Object -First 1
    if ($null -ne $PinnedActiveCard) {
        if ($null -ne $actFileObj) {
            $PinnedActiveCard.Visibility = 'Collapsed'
        } else {
            $hasActName = ($script:ActiveStratName -and $script:ActiveStratName -ne 'Не установлена')
            if ($null -ne $TxtPinnedName) { $TxtPinnedName.Text = if ($hasActName) { $script:ActiveStratName } else { 'Стратегия не выбрана' } }
            if ($null -ne $TxtPinnedDesc) { $TxtPinnedDesc.Text = if ($hasActName) { 'Файл стратегии не найден. Верни его в папку или выбери другую стратегию.' } else { 'Нажми «Быстрый подбор» сверху или включи любую стратегию ниже' } }
            if ($null -ne $TxtPinnedStateBadge) { $TxtPinnedStateBadge.Text = if (-not $hasActName) { '○ Не активна' } elseif ($script:ZapretIsRunning) { '● Активна' } else { '○ Остановлена' } }
            $PinnedActiveCard.Visibility = 'Visible'
        }
    }

    $sourcePool = @(switch ($tab) {
        'rec'    { $core; $recent }
        'tested' { @($allCombined | Where-Object { $scores.ContainsKey($_.Name) }) }
        default  { $allCombined }
    })
    if ($null -ne $actFileObj -and @($sourcePool | Where-Object { $_.Name -ieq $actFileObj.Name }).Count -eq 0) {
        $sourcePool = @($actFileObj) + @($sourcePool)
    }

    # Preserve scroll position during live updates
    $savedScrollOff = -1.0
    try {
        $svChild = [System.Windows.Media.VisualTreeHelper]::GetChild($ListStrategies, 0)
        if ($null -ne $svChild) {
            $svScroll = $svChild -as [System.Windows.Controls.ScrollViewer]
            if ($null -eq $svScroll -and [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($svChild) -gt 0) {
                $svScroll = [System.Windows.Media.VisualTreeHelper]::GetChild($svChild, 0) -as [System.Windows.Controls.ScrollViewer]
            }
            if ($null -ne $svScroll) { $savedScrollOff = $svScroll.VerticalOffset }
        }
    } catch {}

    $prevSelName = if ($ListStrategies.SelectedItem -and $ListStrategies.SelectedItem.Name) { [string]$ListStrategies.SelectedItem.Name } else { '' }
    $rowsList = New-Object System.Collections.Generic.List[object]

    foreach ($f in $sourcePool) {
        $shortName = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
        $isAct = ($script:ActiveStratName -and ($shortName -ieq $script:ActiveStratName))
        $isArch = (-not $coreSet.Contains($f.Name))
        $originTag = ''
        $techInfo  = ''
        $descTxt   = 'Пользовательская или резервная стратегия обхода'
        if ($stratMetaMap.ContainsKey($shortName)) {
            $originTag = $stratMetaMap[$shortName][0]
            $descTxt   = $stratMetaMap[$shortName][1]
            $techInfo  = $stratMetaMap[$shortName][2]
        } elseif ($shortName -match '^(hybrid|built)_(\d{2})(\d{2})(\d{2})_(\d{2})(\d{2})\d{2}_[a-f0-9]{4}$') {
            $originTag = if ($Matches[1] -eq 'hybrid') { 'Гибрид' } else { 'Конструктор' }
            $descTxt = "$originTag от $($Matches[4]).$($Matches[3]).20$($Matches[2]) в $($Matches[5]):$($Matches[6])"
        } elseif ($shortName -match '(?i)ALT\d*') {
            $descTxt  = 'Альтернативный профиль из коллекции Flowseal'
            $techInfo = 'Flowseal ALT'
        }
        if (-not $originTag -and $isArch) { $originTag = 'Архив' }
        if ($shortName -ieq 'custom_auto_synthesized' -and $hybRecipeDesc) {
            $descTxt = $hybRecipeDesc
        }

        $scoreMain = '—'
        $pingTxt   = '—'
        $ytTxt = '—'; $ytFg = $fgNone
        $dcTxt = '—'; $dcFg = $fgNone
        $frTxt = '—'; $frFg = $fgNone
        $techLine = if ($techInfo) { "`nТехника: $techInfo" } else { '' }
        $tipTxt   = "$($f.Name)$techLine`nЕщё не проверялась — нажми «Тест» на строке"
        $stClr    = '#8A91A0'
        $sortHas   = 0
        $sortRatio = -1.0
        $sortFr    = 0
        $sortMs    = 99999

        if ($scores.ContainsKey($f.Name)) {
            $sc = $scores[$f.Name]
            $okN = [int]$sc.ok; $totN = if ($sc.total) { [int]$sc.total } else { 17 }; $msN = [int]$sc.ms
            $ratio = if ($totN -gt 0) { $okN / [double]$totN } else { 0.0 }
            $pctN  = [int][Math]::Round($ratio * 100.0)
            $scoreMain = "$pctN%"
            $pingTxt   = "~${msN} мс"
            if ($pctN -ge 80 -and $sc.freeze) { $stClr = $AccentLightHex }
            elseif ($pctN -ge 55) { $stClr = '#D9B066' }
            else { $stClr = '#D97777' }

            $ytOkRow = [bool]$sc.yt
            $dcOkRow = [bool]$sc.dc
            $ytTxt = if ($ytOkRow) { '✓' } else { '✕' }
            $ytFg  = if ($ytOkRow) { $fgOk } else { $fgFail }
            $dcTxt = if ($dcOkRow) { '✓' } else { '✕' }
            $dcFg  = if ($dcOkRow) { $fgOk } else { $fgFail }
            $frTxt = if ($sc.freeze) { '✓' } else { 'SLOW' }
            $frFg  = if ($sc.freeze) { $fgOk } else { $fgWarn }

            $ytPart  = if ($null -ne $sc.ytHits) { "YT $($sc.ytHits)/$($sc.ytTotal)" } else { if ($ytOkRow) { 'YT OK' } else { 'YT ✕' } }
            $dcPart  = if ($null -ne $sc.dcHits) { "DC $($sc.dcHits)/$($sc.dcTotal)" } else { if ($dcOkRow) { 'DC OK' } else { 'DC ✕' } }
            $ytFPart = if ($null -ne $sc.PSObject.Properties['ytF']) { if ($sc.ytF) { 'OK' } else { 'SLOW' } } else { if ($sc.freeze) { 'OK' } else { 'SLOW' } }
            $cfFPart = if ($null -ne $sc.PSObject.Properties['cfF']) { if ($sc.cfF) { 'OK' } else { 'SLOW' } } else { if ($sc.freeze) { 'OK' } else { 'SLOW' } }
            $tsPart  = if ($sc.ts) { $sc.ts } else { '—' }
            $tipTxt  = "$($f.Name)$techLine`nИтог: $pctN% ($okN/$totN целей, ~${msN} мс)`n$ytPart · $dcPart`nВидео YouTube: $ytFPart · Скорость CF: $cfFPart`nПроверка: $tsPart"

            $sortHas   = 1
            $sortRatio = $ratio
            $sortFr    = if ($sc.freeze) { 1 } else { 0 }
            $sortMs    = $msN
        }

        $rowsList.Add([PSCustomObject]@{
            FileObj     = $f
            Name        = $f.Name
            DisplayName = $shortName
            FullName    = $f.FullName
            ActiveVis   = if ($isAct) { 'Visible' } else { 'Collapsed' }
            RemoveVis   = if ($isArch -and -not $isAct -and $f.Name -ine $script:ActiveStratName -and (Test-Z2RemovableVariantName -Name $f.Name)) { 'Visible' } else { 'Collapsed' }
            ApplyVis    = if ($isAct) { 'Hidden' } else { 'Visible' }
            ActiveText  = $actText
            ActiveFg    = $actFg
            OriginTag   = $originTag
            OriginVis   = if ($originTag) { 'Visible' } else { 'Collapsed' }
            DescText    = $descTxt
            YtText      = $ytTxt
            YtFg        = $ytFg
            DcText      = $dcTxt
            DcFg        = $dcFg
            FreezeText  = $frTxt
            FreezeFg    = $frFg
            ScoreMain   = $scoreMain
            PingText    = $pingTxt
            ScoreTip    = $tipTxt
            ScoreBrush  = Get-Z2Brush $stClr
            SortAct     = if ($isAct) { 1 } else { 0 }
            SortHas     = $sortHas
            SortRatio   = $sortRatio
            SortFr      = $sortFr
            SortMs      = $sortMs
        })
    }

    $sortedRows = @(switch ($script:StratSortMode) {
        'speed' { @($rowsList | Sort-Object @{Expression='SortAct';Descending=$true}, @{Expression='SortHas';Descending=$true}, @{Expression='SortMs';Ascending=$true}, @{Expression='SortRatio';Descending=$true}, @{Expression='DisplayName';Ascending=$true}) }
        'name'  { @($rowsList | Sort-Object @{Expression='SortAct';Descending=$true}, @{Expression='DisplayName';Ascending=$true}) }
        default { @($rowsList | Sort-Object @{Expression='SortAct';Descending=$true}, @{Expression='SortHas';Descending=$true}, @{Expression='SortRatio';Descending=$true}, @{Expression='SortFr';Descending=$true}, @{Expression='SortMs';Ascending=$true}, @{Expression='DisplayName';Ascending=$true}) }
    })
    $script:CurrentItems = @($sortedRows | ForEach-Object { $_.FileObj })
    $restoreKeyboard = $ListStrategies.IsKeyboardFocusWithin
    $ListStrategies.Items.Clear()
    $restoreIdx = -1
    $rowIdx = 0
    foreach ($ro in $sortedRows) {
        [void]$ListStrategies.Items.Add($ro)
        if ($prevSelName -and $ro.Name -ieq $prevSelName) { $restoreIdx = $rowIdx }
        $rowIdx++
    }
    if ($restoreIdx -ge 0 -and $restoreIdx -lt $ListStrategies.Items.Count) {
        $ListStrategies.SelectedIndex = $restoreIdx
    }
    if ($restoreKeyboard -or $savedScrollOff -ge 0) {
        $ListStrategies.UpdateLayout()
        if ($restoreKeyboard -and $restoreIdx -ge 0) {
            $item = $ListStrategies.ItemContainerGenerator.ContainerFromIndex($restoreIdx)
            if ($item) { [void]$item.Focus() }
        }
    }
    if ($savedScrollOff -ge 0.0) {
        try {
            $svChild2 = [System.Windows.Media.VisualTreeHelper]::GetChild($ListStrategies, 0)
            if ($null -ne $svChild2) {
                $svScroll2 = $svChild2 -as [System.Windows.Controls.ScrollViewer]
                if ($null -eq $svScroll2 -and [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($svChild2) -gt 0) {
                    $svScroll2 = [System.Windows.Media.VisualTreeHelper]::GetChild($svChild2, 0) -as [System.Windows.Controls.ScrollViewer]
                }
                if ($null -ne $svScroll2) { $svScroll2.ScrollToVerticalOffset($savedScrollOff) }
            }
        } catch {}
    }
    Update-Z2HeroStratDisplay
}

function Get-KotekReplacementBuild([string]$Root, [string]$RunningBuild) {
    try {
        $marker = Join-Path $Root '.update_in_progress'
        if (Test-Path -LiteralPath $marker) { return '' }
        $versionPath = Join-Path $Root 'utils\version.txt'
        if (-not [IO.File]::Exists($versionPath) -or [IO.File]::ReadAllText($versionPath).Trim() -notmatch '^\d+\.\d+\.\d+$') { return '' }
        $installed = Get-Z2BuildLabel $Root
        if ($installed -ne $RunningBuild -and -not (Test-Path -LiteralPath $marker)) { return $installed }
    } catch {}
    return ''
}

function Update-KotekBuildNotice {
    $installed = Get-KotekReplacementBuild $Root $BuildLabel
    if ($installed) {
        $TxtUpdateInfo.Text = "Установлена v$installed. Перезапусти окно Котека после завершения задач."
        if ($script:AnnouncedBuild -ne $installed -and $win.IsVisible -and -not $script:WatchedProc -and -not $script:BgOpBusy) {
            Show-Toast $TxtUpdateInfo.Text $false '↻' -Silent
            $script:AnnouncedBuild = $installed
        }
    } elseif ($script:AnnouncedBuild) {
        $script:AnnouncedBuild = ''
        $TxtUpdateInfo.Text = "Текущая версия · v$BuildLabel"
    }
}

function Refresh-DashboardCore([switch]$Full) {
    if ($Full) {
        if ($script:ActiveTaskKind -ne 'selfupdate') { Update-KotekBuildNotice }
        $script:StartupGen++
        [void](Ensure-Z2ScriptLoaded 'browser_helper.ps1' $true)
        [void](Ensure-Z2ScriptLoaded 'ai_bypass_helper.ps1' $true)
    }
    $bc = $script:BrushConv
    $svcZ = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    $zRunNow = ($null -ne $svcZ -and $svcZ.Status -eq 'Running')
    if ($null -ne $svcZ) { try { $svcZ.Dispose() } catch {} }
    $isTestingZapret = ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited -and $script:ActiveTaskKind -in @('fastpick','autosetup','hybrid','benchall','builder','probe','udp'))
    $script:ZapretIsRunning = $zRunNow
    if ($isTestingZapret) {
        $TxtZapretState.Text = '◐ Тестирование'
        $TxtZapretState.Foreground = $bc.ConvertFromString('#D9B066')
        $TxtSideState.Text = '◐ Тест...'
        $TxtSideState.Foreground = $bc.ConvertFromString('#D9B066')
        $BtnPause.IsEnabled = $false
    } elseif ($zRunNow) {
        $TxtZapretState.Text = '● Обход DPI работает'
        $TxtZapretState.Foreground = $bc.ConvertFromString($AccentLightHex)
        $TxtSideState.Text = '● Работает'
        $TxtSideState.Foreground = $bc.ConvertFromString($AccentLightHex)
        $BtnPause.Content = 'Пауза'
    } else {
        $TxtZapretState.Text = '○ Обход DPI остановлен'
        $TxtZapretState.Foreground = $bc.ConvertFromString('#D97777')
        $TxtSideState.Text = '○ Остановлен'
        $TxtSideState.Foreground = $bc.ConvertFromString('#D97777')
        $BtnPause.Content = 'Включить'
    }
    if ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited) {
        if ($script:ZapretIsRunning) { Set-KotekEmotion 'happy' } else { Set-KotekEmotion 'sleep' }
    }

    $strat = 'Не установлена'
    try {
        $rv = (Get-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -ErrorAction SilentlyContinue).'zapret-discord-youtube'
        if (-not [string]::IsNullOrWhiteSpace($rv)) { $strat = $rv }
    } catch {}
    if ($Full -and $script:ActiveStratName -and $script:ActiveStratName -ine $strat) {
        $script:HealthWarnShown  = $false
        $script:HealthFailStreak = 0
    }
    $script:ActiveStratName = $strat
    $TxtSideStrat.Text = $strat

    $tgMode = 'cfonly'; $tgHost = '127.0.0.1'; $tgPort = '1443'
    $tgConf = Join-Path $Root 'utils\tgws_proxy.conf'
    if (Test-Path -LiteralPath $tgConf) {
        foreach ($l in (Get-Content -LiteralPath $tgConf -Encoding UTF8)) {
            if ($l -match '^(?i)mode=(.+)$') { $tgMode = $matches[1].Trim() }
            elseif ($l -match '^(?i)host=(.+)$') { $tgHost = $matches[1].Trim() }
            elseif ($l -match '^(?i)port=(\d+)$') { $tgPort = $matches[1].Trim() }
        }
    }
    $tgModeNorm = $tgMode.ToLowerInvariant()
    if ($tgModeNorm -eq 'smart' -or $script:TgModeKeys -notcontains $tgModeNorm) {
        $tgModeNorm = 'cfonly'
    }

    $svcTg = Get-Service -Name 'zapret-tgws' -ErrorAction SilentlyContinue
    $tgRunNow = ($null -ne $svcTg -and $svcTg.Status -eq 'Running')
    if ($null -ne $svcTg) { try { $svcTg.Dispose() } catch {} }
    $script:SuppressTgModeEvent = $true
    try {
        $mIdx = [Array]::IndexOf([string[]]$script:TgModeKeys, $tgModeNorm)
        if ($mIdx -ge 0) { $CmbTgMode.SelectedIndex = $mIdx }
    } finally { $script:SuppressTgModeEvent = $false }
    $modeHint = if ($script:TgModeHints.ContainsKey($tgModeNorm)) { $script:TgModeHints[$tgModeNorm] } else { $tgModeNorm }
    if ($tgRunNow) {
        $TxtTgStatusLine.Text = "Активен · ${tgHost}:${tgPort} · $modeHint"
        $TxtTgStatusLine.Foreground = $bc.ConvertFromString($AccentLightHex)
        if ($null -ne $BtnTgToggle) { $BtnTgToggle.IsChecked = $true }
    } else {
        $TxtTgStatusLine.Text = "Выключен · ${tgHost}:${tgPort} · $modeHint"
        $TxtTgStatusLine.Foreground = $bc.ConvertFromString('#9CA3AF')
        if ($null -ne $BtnTgToggle) { $BtnTgToggle.IsChecked = $false }
    }
    Update-Z2HeroStratDisplay

    $ufFile = Join-Path $Root 'utils\active_udp_fake.txt'
    $udpFake = 'quic_initial_www_google_com.bin'
    if (Test-Path -LiteralPath $ufFile) {
        $v = ([string](Get-Content -LiteralPath $ufFile -TotalCount 1 -Encoding UTF8 -ErrorAction SilentlyContinue)).Trim()
        if ($v) { $udpFake = $v }
    }
    if ($Full) {
        Load-UdpFakes $udpFake
    } else {
        $script:LastUdpFakeName = $udpFake
        if ($null -ne $TxtUdpCurrent) { $TxtUdpCurrent.Text = "Файл UDP-фейка: $udpFake" }
    }

    $ChkAutoHost.IsChecked = (Test-Path -LiteralPath (Join-Path $Root 'utils\autohostlist.enabled'))
    $ChkWarp.IsChecked     = (Test-Path -LiteralPath (Join-Path $Root 'utils\warp_unblock.enabled'))

    $gfOn = $false
    $gfFile = Join-Path $Root 'utils\game_filter.enabled'
    if (Test-Path -LiteralPath $gfFile) {
        foreach ($l in (Get-Content -LiteralPath $gfFile -Encoding UTF8)) {
            if ($l -match '^(?i)mode=(.+)$') {
                $m = $matches[1].Trim().ToLowerInvariant()
                if ($m -ne 'disabled' -and $m -ne 'off') { $gfOn = $true }
            }
        }
    }
    $ChkGameFilter.IsChecked = $gfOn
    $vpnIfFlag  = Join-Path $Root 'utils\vpn_ifidx.enabled'
    $vpnIfNames = Join-Path $Root 'utils\vpn_ifidx.names'
    $vpnIfOn    = (Test-Path -LiteralPath $vpnIfFlag)
    $ChkNlmVpn.IsChecked = $vpnIfOn
    if ($vpnIfOn) {
        $nmTxt = if (Test-Path -LiteralPath $vpnIfNames) { ([string](Get-Content -LiteralPath $vpnIfNames -Raw -Encoding UTF8 -ErrorAction SilentlyContinue)).Trim() } else { '' }
        if ($nmTxt) {
            $cleanNms = @($nmTxt -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            $shortNms = if ($cleanNms.Count -gt 2) { ($cleanNms[0..1] -join ', ') + " и ещё $($cleanNms.Count - 2)" } else { ($cleanNms -join ', ') }
            $TxtNlmStatus.Text = "Обход на: $shortNms (все VPN исключены)"
            $TxtNlmStatus.ToolTip = "Интерфейсы обхода WinDivert: $($cleanNms -join ', ')"
            $TxtNlmStatus.Foreground = $bc.ConvertFromString($AccentLightHex)
        } else {
            $TxtNlmStatus.Text = 'Активно: обход только на физ. картах (Ethernet / Wi-Fi / PPPoE), все VPN исключены'
            $TxtNlmStatus.ToolTip = $null
            $TxtNlmStatus.Foreground = $bc.ConvertFromString($AccentLightHex)
        }
    } else {
        $TxtNlmStatus.Text = 'Выключено — обход работает на всех сетевых интерфейсах Windows'
        $TxtNlmStatus.ToolTip = $null
        $TxtNlmStatus.Foreground = $bc.ConvertFromString('#9CA3AF')
    }
    $ChkKernelFilter.IsChecked = (Test-Path -LiteralPath (Join-Path $Root 'utils\kernel_filter.enabled'))
    if ($null -ne $ChkYoutubeWs) { $ChkYoutubeWs.IsChecked = (Test-Path -LiteralPath (Join-Path $Root 'utils\youtube_ws.enabled')) }
    $trayEn = (Test-Path -LiteralPath (Join-Path $Root 'utils\tray_mode.enabled'))
    $ChkTrayMode.IsChecked = $trayEn
    if ($null -ne $ChkTrayStartMin) { $ChkTrayStartMin.IsChecked = $trayEn -and (Test-Path -LiteralPath (Join-Path $Root 'utils\tray_start_minimized.enabled')) }
    if ($null -ne $ChkTelemetry)    { $ChkTelemetry.IsChecked    = (Test-Path -LiteralPath (Join-Path $Root 'utils\telemetry.enabled')) }
    if ($null -ne $ChkAiVpnAutoPause) {
        $ChkAiVpnAutoPause.IsChecked = (Test-Path -LiteralPath (Join-Path $Root 'utils\ai_vpn_autopause.enabled') -PathType Leaf)
    }

    if ($Full) {
        $bpAppliedNames = @()
        $anyQuicOff = $false
        $anyDohOn   = $false
        $bpMissingNames = @()
        $bhCheck = Join-Path $Root 'utils\browser_helper.ps1'
        if (Test-Path -LiteralPath $bhCheck) {
            try {
                $brAll = @(Get-Z2BrowserStates)
                $brAuto = @($brAll | Where-Object { $_.Kind -ne 'manual' })
                $bpAppliedNames = @($brAuto | Where-Object { $_.QuicOff } | ForEach-Object { $_.Name })
                $bpMissingNames = @($brAuto | Where-Object { -not $_.QuicOff } | ForEach-Object { $_.Name })
                $anyQuicOff = ($bpAppliedNames.Count -gt 0)
                $anyDohOn   = (@($brAuto | Where-Object { $_.DohOn }).Count -gt 0)
            } catch {}
        }
        if ($null -ne $ChkBrowserQuic) { $ChkBrowserQuic.IsChecked = $anyQuicOff }
        $bpApplied = ($bpAppliedNames.Count -gt 0)

        # Refresh AI bypass card
        $aiHelperPath = Join-Path $Root 'utils\ai_bypass_helper.ps1'
        if ((Test-Path -LiteralPath $aiHelperPath) -and $null -ne $TxtAiStatusLine) {
            $aiSt = $null
            try { $aiSt = Get-Z2AiBypassState $Root } catch {}
            if ($null -ne $aiSt) {
                if ($null -ne $CmbAiMode) {
                    try {
                        $script:SuppressAiModeEvent = $true
                        $aIdx = [Array]::IndexOf([string[]]$script:AiModeKeys, [string]$aiSt.Mode)
                        if ($aIdx -lt 0) { $aIdx = 0 }
                        $CmbAiMode.SelectedIndex = $aIdx
                    } catch {} finally {
                        $script:SuppressAiModeEvent = $false
                    }
                }
                $selSvcList = @($aiSt.Services)
                $script:AiAppliedServicesStr = ($selSvcList -join ',')
                $script:AiNeedsRestart = $false
                foreach ($sid in @($script:AiServiceCheckMap.Keys)) {
                    $chk = $script:AiServiceCheckMap[$sid]
                    if ($null -ne $chk) { $chk.IsChecked = ($selSvcList -contains $sid) }
                }
                if ($null -ne $PnlAiPendingApply) { $PnlAiPendingApply.Visibility = 'Collapsed' }
                Update-Z2AiSpecialHints
                $vpnNowAi = $null
                if (Get-Command Get-Z2ActiveVpnInfo -ErrorAction SilentlyContinue) {
                    try { $vpnNowAi = Get-Z2ActiveVpnInfo } catch {}
                }
                $isFullVpnNow = ($null -ne $vpnNowAi -and [bool]$vpnNowAi.IsFullTunnel)
                $script:LastFullVpnState = $isFullVpnNow
                $script:AiBypassActiveNow = [bool]$aiSt.Active
                if ($aiSt.Active) {
                    $script:AiPausedByVpn     = $false
                    $script:AiPausedByVpnInfo = $null
                    if (Get-Command Clear-Z2AiPausedVpnSnapshot -ErrorAction SilentlyContinue) {
                        Clear-Z2AiPausedVpnSnapshot $Root
                    }
                    $warnDoh = if ($anyDohOn) { ' · ⚠ DoH браузера мешает' } else { '' }
                    $warnVpn = if ($isFullVpnNow) { " · ⚠ полный VPN ($($vpnNowAi.Label)) — возможен двойной прокси" } else { '' }
                    $TxtAiStatusLine.Text = "Включён · $($aiSt.ActiveName) · $($aiSt.ServicesLabel) ($($aiSt.RuleCount) доменов)$warnDoh$warnVpn"
                    $TxtAiStatusLine.Foreground = if ($anyDohOn -or $isFullVpnNow) { $bc.ConvertFromString('#D9B066') } else { $bc.ConvertFromString($AccentLightHex) }
                    if ($null -ne $BtnAiToggle) { $BtnAiToggle.IsChecked = $true }
                } else {
                    if (-not $script:AiPausedByVpn -and (Get-Command Get-Z2AiPausedVpnSnapshot -ErrorAction SilentlyContinue)) {
                        $diskSnap = Get-Z2AiPausedVpnSnapshot $Root
                        if ($null -ne $diskSnap) {
                            $script:AiPausedByVpn = $true
                            $script:AiPausedByVpnInfo = @{
                                Domains = [string[]]@($diskSnap.Domains)
                                Ips     = [string[]]@($diskSnap.Ips)
                            }
                        }
                    }
                    if ($script:AiPausedByVpn) {
                        $vpnLblP = if ($isFullVpnNow) { $vpnNowAi.Label } else { 'VPN' }
                        $TxtAiStatusLine.Text = "На паузе (активен $vpnLblP) · вернётся сам после отключения VPN"
                        $TxtAiStatusLine.Foreground = $bc.ConvertFromString('#D9B066')
                        if ($null -ne $BtnAiToggle) { $BtnAiToggle.IsChecked = $true }
                    } else {
                        $TxtAiStatusLine.Text = if ($aiSt.ServicesLabel -and $aiSt.ServicesLabel -ne 'не выбрано') { "Выключен · выбрано: $($aiSt.ServicesLabel)" } else { 'Выключен' }
                        $TxtAiStatusLine.Foreground = $bc.ConvertFromString('#9CA3AF')
                        if ($null -ne $BtnAiToggle) { $BtnAiToggle.IsChecked = $false }
                    }
                }
            }
        }
        if ($bpApplied) {
            if ($bpMissingNames.Count -gt 0) {
                $totBr = $bpAppliedNames.Count + $bpMissingNames.Count
                $TxtBrowserFixState.Text = "QUIC выкл: $($bpAppliedNames -join ', ')  ·  Без фикса: $($bpMissingNames -join ', ')"
                $TxtBrowserFixState.Foreground = $bc.ConvertFromString('#D9B066')
                if ($null -ne $TxtBrowserFixBadge) { $TxtBrowserFixBadge.Text = "$($bpAppliedNames.Count) из $totBr"; $TxtBrowserFixBadge.Foreground = $bc.ConvertFromString('#D9B066') }
                if ($null -ne $BdBrowserFixBadge)  { $BdBrowserFixBadge.Background = $bc.ConvertFromString('#2B2518') }
            } else {
                $TxtBrowserFixState.Text = "QUIC выкл для: $($bpAppliedNames -join ', ')"
                $TxtBrowserFixState.Foreground = $bc.ConvertFromString($AccentLightHex)
                if ($null -ne $TxtBrowserFixBadge) { $TxtBrowserFixBadge.Text = "Применён ($($bpAppliedNames.Count))"; $TxtBrowserFixBadge.Foreground = $bc.ConvertFromString($AccentLightHex) }
                if ($null -ne $BdBrowserFixBadge)  { $BdBrowserFixBadge.Background = $bc.ConvertFromString($AccentSoftHex) }
            }
        } else {
            $TxtBrowserFixState.Text = 'Переводит браузеры на обычный протокол TCP — помогает с YouTube и смайлами 7TV'
            $TxtBrowserFixState.Foreground = $bc.ConvertFromString('#9CA3AF')
            if ($null -ne $TxtBrowserFixBadge) { $TxtBrowserFixBadge.Text = 'Выключен'; $TxtBrowserFixBadge.Foreground = $bc.ConvertFromString('#9CA3AF') }
            if ($null -ne $BdBrowserFixBadge)  { $BdBrowserFixBadge.Background = $bc.ConvertFromString($accPal.SurfaceHigh) }
        }
    }

    $auEnabled = Test-Z2AutoUpdateTaskEnabled (Get-Z2AutoUpdateTask) $Root
    $curIpMode = Get-Z2IpsetMode $Root
    $script:SuppressIpsetEvent = $true
    try {
        $ipIdx = [Array]::IndexOf($script:IpsetModeKeys, $curIpMode)
        $CmbIpsetMode.SelectedIndex = if ($ipIdx -ge 0) { $ipIdx } else { 0 }
    } finally { $script:SuppressIpsetEvent = $false }
    $ChkAutoUpdate.IsChecked = $auEnabled
    $auModeVal = 'weekly'
    $auModeFile = Join-Path $Root 'utils\autoupdate.mode'
    if (Test-Path -LiteralPath $auModeFile) {
        $mv = ([string](Get-Content -LiteralPath $auModeFile -TotalCount 1 -Encoding UTF8 -ErrorAction SilentlyContinue)).Trim().ToLowerInvariant()
        if ($mv -in $script:AutoUpdKeys) { $auModeVal = $mv }
    }
    $script:SuppressAutoUpdEvent = $true
    try {
        $auIdx = [Array]::IndexOf($script:AutoUpdKeys, $auModeVal)
        $CmbAutoUpdMode.SelectedIndex = if ($auIdx -ge 0) { $auIdx } else { 0 }
        $CmbAutoUpdMode.IsEnabled = $auEnabled -and $ChkAutoUpdate.IsEnabled
    } finally { $script:SuppressAutoUpdEvent = $false }
    if ($null -ne $script:TrayPopupWin -and $script:TrayPopupWin.IsVisible -and (Get-Command Update-Z2TrayPopupState -ErrorAction SilentlyContinue)) {
        try { Update-Z2TrayPopupState } catch {}
    }
}

function Refresh-DashboardFast { Refresh-DashboardCore }

function Refresh-Dashboard { Refresh-DashboardCore -Full }

$CmbUdpFake.Add_SelectionChanged({
    if ($script:SuppressUdpEvent) { return }
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
    if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) {
        Refresh-Dashboard
        return
    }
    $sel = [string]$CmbUdpFake.SelectedItem
    if ([string]::IsNullOrWhiteSpace($sel)) { return }
    $src = Join-Path (Join-Path $Root 'bin') $sel
    if (Test-Path -LiteralPath $src) {
        try {
            Copy-Item -LiteralPath $src -Destination (Join-Path $Root 'bin\ACTIVE_DISCORD_UDP.bin') -Force -ErrorAction Stop
            Copy-Item -LiteralPath $src -Destination (Join-Path $Root 'bin\ACTIVE_GAME_UDP.bin') -Force -ErrorAction Stop
            [System.IO.File]::WriteAllText((Join-Path $Root 'utils\active_udp_fake.txt'), $sel, (New-Object System.Text.UTF8Encoding($false)))
        } catch {
            Show-Toast "Не удалось сохранить UDP-фейк: $($_.Exception.Message)" $true
            Refresh-Dashboard
            return
        }
        $script:LastUdpFakeName = $sel
        if ($null -ne $TxtUdpCurrent) { $TxtUdpCurrent.Text = "Файл UDP-фейка: $sel" }
        $svcZ = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
        $needRst = ($null -ne $svcZ -and $svcZ.Status -eq 'Running')
        if ($null -ne $svcZ) { try { $svcZ.Dispose() } catch {} }
        if (-not $needRst) {
            Set-Status "Применён UDP-фейк: $sel" $AccentLightHex
            return
        }
        Set-Status "Применяю UDP-фейк ($sel) и перезапускаю службу..." '#D9B066'
        Invoke-Z2BgUiWork {
            param($FakeName)
            try {
                Restart-Service -Name 'zapret' -Force -ErrorAction Stop
                return @{ Ok = $true; Fake = $FakeName; Err = '' }
            } catch {
                return @{ Ok = $false; Fake = $FakeName; Err = $_.Exception.Message }
            }
        } @{ FakeName = $sel } {
            param($res, $err)
            $r = if ($res -is [System.Collections.IList] -and $res.Count -gt 0) { $res[0] } else { $res }
            Refresh-Dashboard
            if ($null -ne $r -and $r.Ok) {
                Set-Status "Применён UDP-фейк: $($r.Fake)" $AccentLightHex
            } else {
                $eTxt = if ($null -ne $r -and $r.Err) { $r.Err } elseif ($err) { $err } else { 'ошибка службы' }
                Set-Status 'Не удалось перезапустить службу zapret после смены UDP-фейка.' '#D97777'
                Show-Toast "UDP-фейк обновлён, но не удалось перезапустить службу zapret: $eTxt" $true
            }
        } 20
    }
})

$script:CatTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:CatTimer.Interval = [TimeSpan]::FromMilliseconds(650)
$script:CatTimer.Add_Tick({
    $script:CatIdx++
    $busy = ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)
    if ($ToastBanner.Visibility -eq 'Visible' -and $script:UiClock.ElapsedMilliseconds -ge $script:ToastDeadline) {
        $ToastBanner.Visibility = 'Collapsed'
        if ($ActiveTaskCard.Visibility -ne 'Visible') { $StatusRow.Visibility = 'Visible' }

    }
    $isPetted = ($script:PetUntilTick -gt 0 -and $script:CatIdx -le $script:PetUntilTick)
    if (-not $isPetted -and $script:PetUntilTick -gt 0) {
        $script:PetUntilTick = 0
        $TxtKotekPurr.Visibility = 'Collapsed'
        try {
            $KotekScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
            $KotekScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
            $KotekScale.ScaleX = 1.0
            $KotekScale.ScaleY = 1.0
        } catch {}
        Start-KotekIdleBreath
    }
    if ($busy) {
        if (-not $isPetted) {
            $TxtCatArt.Text = $script:CatWorkFrames[$script:CatIdx % $script:CatWorkFrames.Count]
            $TxtCatMood.Foreground = $script:BrushConv.ConvertFromString('#9CA3AF')
            $TxtCatMood.Text = '  трудится...'
            Set-KotekEmotion 'work'
            if ($null -ne $KotekRotate) {
                try {
                    $ang = if (($script:CatIdx % 2) -eq 0) { -2.4 } else { 2.4 }
                    $aRot = New-Object System.Windows.Media.Animation.DoubleAnimation($ang, (New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(420))))
                    $KotekRotate.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $aRot)
                } catch {}
            }
        }
        if ($script:ActiveTaskKind -in @('fastpick', 'autosetup', 'hybrid', 'benchall', 'builder', 'probe')) {
            $scLivePath = Join-Path $Root 'utils\strategy_scores.json'
            if (Test-Path -LiteralPath $scLivePath) {
                try {
                    $scTick = (Get-Item -LiteralPath $scLivePath).LastWriteTimeUtc.Ticks
                    if ($scTick -ne $script:LastScoresTick) {
                        $script:LastScoresTick = $scTick
                        Load-Strategies $script:CurrentTab
                    }
                } catch {}
            }
        }
        if (Test-Path -LiteralPath $script:TaskLogPath) {
            try {
                $fs = New-Object System.IO.FileStream($script:TaskLogPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                try {
                    if ($fs.Length -gt 0 -and $fs.Length -ne $script:LastLogLen) {
                        $script:LastLogLen = $fs.Length
                        $tailBytes = [int][Math]::Min([long]16384, $fs.Length)
                        [void]$fs.Seek(-[long]$tailBytes, [System.IO.SeekOrigin]::End)
                        $buf = New-Object byte[] $tailBytes
                        $readN = $fs.Read($buf, 0, $tailBytes)
                        $startOff = 0
                        while ($startOff -lt $readN -and (($buf[$startOff] -band 0xC0) -eq 0x80)) { $startOff++ }
                        $chunk = [System.Text.Encoding]::UTF8.GetString($buf, $startOff, $readN - $startOff)
                        $chunk = $chunk -replace '(?m)^\s*\[Z2_(?:AUTO|BENCH|HYBRID|BUILT|KEEP)\][^\r\n]*\r?\n?', ''
                        $parts = $chunk -split '[\r\n]+'
                        $lastLine = ''
                        for ($li = $parts.Length - 1; $li -ge 0; $li--) {
                            $candL = $parts[$li].Trim()
                            if ($candL.Length -gt 2 -and $candL -notmatch '^[=\-\s/\\_()=*~^o.]+$') {
                                $lastLine = $candL
                                break
                            }
                        }
                        $progFound = $false
                        for ($pi = $parts.Length - 1; $pi -ge 0 -and -not $progFound; $pi--) {
                            if ($parts[$pi] -match '\[(\d{1,5})/(\d{1,5})\]\s+(?:Тестирую|Проверяю|Стадия|Финальная проверка)') {
                                $currentStep = [int]$Matches[1]
                                $totalSteps = [int]$Matches[2]
                                if ($currentStep -lt 1 -or $currentStep -gt $totalSteps) { continue }
                                if ($currentStep -ne $script:ActiveTaskCurStep -or $totalSteps -ne $script:ActiveTaskTotStep) {
                                    $script:StepStartedAt = [int](($script:UiClock.ElapsedMilliseconds - $script:TaskStartTick) / 1000)
                                    $script:ActiveTaskCurStep = $currentStep
                                    $script:ActiveTaskTotStep = $totalSteps
                                }
                                if ($null -ne $BarActiveTask) {
                                    $BarActiveTask.IsIndeterminate = $false
                                    $BarActiveTask.Maximum = $totalSteps
                                    $BarActiveTask.Value = $currentStep - 1
                                }
                                $progFound = $true
                            }
                        }
                        if ($lastLine) {
                            Set-Status "$($script:ActiveTaskLabel): $lastLine" $AccentLightHex
                            $TxtActiveTaskStep.Text = $lastLine
                        }
                        if ($null -ne $TxtTaskLogBox) {
                            $TxtTaskLogBox.Text = ($chunk -replace "`r(?!`n)", "`r`n").TrimStart()
                            $TxtTaskLogBox.ScrollToEnd()
                        }
                    }
                } finally {
                    $fs.Close()
                }
            } catch {}
        }
        if ($null -ne $TxtActiveTaskEta -and $null -ne $script:TaskStartTick) {
            $elSec = [int](($script:UiClock.ElapsedMilliseconds - $script:TaskStartTick) / 1000)
            $TxtActiveTaskEta.Text = Get-KotekTaskEta $elSec $script:ActiveTaskCurStep $script:ActiveTaskTotStep $script:StepStartedAt $script:ActiveTaskEtaBase
        }
    } else {
        if ($null -ne $script:WatchedProc) {
            $ec = 0
            try { $ec = $script:WatchedProc.ExitCode } catch {}
            try { $script:WatchedProc.Dispose() } catch {}
            $script:WatchedProc = $null
            $script:ZapretWasRunningBeforeTask = $false
            $BarProgress.Visibility = 'Collapsed'
            $ActiveTaskCard.Visibility = 'Collapsed'
            if ($null -ne $BtnStopTask) { $BtnStopTask.Visibility = 'Collapsed' }
            if ($null -ne $KotekRotate) {
                try { $KotekRotate.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, (New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, (New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(220)))))) } catch {}
            }
            Set-Z2BusyUiState $false
            if ($null -ne $script:ActiveTaskBtn) {
                if ($script:ActiveTaskBtn -is [System.Windows.Controls.Button] -and -not [string]::IsNullOrEmpty($script:ActiveTaskBtnOrigText)) {
                    $script:ActiveTaskBtn.Content = $script:ActiveTaskBtnOrigText
                }
                $script:ActiveTaskBtn.IsEnabled = $true
                $script:ActiveTaskBtn = $null
            }
            $summaryLine = ''
            $errLine = ''
            $allLogLines = @()
            if ($script:ActiveTaskKind -in @('fastpick', 'autosetup', 'hybrid', 'benchall', 'builder', 'probe')) {
                $scLivePath = Join-Path $Root 'utils\strategy_scores.json'
                if (Test-Path -LiteralPath $scLivePath) {
                    try { $script:LastScoresTick = (Get-Item -LiteralPath $scLivePath).LastWriteTimeUtc.Ticks } catch {}
                }
            }
        if (Test-Path -LiteralPath $script:TaskLogPath) {
                try {
                    $allLogLines = @(Get-Content -LiteralPath $script:TaskLogPath -Encoding UTF8 -ErrorAction SilentlyContinue | ForEach-Object { $_.Trim() })
                    $okLines  = @($allLogLines | Where-Object { $_ -match '^(\[OK\]|\[ЛУЧШАЯ\]|\[ПОБЕДИТЕЛЬ\])' })
                    $errLines = @($allLogLines | Where-Object { $_ -match '^(\[X\]|\[ОШИБКА\])' })
                    if ($okLines.Count -gt 0)  { $summaryLine = $okLines[$okLines.Count - 1] }
                    if ($errLines.Count -gt 0) { $errLine     = $errLines[$errLines.Count - 1] }
                } catch {}
            }
            Clear-Z2GuiCaches
            Refresh-Dashboard
            Load-Strategies $script:CurrentTab
            $lbl = if ($script:ActiveTaskLabel) { $script:ActiveTaskLabel } else { 'Задача' }
            $taskKind = $script:ActiveTaskKind
            $script:ActiveTaskKind = ''
            $historyNotice = Get-KotekScoreRecovery $allLogLines
            if ($taskKind -eq 'applyresult') { Complete-KotekResultApply $ec $errLine }
            if ($ec -ne 0) {
                $errMsg = if ($errLine) { "$lbl — $errLine" } else { "Задача «$lbl» завершилась с кодом $ec" }
                if ($historyNotice) { $errMsg += " $historyNotice" }
                Set-Status $errMsg '#D97777'
                Show-Toast $errMsg $true
                if ((Get-Command Send-Z2TelemetryEvent -ErrorAction SilentlyContinue) -and (Test-Z2TelemetryEnabled $Root)) {
                    try {
                        $snapE = if (Get-Command Get-Z2TelemetrySnapshot -ErrorAction SilentlyContinue) { Get-Z2TelemetrySnapshot $Root } else { '' }
                        $logTailE = if ($allLogLines -and $allLogLines.Count -gt 0) { ($allLogLines | Select-Object -Last 15) -join "`n" } else { '' }
                        $errDet = "$errMsg`n$snapE"
                        if ($logTailE) { $errDet += "`n--- Last log ---`n$logTailE" }
                        $errCode = if ($taskKind) { "${taskKind}:$ec" } else { "$ec" }
                        Send-Z2TelemetryEventAsync -Event 'error' -Strategy $script:ActiveStratName -Code $errCode -Detail $errDet
                    } catch {}
                }
            } elseif ($taskKind -in @('autosetup', 'fastpick') -and -not $script:ZapretIsRunning) {
                $errMsg = if ($errLine) { "Автонастройка: $errLine" } else { "Автонастройка не смогла запустить службу zapret (проверь диагностику)." }
                if ($historyNotice) { $errMsg += " $historyNotice" }
                Set-Status $errMsg '#D97777'
                Show-Toast $errMsg $true
                if ((Get-Command Send-Z2TelemetryEvent -ErrorAction SilentlyContinue) -and (Test-Z2TelemetryEnabled $Root)) {
                    try {
                        $snapE = if (Get-Command Get-Z2TelemetrySnapshot -ErrorAction SilentlyContinue) { Get-Z2TelemetrySnapshot $Root } else { '' }
                        $logTailE = if ($allLogLines -and $allLogLines.Count -gt 0) { ($allLogLines | Select-Object -Last 15) -join "`n" } else { '' }
                        $errDet = "$errMsg`n$snapE"
                        if ($logTailE) { $errDet += "`n--- Last log ---`n$logTailE" }
                        Send-Z2TelemetryEventAsync -Event 'error' -Strategy $script:ActiveStratName -Code 'autosetup:no_svc' -Detail $errDet
                    } catch {}
                }
            } else {
                if ($taskKind -eq 'selfupdate') {
                    $updMarkerHit = ($allLogLines -and (@($allLogLines | Where-Object { $_ -match '^\[Z2_UPDATED\]' }).Count -gt 0))
                    $verChanged = [bool](Get-KotekReplacementBuild $Root $BuildLabel)
                    if ($updMarkerHit -or $verChanged) {
                        $rstMsg = 'Обновление установлено — перезапускаю Котек...'
                        Set-Status $rstMsg $AccentLightHex
                        Show-Toast $rstMsg $false
                        $script:RestartGuiTimer = New-Object System.Windows.Threading.DispatcherTimer
                        $script:RestartGuiTimer.Interval = [TimeSpan]::FromMilliseconds(850)
                        $script:RestartGuiTimer.Add_Tick({
                            param($tmr, $evArgs)
                            try { $tmr.Stop() } catch {}
                            try { $script:CatTimer.Stop() } catch {}
                            try { $script:WakeTimer.Stop() } catch {}
                            if ($null -ne $script:AgAutoPatchTimer) { try { $script:AgAutoPatchTimer.Stop() } catch {} }
                            if ($null -ne $script:AgReleaseTimer) { $script:AgReleaseTimer.Stop() }
                            if ($null -ne $script:HealthCheckTimer) { try { $script:HealthCheckTimer.Stop() } catch {} }
                            $script:PendingBgUiWork = $null
    Stop-Z2PendingSettingsApply
                            $script:ForceExitGui = $true
                            Dispose-Z2TrayIcon
                            if ($null -ne $script:ShowWindowEvent) {
                                try { $script:ShowWindowEvent.Dispose() } catch {}
                                $script:ShowWindowEvent = $null
                            }
                            Exit-Z2GuiMutex
                            $rootNoSlash = Format-Z2DirNoSlash $Root
                            $rootCliArg  = Format-Z2CliPathArg $rootNoSlash
                            $guiScript = Join-Path $rootNoSlash 'utils\gui_app.ps1'
                            $psExe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
                            $b64Root    = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($rootNoSlash))
                            $b64RootCli = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($rootCliArg))
                            $b64Gui     = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($guiScript))
                            $b64Ps      = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($psExe))
                            $relaunchCmd = "Start-Sleep -Milliseconds 1000; `$r=[System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String('$b64Root')); `$rc=[System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String('$b64RootCli')); `$g=[System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String('$b64Gui')); `$p=[System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String('$b64Ps')); `$env:Z2_ROOT=`$r; `$a='-STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""' + `$g + '"" -Root ""' + `$rc + '""'; Start-Process -FilePath `$p -ArgumentList `$a -WorkingDirectory `$r"
                            $b64Cmd = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($relaunchCmd))
                            try {
                                $psiRst = New-Object System.Diagnostics.ProcessStartInfo
                                $psiRst.FileName = $psExe
                                $psiRst.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand $b64Cmd"
                                $psiRst.WorkingDirectory = $rootNoSlash
                                $psiRst.UseShellExecute = $false
                                $psiRst.CreateNoWindow = $true
                                $pRst = [System.Diagnostics.Process]::Start($psiRst)
                                if ($null -ne $pRst) { try { $pRst.Dispose() } catch {} }
                            } catch {}
                            $win.Close()
                        })
                        $script:RestartGuiTimer.Start()
                        return
                    }
                }
                $runResult = Get-KotekRunResult $taskKind $allLogLines
                $okMsg = if ($taskKind -eq 'autosetup') { "Автонастройка завершена — стратегия $($script:ActiveStratName) активна!" } elseif ($taskKind -eq 'fastpick') { "Быстрый подбор завершён — стратегия $($script:ActiveStratName) активна!" } elseif ($taskKind -eq 'benchall') { 'Проверка всех стратегий завершена — рейтинги обновлены (текущая стратегия не менялась)' } elseif ($summaryLine) { "$lbl — $summaryLine" } else { "Задача «$lbl» завершена!" }
                if ($taskKind -in @('fastpick','autosetup','hybrid','benchall','builder') -and $null -eq $runResult) {
                    $okMsg = 'Нет итоговой оценки текущего запуска. Проверь журнал задачи.'
                    if ($historyNotice) { $okMsg += " $historyNotice" }
                    Set-Status $okMsg '#D9B066'
                    Show-Toast $okMsg $false '⚠' -Silent
                } elseif ($null -ne $runResult -and $runResult.scoresSaved -eq $false) {
                    $okMsg = 'Проверка завершена. Не все результаты удалось сохранить в историю.'
                    if ($historyNotice) { $okMsg += " $historyNotice" }
                    Set-Status $okMsg '#D9B066'
                    Show-Toast $okMsg $false '⚠' -Silent
                } elseif ($historyNotice) {
                    Set-Status $historyNotice '#D9B066'
                    Show-Toast $historyNotice $false '⚠' -Silent
                } elseif ($taskKind -eq 'diag') {
                    $summary = Get-KotekDiagOutcome $allLogLines
                    $okMsg = if ($summary.Text -like 'Диагностика*') { $summary.Text } else { "Диагностика — $($summary.Text)" }
                    $color = switch ($summary.State) { 'OK' { $AccentLightHex }; 'FAIL' { '#D97777' }; default { '#D9B066' } }
                    Set-Status $okMsg $color
                    if ($summary.State -eq 'OK') { Show-Toast $okMsg $false }
                    elseif ($summary.State -eq 'FAIL') { Show-Toast $okMsg $true }
                    else { Show-Toast $okMsg $false '⚠' -Silent }
                } else {
                    Set-Status $okMsg $AccentLightHex
                    Show-Toast $okMsg $false
                }
                if ($taskKind -eq 'diag') {
                    [void](Ensure-Z2ScriptLoaded 'gui_diag_dialog.ps1' $false)
                    if (Get-Command Show-Z2DiagDialog -ErrorAction SilentlyContinue) {
                        [void]$win.Dispatcher.BeginInvoke([Action]{
                            try { [void](Show-Z2DiagDialog $Root $win $AccentHex) } catch { Show-Toast $_.Exception.Message $true }
                        }, [Windows.Threading.DispatcherPriority]::Background)
                    } else { Show-Toast 'Не удалось загрузить окно диагностики.' $true }
                }
                if ($taskKind -eq 'fastpick' -and $script:ZapretIsRunning -and $null -ne $runResult) {
                    $fpOk = [int]$runResult.ok
                    $fpTot = [int]$runResult.total
                    $fpPct = [int]$runResult.pct
                    if ($fpTot -gt 0 -and $fpPct -lt 85 -and $null -ne $StratResultCard) {
                        $script:PendingResultBatPath = ''
                        $TxtStratResultTitle.Text = "Быстрый подбор: $($script:ActiveStratName) ($fpPct%) — можно усилить"
                        $TxtStratResultSub.Text   = 'Готовые стратегии пробили не все цели. Если YouTube или Discord тормозит — попробуй собрать гибрид или конструктор с нуля.'
                        $BtnStratResultApply.Visibility = 'Collapsed'
                        $BtnStratResultAlt.Tag = $null
                        $BtnStratResultAlt.Content = 'Собрать гибрид'
                        $BtnStratResultAlt.Visibility   = 'Visible'
                        $StratResultCard.Visibility     = 'Visible'
                    }
                    if ((Get-Command Send-Z2TelemetryEvent -ErrorAction SilentlyContinue) -and (Test-Z2TelemetryEnabled $Root)) {
                        $tScoreF = if ($fpTot -gt 0) { "$fpOk/$fpTot ($fpPct%)" } else { 'OK' }
                        try {
                            $okSnapF = if (Get-Command Get-Z2TelemetrySnapshot -ErrorAction SilentlyContinue) { Get-Z2TelemetrySnapshot $Root } else { '' }
                            Send-Z2TelemetryEventAsync -Event 'fastpick' -Strategy $script:ActiveStratName -Score $tScoreF -Code '0' -Detail $okSnapF
                        } catch {}
                    }
                } elseif ($taskKind -in 'benchall','builder','hybrid' -and $null -ne $StratResultCard) {
                    Show-KotekStrategyResult $runResult $historyNotice
                    if ($null -ne $runResult -and $runResult.ResultType -eq 'HYBRID' -and (Get-Command Send-Z2TelemetryEvent -ErrorAction SilentlyContinue) -and (Test-Z2TelemetryEnabled $Root)) {
                        try {
                            $winShort = [IO.Path]::GetFileNameWithoutExtension($runResult.winner)
                            $okSnapH = if (Get-Command Get-Z2TelemetrySnapshot -ErrorAction SilentlyContinue) { Get-Z2TelemetrySnapshot $Root } else { '' }
                            Send-Z2TelemetryEventAsync -Event 'hybrid' -Strategy $winShort -Score "$($runResult.ok)/$($runResult.total) ($($runResult.pct)%)" -Code '0' -Detail $okSnapH
                        } catch {}
                    }
                } elseif ($taskKind -eq 'autosetup' -and $script:ZapretIsRunning -and $null -ne $runResult) {
                    $tgSt = if ($TxtTgStatusLine.Text -like 'Активен*') { 'активен' } else { 'не активен' }
                    $okN = [int]$runResult.ok
                    $totN = [int]$runResult.total
                    $pct = [int]$runResult.pct
                    $bcDone = $script:BrushConv
                    $primStyle = $win.FindResource('PrimaryBtn')
                    $AutoDoneCard.Background  = $bcDone.ConvertFromString($accPal.SurfaceHero)
                    $AutoDoneCard.BorderBrush = $bcDone.ConvertFromString($AccentBorderHx)
                    if ($null -ne $TxtAutoDoneTitle) {
                        $TxtAutoDoneTitle.Text = if ($totN -gt 0 -and $pct -lt 85) { "Котек настроил базовый обход ($pct%) — можно усилить гибридом" } else { "✓  Котек всё настроил — можно пользоваться!" }
                        $TxtAutoDoneTitle.Foreground = $bcDone.ConvertFromString($AccentLightHex)
                    }
                    $scoreSuffix = if ($totN -gt 0) { " ($pct%)" } else { "" }
                    $TxtAutoDoneSummary.Text = "Активная стратегия: $($script:ActiveStratName)$scoreSuffix  ·  Обход DPI: работает  ·  Telegram Proxy: $tgSt"
                    if ($null -ne $TxtAutoDoneHints) {
                        $TxtAutoDoneHints.Text = "Обход работает в фоне сам — это окно можно свернуть или закрыть в любой момент."
                    }
                    $BtnAutoDoneDeep.Visibility = 'Visible'
                    $BtnAutoDoneDeep.Style  = $primStyle
                    if ((Get-Command Send-Z2TelemetryEvent -ErrorAction SilentlyContinue) -and (Test-Z2TelemetryEnabled $Root)) {
                        $tScore = if ($totN -gt 0) { "$okN/$totN ($pct%)" } else { 'OK' }
                        try {
                            $okSnap = if (Get-Command Get-Z2TelemetrySnapshot -ErrorAction SilentlyContinue) { Get-Z2TelemetrySnapshot $Root } else { '' }
                            Send-Z2TelemetryEventAsync -Event $taskKind -Strategy $script:ActiveStratName -Score $tScore -Code '0' -Detail $okSnap
                        } catch {}
                    }
                    Sync-AutoDoneUpdBtn
                    $AutoDoneCard.Visibility = 'Visible'
                    Switch-Nav 'home'
                }
            }
            if (-not $win.IsVisible -and -not $script:BgOpBusy -and ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited)) {
                $script:CatTimer.Stop()
            }
        }
        if (-not $isPetted) {
            if ($null -ne $TxtCatMood) { $TxtCatMood.Foreground = $script:BrushConv.ConvertFromString('#9CA3AF') }
            if ($script:ZapretIsRunning) {
                $TxtCatArt.Text = $script:CatIdleFrames[([Math]::Floor($script:CatIdx / 3)) % $script:CatIdleFrames.Count]
                $TxtCatMood.Text = '  на страже'
                Set-KotekEmotion 'happy'
            } else {
                $TxtCatArt.Text = '(=-.-=)'
                $TxtCatMood.Text = '  отдыхает'
                Set-KotekEmotion 'sleep'
            }
        }
    }
})
$script:CatTimer.Start()

function Request-KotekStrategyOwner {
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
    try {
        $service = Get-Z2AuthorizedStrategyService -Root $Root -Ask {
            param($Question)
            if (-not (Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)) { return 'No' }
            return Show-Z2MessageDialog -Owner $win -Title 'Переключить службу zapret?' -Message $Question -Kind 'Warning' -Buttons 'YesNo' -DefaultResult 'No' -CloseResult 'No' -AccentHex $AccentHex
        }
        if ($null -eq $service) { return 'absent' }
        return $service.Id
    } catch {
        Show-Toast $_.Exception.Message $true
        return
    }
}

# Returns the agreed process ids, 'none', or nothing after a refusal.
function Request-KotekBypassClose {
    try {
        $ids = Get-Z2BypassConsent -Root $Root -Ask {
            param($Question)
            if (-not (Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)) { return 'No' }
            return Show-Z2MessageDialog -Owner $win -Title 'Закрыть другой обход?' -Message $Question -Kind 'Warning' -Buttons 'YesNo' -DefaultResult 'No' -CloseResult 'No' -AccentHex $AccentHex
        }
        if (-not $ids) { return 'none' }
        return $ids
    } catch {
        Show-Toast $_.Exception.Message $true
        return
    }
}

function Run-ConsoleTool([string]$ScriptRel, [string]$ExtraArgs = '', [bool]$KeepOpen = $false, [string]$Label = '', $SourceBtn = $null, [string]$TaskKind = '') {
    if (($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited) -or $script:BgOpBusy) {
        Set-Status 'Дождись завершения текущей задачи перед запуском новой.' '#D9B066'
        return
    }
    if ($ScriptRel -in 'utils\apply_strategy.ps1','utils\auto_setup.ps1') {
        $serviceId = Request-KotekStrategyOwner
        if (-not $serviceId) { return }
        $closing = Request-KotekBypassClose
        if (-not $closing) { return }
        if ($closing -ne 'none') { $ExtraArgs += " -StopBypass $closing" }
        $ExtraArgs += " -ExpectedService $serviceId"
    } elseif ($ScriptRel -in 'utils\probe_one.ps1','utils\deep_optimize.ps1','utils\strategy_builder.ps1','utils\fake_selector.ps1') {
        # These tools close every winws before measuring, so ask in the same way first.
        if ((Test-Z2IsAdmin) -and -not (Request-KotekBypassClose)) { return }
    }
    $script:PendingBgUiWork = $null
    Stop-Z2PendingSettingsApply
    $script:StartupGen++
    $sp = Join-Path $Root $ScriptRel
    $script:ActiveTaskLabel = if ($Label) { $Label } else { [System.IO.Path]::GetFileNameWithoutExtension($ScriptRel) }
    if ($TaskKind) {
        $script:ActiveTaskKind = $TaskKind
    } elseif ($ScriptRel -match 'auto_setup') {
        $script:ActiveTaskKind = if ($ExtraArgs -match '-StrategyOnly') { 'fastpick' } else { 'autosetup' }
    } elseif ($ScriptRel -match 'deep_optimize') {
        $script:ActiveTaskKind = if ($ExtraArgs -match '-BenchmarkOnly') { 'benchall' } else { 'hybrid' }
    } elseif ($ScriptRel -match 'strategy_builder') {
        $script:ActiveTaskKind = 'builder'
    } elseif ($ScriptRel -match 'fake_selector') {
        $script:ActiveTaskKind = 'udp'
    } elseif ($ScriptRel -match 'diag_report') {
        $script:ActiveTaskKind = 'diag'
    } elseif ($ScriptRel -match 'probe_one') {
        $script:ActiveTaskKind = 'probe'
    } elseif ($ScriptRel -match 'self_update') {
        $script:ActiveTaskKind = 'selfupdate'
    } else {
        $script:ActiveTaskKind = 'other'
    }
    if ($null -ne $SourceBtn) {
        $script:ActiveTaskBtn = $SourceBtn
        if ($SourceBtn -is [System.Windows.Controls.Button] -and $SourceBtn.Content -is [string]) {
            $script:ActiveTaskBtnOrigText = [string]$SourceBtn.Content
            $SourceBtn.Content = 'Работает...'
        } else {
            $script:ActiveTaskBtnOrigText = ''
        }
        $SourceBtn.IsEnabled = $false
    }
    $script:LastLogLen = -1
    if (Test-Path -LiteralPath $script:TaskLogPath) { Remove-Item -LiteralPath $script:TaskLogPath -Force -ErrorAction SilentlyContinue }
    $BarProgress.Visibility = 'Visible'
    $script:TaskStartTick = $script:UiClock.ElapsedMilliseconds
    $script:StepStartedAt = 0
    $script:ActiveTaskCurStep  = 0
    $script:ActiveTaskTotStep  = 0
    if ($null -ne $BarActiveTask) {
        $BarActiveTask.IsIndeterminate = $true
        $BarActiveTask.Value = 0
    }
    Set-Z2BusyUiState $true
    $script:ActiveTaskEtaBase = switch ($script:ActiveTaskKind) {
        'fastpick'  { 'обычно ~2 мин' }
        'autosetup' { 'обычно ~1–2 мин' }
        'benchall'  { 'обычно ~3–5 мин' }
        'hybrid'    { 'обычно ~3–5 мин' }
        'builder'   { 'обычно ~4–5 мин' }
        'probe'     { 'обычно ~5–8 сек' }
        'udp'       { 'обычно ~15–30 сек' }
        default     { 'обычно ~5–15 сек' }
    }
    if ($null -ne $TxtActiveTaskEta) { $TxtActiveTaskEta.Text = $script:ActiveTaskEtaBase }
    $TxtActiveTaskTitle.Text = "Выполняется: $($script:ActiveTaskLabel)"
    $TxtActiveTaskStep.Text  = "Запуск задачи..."
    if ($null -ne $TxtTaskLogBox) { $TxtTaskLogBox.Text = "Запуск задачи..." }
    Set-KotekEmotion 'work'
    $AutoDoneCard.Visibility = 'Collapsed'
    if ($null -ne $StratResultCard -and $script:ActiveTaskKind -in @('fastpick','autosetup','hybrid','benchall','builder')) {
        $StratResultCard.Visibility = 'Collapsed'
    }
    $canStopTask = ($script:ActiveTaskKind -in @('fastpick','autosetup','hybrid','benchall','builder','probe','udp','diag'))
    if ($null -ne $BtnStopTask) { $BtnStopTask.Visibility = if ($canStopTask) { 'Visible' } else { 'Collapsed' } }
    $ActiveTaskCard.Visibility = 'Visible'
    if ($ScriptRel -match 'auto_setup|deep_optimize|strategy_builder|probe_one|fake_selector|apply_strategy') {
        $script:ZapretWasRunningBeforeTask = [bool]$script:ZapretIsRunning
        $TxtZapretState.Text = '◐ Тестирование'
        $TxtZapretState.Foreground = Get-Z2Brush '#D9B066'
        $TxtSideState.Text = '◐ Тест...'
        $TxtSideState.Foreground = Get-Z2Brush '#D9B066'
        $BtnPause.IsEnabled = $false
    } else {
        $script:ZapretWasRunningBeforeTask = $false
    }
    $ToastBanner.Visibility = 'Collapsed'
    $StatusRow.Visibility = 'Collapsed'
    Set-Status "Выполняется: $($script:ActiveTaskLabel)..." $AccentLightHex
    try {
        $script:WatchedProc = Start-Z2AsyncTask $Root $sp $ExtraArgs $script:TaskLogPath
        if ($null -ne $script:CatTimer -and -not $script:CatTimer.IsEnabled) {
            $script:CatTimer.Start()
        }
        if ($null -ne $script:TrayPopupWin -and $script:TrayPopupWin.IsVisible -and (Get-Command Update-Z2TrayPopupState -ErrorAction SilentlyContinue)) {
            try { Update-Z2TrayPopupState } catch {}
        }
    } catch {
        $script:ZapretWasRunningBeforeTask = $false
        $BarProgress.Visibility = 'Collapsed'
        $ActiveTaskCard.Visibility = 'Collapsed'
        if ($null -ne $BtnStopTask) { $BtnStopTask.Visibility = 'Collapsed' }
        $script:ActiveTaskKind = ''
        Set-Z2BusyUiState $false
        $StatusRow.Visibility = 'Visible'
        if ($null -ne $script:ActiveTaskBtn) {
            if ($script:ActiveTaskBtn -is [System.Windows.Controls.Button] -and -not [string]::IsNullOrEmpty($script:ActiveTaskBtnOrigText)) {
                $script:ActiveTaskBtn.Content = $script:ActiveTaskBtnOrigText
            }
            $script:ActiveTaskBtn.IsEnabled = $true
            $script:ActiveTaskBtn = $null
        }
        try { Refresh-DashboardFast } catch {}
        if ($null -ne $script:TrayPopupWin -and $script:TrayPopupWin.IsVisible -and (Get-Command Update-Z2TrayPopupState -ErrorAction SilentlyContinue)) {
            try { Update-Z2TrayPopupState } catch {}
        }
        Show-Toast "Не удалось запустить $($script:ActiveTaskLabel)" $true
    }
}

function Complete-KotekResultApply([int]$ExitCode, [string]$ErrorLine = '') {
    if ($ExitCode -eq 0) {
        $script:PendingResultBatPath = ''
        $StratResultCard.Visibility = 'Collapsed'
    } elseif ($ExitCode -eq 2) {
        $TxtStratResultSub.Text = '[E205] Восстановление не завершилось. Сохрани резервную копию и открой журнал.'
        $BtnStratResultApply.Visibility = 'Collapsed'
    } elseif ($ErrorLine -match '\[E401\]') {
        $TxtStratResultSub.Text = '[E401] Путь службы изменился или недоступен. Проверь программу в службах Windows и повтори выбор кнопкой «Включить». Для переноса настроек открой Котек из новой папки.'
        $BtnStratResultApply.Visibility = 'Collapsed'
    } else {
        $TxtStratResultSub.Text = 'Применить не удалось. Файл сохранён. Открой журнал или повтори попытку.'
    }
}

function Install-Strategy([string]$BatFullPath) {
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
    if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) {
        Set-Status 'Дождись завершения текущей задачи перед установкой стратегии.' '#D9B066'
        return
    }
    $script:HealthWarnShown  = $false
    $script:HealthFailStreak = 0
    $kind = if ($script:PendingResultBatPath -eq $BatFullPath) { 'applyresult' } else { 'other' }
    if ($kind -eq 'other' -and $null -ne $StratResultCard) {
        $script:PendingResultBatPath = ''
        $StratResultCard.Visibility = 'Collapsed'
    }
    $batName = [System.IO.Path]::GetFileName($BatFullPath)
    $escBat = $BatFullPath.Replace("'", "''")
    Run-ConsoleTool 'utils\apply_strategy.ps1' "-BatPath '$escBat'" $false "Установка $batName" $null $kind
}

function Request-KotekVariantRemoval([string]$BatFullPath) {
    $name = [IO.Path]::GetFileName($BatFullPath)
    if (-not (Test-Z2RemovableVariantName -Name $name)) { return }
    if ($BatFullPath -ine (Join-Path $Root "configs_archive\$name")) { return }
    if ($script:ActiveStratName -in @($name, [IO.Path]::GetFileNameWithoutExtension($name))) {
        Show-Toast 'Сначала выбери другую стратегию. Текущий вариант защищён и при остановке.' $true
        return
    }
    if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) {
        Set-Status 'Дождись завершения текущей задачи.' '#D9B066'
        return
    }
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
    if (-not (Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)) {
        Show-Toast 'Не удалось открыть подтверждение. Вариант сохранён.' $true
        return
    }
    $message = "Удалить $($name)?`n`nФайл, его оценка и рецепт (если он есть) будут удалены без возможности восстановления."
    $answer = Show-Z2MessageDialog -Owner $win -Title 'Удалить сохранённый вариант?' -Message $message -Kind 'Warning' -Buttons 'YesNo' -DefaultResult 'No' -CloseResult 'No' -AccentHex $AccentHex
    if ($answer -ne 'Yes') { return }
    if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) {
        Set-Status 'Началась другая задача. Повтори удаление после её завершения.' '#D9B066'
        return
    }
    try {
        if (-not (Remove-Z2GeneratedVariant -Root $Root -Name $name)) { throw 'Не удалось удалить вариант.' }
    } catch {
        Show-Toast $_.Exception.Message $true
        return
    }
    if ($script:PendingResultBatPath -ieq $BatFullPath) {
        $script:PendingResultBatPath = ''
        $BtnStratResultApply.Visibility = 'Collapsed'
        $StratResultCard.Visibility = 'Collapsed'
        $BtnStratResultAlt.Tag = $null
        $BtnStratResultAlt.Visibility = 'Collapsed'
    } elseif ($null -ne $BtnStratResultAlt.Tag -and $BtnStratResultAlt.Tag.winner -ieq $name) {
        $BtnStratResultAlt.Tag = $null
        $BtnStratResultAlt.Visibility = 'Collapsed'
        $TxtStratResultSub.Text = $TxtStratResultSub.Text.Replace('Гибрид тоже сохранён. Можно сравнить его с прежним.', 'Дополнительный гибрид удалён.')
    }
    Clear-Z2GuiCaches
    Load-Strategies $script:CurrentTab
    Show-Toast "Вариант $name удалён." $false
}

function Start-Z2ProbeStrategy([string]$BatFullPath) {
    if (($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited) -or $script:BgOpBusy) {
        Set-Status 'Дождись завершения текущей задачи или нажми «Остановить».' '#D9B066'
        return
    }
    if (-not $BatFullPath -or -not (Test-Path -LiteralPath $BatFullPath)) { return }
    $batLeaf = [System.IO.Path]::GetFileName($BatFullPath)
    $escBat = $BatFullPath.Replace("'", "''")
    Run-ConsoleTool 'utils\probe_one.ps1' "-BatPath '$escBat'" $false "Тест $batLeaf" $null 'probe'
}

if ($null -ne $BtnFilterRec)    { $BtnFilterRec.Add_Click({ Load-Strategies 'rec' }) }
if ($null -ne $BtnFilterAll)    { $BtnFilterAll.Add_Click({ Load-Strategies 'all' }) }
if ($null -ne $BtnFilterTested) { $BtnFilterTested.Add_Click({ Load-Strategies 'tested' }) }
if ($null -ne $CmbStratSort) {
    $CmbStratSort.Add_SelectionChanged({
        if ($script:SuppressStratSortEvent) { return }
        $script:StratSortMode = switch ($CmbStratSort.SelectedIndex) {
            1 { 'speed' }
            2 { 'name' }
            default { 'rating' }
        }
        Load-Strategies $script:CurrentTab
    })
}
$BtnRefresh.Add_Click({ Clear-Z2GuiCaches; Refresh-Dashboard; Load-Strategies $script:CurrentTab; Set-Status 'Статус обновлён.' $AccentLightHex })
$BtnOpenDir.Add_Click({
    $dirArg = Format-Z2DirNoSlash $Root
    Start-Process -FilePath "$env:SystemRoot\explorer.exe" -ArgumentList "`"$dirArg`""
})
$BtnCreateShortcut.Add_Click({
    try { Set-Z2DesktopAndFolderIcons $Root -RequireShortcuts }
    catch { Show-Toast "Не удалось создать ярлыки: $($_.Exception.Message)" $true; return }
    Show-Toast 'Ярлык Zapret2 Kotek создан на Рабочем столе и в меню Пуск' $false
})

# Inline row buttons via routed ClickEvent (zero .GetNewClosure())
$ListStrategies.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler]{
    param($s, $e)
    $btn = $e.OriginalSource -as [System.Windows.Controls.Button]
    if ($null -eq $btn) { return }
    $act  = [string]$btn.CommandParameter
    $batP = [string]$btn.Tag
    if (-not $act -or -not $batP) { return }
    $e.Handled = $true
    if (($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited) -or $script:BgOpBusy) {
        Set-Status 'Дождись завершения текущей задачи или нажми «Остановить».' '#D9B066'
        return
    }
    if ($act -eq 'probe') {
        Start-Z2ProbeStrategy $batP
    } elseif ($act -eq 'apply') {
        Install-Strategy $batP
    } elseif ($act -eq 'removeVariant') {
        Request-KotekVariantRemoval $batP
    }
})
$ListStrategies.Add_PreviewKeyDown({
    param($s, $e)
    if ($e.Key -ne 'Delete' -or $e.KeyboardDevice.Modifiers -ne 'None' -or $e.IsRepeat) { return }
    # A row button can have focus without changing the ListBox selection.
    $row = $s.ContainerFromElement($e.OriginalSource)
    if ($null -eq $row -or $row.DataContext.RemoveVis -ne 'Visible') { return }
    $e.Handled = $true
    Request-KotekVariantRemoval $row.DataContext.FullName
})
$ListStrategies.Add_MouseDoubleClick({
    param($s, $e)
    $dep = $e.OriginalSource -as [System.Windows.DependencyObject]
    while ($null -ne $dep -and -not [object]::ReferenceEquals($dep, $ListStrategies)) {
        if ($dep -is [System.Windows.Controls.Primitives.ButtonBase]) { return }
        if ($dep -is [System.Windows.Media.Visual]) { $dep = [System.Windows.Media.VisualTreeHelper]::GetParent($dep) } else { break }
    }
    if (($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited) -or $script:BgOpBusy) {
        Set-Status 'Дождись завершения текущей задачи или нажми «Остановить».' '#D9B066'
        return
    }
    $i = $ListStrategies.SelectedIndex
    if ($i -ge 0 -and $i -lt $script:CurrentItems.Count) { Install-Strategy $script:CurrentItems[$i].FullName }
})

if ($null -ne $BtnStratResultApply) {
    $BtnStratResultApply.Add_Click({
        if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
        if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) {
            Set-Status 'Дождись завершения текущей задачи.' '#D9B066'
            return
        }
        if ($script:PendingResultBatPath -and (Test-Path -LiteralPath $script:PendingResultBatPath)) {
            Install-Strategy $script:PendingResultBatPath
        } else {
            $BtnStratResultApply.Visibility = 'Collapsed'
            $TxtStratResultSub.Text = 'Файл стратегии больше не найден. Повтори проверку.'
        }
    })
}
if ($null -ne $BtnStratResultAlt) {
    $BtnStratResultAlt.Add_Click({
        if ($null -ne $BtnStratResultAlt.Tag) {
            Show-KotekStrategyResult $BtnStratResultAlt.Tag
            return
        }
        if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
        if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) {
            Set-Status 'Дождись завершения текущей задачи.' '#D9B066'
            return
        }
        if ($null -ne $StratResultCard) { $StratResultCard.Visibility = 'Collapsed' }
        Run-ConsoleTool 'utils\deep_optimize.ps1' '-NonInteractive -NoInstall' $false 'Сборка гибрида' $BtnDeepOpt 'hybrid'
    })
}
if ($null -ne $BtnStratResultDismiss) {
    $BtnStratResultDismiss.Add_Click({
        $script:PendingResultBatPath = ''
        if ($null -ne $StratResultCard) { $StratResultCard.Visibility = 'Collapsed' }
    })
}

$CmbTgMode.Add_SelectionChanged({
    if ($script:SuppressTgModeEvent) { return }
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
    if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) {
        Refresh-Dashboard
        return
    }
    $mi = $CmbTgMode.SelectedIndex
    if ($mi -lt 0 -or $mi -ge $script:TgModeKeys.Count) { return }
    $newMode = $script:TgModeKeys[$mi]
    $tgConf = Join-Path $Root 'utils\tgws_proxy.conf'
    try {
        if (Test-Path -LiteralPath $tgConf) {
            $rawC = [string](Get-Content -LiteralPath $tgConf -Raw -Encoding UTF8 -ErrorAction Stop)
            if ($rawC -match '(?m)^mode=[^\r\n]*') { $rawC = [regex]::Replace($rawC, '(?m)^mode=[^\r\n]*', "mode=$newMode") }
            else { $rawC = $rawC.TrimEnd() + "`r`nmode=$newMode`r`n" }
            [System.IO.File]::WriteAllText($tgConf, $rawC, (New-Object System.Text.UTF8Encoding($false)))
        } else {
            Refresh-Dashboard
            Show-Toast 'Файл настроек utils\tgws_proxy.conf не найден.' $true
            return
        }
    } catch {
        Refresh-Dashboard
        Show-Toast "Не удалось сохранить режим Telegram Proxy: $($_.Exception.Message)" $true
        return
    }
    $svcTg = Get-Service -Name 'zapret-tgws' -ErrorAction SilentlyContinue
    $needRstTg = ($null -ne $svcTg -and $svcTg.Status -eq 'Running')
    if ($null -ne $svcTg) { try { $svcTg.Dispose() } catch {} }
    if (-not $needRstTg) {
        Refresh-Dashboard
        Show-Toast "Telegram Proxy: $($script:TgModeHints[$newMode])" $false
        return
    }
    Set-Status 'Переключение режима Telegram Proxy...' '#D9B066'
    Invoke-Z2BgUiWork {
        param($ModeKey)
        try {
            Restart-Service -Name 'zapret-tgws' -Force -ErrorAction Stop
            return @{ Ok = $true; Mode = $ModeKey; Err = '' }
        } catch {
            return @{ Ok = $false; Mode = $ModeKey; Err = $_.Exception.Message }
        }
    } @{ ModeKey = $newMode } {
        param($res, $err)
        $r = if ($res -is [System.Collections.IList] -and $res.Count -gt 0) { $res[0] } else { $res }
        Refresh-Dashboard
        if ($null -ne $r -and $r.Ok) {
            Show-Toast "Telegram Proxy: $($script:TgModeHints[$r.Mode])" $false
        } else {
            $eTg = if ($null -ne $r -and $r.Err) { $r.Err } elseif ($err) { $err } else { 'ошибка службы' }
            Show-Toast "Режим сохранён, но не удалось перезапустить службу zapret-tgws: $eTg" $true
        }
    } 20
})

function Copy-KotekStrategyFile([string]$Root, [string]$Source) {
    $sourceFull = [IO.Path]::GetFullPath($Source)
    $name = [IO.Path]::GetFileName($sourceFull)
    $folder = Join-Path $Root 'strategies'
    $destination = Join-Path $folder $name
    if ($sourceFull -ieq [IO.Path]::GetFullPath($destination)) { return 'Same' }
    # A duplicate in the archive would silently disappear from the All filter, too.
    if ($name -in @('custom_auto_synthesized.bat', 'custom_built_for_me.bat') -or
        $name -match '^(hybrid|built)_\d{6}_\d{6}_[a-f0-9]{4}\.bat$' -or
        (Test-Path -LiteralPath $destination) -or
        (Test-Path -LiteralPath (Join-Path $Root "configs_archive\$name")) -or
        (Test-Path -LiteralPath (Join-Path $Root $name))) { return 'Conflict' }
    [void][IO.Directory]::CreateDirectory($folder)
    [IO.File]::Copy($sourceFull, $destination, $false)
    return 'Added'
}

$BtnAddStrat.Add_Click({
    Add-Type -AssemblyName System.Windows.Forms
    $ofd = New-Object System.Windows.Forms.OpenFileDialog
    try {
        $ofd.Title = 'Выбери .bat-файл стратегии Zapret2'
        $ofd.Filter = 'Batch стратегии (*.bat)|*.bat'
        if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $leaf = [System.IO.Path]::GetFileName($ofd.FileName)
            $reserved = @('service.bat','1_AUTO_SETUP.bat','2_KOTEK.bat','!_START_KOTEK.bat','KOTEK.bat','AUTO_SETUP.bat','DEEP_OPTIMIZE.bat','PAUSE_RESUME.bat','UNINSTALL.bat')
            if ($reserved -contains $leaf) {
                Show-Toast "Имя $leaf зарезервировано системой — переименуй файл стратегии." $true
                return
            }
            if ($leaf -notmatch '^[A-Za-z0-9 _().-]+\.bat$') {
                Show-Toast "В имени .bat-файла разрешены латинские буквы, цифры, пробелы и знаки _ ( ) . -" $true
                return
            }
            $fi = Get-Item -LiteralPath $ofd.FileName -ErrorAction SilentlyContinue
            if ($null -eq $fi -or $fi.Length -gt 524288) {
                Show-Toast "Файл $leaf слишком большой (макс. 512 КБ)." $true
                return
            }
            try { $batText = [IO.File]::ReadAllText($ofd.FileName, [Text.Encoding]::UTF8) }
            catch { Show-Toast "Не удалось прочитать $leaf. Проверь доступ к файлу." $true; return }
            if ($batText -notmatch '(?i)winws2\.exe') {
                Show-Toast "Файл $leaf не содержит запуск winws2.exe — это не стратегия Zapret2." $true
                return
            }
            try {
                $copyResult = Copy-KotekStrategyFile $Root $ofd.FileName
                if ($copyResult -eq 'Conflict') {
                    Show-Toast "Имя $leaf уже занято. Переименуй свой файл и добавь его снова." $true
                    return
                }
                if ($copyResult -eq 'Same') {
                    Show-Toast "Стратегия $leaf уже в Рекомендуемых." $false -Silent
                    return
                }
                Clear-Z2GuiCaches
                Load-Strategies 'rec'
                Show-Toast "Стратегия $leaf добавлена в Рекомендуемые" $false
            } catch {
                Show-Toast "Не удалось добавить $leaf" $true
            }
        }
    } finally {
        try { $ofd.Dispose() } catch {}
    }
})

$BtnAutoSetup.Add_Click({
    Run-ConsoleTool 'utils\auto_setup.ps1' '-NonInteractive -StrategyOnly' $false 'Быстрый подбор стратегии' $null 'fastpick'
})
if ($null -ne $BtnTestAllStrats) {
    $BtnTestAllStrats.Add_Click({
        Run-ConsoleTool 'utils\deep_optimize.ps1' '-NonInteractive -BenchmarkOnly' $false 'Проверка всех стратегий' $null 'benchall'
    })
}
$BtnDeepOpt.Add_Click({
    Run-ConsoleTool 'utils\deep_optimize.ps1' '-NonInteractive -NoInstall' $false 'Сборка гибрида' $null 'hybrid'
})
$BtnStrategyBuilder.Add_Click({
    Run-ConsoleTool 'utils\strategy_builder.ps1' '-NonInteractive -NoInstall' $false 'Конструктор с нуля' $null 'builder'
})
if ($null -ne $BtnFullAutoSetup) {
    $BtnFullAutoSetup.Add_Click({
        Run-ConsoleTool 'utils\auto_setup.ps1' '-NonInteractive -SkipUpdateCheck' $false 'Полная автонастройка ПК' $null 'autosetup'
    })
}
$BtnUdpOpt.Add_Click({ Run-ConsoleTool 'utils\fake_selector.ps1' '-Action auto' $false 'Подбор UDP-фейка' $BtnUdpOpt 'udp' })
if ($null -ne $ChkUdpManual) {
    $ChkUdpManual.Add_Click({
        $visU = if ($ChkUdpManual.IsChecked) { 'Visible' } else { 'Collapsed' }
        if ($null -ne $PnlUdpManual) { $PnlUdpManual.Visibility = $visU }
    })
}
$BtnDiag.Add_Click({ Run-ConsoleTool 'utils\diag_report.ps1' '' $false 'Диагностика' $BtnDiag })
if ($null -ne $BtnOpenLog) {
    $BtnOpenLog.Add_Click({
        [void](Ensure-Z2ScriptLoaded 'gui_log_dialog.ps1' $false)
        if (Get-Command Show-Z2LogDialog -ErrorAction SilentlyContinue) {
            [void](Show-Z2LogDialog -Root $Root -OwnerWin $win -AccentHex $AccentHex)
        }
    })
}
$BtnUpdateLists.Add_Click({ Run-ConsoleTool 'utils\update_lists.ps1' '' $false 'Обновление IPSet и Hosts' $BtnUpdateLists })

function Show-KotekReleaseStatus($Release) {
    $info = Get-Z2StableUpdate $Release $BuildLabel
    if ($null -eq $info) {
        $TxtUpdateInfo.Text = 'Не удалось определить версию стабильного выпуска.'
        Set-Status $TxtUpdateInfo.Text '#D9B066'
        return
    }
    $latestTag = $info.Version
    if ($info.Direction -gt 0) {
        $TxtUpdateInfo.Text = "Доступен стабильный выпуск v$latestTag. У тебя v$BuildLabel."
        Set-Status $TxtUpdateInfo.Text $AccentLightHex
        [void](Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)
        $message = "У тебя v$BuildLabel. Вышел стабильный выпуск v$latestTag.`nСкачать и установить его с сохранением настроек?"
        $ans = Show-Z2MessageDialog -Owner $win -Title 'Обновление Zapret2 Kotek' -Message $message -Kind 'Info' -Buttons 'YesNo' -AccentHex $AccentHex
        if ($ans -eq 'Yes') {
            Run-ConsoleTool 'utils\self_update.ps1' "-Repo $($script:PendingUpdRepo)" $false 'Обновление Zapret2 Kotek' $BtnCheckUpdate
        }
    } elseif ($info.Direction -lt 0) {
        $TxtUpdateInfo.Text = "Эта сборка (v$BuildLabel) новее опубликованной (v$latestTag)."
        Set-Status $TxtUpdateInfo.Text $AccentLightHex
    } else {
        $TxtUpdateInfo.Text = "Установлена последняя версия (v$BuildLabel)."
        Set-Status $TxtUpdateInfo.Text $AccentLightHex
    }
}

function Get-KotekUpdateFailure($Problem) {
    $status = 0
    try { $status = [int]$Problem.Response.StatusCode } catch {}
    switch ($status) {
        403 { return 'GitHub ограничил доступ. Повтори проверку позже.' }
        429 { return 'Слишком много запросов к GitHub. Повтори проверку позже.' }
        404 { return 'Релиз не найден. Проверь адрес репозитория в utils\repo.conf.' }
        0   { return 'Нет связи с GitHub. Проверь подключение к интернету.' }
        default { return "GitHub вернул ошибку HTTP $status. Повтори проверку позже." }
    }
}

$script:ReleaseCheckClient = $null
$script:ReleaseCheckTimer = New-Object Windows.Threading.DispatcherTimer
$script:ReleaseCheckTimer.Interval = [TimeSpan]::FromSeconds(25)
$script:ReleaseCheckTimer.Add_Tick({
    $script:ReleaseCheckTimer.Stop()
    $pending = $script:ReleaseCheckClient
    $script:ReleaseCheckClient = $null
    if ($null -ne $pending) {
        try { $pending.CancelAsync() } catch {}
        try { $pending.Dispose() } catch {}
        $TxtUpdateInfo.Text = 'GitHub не ответил за 25 секунд. Повтори проверку позже.'
        Set-Status $TxtUpdateInfo.Text '#D9B066'
        if (-not $script:BgOpBusy -and -not $script:WatchedProc) { $BtnCheckUpdate.IsEnabled = $true }
    }
})
$win.Add_Activated({
    if ($script:DeferredInitDone -and $script:ActiveTaskKind -ne 'selfupdate') { Update-KotekBuildNotice }
})
$win.Add_Closed({
    $script:ReleaseCheckTimer.Stop()
    $pending = $script:ReleaseCheckClient
    $script:ReleaseCheckClient = $null
    if ($null -ne $pending) {
        try { $pending.CancelAsync() } catch {}
        try { $pending.Dispose() } catch {}
    }
})
$BtnCheckUpdate.Add_Click({
    if ($null -ne $script:ReleaseCheckClient) { return }
    if (Get-KotekReplacementBuild $Root $BuildLabel) {
        Update-KotekBuildNotice
        Set-Status $TxtUpdateInfo.Text '#D9B066'
        return
    }
    $repo = ''
    $rc = Join-Path $Root 'utils\repo.conf'
    if (Test-Path -LiteralPath $rc) {
        foreach ($l in (Get-Content -LiteralPath $rc -Encoding UTF8)) {
            if ($l -match '^\s*repo\s*=\s*(.+)$') { $repo = $matches[1].Trim() }
        }
    }
    if ([string]::IsNullOrWhiteSpace($repo) -or $repo -like 'OWNER/*' -or ($repo -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')) {
        $TxtUpdateInfo.Text = 'Укажи свой GitHub в utils\repo.conf (repo=НИК/zapret2-kotek)'
        Set-Status 'Укажи свой GitHub-репозиторий в utils\repo.conf.' '#D9B066'
        return
    }
    Set-Status "Проверяю релизы на github.com/$repo ..." $AccentLightHex
    $BtnCheckUpdate.IsEnabled = $false
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $wc = New-Object System.Net.WebClient
    $wc.Encoding = [System.Text.Encoding]::UTF8
    $wc.Headers.Add('User-Agent', 'Zapret2-Kotek-Updater')
    $script:PendingUpdRepo = $repo
    $script:ReleaseCheckClient = $wc
    $TxtUpdateInfo.Text = 'Проверяю обновления…'
    $script:ReleaseCheckTimer.Start()
    $wc.add_DownloadStringCompleted({
        param($sender, $ev)
        try {
            if ($sender -ne $script:ReleaseCheckClient) { return }
            $script:ReleaseCheckTimer.Stop()
            $script:ReleaseCheckClient = $null
            if ($null -ne $win -and $null -ne $win.Dispatcher -and -not $win.Dispatcher.HasShutdownStarted -and -not $win.Dispatcher.HasShutdownFinished) {
                $win.Dispatcher.Invoke([Action]{
                    if (-not $script:BgOpBusy -and ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited)) {
                        $BtnCheckUpdate.IsEnabled = $true
                    }
                    try {
                        if ($ev.Error) {
                            $TxtUpdateInfo.Text = Get-KotekUpdateFailure $ev.Error
                            Set-Status $TxtUpdateInfo.Text '#D97777'
                            return
                        }
                        if ($ev.Cancelled) {
                            $TxtUpdateInfo.Text = 'Проверка обновлений отменена.'
                            Set-Status $TxtUpdateInfo.Text '#D9B066'
                            return
                        }
                        $rel = $ev.Result | ConvertFrom-Json -ErrorAction Stop
                        Show-KotekReleaseStatus $rel
                    } catch {
                        $TxtUpdateInfo.Text = 'Ошибка разбора ответа GitHub'
                        Set-Status "Ошибка проверки обновлений: $($_.Exception.Message)" '#D97777'
                    }
                })
            }
        } catch {
        } finally {
            if ($null -ne $sender) { try { $sender.Dispose() } catch {} }
        }
    })
    try { $wc.DownloadStringAsync([Uri]"https://api.github.com/repos/$repo/releases/latest") }
    catch {
        $script:ReleaseCheckTimer.Stop()
        $script:ReleaseCheckClient = $null
        if (-not $script:BgOpBusy -and -not $script:WatchedProc) { $BtnCheckUpdate.IsEnabled = $true }
        try { $wc.Dispose() } catch {}
        $TxtUpdateInfo.Text = 'Не удалось подключиться к GitHub.'
        Show-Toast $TxtUpdateInfo.Text $true
    }
})

$BtnUninstall.Add_Click({
    [void](Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)
    $ans = Show-Z2MessageDialog -Owner $win -Title 'Удаление Zapret2 Kotek' -Message 'Удалить службы и задачи этой установки? Папка и общий драйвер WinDivert останутся.' -Kind 'Warning' -Buttons 'YesNo' -AccentHex $AccentHex
    if ($ans -eq 'Yes') {
        Run-ConsoleTool 'utils\uninstall.ps1' '-Force' $false 'Удаление Zapret2 Kotek' $BtnUninstall
    }
})

$BtnTgConnect.Add_Click({
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
    if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) {
        Set-Status 'Дождись завершения текущей задачи перед запуском новой.' '#D9B066'
        return
    }
    $env:Z2_ROOT = $Root
    $marker = Join-Path $Root 'utils\.tgws_connected'
    if (Test-Path -LiteralPath $marker) { Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue }
    Run-ConsoleTool 'utils\tgws_helper.ps1' 'ensure-service' $false 'Telegram Proxy' $BtnTgConnect
})

$BtnToggleTaskLog.Add_Click({
    if ($TaskLogBorder.Visibility -eq 'Visible') {
        $TaskLogBorder.Visibility = 'Collapsed'
        if ($null -ne $BtnCopyTaskLog) { $BtnCopyTaskLog.Visibility = 'Collapsed' }
        $BtnToggleTaskLog.Content = 'Лог ▾'
    } else {
        $TaskLogBorder.Visibility = 'Visible'
        if ($null -ne $BtnCopyTaskLog) { $BtnCopyTaskLog.Visibility = 'Visible' }
        $BtnToggleTaskLog.Content = 'Скрыть ▴'
        if ($null -ne $TxtTaskLogBox) { $TxtTaskLogBox.ScrollToEnd() }
    }
})
if ($null -ne $BtnCopyTaskLog) {
    $BtnCopyTaskLog.Add_Click({
        try {
            if ($TxtTaskLogBox -and $TxtTaskLogBox.Text) {
                [System.Windows.Clipboard]::SetText((Protect-Z2SensitiveText $TxtTaskLogBox.Text))
                Set-Status 'Лог скопирован в буфер обмена.' $AccentLightHex
            }
        } catch {}
    })
}

$BtnTgToggle.Add_Click({
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
    if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) {
        Refresh-Dashboard
        Set-Status 'Дождись завершения текущей задачи.' '#D9B066'
        return
    }
    $svcTg = Get-Service -Name 'zapret-tgws' -ErrorAction SilentlyContinue
    $svcExists = ($null -ne $svcTg)
    $isRun = ($svcExists -and $svcTg.Status -eq 'Running')
    if ($svcTg) { try { $svcTg.Dispose() } catch {} }

    $tgNeedsReinstall = (-not $svcExists)
    if (-not $isRun -and $svcExists) {
        try {
            $tgExpectedExe = [System.IO.Path]::GetFullPath((Join-Path $Root 'bin\tg-ws-proxy.exe'))
            $tgImgPath = [string](Get-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\zapret-tgws' -Name 'ImagePath' -ErrorAction SilentlyContinue).ImagePath
            $tgMatch = [regex]::Match($tgImgPath, '"?([A-Za-z]:\\(?:[^"]+\\)?bin\\tg-ws-proxy\.exe)"?', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
            if (-not $tgMatch.Success) {
                $tgNeedsReinstall = $true
            } else {
                $tgActualExe = [System.IO.Path]::GetFullPath($tgMatch.Groups[1].Value)
                if (($tgActualExe -ine $tgExpectedExe) -or (-not (Test-Path -LiteralPath $tgExpectedExe))) {
                    $tgNeedsReinstall = $true
                }
            }
        } catch {
            $tgNeedsReinstall = $true
        }
    }

    if (-not $isRun -and $tgNeedsReinstall) {
        $tgConf = Join-Path $Root 'utils\tgws_proxy.conf'
        try {
            if (Test-Path -LiteralPath $tgConf) {
                $rawC = [string](Get-Content -LiteralPath $tgConf -Raw -Encoding UTF8)
                $rawC = if ($rawC -match '(?m)^enabled=[^\r\n]*') { [regex]::Replace($rawC, '(?m)^enabled=[^\r\n]*', 'enabled=1') } else { $rawC.TrimEnd() + "`r`nenabled=1`r`n" }
                [System.IO.File]::WriteAllText($tgConf, $rawC, (New-Object System.Text.UTF8Encoding($false)))
            }
        } catch {}
        $env:Z2_ROOT = $Root
        Run-ConsoleTool 'utils\tgws_helper.ps1' 'ensure-service-silent' $false 'Запуск Telegram Proxy' $BtnTgToggle
        return
    }

    Set-Status $(if ($isRun) { 'Остановка Telegram Proxy...' } else { 'Запуск Telegram Proxy...' }) '#D9B066'
    Invoke-Z2BgUiWork {
        param($RootDir, $TurnOff)
        $tgConf = Join-Path $RootDir 'utils\tgws_proxy.conf'
        try {
            if ($TurnOff) {
                Stop-Service -Name 'zapret-tgws' -Force -ErrorAction SilentlyContinue
                Get-Process -Name 'tg-ws-proxy' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
                Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList 'config zapret-tgws start= demand' -WindowStyle Hidden -Wait | Out-Null
                if (Test-Path -LiteralPath $tgConf) {
                    $rawC = [string](Get-Content -LiteralPath $tgConf -Raw -Encoding UTF8)
                    $rawC = if ($rawC -match '(?m)^enabled=[^\r\n]*') { [regex]::Replace($rawC, '(?m)^enabled=[^\r\n]*', 'enabled=0') } else { $rawC.TrimEnd() + "`r`nenabled=0`r`n" }
                    [System.IO.File]::WriteAllText($tgConf, $rawC, (New-Object System.Text.UTF8Encoding($false)))
                }
                Start-Sleep -Milliseconds 300
                $s = Get-Service -Name 'zapret-tgws' -ErrorAction SilentlyContinue
                $ok = ($null -eq $s -or $s.Status -eq 'Stopped')
                if ($s) { try { $s.Dispose() } catch {} }
                return @{ Ok = $ok; Off = $true }
            } else {
                $prevConf = $null
                if (Test-Path -LiteralPath $tgConf) {
                    $prevConf = [string](Get-Content -LiteralPath $tgConf -Raw -Encoding UTF8)
                    $rawC = if ($prevConf -match '(?m)^enabled=[^\r\n]*') { [regex]::Replace($prevConf, '(?m)^enabled=[^\r\n]*', 'enabled=1') } else { $prevConf.TrimEnd() + "`r`nenabled=1`r`n" }
                    [System.IO.File]::WriteAllText($tgConf, $rawC, (New-Object System.Text.UTF8Encoding($false)))
                }
                $scProc = Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList 'config zapret-tgws start= auto' -WindowStyle Hidden -Wait -PassThru
                $scOk = ($null -ne $scProc -and $scProc.ExitCode -eq 0)
                if ($scProc) { try { $scProc.Dispose() } catch {} }
                if ($scOk) {
                    Start-Service -Name 'zapret-tgws' -ErrorAction SilentlyContinue
                    Start-Sleep -Milliseconds 450
                }
                $s = Get-Service -Name 'zapret-tgws' -ErrorAction SilentlyContinue
                $ok = ($scOk -and $null -ne $s -and $s.Status -eq 'Running')
                if ($s) { try { $s.Dispose() } catch {} }
                if (-not $ok) {
                    if ($null -ne $prevConf) {
                        try { [System.IO.File]::WriteAllText($tgConf, $prevConf, (New-Object System.Text.UTF8Encoding($false))) } catch {}
                    }
                    try { Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList 'config zapret-tgws start= demand' -WindowStyle Hidden -Wait | Out-Null } catch {}
                }
                return @{ Ok = $ok; Off = $false }
            }
        } catch { return @{ Ok = $false; Off = $TurnOff } }
    } @{ RootDir = $Root; TurnOff = $isRun } {
        param($res, $err)
        $r = if ($res -is [System.Collections.IList] -and $res.Count -gt 0) { $res[0] } else { $res }
        Refresh-Dashboard
        if ($r -and $r.Ok) {
            if ($r.Off) { Show-Toast 'Telegram Proxy выключен — в Telegram переключи Тип соединения на Системный' $false }
            else { Show-Toast 'Telegram Proxy запущен' $false }
        } else {
            Show-Toast 'Не удалось изменить состояние службы Telegram Proxy' $true
        }
    }
})

$BtnPause.Add_Click({
    if (-not (Test-Z2GuiAdmin)) { return }
    $script:PendingBgUiWork = $null
    Stop-Z2PendingSettingsApply
    $svcZ = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if ($null -eq $svcZ) {
        Set-Status 'Служба zapret не установлена — сначала запусти Автонастройку.' '#D9B066'
        Refresh-Dashboard
        return
    }
    $pauseFlagPath = Join-Path $Root 'utils\pause_tgws.flag'
    $needFinishTgResumeGui = $false
    if ($svcZ.Status -eq 'Running' -and (Test-Path -LiteralPath $pauseFlagPath)) {
        try {
            $pfVal = ([System.IO.File]::ReadAllText($pauseFlagPath, [System.Text.Encoding]::UTF8)).Trim()
            if ($pfVal -eq '1') {
                $tgChkGui = Get-Service -Name 'zapret-tgws' -ErrorAction SilentlyContinue
                if ($null -ne $tgChkGui) {
                    if ($tgChkGui.Status -ne 'Running') { $needFinishTgResumeGui = $true }
                    try { $tgChkGui.Dispose() } catch {}
                }
            }
        } catch {}
    }
    $isRunNow = ($svcZ.Status -eq 'Running' -and -not $needFinishTgResumeGui)
    try { $svcZ.Dispose() } catch {}
    Set-Status $(if ($isRunNow) { 'Приостановка обхода...' } else { 'Возобновление обхода...' }) '#D9B066'
    Invoke-Z2BgUiWork {
        param($RootDir, $DoPause)
        try {
            . (Join-Path $RootDir 'utils\common.ps1')
            $action = if ($DoPause) { 'pause' } else { 'resume' }
            & (Join-Path $RootDir 'utils\pause_resume.ps1') -Root $RootDir | Out-Null
            return @{ Action = $action; Ok = ($LASTEXITCODE -eq 0) }
        } catch { return @{ Action = 'error'; Ok = $false } }
    } @{ RootDir = $Root; DoPause = $isRunNow } {
        param($res, $err)
        $r = if ($res -is [System.Collections.IList] -and $res.Count -gt 0) { $res[0] } else { $res }
        Refresh-Dashboard
        if ($r -and $r.Action -eq 'pause' -and $r.Ok) {
            Set-Status 'Обход поставлен на паузу.' '#D9B066'
        } elseif ($r -and $r.Action -eq 'resume' -and $r.Ok) {
            Set-Status 'Обход возобновлён.' $AccentLightHex
        } else {
            Set-Status 'Не удалось изменить состояние службы zapret — проверь диагностику.' '#D97777'
            Show-Toast 'Проверь службы zapret и Telegram. Повтори попытку.' $true
        }
    }
})

$script:SettingsApplyRunning = $false
$script:SettingsApplyAgain   = $false
$script:SettingsApplyPs      = $null
$script:SettingsApplyRs      = $null
$script:SettingsApplyTimer   = $null

function Stop-Z2PendingSettingsApply {
    if ($null -ne $script:SettingsDebounceTimer) {
        try { $script:SettingsDebounceTimer.Stop() } catch {}
    }
    $script:SettingsApplyAgain = $false
    if ($null -ne $script:SettingsApplyTimer) {
        try { $script:SettingsApplyTimer.Stop() } catch {}
        try { $script:SettingsApplyTimer.Tag = $null } catch {}
        $script:SettingsApplyTimer = $null
    }
    if ($null -ne $script:SettingsApplyPs) {
        $sPsStop = $script:SettingsApplyPs
        $sRsStop = $script:SettingsApplyRs
        $script:SettingsApplyPs = $null
        $script:SettingsApplyRs = $null
        $stS = ''
        try { $stS = [string]$sPsStop.InvocationStateInfo.State } catch {}
        if ($stS -eq 'Running' -or $stS -eq 'Stopping') {
            try { [void]$sPsStop.BeginStop($null, $null) } catch {}
            $script:DyingBgList.Add(@{ Ps = $sPsStop; Rs = $sRsStop })
        } else {
            try { $sPsStop.Dispose() } catch {}
            if ($null -ne $sRsStop) {
                try { $sRsStop.Close() } catch {}
                try { $sRsStop.Dispose() } catch {}
            }
        }
    } elseif ($null -ne $script:SettingsApplyRs) {
        try { $script:SettingsApplyRs.Close(); $script:SettingsApplyRs.Dispose() } catch {}
        $script:SettingsApplyRs = $null
    }
    $script:SettingsApplyRunning = $false
    if ($null -ne $BdSettingsSync) { $BdSettingsSync.Visibility = 'Collapsed' }
}

function Start-Z2SilentSettingsApply {
    if ($script:SettingsApplyRunning) {
        $script:SettingsApplyAgain = $true
        return
    }
    if ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited) { return }
    if ($script:BgOpBusy) {
        $script:SettingsApplyAgain = $true
        if ($null -ne $script:SettingsDebounceTimer) {
            $script:SettingsDebounceTimer.Stop()
            $script:SettingsDebounceTimer.Start()
        }
        return
    }
    $cur = $script:ActiveStratName
    $batTry = Join-Path (Join-Path $Root 'strategies') ($cur + '.bat')
    if (-not (Test-Path -LiteralPath $batTry)) { $batTry = Join-Path $Root ($cur + '.bat') }
    if (-not (Test-Path -LiteralPath $batTry)) { $batTry = Join-Path (Join-Path $Root 'configs_archive') ($cur + '.bat') }
    if (-not (Test-Path -LiteralPath $batTry)) {
        if ($null -ne $BdSettingsSync) { $BdSettingsSync.Visibility = 'Collapsed' }
        Refresh-Dashboard
        Set-Status 'Настройки сохранены.' $AccentLightHex
        return
    }

    $script:SettingsApplyRunning = $true
    $script:SettingsApplyAgain   = $false
    if ($null -ne $TxtSettingsSync) { $TxtSettingsSync.Text = 'Применяю изменения...' }
    if ($null -ne $BdSettingsSync)  { $BdSettingsSync.Visibility = 'Visible' }
    Set-Status 'Применяю изменения настроек...' $AccentLightHex

    $rsSet = $null; $psSet = $null
    try {
        $psSet = [System.Management.Automation.PowerShell]::Create()
        $psSet.RunspacePool = (Get-Z2RunspacePool -EnsureOpen)
        [void]$psSet.AddScript(({
            param($RootDir, $BatFile)
            try {
                $global:LASTEXITCODE = 0
                & (Join-Path $RootDir 'utils\apply_strategy.ps1') -Root $RootDir -BatPath $BatFile -PreserveStopped | Out-Null
                return ($LASTEXITCODE -eq 0)
            } catch { return $false }
        }).ToString(), $true).AddArgument($Root).AddArgument($batTry)
        $arSet = $psSet.BeginInvoke()
        $script:SettingsApplyPs = $psSet
        $script:SettingsApplyRs = $null

        $tPoll = New-Object System.Windows.Threading.DispatcherTimer
        $tPoll.Interval = [TimeSpan]::FromMilliseconds(180)
        $tPoll.Tag = @{ Ps = $psSet; Rs = $rsSet; Ar = $arSet; Start = [DateTime]::UtcNow; StopRequested = $false; StopAt = [DateTime]::MinValue }
        $script:SettingsApplyTimer = $tPoll
        $tPoll.Add_Tick({
            param($s, $e)
            $st = $s.Tag
            if ($null -eq $st) { $s.Stop(); return }
            $elapsed = ([DateTime]::UtcNow - $st.Start).TotalSeconds
            $timedOut = ($elapsed -ge 45)
            if (-not $st.Ar.IsCompleted) {
                if (-not $timedOut) { return }
                if (-not $st.StopRequested) {
                    $st.StopRequested = $true
                    $st.StopAt = [DateTime]::UtcNow
                    try { [void]$st.Ps.BeginStop($null, $null) } catch {}
                    return
                }
                if (([DateTime]::UtcNow - $st.StopAt).TotalSeconds -lt 6) {
                    return
                }
            }
            $s.Stop()
            $okApply = $false
            $stillStopping = (-not $st.Ar.IsCompleted)
            try {
                if ($stillStopping) {
                    $script:DyingBgList.Add(@{ Ps = $st.Ps; Rs = $st.Rs })
                } else {
                    if (-not $st.StopRequested) {
                        $outS = $st.Ps.EndInvoke($st.Ar)
                        if ($null -ne $outS -and $outS.Count -gt 0 -and [bool]$outS[0]) { $okApply = $true }
                    } else {
                        try { [void]$st.Ps.EndInvoke($st.Ar) } catch {}
                    }
                    try { $st.Ps.Dispose() } catch {}
                    if ($null -ne $st.Rs) { try { $st.Rs.Close(); $st.Rs.Dispose() } catch {} }
                }
            } catch {
                try { $st.Ps.Dispose() } catch {}
                if ($null -ne $st.Rs) { try { $st.Rs.Close(); $st.Rs.Dispose() } catch {} }
            } finally {
                $s.Tag = $null
                $script:SettingsApplyPs = $null
                $script:SettingsApplyRs = $null
                $script:SettingsApplyTimer = $null
                $script:SettingsApplyRunning = $false
            }
            if ($null -ne $script:PendingBgUiWork) {
                $pending = $script:PendingBgUiWork
                $script:PendingBgUiWork = $null
                $script:BgOpBusy = $false
                if ($null -ne $BdSettingsSync) { $BdSettingsSync.Visibility = 'Collapsed' }
                if ($stillStopping) {
                    if ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited) {
                        Set-Z2BusyUiState $false
                    }
                    if ($null -ne $pending.OnComplete) {
                        try { & $pending.OnComplete $null 'Предыдущее применение настроек ещё завершается — повтори действие через пару секунд.' } catch {}
                    }
                    return
                }
                Invoke-Z2BgUiWork $pending.WorkScript $pending.Params $pending.OnComplete $pending.TimeoutSec
                return
            }
            if ($script:SettingsApplyAgain -and -not $stillStopping) {
                Start-Z2SilentSettingsApply
                return
            }
            if ($null -ne $BdSettingsSync) { $BdSettingsSync.Visibility = 'Collapsed' }
            Refresh-Dashboard
            if ($okApply) {
                Set-Status 'Настройки применены.' $AccentLightHex
            } else {
                Set-Status 'Не удалось применить настройки — проверь статус службы.' '#D97777'
                Show-Toast 'Не удалось перезапустить службу zapret после смены настроек' $true
            }
        })
        $tPoll.Start()
    } catch {
        $script:SettingsApplyRunning = $false
        if ($null -ne $BdSettingsSync) { $BdSettingsSync.Visibility = 'Collapsed' }
        if ($null -ne $psSet) { try { $psSet.Dispose() } catch {} }
        if ($null -ne $rsSet) { try { $rsSet.Close(); $rsSet.Dispose() } catch {} }
        if ($null -ne $script:PendingBgUiWork) {
            $pending = $script:PendingBgUiWork
            $script:PendingBgUiWork = $null
            $script:BgOpBusy = $false
            Invoke-Z2BgUiWork $pending.WorkScript $pending.Params $pending.OnComplete $pending.TimeoutSec
        }
    }
}

$script:SettingsDebounceTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:SettingsDebounceTimer.Interval = [TimeSpan]::FromMilliseconds(900)
$script:SettingsDebounceTimer.Add_Tick({
    $script:SettingsDebounceTimer.Stop()
    Start-Z2SilentSettingsApply
})

function Apply-SettingsNow([bool]$UpdateGameFilter = $false, [bool]$Immediate = $false) {
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { return $false }
    try {
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        $fAuto = Join-Path $Root 'utils\autohostlist.enabled'
        if ($ChkAutoHost.IsChecked) { [IO.File]::WriteAllText($fAuto, "1`r`n", $utf8NoBom) }
        elseif (Test-Path -LiteralPath $fAuto) { Remove-Item -LiteralPath $fAuto -Force -ErrorAction Stop }

        $fWarp = Join-Path $Root 'utils\warp_unblock.enabled'
        if ($ChkWarp.IsChecked) { [IO.File]::WriteAllText($fWarp, "1`r`n", $utf8NoBom) }
        elseif (Test-Path -LiteralPath $fWarp) { Remove-Item -LiteralPath $fWarp -Force -ErrorAction Stop }

        $fKern = Join-Path $Root 'utils\kernel_filter.enabled'
        if ($ChkKernelFilter.IsChecked) { [IO.File]::WriteAllText($fKern, "1`r`n", $utf8NoBom) }
        elseif (Test-Path -LiteralPath $fKern) { Remove-Item -LiteralPath $fKern -Force -ErrorAction Stop }

        if ($null -ne $ChkYoutubeWs) {
            $fYtWs = Join-Path $Root 'utils\youtube_ws.enabled'
            if ($ChkYoutubeWs.IsChecked) {
                if (-not (Test-Path -LiteralPath $fYtWs)) { [IO.File]::WriteAllText($fYtWs, "mode=ws-disorder`r`n", $utf8NoBom) }
            } elseif (Test-Path -LiteralPath $fYtWs) {
                Remove-Item -LiteralPath $fYtWs -Force -ErrorAction Stop
            }
        }

        if ($UpdateGameFilter) {
            $fGf = Join-Path $Root 'utils\game_filter.enabled'
            $curTcp = '1024-65535'; $curUdp = '1024-65535'; $curMode = 'all'
            if (Test-Path -LiteralPath $fGf) {
                foreach ($gl in (Get-Content -LiteralPath $fGf -Encoding UTF8)) {
                    if ($gl -match '^(?i)tcp=(.+)$') { $curTcp = $matches[1].Trim() }
                    elseif ($gl -match '^(?i)udp=(.+)$') { $curUdp = $matches[1].Trim() }
                    elseif ($gl -match '^(?i)mode=(.+)$') { $m = $matches[1].Trim().ToLowerInvariant(); if ($m -in @('all','tcp','udp')) { $curMode = $m } }
                }
            }
            $gfVal = if ($ChkGameFilter.IsChecked) { $curMode } else { 'disabled' }
            [IO.File]::WriteAllText($fGf, "mode=$gfVal`r`ntcp=$curTcp`r`nudp=$curUdp`r`n", $utf8NoBom)
        }
    } catch {
        Show-Toast "Не удалось сохранить настройки на диск: $($_.Exception.Message)" $true
        Refresh-Dashboard
        return $false
    }

    if ($Immediate) {
        $script:SettingsDebounceTimer.Stop()
        Start-Z2SilentSettingsApply
    } else {
        if ($null -ne $TxtSettingsSync) { $TxtSettingsSync.Text = 'Сохранено · применяю...' }
        if ($null -ne $BdSettingsSync)  { $BdSettingsSync.Visibility = 'Visible' }
        Set-Status 'Настройка сохранена — применяю через секунду...' $AccentLightHex
        $script:SettingsDebounceTimer.Stop()
        $script:SettingsDebounceTimer.Start()
    }
    return $true
}
$ChkAutoHost.Add_Click({ [void](Apply-SettingsNow $false $false) })
$ChkWarp.Add_Click({ [void](Apply-SettingsNow $false $false) })
$ChkGameFilter.Add_Click({ [void](Apply-SettingsNow $true $false) })
$ChkKernelFilter.Add_Click({ [void](Apply-SettingsNow $false $false) })
if ($null -ne $ChkYoutubeWs) { $ChkYoutubeWs.Add_Click({ [void](Apply-SettingsNow $false $false) }) }
$ChkNlmVpn.Add_Click({
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
    [void](Ensure-Z2ScriptLoaded 'nlm_helper.ps1' $true)
    if (-not (Get-Command Update-Z2VpnIfIdxFilter -ErrorAction SilentlyContinue)) {
        Refresh-Dashboard
        Show-Toast 'Не удалось загрузить модуль сетевых адаптеров.' $true
        return
    }
    if ($ChkNlmVpn.IsChecked) {
        $uRes = $null
        if (Get-Command Update-Z2VpnIfIdxFilter -ErrorAction SilentlyContinue) {
            foreach ($lf in @('utils\nlm_auto.enabled', 'utils\nlm_filter.enabled', 'utils\nlm_filter.names')) {
                $lfp = Join-Path $Root $lf
                if (Test-Path -LiteralPath $lfp) { Remove-Item -LiteralPath $lfp -Force -ErrorAction SilentlyContinue }
            }
            [System.IO.File]::WriteAllText((Join-Path $Root 'utils\vpn_ifidx.enabled'), "1`r`n", (New-Object System.Text.UTF8Encoding($false)))
            $uRes = Update-Z2VpnIfIdxFilter $Root
        }
        if ($null -eq $uRes -or -not $uRes.Ok) {
            $ChkNlmVpn.IsChecked = $false
            if (Get-Command Clear-Z2VpnIfIdxFilter -ErrorAction SilentlyContinue) { Clear-Z2VpnIfIdxFilter $Root }
            Refresh-DashboardFast
            Show-Toast 'Не найдено физических адаптеров для фильтра WinDivert.' $true
            return
        }
    } else {
        if (Get-Command Clear-Z2VpnIfIdxFilter -ErrorAction SilentlyContinue) {
            Clear-Z2VpnIfIdxFilter $Root
        }
    }
    Refresh-DashboardFast
    [void](Apply-SettingsNow $false)
})
$BtnNlmConfig.Add_Click({
    if (-not (Test-Z2GuiAdmin)) { return }
    [void](Ensure-Z2ScriptLoaded 'gui_nlm_dialog.ps1' $false)
    if (Get-Command Show-Z2NlmDialog -ErrorAction SilentlyContinue) {
        $saved = Show-Z2NlmDialog $Root $win $AccentHex
        if ($saved) {
            Refresh-Dashboard
            if (Apply-SettingsNow $false) {
                Show-Toast 'Список интерфейсов обхода (WinDivert) обновлён и применён' $false
            }
        }
    }
})
$BtnBrowserFix.Add_Click({
    if (-not (Test-Z2GuiAdmin)) { return }
    [void](Ensure-Z2ScriptLoaded 'gui_browser_dialog.ps1' $false)
    if (Show-Z2BrowserDialog $Root $win $AccentHex) {
        Refresh-Dashboard
        if ($script:Z2LastBrowserOpOk) {
            Show-Toast 'Настройки браузеров обновлены — перезапусти браузер.' $false
        } else {
            Show-Toast 'Не все политики браузеров удалось обновить — проверь права администратора.' $true
        }
    }
})
if ($null -ne $ChkBrowserQuic) {
    $ChkBrowserQuic.Add_Click({
        if ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited) { $ChkBrowserQuic.IsChecked = -not [bool]$ChkBrowserQuic.IsChecked; Set-Status 'Дождись завершения текущей задачи.' '#D9B066'; return }
        if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
        [void](Ensure-Z2ScriptLoaded 'browser_helper.ps1' $true)
        $bhP = Join-Path $Root 'utils\browser_helper.ps1'
        if (Test-Path -LiteralPath $bhP) {
            if ($ChkBrowserQuic.IsChecked) {
                $appliedBr = @(Enable-BrowserFix @() $Root $true $false | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
                Refresh-Dashboard
                if (-not $script:Z2LastBrowserOpOk) {
                    Show-Toast 'Не удалось применить политики браузеров — проверь права администратора.' $true
                } elseif ($appliedBr.Count -gt 0) {
                    Show-Toast 'QUIC (HTTP/3) отключён в браузерах — перезапусти браузер.' $false
                } else {
                    Show-Toast 'Подходящие браузеры не найдены (Opera настраивается вручную).' $true
                }
            } else {
                [void](Disable-BrowserFix $true @() $Root $true $false)
                Refresh-Dashboard
                if ($script:Z2LastBrowserOpOk) {
                    Show-Toast 'Политики браузеров возвращены к стандартным — перезапусти браузер.' $false
                } else {
                    Show-Toast 'Не удалось сбросить политики браузеров — проверь права администратора.' $true
                }
            }
        }
    })
}

function Get-Z2GuiCheckedAiServices {
    $ids = New-Object System.Collections.Generic.List[string]
    foreach ($sid in $script:AiServiceCheckMap.Keys) {
        $chk = $script:AiServiceCheckMap[$sid]
        if ($null -ne $chk -and [bool]$chk.IsChecked) { $ids.Add($sid) }
    }
    return $ids.ToArray()
}

if ($null -ne $BtnAiServices) {
    $BtnAiServices.Add_Click({
        Switch-Nav 'ai'
    })
}
if ($null -ne $BtnAiPageProbe -and $null -ne $BtnAiProbe) {
    $BtnAiPageProbe.Add_Click({
        $BtnAiProbe.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    })
}
if ($null -ne $BtnAiPageAntigravity -and $null -ne $BtnToolAntigravity) {
    $BtnAiPageAntigravity.Add_Click({
        $BtnToolAntigravity.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    })
}
$script:SyncingAiToggle = $false
function Set-Z2AiTogglesVisual([bool]$StateOn) {
    $script:SyncingAiToggle = $true
    try {
        if ($null -ne $BtnAiToggle)     { $BtnAiToggle.IsChecked     = $StateOn }
        if ($null -ne $ChkAiPageToggle) { $ChkAiPageToggle.IsChecked = $StateOn }
    } finally {
        $script:SyncingAiToggle = $false
    }
}
if ($null -ne $BtnAiToggle -and $null -ne $ChkAiPageToggle) {
    $BtnAiToggle.Add_Checked({
        if (-not $script:SyncingAiToggle) {
            $script:SyncingAiToggle = $true
            try { $ChkAiPageToggle.IsChecked = $true } finally { $script:SyncingAiToggle = $false }
        }
    })
    $BtnAiToggle.Add_Unchecked({
        if (-not $script:SyncingAiToggle) {
            $script:SyncingAiToggle = $true
            try { $ChkAiPageToggle.IsChecked = $false } finally { $script:SyncingAiToggle = $false }
        }
    })
    $ChkAiPageToggle.Add_Click({
        if ($script:SyncingAiToggle) { return }
        $script:SyncingAiToggle = $true
        try {
            $BtnAiToggle.IsChecked = [bool]$ChkAiPageToggle.IsChecked
        } finally {
            $script:SyncingAiToggle = $false
        }
        $BtnAiToggle.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    })
}

function Update-Z2AiSpecialHints {
    if ($null -ne $BdAiClaudeWarn) {
        $BdAiClaudeWarn.Visibility = if ($null -ne $ChkAi_claude -and [bool]$ChkAi_claude.IsChecked) { 'Visible' } else { 'Collapsed' }
    }
    if ($null -ne $BdAiAntigravityHint) {
        $BdAiAntigravityHint.Visibility = if ($null -ne $ChkAi_antigravity -and [bool]$ChkAi_antigravity.IsChecked) { 'Visible' } else { 'Collapsed' }
    }
}

function Open-KotekAntigravity {
    [void](Ensure-Z2ScriptLoaded 'gui_antigravity_dialog.ps1' $false)
    if (Get-Command Show-Z2AntigravityDialog -ErrorAction SilentlyContinue) {
        $agChanged = $false
        $script:AgDialogOpen = $true
        Stop-Z2AgBgProc
        try {
            $agChanged = [bool](Show-Z2AntigravityDialog $Root $win $AccentHex)
        } finally {
            $script:AgDialogOpen = $false
        }
        if ($agChanged) {
            $script:AgAutoPatchBlocked = $false
            $script:AgNeedPatchToasted = $false
            if (Get-Command Refresh-Dashboard -ErrorAction SilentlyContinue) { Refresh-Dashboard }
        }
    } else {
        try { Start-Process 'https://github.com/vanch150/kotek-antigravity-helper/releases/latest' } catch {}
    }
}
foreach ($agButton in @($BtnAiAntigravityHelper, $BtnToolAntigravity)) {
    if ($agButton) { $agButton.Add_Click({ Open-KotekAntigravity }) }
}

function Sync-Z2AiSelectionUi {
    [void](Ensure-Z2ScriptLoaded 'ai_bypass_helper.ps1' $true)
    Update-Z2AiSpecialHints
    $selIds = @(Get-Z2GuiCheckedAiServices)
    $selStr = ($selIds -join ',')
    if ($selIds.Count -gt 0) { $ToastBanner.Visibility = 'Collapsed'; $StatusRow.Visibility = 'Visible' }
    if ($script:AiBypassActiveNow) {
        $hasCustNow = $false
        if (Get-Command Get-Z2AiCustomDomains -ErrorAction SilentlyContinue) {
            $hasCustNow = (@(Get-Z2AiCustomDomains $Root).Count -gt 0)
        }
        if ($selIds.Count -eq 0 -and -not $hasCustNow) {
            $script:AiNeedsRestart = $false
            if ($null -ne $PnlAiPendingApply) { $PnlAiPendingApply.Visibility = 'Collapsed' }
        } else {
            $changed = ($selStr -ne $script:AiAppliedServicesStr)
            $script:AiNeedsRestart = $changed
            if ($null -ne $PnlAiPendingApply) {
                $PnlAiPendingApply.Visibility = if ($changed) { 'Visible' } else { 'Collapsed' }
            }
        }
    } elseif ($script:AiPausedByVpn) {
        $script:AiNeedsRestart = $false
        try {
            $cfgAuto = Get-Z2AiBypassConf $Root
            $cfgAuto.Services = $selStr
            Save-Z2AiBypassConf $Root $cfgAuto
            if ($null -ne $script:AiPausedByVpnInfo) {
                $selNewP = Get-Z2AiSelectionInfo $Root $selStr
                $script:AiPausedByVpnInfo.Domains = [string[]]@($selNewP.Domains)
                if (Get-Command Save-Z2AiPausedVpnSnapshot -ErrorAction SilentlyContinue) {
                    [void](Save-Z2AiPausedVpnSnapshot $Root $script:AiPausedByVpnInfo.Domains $script:AiPausedByVpnInfo.Ips)
                }
            }
        } catch {}
        if ($null -ne $PnlAiPendingApply) { $PnlAiPendingApply.Visibility = 'Collapsed' }
    } else {
        $script:AiNeedsRestart = $false
        try {
            $cfgAuto = Get-Z2AiBypassConf $Root
            $cfgAuto.Services = $selStr
            Save-Z2AiBypassConf $Root $cfgAuto
        } catch {}
        if ($null -ne $TxtAiStatusLine) {
            $lblList = New-Object System.Collections.Generic.List[string]
            foreach ($sidL in $selIds) {
                $cL = $script:AiServiceCheckMap[$sidL]
                if ($null -ne $cL -and $cL.Content) { $lblList.Add([string]$cL.Content) }
            }
            $lblTxt = $lblList -join ', '
            $TxtAiStatusLine.Text = if ($lblTxt) { "Выключен · выбрано: $lblTxt" } else { 'Выключен' }
        }
        if ($null -ne $PnlAiPendingApply) { $PnlAiPendingApply.Visibility = 'Collapsed' }
    }
}

foreach ($sid in @($script:AiServiceCheckMap.Keys)) {
    $chkAiItem = $script:AiServiceCheckMap[$sid]
    if ($null -ne $chkAiItem) {
        $chkAiItem.Add_Click({ Sync-Z2AiSelectionUi })
    }
}

if ($null -ne $BtnAiSelAll) {
    $BtnAiSelAll.Add_Click({
        $safeKeys = @($script:AiServiceCheckMap.Keys | Where-Object { $_ -notin @('claude', 'antigravity') })
        $curSafeChecked = @($safeKeys | Where-Object { $c = $script:AiServiceCheckMap[$_]; $null -ne $c -and [bool]$c.IsChecked })
        $targetState = ($curSafeChecked.Count -lt $safeKeys.Count)
        foreach ($sid in $safeKeys) {
            $chk = $script:AiServiceCheckMap[$sid]
            if ($null -ne $chk) { $chk.IsChecked = $targetState }
        }
        Sync-Z2AiSelectionUi
    })
}

if ($null -ne $ChkAiVpnAutoPause) {
    $ChkAiVpnAutoPause.Add_Click({
        Stop-Z2VpnBgWatch
        $flagP = Join-Path $Root 'utils\ai_vpn_autopause.enabled'
        try {
            if ([bool]$ChkAiVpnAutoPause.IsChecked) {
                [System.IO.File]::WriteAllText($flagP, '', (New-Object System.Text.UTF8Encoding($false)))
                Show-Toast 'Автопауза «Обхода ИИ» при полном VPN включена.' $false
            } else {
                if (Test-Path -LiteralPath $flagP -PathType Leaf) {
                    Remove-Item -LiteralPath $flagP -Force -ErrorAction Stop
                }
                Show-Toast 'Автопауза «Обхода ИИ» при VPN выключена — правила NRPT останутся активными.' $false
            }
        } catch {
            $ChkAiVpnAutoPause.IsChecked = Test-Path -LiteralPath $flagP -PathType Leaf
            Show-Toast "Не удалось изменить автопаузу: $($_.Exception.Message)" $true
        }
    })
}

if ($null -ne $BtnAiApplyServices) {
    $BtnAiApplyServices.Add_Click({
        if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) { Set-Status 'Дождись завершения текущей задачи.' '#D9B066'; return }
        if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
        [void](Ensure-Z2ScriptLoaded 'ai_bypass_helper.ps1' $true)
        $selIdsA = @(Get-Z2GuiCheckedAiServices)
        $selStrA = ($selIdsA -join ',')
        $selModeA = if ($null -ne $CmbAiMode -and $CmbAiMode.SelectedIndex -ge 0 -and $CmbAiMode.SelectedIndex -lt $script:AiModeKeys.Count) { $script:AiModeKeys[$CmbAiMode.SelectedIndex] } else { 'auto' }
        $escMA = $selModeA.Replace("'", "''")
        $escSA = $selStrA.Replace("'", "''")
        if ($null -ne $PnlAiPendingApply) { $PnlAiPendingApply.Visibility = 'Collapsed' }
        Run-ConsoleTool 'utils\ai_bypass_helper.ps1' "-Action enable -Provider '$escMA' -Services '$escSA'" $false 'Обновление сервисов ИИ' $BtnAiApplyServices
    })
}

if ($null -ne $BtnAiToggle) {
    $BtnAiToggle.Add_Click({
        if ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited) { Set-Status 'Дождись завершения текущей задачи.' '#D9B066'; Refresh-Dashboard; return }
        if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
        $aiLoaded = Ensure-Z2ScriptLoaded 'ai_bypass_helper.ps1' $true
        [void](Ensure-Z2ScriptLoaded 'browser_helper.ps1' $true)
        $aiP = Join-Path $Root 'utils\ai_bypass_helper.ps1'
        $bhP = Join-Path $Root 'utils\browser_helper.ps1'
        if (-not $aiLoaded -or -not (Test-Path -LiteralPath $aiP) -or -not (Get-Command Get-Z2AiBypassState -ErrorAction SilentlyContinue)) {
            Set-Z2AiTogglesVisual ([bool]($script:AiBypassActiveNow -or $script:AiPausedByVpn))
            Show-Toast 'Не найден модуль utils\ai_bypass_helper.ps1 — переустанови сборку.' $true
            return
        }
        Stop-Z2VpnBgWatch
        $st = Get-Z2AiBypassState $Root
        if ($st.Active -or $script:AiPausedByVpn) {
            $script:AiPausedByVpn     = $false
            $script:AiPausedByVpnInfo = $null
            $script:AiVpnOverride     = $false
            if (Get-Command Clear-Z2AiPausedVpnSnapshot -ErrorAction SilentlyContinue) { Clear-Z2AiPausedVpnSnapshot $Root }
            Set-Status 'Отключение обхода ИИ...' '#D9B066'
            Invoke-Z2BgUiWork {
                param($RootDir)
                try {
                    . (Join-Path $RootDir 'utils\ai_bypass_helper.ps1') -Root $RootDir
                    [void](Disable-Z2AiBypass $RootDir)
                    return (-not (Get-Z2AiBypassState $RootDir).Active)
                } catch { return $false }
            } @{ RootDir = $Root } {
                param($res, $err)
                Refresh-Dashboard
                $ok = ($res -is [System.Collections.IList] -and $res.Count -gt 0 -and [bool]$res[0]) -or ($res -eq $true)
                if ($ok) { Show-Toast 'Обход ИИ выключен, правила NRPT удалены.' $false }
                else { Show-Toast 'Не удалось отключить обход ИИ.' $true }
            } 20
        } else {
            $selIds = @(Get-Z2GuiCheckedAiServices)
            if ($selIds.Count -eq 0 -and -not $win.IsVisible -and $null -ne $st -and @($st.Services).Count -gt 0) {
                $selIds = [string[]]@($st.Services)
                foreach ($sidSync in @($script:AiServiceCheckMap.Keys)) {
                    $chkSync = $script:AiServiceCheckMap[$sidSync]
                    if ($null -ne $chkSync) { $chkSync.IsChecked = ($selIds -contains $sidSync) }
                }
            }
            $selStr = ($selIds -join ',')
            $hasCustomAi = $false
            if (Get-Command Get-Z2AiCustomDomains -ErrorAction SilentlyContinue) {
                $hasCustomAi = (@(Get-Z2AiCustomDomains $Root).Count -gt 0)
            }
            if ($selIds.Count -eq 0 -and -not $hasCustomAi) {
                if ($null -ne $BtnAiToggle) { $BtnAiToggle.IsChecked = $false }
                Switch-Nav 'ai'
                if (-not $win.IsVisible) { Restore-Z2WindowFromTray }
                Show-Toast 'Отметь нужные ИИ-сервисы и включи переключатель снова.' $true
                return
            }
            if (Get-Command Get-Z2ActiveVpnInfo -ErrorAction SilentlyContinue) {
                $vpnBeforeEn = Get-Z2ActiveVpnInfo
                if ($vpnBeforeEn.IsFullTunnel) {
                    $vpnMsg = "Сейчас активен полный VPN/прокси: $($vpnBeforeEn.Label).`r`nОдновременная работа «Обхода ИИ» (SmartDNS) и полного VPN создаёт двойной прокси и сильные тормоза (особенно в Gemini и ChatGPT).`r`n`r`nВсё равно включить «Обход ИИ» принудительно?"
                    [void](Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)
                    $dlgOwner = if ($win.IsVisible) { $win } else { $null }
                    $vpnAns = Show-Z2MessageDialog -Owner $dlgOwner -Title 'Конфликт: активен полный VPN' -Message $vpnMsg -Kind 'Warning' -Buttons 'YesNo' -AccentHex $AccentHex
                    if ($vpnAns -ne 'Yes') {
                        if ($null -ne $BtnAiToggle) { $BtnAiToggle.IsChecked = $false }
                        return
                    }
                    $script:AiVpnOverride = $true
                } else {
                    $script:AiVpnOverride = $false
                }
            }
            $script:AiPausedByVpn     = $false
            $script:AiPausedByVpnInfo = $null
            if (Get-Command Clear-Z2AiPausedVpnSnapshot -ErrorAction SilentlyContinue) { Clear-Z2AiPausedVpnSnapshot $Root }
            try {
                $cfgNow = Get-Z2AiBypassConf $Root
                $cfgNow.Services = $selStr
                Save-Z2AiBypassConf $Root $cfgNow
            } catch {}
            $dohConflict = $false
            if (Test-Path -LiteralPath $bhP) {
                $dohConflict = (@(Get-Z2BrowserStates | Where-Object { $_.DohOn }).Count -gt 0)
            }
            if ($dohConflict) {
                [void](Disable-BrowserFix $true @() $Root $false $true)
                $stillDoh = (@(Get-Z2BrowserStates | Where-Object { $_.DohOn }).Count -gt 0)
                if (-not $stillDoh -and $script:Z2LastBrowserOpOk) {
                    Show-Toast 'Устаревший DoH Zapret2 в браузерах отключён — перезапусти браузер.' $false
                } else {
                    Show-Toast 'В браузере включён сторонний DoH — отключи Безопасный DNS (DoH) в настройках браузера для работы «Обхода ИИ».' $true
                }
            }
            $selMode = 'auto'
            if ($null -ne $CmbAiMode -and $CmbAiMode.SelectedIndex -ge 0 -and $CmbAiMode.SelectedIndex -lt $script:AiModeKeys.Count) {
                $selMode = $script:AiModeKeys[$CmbAiMode.SelectedIndex]
            }
            $escM = $selMode.Replace("'", "''")
            $escS = $selStr.Replace("'", "''")
            Run-ConsoleTool 'utils\ai_bypass_helper.ps1' "-Action enable -Provider '$escM' -Services '$escS'" $false 'Включение обхода ИИ' $BtnAiToggle
        }
    })
}

if ($null -ne $BtnAiProbe) {
    $BtnAiProbe.Add_Click({
        if ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited) { Set-Status 'Дождись завершения текущей задачи.' '#D9B066'; return }
        Run-ConsoleTool 'utils\ai_bypass_helper.ps1' '-Action probe' $false 'Проверка обхода ИИ' $BtnAiProbe
    })
}

if ($null -ne $CmbAiMode) {
    $CmbAiMode.Add_SelectionChanged({
        if ($script:SuppressAiModeEvent) { return }
        if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) { Set-Status 'Дождись завершения текущей задачи.' '#D9B066'; Refresh-Dashboard; return }
        if (-not (Ensure-Z2ScriptLoaded 'ai_bypass_helper.ps1' $true) -or -not (Get-Command Get-Z2AiBypassState -ErrorAction SilentlyContinue)) {
            Set-Status 'Модуль обхода ИИ не загружен.' '#D97777'
            Refresh-Dashboard
            return
        }
        $aiP = Join-Path $Root 'utils\ai_bypass_helper.ps1'
        if (-not (Test-Path -LiteralPath $aiP)) { Refresh-Dashboard; return }
        $st = Get-Z2AiBypassState $Root
        if ($st.Active -and -not (Test-Z2GuiAdmin -RefreshUi)) { Refresh-Dashboard; return }
        Stop-Z2VpnBgWatch
        $selMode = if ($CmbAiMode.SelectedIndex -ge 0 -and $CmbAiMode.SelectedIndex -lt $script:AiModeKeys.Count) { $script:AiModeKeys[$CmbAiMode.SelectedIndex] } else { 'auto' }
        if ($st.Active) {
            $escM = $selMode.Replace("'", "''")
            Run-ConsoleTool 'utils\ai_bypass_helper.ps1' "-Action enable -Provider '$escM'" $false 'Переключение SmartDNS ИИ' $BtnAiToggle
        } else {
            try { $cfg = Get-Z2AiBypassConf $Root; $cfg.Mode = $selMode; Save-Z2AiBypassConf $Root $cfg } catch {}
        }
    })
}
function Open-KotekLists([string]$Tab) {
    if ($script:BgOpBusy -or ($script:WatchedProc -and -not $script:WatchedProc.HasExited)) {
        Show-Toast 'Дождись завершения текущей задачи.' $true
        return
    }
    [void](Ensure-Z2ScriptLoaded 'gui_lists_dialog.ps1' $false)
    if (-not (Show-Z2ListsDialog $Root $win $Tab $AccentHex)) { return }
    Invoke-Z2BgUiWork {
        param($RootDir)
        try {
            & (Join-Path $RootDir 'utils\sync_lists.ps1') -Root $RootDir
            $svc = Get-Service -Name zapret -ErrorAction SilentlyContinue
            if ($null -eq $svc) { return 'Списки сохранены.' }
            try {
                if ($svc.Status -ne 'Running') { return 'Списки сохранены.' }
                Restart-Service -InputObject $svc -Force -ErrorAction Stop
                $svc.WaitForStatus('Running', [TimeSpan]::FromSeconds(10))
                return 'Списки сохранены, служба перезапущена.'
            } finally { $svc.Dispose() }
        } catch { throw "Списки сохранены, но не применены: $($_.Exception.Message)" }
    } @{ RootDir = $Root } {
        param($res, $err)
        Refresh-Dashboard
        if ($err -or -not $res) { Show-Toast "Ошибка применения списков. $err" $true }
        else { Show-Toast ([string]@($res)[-1]) $false }
    } 30
}
$BtnEditGenUser.Add_Click({ Open-KotekLists 'general' })
$BtnEditExUser.Add_Click({ Open-KotekLists 'exclude' })
$ChkAutoUpdate.Add_Click({
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { Sync-AutoDoneUpdBtn; return }
    $selIdx = [Math]::Max(0, [Math]::Min($CmbAutoUpdMode.SelectedIndex, $script:AutoUpdKeys.Count - 1)); $selM = $script:AutoUpdKeys[$selIdx]
    Set-Z2AutoUpdateAsync ([bool]$ChkAutoUpdate.IsChecked) $selM $false
})
$CmbAutoUpdMode.Add_SelectionChanged({
    if ($script:SuppressAutoUpdEvent -or -not $ChkAutoUpdate.IsChecked) { return }
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
    $selIdx = [Math]::Max(0, [Math]::Min($CmbAutoUpdMode.SelectedIndex, $script:AutoUpdKeys.Count - 1)); $selM = $script:AutoUpdKeys[$selIdx]
    Set-Z2AutoUpdateAsync $true $selM $true
})


# Fast initial dashboard paint (~15 ms); heavy sync & list/helper loading runs in deferred startup phase
Refresh-DashboardFast
# Unified ContentRendered handler is registered below (merges AutoStart relocation + service migration)
$CmbIpsetMode.Add_SelectionChanged({
    if ($script:SuppressIpsetEvent) { return }
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
    if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) {
        Refresh-Dashboard
        return
    }
    $idx = $CmbIpsetMode.SelectedIndex
    if ($idx -lt 0 -or $idx -ge $script:IpsetModeKeys.Count) { return }
    $mode = $script:IpsetModeKeys[$idx]
    Set-Status "Переключение режима IPSet ($mode)..." '#D9B066'
    Invoke-Z2BgUiWork {
        param($RootDir, $ModeVal)
        try {
            . (Join-Path $RootDir 'utils\common.ps1')
            $okSet = [bool](Set-Z2IpsetMode $RootDir $ModeVal)
            $hasBak = (Test-Path -LiteralPath (Join-Path $RootDir 'lists\ipset-all.txt.backup'))
            return @{ Ok = $okSet; Mode = $ModeVal; HasBak = $hasBak }
        } catch {
            return @{ Ok = $false; Mode = $ModeVal; HasBak = $false }
        }
    } @{ RootDir = $Root; ModeVal = $mode } {
        param($res, $err)
        $r = if ($res -is [System.Collections.IList] -and $res.Count -gt 0) { $res[0] } else { $res }
        if ($null -eq $r -or -not $r.Ok) {
            $mFail = if ($null -ne $r) { $r.Mode } else { '' }
            if ($mFail -eq 'loaded' -and ($null -eq $r -or -not $r.HasBak)) {
                Show-Toast 'Нет резервной копии IPSet — нажми «Обновить» для загрузки списка.' $true
            } else {
                Show-Toast 'Не удалось переключить режим IPSet или перезапустить службу zapret.' $true
            }
            Refresh-Dashboard
            return
        }
        $script:CachedIpStamp = ''
        Refresh-Dashboard
        Set-Status "Режим IPSet переключён: $($r.Mode)" $AccentLightHex
        $modeText = @{ loaded = 'список IP'; none = 'только домены'; any = 'весь трафик' }[[string]$r.Mode]
            Show-Toast "Режим IPSet: $modeText" $false
    } 25
})

$script:ForceExitGui = $false
$script:TrayIcon = $null
$script:TrayPopupWin = $null
$script:TrayPopupItems = $null
$script:TrayPopupOpenedTick = 0
$script:TrayPopupClosedTick = ($script:UiClock.ElapsedMilliseconds - 1000)
$script:TrayPopupCacheDpi = 0.0
$script:TrayPopupUncloaked = $false
$script:TrayPopupAnimTimer = $null
$script:TrayPopupDeactCheckTimer = $null
$script:RestoreUncloakTimer = $null

function Dispose-Z2TrayIcon {
    if ($null -ne $script:TrayPopupAnimTimer) {
        try { $script:TrayPopupAnimTimer.Stop() } catch {}
        $script:TrayPopupAnimTimer = $null
    }
    if ($null -ne $script:TrayPopupDeactCheckTimer) {
        try { $script:TrayPopupDeactCheckTimer.Stop() } catch {}
        $script:TrayPopupDeactCheckTimer = $null
    }
    $script:TrayPopupUncloaked = $false
    if ($null -ne $script:RestoreUncloakTimer) {
        try { $script:RestoreUncloakTimer.Stop() } catch {}
        $script:RestoreUncloakTimer = $null
    }
    if ($null -ne $script:TrayPopupWin) {
        try { $script:TrayPopupWin.Close() } catch {}
        $script:TrayPopupWin = $null
    }
    $script:TrayPopupItems = $null
    $script:TrayPopupCacheDpi = 0.0
    if ($null -ne $script:TrayIcon) {
        try {
            $script:TrayIcon.Visible = $false
            if ($null -ne $script:TrayIcon.Icon) {
                try { $script:TrayIcon.Icon.Dispose() } catch {}
            }
            $script:TrayIcon.Dispose()
        } catch {}
        $script:TrayIcon = $null
    }
}

function Hide-Z2TrayFlyout {
    if ($null -ne $script:TrayPopupAnimTimer) {
        try { $script:TrayPopupAnimTimer.Stop() } catch {}
        $script:TrayPopupAnimTimer = $null
    }
    if ($null -ne $script:TrayPopupDeactCheckTimer) {
        try { $script:TrayPopupDeactCheckTimer.Stop() } catch {}
        $script:TrayPopupDeactCheckTimer = $null
    }
    $script:TrayPopupUncloaked = $false
    if ($null -eq $script:TrayPopupWin) { return }
    $script:TrayPopupClosedTick = $script:UiClock.ElapsedMilliseconds
    try {
        $ph = (New-Object System.Windows.Interop.WindowInteropHelper($script:TrayPopupWin)).Handle
        if ($ph -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
            $cloakOn = 1
            [void][WinDwmHelper]::DwmSetWindowAttribute($ph, 13, [ref]$cloakOn, 4)
        }
    } catch {}
    if ($null -ne $script:TrayPopupItems) {
        $rb = $script:TrayPopupItems.RootBorder
        $ts = $script:TrayPopupItems.ScaleTransform
        $tt = $script:TrayPopupItems.TranslateTransform
        try {
            if ($null -ne $rb) {
                $rb.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
                $rb.Opacity = 0.0
            }
            if ($null -ne $ts) {
                $ts.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
                $ts.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
                $ts.ScaleX = 0.97
                $ts.ScaleY = 0.97
            }
            if ($null -ne $tt) {
                $tt.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null)
                $tt.Y = 10.0
            }
        } catch {}
    }
    try { $script:TrayPopupWin.Hide() } catch {}
}

$script:WindowStateBeforeTray = 'Normal'

function Restore-Z2WindowFromTray {
    try {
        $wasHidden = (-not $win.IsVisible)
        if ($wasHidden) {
            if ($null -ne $script:RestoreUncloakTimer) {
                try { $script:RestoreUncloakTimer.Stop() } catch {}
                $script:RestoreUncloakTimer = $null
            }
            Ensure-Z2DwmHelper
            $helper = New-Object System.Windows.Interop.WindowInteropHelper($win)
            $hwnd = $helper.Handle
            if ($hwnd -eq [IntPtr]::Zero) {
                $hwnd = $helper.EnsureHandle()
            }
            if ($hwnd -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
                Set-Z2WindowDarkBackground $hwnd $accPal.SurfaceBg
                $cloakOn = 1
                [void][WinDwmHelper]::DwmSetWindowAttribute($hwnd, 13, [ref]$cloakOn, 4)
            }
            $win.ShowInTaskbar = $true
            if ($win.WindowState -eq 'Minimized') {
                $win.WindowState = if ($script:WindowStateBeforeTray -eq 'Maximized') { 'Maximized' } else { 'Normal' }
            }
            $wasLoaded = $win.IsLoaded
            $win.Show()
            if ($wasLoaded) { Update-Z2WindowFit $win -Restore }
            Update-Z2ResponsiveLayout
            $win.UpdateLayout()
            [void]$win.Dispatcher.BeginInvoke(
                [System.Windows.Threading.DispatcherPriority]::Loaded,
                [Action]{
                    if (-not $win.IsVisible) { return }
                    if ($null -ne $script:RestoreUncloakTimer) {
                        try { $script:RestoreUncloakTimer.Stop() } catch {}
                    }
                    $ut = New-Object System.Windows.Threading.DispatcherTimer
                    $ut.Interval = [TimeSpan]::FromMilliseconds(55)
                    $ut.Add_Tick({
                        param($s, $e)
                        try { $s.Stop() } catch {}
                        $script:RestoreUncloakTimer = $null
                        try {
                            $hUncloak = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
                            if ($hUncloak -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
                                try { [void][WinDwmHelper]::DwmFlush() } catch {}
                                $cloakOff = 0
                                [void][WinDwmHelper]::DwmSetWindowAttribute($hUncloak, 13, [ref]$cloakOff, 4)
                                if ($win.IsVisible) {
                                    [void][WinDwmHelper]::SetForegroundWindow($hUncloak)
                                }
                            }
                        } catch {}
                        if ($win.IsVisible) {
                            try { [void]$win.Activate() } catch {}
                            try { $script:CatTimer.Start() } catch {}
                            if (Get-Command Update-Z2SnowState -ErrorAction SilentlyContinue) { Update-Z2SnowState }
                            [void]$win.Dispatcher.BeginInvoke(
                                [System.Windows.Threading.DispatcherPriority]::Background,
                                [Action]{
                                    Refresh-Dashboard
                                }
                            )
                        }
                    })
                    $script:RestoreUncloakTimer = $ut
                    $ut.Start()
                }
            )
        } else {
            $win.ShowInTaskbar = $true
            if ($win.WindowState -eq 'Minimized') { $win.WindowState = if ($script:WindowStateBeforeTray -eq 'Maximized') { 'Maximized' } else { 'Normal' } }
            if ($null -eq $script:RestoreUncloakTimer) {
                try {
                    $hVis = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
                    if ($hVis -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
                        $cloakOff = 0
                        [void][WinDwmHelper]::DwmSetWindowAttribute($hVis, 13, [ref]$cloakOff, 4)
                        [void][WinDwmHelper]::SetForegroundWindow($hVis)
                    }
                } catch {}
                try { [void]$win.Activate() } catch {}
                try { $script:CatTimer.Start() } catch {}
                if (Get-Command Update-Z2SnowState -ErrorAction SilentlyContinue) { Update-Z2SnowState }
                Refresh-Dashboard
            }
        }
    } catch {
        try {
            if ($null -ne $script:RestoreUncloakTimer) {
                try { $script:RestoreUncloakTimer.Stop() } catch {}
                $script:RestoreUncloakTimer = $null
            }
            $hErr = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
            if ($hErr -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
                $cloakOff = 0
                [void][WinDwmHelper]::DwmSetWindowAttribute($hErr, 13, [ref]$cloakOff, 4)
            }
            $win.ShowInTaskbar = $true
            $win.Show()
            [void]$win.Activate()
        } catch {}
    }
}

function Set-Z2TrayBadge($BadgeBd, $BadgeTxt, [bool]$IsOn) {
    if ($null -eq $BadgeBd -or $null -eq $BadgeTxt) { return }
    if ($IsOn) {
        $BadgeBd.Background  = $script:TrayBadgeOnBg
        $BadgeBd.BorderBrush = $script:TrayBadgeOnBorder
        $BadgeTxt.Foreground = $script:TrayBadgeOnFg
        $BadgeTxt.Text       = 'Вкл'
    } else {
        $BadgeBd.Background  = $script:TrayBadgeOffBg
        $BadgeBd.BorderBrush = $script:TrayBadgeOffBorder
        $BadgeTxt.Foreground = $script:TrayBadgeOffFg
        $BadgeTxt.Text       = 'Выкл'
    }
}

function Update-Z2TrayPopupState {
    if ($null -eq $script:TrayPopupItems) { return }
    $busy = ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited) -or $script:BgOpBusy
    $svcState = 'Missing'
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if ($null -ne $svc) {
        try { $svcState = [string]$svc.Status } finally { try { $svc.Dispose() } catch {} }
    }
    $dpiOn = ($svcState -eq 'Running')
    $stratLabel = if ($script:ActiveStratName) { $script:ActiveStratName -replace '\.bat$', '' } else { '' }
    if (-not $stratLabel) {
        $actF = Join-Path $Root 'utils\active_strategy.txt'
        if (Test-Path -LiteralPath $actF -PathType Leaf) {
            try { $stratLabel = ([string](Get-Content -LiteralPath $actF -TotalCount 1 -Encoding UTF8 -ErrorAction SilentlyContinue)).Trim() -replace '\.bat$', '' } catch {}
        }
    }
    if ($dpiOn) {
        $script:TrayPopupItems.SubText.Text = if ($stratLabel) { "v$Version · $stratLabel" } else { "v$Version · Работает" }
        $script:TrayPopupItems.BtnDpi.IsEnabled = (-not $busy) -and $BtnPause.IsEnabled
        $script:TrayPopupItems.BtnRestart.IsEnabled = (-not $busy)
    } elseif ($svcState -eq 'Stopped') {
        $isPausedNow = ($null -ne $BtnPause -and [string]$BtnPause.Content -eq 'Включить')
        $script:TrayPopupItems.SubText.Text = if ($isPausedNow) { "v$Version · На паузе" } else { "v$Version · Остановлена" }
        $script:TrayPopupItems.BtnDpi.IsEnabled = (-not $busy) -and $BtnPause.IsEnabled
        $script:TrayPopupItems.BtnRestart.IsEnabled = (-not $busy)
    } else {
        $script:TrayPopupItems.SubText.Text = "v$Version · Не настроена"
        $script:TrayPopupItems.BtnDpi.IsEnabled = $false
        $script:TrayPopupItems.BtnRestart.IsEnabled = $false
    }
    $installedBuild = Get-KotekReplacementBuild $Root $BuildLabel
    if ($installedBuild) { $script:TrayPopupItems.SubText.Text = "Установлена v$installedBuild · перезапусти окно" }
    Set-Z2TrayBadge $script:TrayPopupItems.DpiBadgeBd $script:TrayPopupItems.DpiBadgeTxt $dpiOn

    $tgRunning = $false
    $tgSvc = Get-Service -Name 'zapret-tgws' -ErrorAction SilentlyContinue
    if ($null -ne $tgSvc) {
        try { $tgRunning = ($tgSvc.Status -eq 'Running') } finally { try { $tgSvc.Dispose() } catch {} }
    }
    Set-Z2TrayBadge $script:TrayPopupItems.TgBadgeBd $script:TrayPopupItems.TgBadgeTxt $tgRunning
    $script:TrayPopupItems.BtnTg.IsEnabled = (-not $busy) -and ($null -ne $BtnTgToggle) -and $BtnTgToggle.IsEnabled

    $aiOn = $false
    [void](Ensure-Z2ScriptLoaded 'ai_bypass_helper.ps1' $true)
    if (Get-Command Get-Z2AiBypassState -ErrorAction SilentlyContinue) {
        try {
            $aiSt = Get-Z2AiBypassState $Root
            if ($null -ne $aiSt) { $aiOn = [bool]$aiSt.Active }
        } catch {}
    } else {
        $aiOn = ($null -ne $BtnAiToggle -and [bool]$BtnAiToggle.IsChecked)
    }
    Set-Z2TrayBadge $script:TrayPopupItems.AiBadgeBd $script:TrayPopupItems.AiBadgeTxt $aiOn
    $script:TrayPopupItems.BtnAi.IsEnabled = (-not $busy) -and ($null -ne $BtnAiToggle) -and $BtnAiToggle.IsEnabled
}

function Show-Z2TrayFlyout {
    if ($null -eq $script:TrayPopupWin -or $null -eq $script:TrayPopupItems) { return }
    $rb = $script:TrayPopupItems.RootBorder
    $ts = $script:TrayPopupItems.ScaleTransform
    $tt = $script:TrayPopupItems.TranslateTransform
    try {
        $nowTick = $script:UiClock.ElapsedMilliseconds
        if ($script:TrayPopupWin.IsVisible) {
            Hide-Z2TrayFlyout
            return
        }
        $sinceClosed = $nowTick - $script:TrayPopupClosedTick
        if ($sinceClosed -ge 0 -and $sinceClosed -lt 250) { return }

        if ($null -ne $script:TrayPopupAnimTimer) {
            try { $script:TrayPopupAnimTimer.Stop() } catch {}
            $script:TrayPopupAnimTimer = $null
        }
        if ($null -ne $script:TrayPopupDeactCheckTimer) {
            try { $script:TrayPopupDeactCheckTimer.Stop() } catch {}
            $script:TrayPopupDeactCheckTimer = $null
        }
        $script:TrayPopupUncloaked = $false

        Update-Z2TrayPopupState
        $mp = [System.Windows.Forms.Cursor]::Position
        $waPx = [System.Windows.Forms.Screen]::FromPoint($mp).WorkingArea

        # Cloak HWND BEFORE Show() so Win32 never flashes the stale WS_EX_LAYERED bitmap from the previous open
        Ensure-Z2DwmHelper
        $pHelper = New-Object System.Windows.Interop.WindowInteropHelper($script:TrayPopupWin)
        $phwnd = $pHelper.Handle
        if ($phwnd -eq [IntPtr]::Zero) {
            $phwnd = $pHelper.EnsureHandle()
        }
        if ($phwnd -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
            $cloakOn = 1
            [void][WinDwmHelper]::DwmSetWindowAttribute($phwnd, 13, [ref]$cloakOn, 4)
        }

        # Opacity=0.001 rounds to 0 alpha on screen while forcing WPF Render Thread to overwrite the stale bitmap & pre-warm BitmapCache
        if ($null -ne $rb) {
            $rb.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
            $rb.Opacity = 0.001
        }
        if ($null -ne $ts) {
            $ts.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
            $ts.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
            $ts.ScaleX = 0.97
            $ts.ScaleY = 0.97
        }
        if ($null -ne $tt) {
            $tt.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null)
            $tt.Y = 10.0
        }

        $dpiX = 1.0; $dpiY = 1.0
        $srcP = [System.Windows.PresentationSource]::FromVisual($script:TrayPopupWin)
        if ($null -eq $srcP -or $null -eq $srcP.CompositionTarget) {
            $srcP = [System.Windows.PresentationSource]::FromVisual($win)
        }
        if ($null -ne $srcP -and $null -ne $srcP.CompositionTarget) {
            $dpiX = $srcP.CompositionTarget.TransformToDevice.M11
            $dpiY = $srcP.CompositionTarget.TransformToDevice.M22
        }

        $script:TrayPopupOpenedTick = $script:UiClock.ElapsedMilliseconds
        # WorkingArea and Cursor.Position use physical pixels. Move the cloaked
        # window onto the target display before measuring at that display's DPI.
        $script:TrayPopupWin.Show()
        for ($pass = 0; $pass -lt 2; $pass++) {
            $script:TrayPopupWin.UpdateLayout()
            $srcP = [System.Windows.PresentationSource]::FromVisual($script:TrayPopupWin)
            if ($srcP -and $srcP.CompositionTarget) {
                $dpiX = $srcP.CompositionTarget.TransformToDevice.M11
                $dpiY = $srcP.CompositionTarget.TransformToDevice.M22
            }
            $pw = [Math]::Ceiling($script:TrayPopupWin.ActualWidth * $dpiX)
            $ph = [Math]::Ceiling($script:TrayPopupWin.ActualHeight * $dpiY)
            $placement = Get-Z2TrayPlacement $waPx $mp.X $pw $ph
            $left = $placement.Left
            $top = $placement.Top
            $placed = $false
            if ($phwnd -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
                # SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
                $placed = [WinDwmHelper]::SetWindowPos($phwnd, [IntPtr]::Zero, [int]$left, [int]$top, 0, 0, 0x15)
            }
            if (-not $placed) {
                $script:TrayPopupWin.Left = $left / $dpiX
                $script:TrayPopupWin.Top = $top / $dpiY
            }
        }

        # Cache card + DropShadowEffect at native physical DPI so GPU animates a single pre-warmed texture
        if ($null -ne $rb -and [Math]::Abs($script:TrayPopupCacheDpi - $dpiX) -gt 0.01) {
            try {
                $bcMode = New-Object System.Windows.Media.BitmapCache
                $bcMode.RenderAtScale = [Math]::Max(1.0, $dpiX)
                $bcMode.EnableClearType = $false
                $bcMode.SnapsToDevicePixels = $true
                $rb.CacheMode = $bcMode
                $script:TrayPopupCacheDpi = $dpiX
            } catch {}
        }

        if ($phwnd -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
            [void][WinDwmHelper]::SetForegroundWindow($phwnd)
        }
        [void]$script:TrayPopupWin.Activate()
        $script:TrayPopupOpenedTick = $script:UiClock.ElapsedMilliseconds

        # Wait ~25ms while cloaked so WPF Render Thread flushes the fresh transparent frame & pre-warms BitmapCache, then DwmFlush + uncloak + animate
        $at = New-Object System.Windows.Threading.DispatcherTimer
        $at.Interval = [TimeSpan]::FromMilliseconds(25)
        $at.Add_Tick({
            param($s, $e)
            try { $s.Stop() } catch {}
            $script:TrayPopupAnimTimer = $null
            if ($null -eq $script:TrayPopupWin -or -not $script:TrayPopupWin.IsVisible -or $null -eq $script:TrayPopupItems) { return }
            $rbA = $script:TrayPopupItems.RootBorder
            $tsA = $script:TrayPopupItems.ScaleTransform
            $ttA = $script:TrayPopupItems.TranslateTransform
            try {
                $phA = (New-Object System.Windows.Interop.WindowInteropHelper($script:TrayPopupWin)).Handle
                if ($phA -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
                    try { [void][WinDwmHelper]::DwmFlush() } catch {}
                    $cloakOff = 0
                    [void][WinDwmHelper]::DwmSetWindowAttribute($phA, 13, [ref]$cloakOff, 4)
                }
                if (-not $script:TrayPopupWin.IsActive) {
                    if ($phA -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
                        [void][WinDwmHelper]::SetForegroundWindow($phA)
                    }
                    try { [void]$script:TrayPopupWin.Activate() } catch {}
                }
                $script:TrayPopupUncloaked = $true
                if (-not $script:TrayPopupWin.IsActive) {
                    if ($null -ne $script:TrayPopupDeactCheckTimer) {
                        try { $script:TrayPopupDeactCheckTimer.Stop() } catch {}
                    }
                    $dtChk = New-Object System.Windows.Threading.DispatcherTimer
                    $dtChk.Interval = [TimeSpan]::FromMilliseconds(80)
                    $dtChk.Add_Tick({
                        param($ds, $de)
                        try { $ds.Stop() } catch {}
                        $script:TrayPopupDeactCheckTimer = $null
                        if ($null -ne $script:TrayPopupWin -and $script:TrayPopupWin.IsVisible -and -not $script:TrayPopupWin.IsActive) {
                            Hide-Z2TrayFlyout
                        }
                    })
                    $script:TrayPopupDeactCheckTimer = $dtChk
                    $dtChk.Start()
                }

                $ease = New-Object System.Windows.Media.Animation.CubicEase
                $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
                $ease.Freeze()
                $dur = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(160))
                $fbStop = [System.Windows.Media.Animation.FillBehavior]::Stop

                if ($null -ne $rbA) {
                    $rbA.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
                    $rbA.Opacity = 1.0
                    $aOp = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, 1.0, $dur)
                    $aOp.EasingFunction = $ease
                    $aOp.FillBehavior = $fbStop
                    $rbA.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $aOp)
                }
                if ($null -ne $tsA) {
                    $tsA.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
                    $tsA.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
                    $tsA.ScaleX = 1.0
                    $tsA.ScaleY = 1.0
                    $aSx = New-Object System.Windows.Media.Animation.DoubleAnimation(0.97, 1.0, $dur)
                    $aSx.EasingFunction = $ease
                    $aSx.FillBehavior = $fbStop
                    $aSy = New-Object System.Windows.Media.Animation.DoubleAnimation(0.97, 1.0, $dur)
                    $aSy.EasingFunction = $ease
                    $aSy.FillBehavior = $fbStop
                    $tsA.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $aSx)
                    $tsA.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $aSy)
                }
                if ($null -ne $ttA) {
                    $ttA.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null)
                    $ttA.Y = 0.0
                    $aTy = New-Object System.Windows.Media.Animation.DoubleAnimation(10.0, 0.0, $dur)
                    $aTy.EasingFunction = $ease
                    $aTy.FillBehavior = $fbStop
                    $ttA.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $aTy)
                }
            } catch {
                $script:TrayPopupUncloaked = $true
                try {
                    $phE = (New-Object System.Windows.Interop.WindowInteropHelper($script:TrayPopupWin)).Handle
                    if ($phE -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
                        $cloakOff = 0
                        [void][WinDwmHelper]::DwmSetWindowAttribute($phE, 13, [ref]$cloakOff, 4)
                    }
                    if ($null -ne $rbA) { $rbA.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null); $rbA.Opacity = 1.0 }
                    if ($null -ne $tsA) {
                        $tsA.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
                        $tsA.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
                        $tsA.ScaleX = 1.0; $tsA.ScaleY = 1.0
                    }
                    if ($null -ne $ttA) { $ttA.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null); $ttA.Y = 0.0 }
                } catch {}
            }
        })
        $script:TrayPopupAnimTimer = $at
        $at.Start()
    } catch {
        if ($null -ne $script:TrayPopupAnimTimer) {
            try { $script:TrayPopupAnimTimer.Stop() } catch {}
            $script:TrayPopupAnimTimer = $null
        }
        if ($null -ne $script:TrayPopupDeactCheckTimer) {
            try { $script:TrayPopupDeactCheckTimer.Stop() } catch {}
            $script:TrayPopupDeactCheckTimer = $null
        }
        $script:TrayPopupUncloaked = $true
        try {
            $phErr = (New-Object System.Windows.Interop.WindowInteropHelper($script:TrayPopupWin)).Handle
            if ($phErr -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
                $cloakOff = 0
                [void][WinDwmHelper]::DwmSetWindowAttribute($phErr, 13, [ref]$cloakOff, 4)
            }
            if ($null -ne $rb) { $rb.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null); $rb.Opacity = 1.0 }
            if ($null -ne $ts) {
                $ts.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
                $ts.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
                $ts.ScaleX = 1.0; $ts.ScaleY = 1.0
            }
            if ($null -ne $tt) { $tt.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null); $tt.Y = 0.0 }
        } catch {}
    }
}

function Ensure-Z2TrayIcon {
    if ($null -ne $script:TrayIcon) { return }
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    Ensure-Z2DwmHelper

    $script:TrayBadgeOnBg      = $script:BrushConv.ConvertFromString($accPal.AccentSoft)
    $script:TrayBadgeOnBorder  = $script:BrushConv.ConvertFromString($accPal.Border)
    $script:TrayBadgeOnFg      = $script:BrushConv.ConvertFromString($accPal.AccentText)
    $script:TrayBadgeOffBg     = $script:BrushConv.ConvertFromString($accPal.SurfaceHigh)
    $script:TrayBadgeOffBorder = $script:BrushConv.ConvertFromString($accPal.BorderSubtle)
    $script:TrayBadgeOffFg     = $script:BrushConv.ConvertFromString('#8A91A0')

    $ni = New-Object System.Windows.Forms.NotifyIcon
    $ni.Text = "Zapret2 Kotek v$BuildLabel"
    $icoF = Join-Path $Root 'utils\kotek.ico'
    if (Test-Path -LiteralPath $icoF) {
        try {
            $icoBytes = [System.IO.File]::ReadAllBytes($icoF)
            $msIco = New-Object System.IO.MemoryStream (,$icoBytes)
            try {
                $tmpIco = New-Object System.Drawing.Icon($msIco)
                try { $ni.Icon = [System.Drawing.Icon]$tmpIco.Clone() } finally { $tmpIco.Dispose() }
            } finally {
                $msIco.Dispose()
            }
        } catch {}
    }
    if ($null -eq $ni.Icon) { $ni.Icon = [System.Drawing.SystemIcons]::Shield }

    $trayFlyoutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ShowInTaskbar="False" Topmost="True" ResizeMode="NoResize"
        SizeToContent="WidthAndHeight" FontFamily="Segoe UI Variable, Segoe UI, Arial">
    <Window.Resources>
        <Style x:Key="TrayRowBtn" TargetType="Button">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="#E6EAF0"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="Padding" Value="8,5"/>
            <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="__TRAY_HIGH__"/>
                            </Trigger>
                        <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="__TRAY_HIGH__"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="__TRAY_PRESS__"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.45"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>
    <Border Margin="10,10,10,14" Width="228" Background="__TRAY_CARD__" BorderBrush="__TRAY_BORDER__" BorderThickness="1" CornerRadius="10" Padding="5" RenderTransformOrigin="0.5,1">
        <Border.RenderTransform>
            <TransformGroup>
                <ScaleTransform ScaleX="1" ScaleY="1"/>
                <TranslateTransform X="0" Y="0"/>
            </TransformGroup>
        </Border.RenderTransform>
        <Border.Effect>
            <DropShadowEffect BlurRadius="14" ShadowDepth="3" Direction="270" Opacity="0.55" Color="#000000"/>
        </Border.Effect>
        <StackPanel>
            <Button Style="{StaticResource TrayRowBtn}" Padding="8,5">
                <StackPanel>
                    <TextBlock Text="Открыть Zapret2 Kotek" FontSize="13" FontWeight="SemiBold" Foreground="#F1F3F5"/>
                    <TextBlock Text="__TRAY_VER__ · Проверка..." FontSize="12" Foreground="#8A91A0" Margin="0,1,0,0" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
            </Button>
            <Border Height="1" Background="__TRAY_BORDER__" Margin="6,3"/>
            <Button Style="{StaticResource TrayRowBtn}">
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock Grid.Column="0" Text="Обход DPI (Zapret)" VerticalAlignment="Center"/>
                    <Border Grid.Column="1" CornerRadius="5" BorderThickness="1" Padding="6,1" Background="__TRAY_HIGH__" BorderBrush="__TRAY_BORDER__" VerticalAlignment="Center">
                        <TextBlock Text="Выкл" FontSize="12" FontWeight="SemiBold" Foreground="#8A91A0"/>
                    </Border>
                </Grid>
            </Button>
            <Button Style="{StaticResource TrayRowBtn}">
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock Grid.Column="0" Text="Telegram WS Proxy" VerticalAlignment="Center"/>
                    <Border Grid.Column="1" CornerRadius="5" BorderThickness="1" Padding="6,1" Background="__TRAY_HIGH__" BorderBrush="__TRAY_BORDER__" VerticalAlignment="Center">
                        <TextBlock Text="Выкл" FontSize="12" FontWeight="SemiBold" Foreground="#8A91A0"/>
                    </Border>
                </Grid>
            </Button>
            <Button Style="{StaticResource TrayRowBtn}">
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock Grid.Column="0" Text="Обход ИИ (SmartDNS)" VerticalAlignment="Center"/>
                    <Border Grid.Column="1" CornerRadius="5" BorderThickness="1" Padding="6,1" Background="__TRAY_HIGH__" BorderBrush="__TRAY_BORDER__" VerticalAlignment="Center">
                        <TextBlock Text="Выкл" FontSize="12" FontWeight="SemiBold" Foreground="#8A91A0"/>
                    </Border>
                </Grid>
            </Button>
            <Border Height="1" Background="__TRAY_BORDER__" Margin="6,3"/>
            <Button Style="{StaticResource TrayRowBtn}" Content="Перезапустить службу"/>
            <Button Style="{StaticResource TrayRowBtn}" Content="Выход" Foreground="#FCA5A5"/>
        </StackPanel>
    </Border>
</Window>
'@
    $trayFlyoutXaml = $trayFlyoutXaml.Replace('__TRAY_CARD__', $accPal.SurfaceCard).Replace('__TRAY_HIGH__', $accPal.SurfaceHigh).Replace('__TRAY_PRESS__', $accPal.SurfaceHover).Replace('__TRAY_BORDER__', $accPal.BorderSubtle).Replace('__TRAY_VER__', "v$Version")
    $pwWin = [Windows.Markup.XamlReader]::Parse($trayFlyoutXaml)
    $rootBd = $pwWin.Content
    $trayTg = $rootBd.RenderTransform
    $trayScale = $trayTg.Children[0]
    $trayTrans = $trayTg.Children[1]
    $sp = $rootBd.Child

    $btnOpen    = $sp.Children[0]
    $pwWin.Add_Activated({ param($sender,$eventArgs) [void]$sender.Content.Child.Children[0].Focus() })
    $subText    = $btnOpen.Content.Children[1]
    $btnDpi     = $sp.Children[2]
    $dpiBadgeBd = $btnDpi.Content.Children[1]
    $btnTg      = $sp.Children[3]
    $tgBadgeBd  = $btnTg.Content.Children[1]
    $btnAi      = $sp.Children[4]
    $aiBadgeBd  = $btnAi.Content.Children[1]
    $btnRestart = $sp.Children[6]
    $btnExit    = $sp.Children[7]

    $pwWin.Add_Deactivated({
        if ($null -ne $script:TrayPopupWin -and $script:TrayPopupWin.IsVisible) {
            if (-not $script:TrayPopupUncloaked) { return }
            $elapsedOpen = [Math]::Abs($script:UiClock.ElapsedMilliseconds - $script:TrayPopupOpenedTick)
            if ($elapsedOpen -ge 60) {
                Hide-Z2TrayFlyout
            } else {
                if ($null -ne $script:TrayPopupDeactCheckTimer) {
                    try { $script:TrayPopupDeactCheckTimer.Stop() } catch {}
                }
                $dtEarly = New-Object System.Windows.Threading.DispatcherTimer
                $dtEarly.Interval = [TimeSpan]::FromMilliseconds(60)
                $dtEarly.Add_Tick({
                    param($ds, $de)
                    try { $ds.Stop() } catch {}
                    $script:TrayPopupDeactCheckTimer = $null
                    if ($null -ne $script:TrayPopupWin -and $script:TrayPopupWin.IsVisible -and -not $script:TrayPopupWin.IsActive) {
                        Hide-Z2TrayFlyout
                    }
                })
                $script:TrayPopupDeactCheckTimer = $dtEarly
                $dtEarly.Start()
            }
        }
    })
    $pwWin.Add_PreviewKeyDown({
        param($s, $e)
        if ($e.Key -eq [System.Windows.Input.Key]::Escape) {
            $e.Handled = $true
            Hide-Z2TrayFlyout
        }
    })

    $btnOpen.Add_Click({
        Hide-Z2TrayFlyout
        Restore-Z2WindowFromTray
    })
    $btnDpi.Add_Click({
        Hide-Z2TrayFlyout
        if ($BtnPause.IsEnabled -and ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited) -and -not $script:BgOpBusy) {
            $BtnPause.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        }
    })
    $btnTg.Add_Click({
        Hide-Z2TrayFlyout
        if ($null -ne $BtnTgToggle -and $BtnTgToggle.IsEnabled -and ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited) -and -not $script:BgOpBusy) {
            $BtnTgToggle.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        }
    })
    $btnAi.Add_Click({
        Hide-Z2TrayFlyout
        if ($null -ne $BtnAiToggle -and $BtnAiToggle.IsEnabled -and ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited) -and -not $script:BgOpBusy) {
            $BtnAiToggle.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        }
    })
    $btnRestart.Add_Click({
        Hide-Z2TrayFlyout
        if (($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited) -or $script:BgOpBusy) { return }
        if (-not (Test-Z2IsAdmin)) {
            Restore-Z2WindowFromTray
            Show-Toast 'Для перезапуска службы нужны права администратора.' $true
            return
        }
        Set-Status 'Перезапуск службы zapret...' '#D9B066'
        Invoke-Z2BgUiWork {
            try {
                Restart-Service -Name 'zapret' -Force -ErrorAction Stop
                $s = Get-Service -Name 'zapret' -ErrorAction Stop
            try {
                $s.WaitForStatus('Running', [TimeSpan]::FromSeconds(10))
                $ok = $true
            } finally { $s.Dispose() }
            return @{ Ok = $ok; Err = '' }
            } catch {
                return @{ Ok = $false; Err = $_.Exception.Message }
            }
        } @{} {
            param($res, $err)
            $r = if ($res -is [System.Collections.IList] -and $res.Count -gt 0) { $res[0] } else { $res }
            Refresh-Dashboard
            if ($r -and $r.Ok) {
                Set-Status 'Служба zapret перезапущена.' $AccentLightHex
                if ($win.IsVisible) { Show-Toast 'Служба zapret перезапущена' $false }
            } else {
                $eMsg = if ($r -and $r.Err) { $r.Err } elseif ($err) { $err } else { 'служба не запустилась' }
                Restore-Z2WindowFromTray
                Show-Toast "Не удалось перезапустить службу: $eMsg" $true
            }
        } 20
    })
    $btnExit.Add_Click({
        $hasSelfUpd = (($script:ActiveTaskKind -eq 'selfupdate' -or (Test-Path -LiteralPath (Join-Path $Root '.update_in_progress'))) -and $script:WatchedProc -and -not $script:WatchedProc.HasExited)
        if ($hasSelfUpd) {
            Restore-Z2WindowFromTray
            Show-Toast 'Дождись завершения обновления.' $true
            return
        }
        Hide-Z2TrayFlyout
        $hasTask = ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited))
        if ($hasTask) {
            Restore-Z2WindowFromTray
            $script:ExitRequestedFromTray = $true
            try { $win.Close() } catch {}
            return
        }
        $script:ExitRequestedFromTray = $true
        try {
            $win.Close()
        } catch {
            Stop-Z2StartupBgWork
            Stop-Z2BgUiWork
            Dispose-Z2TrayIcon
            try { if ($null -ne $script:WpfApp) { $script:WpfApp.Shutdown() } } catch {}
        }
    })

    $script:TrayPopupWin = $pwWin
    $script:TrayPopupItems = @{
        RootBorder         = $rootBd
        ScaleTransform     = $trayScale
        TranslateTransform = $trayTrans
        SubText            = $subText
        BtnDpi             = $btnDpi
        DpiBadgeBd         = $dpiBadgeBd
        DpiBadgeTxt        = $dpiBadgeBd.Child
        BtnTg              = $btnTg
        TgBadgeBd          = $tgBadgeBd
        TgBadgeTxt         = $tgBadgeBd.Child
        BtnAi              = $btnAi
        AiBadgeBd          = $aiBadgeBd
        AiBadgeTxt         = $aiBadgeBd.Child
        BtnRestart         = $btnRestart
        BtnExit            = $btnExit
    }

    $ni.Add_MouseUp({
        param($s, $e)
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            if ($null -ne $script:TrayPopupWin -and $script:TrayPopupWin.IsVisible) {
                Hide-Z2TrayFlyout
            }
            Restore-Z2WindowFromTray
        } elseif ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right) {
            if ($null -ne $script:TrayPopupWin -and $script:TrayPopupWin.IsVisible) {
                Hide-Z2TrayFlyout
                return
            }
            $sinceClosed = $script:UiClock.ElapsedMilliseconds - $script:TrayPopupClosedTick
            if ($sinceClosed -ge 0 -and $sinceClosed -lt 250) { return }
            [void]$win.Dispatcher.BeginInvoke(
                [System.Windows.Threading.DispatcherPriority]::Normal,
                [Action]{ Show-Z2TrayFlyout }
            )
        }
    })
    $ni.Visible = $true
    $script:TrayIcon = $ni
}

$ChkTrayMode.Add_Click({
    if (-not (Test-Z2GuiAdmin -RefreshUi)) { return }
    $fTray = Join-Path $Root 'utils\tray_mode.enabled'
    $fMin  = Join-Path $Root 'utils\tray_start_minimized.enabled'
    try {
        if ($ChkTrayMode.IsChecked) {
            $taskOk = [bool](Register-Z2TrayStartupTask $Root)
            if (-not $taskOk) {
                Show-Toast 'Не удалось зарегистрировать задачу автозапуска в трее (проверь права администратора).' $true
                Refresh-Dashboard
                return
            }
            [System.IO.File]::WriteAllText($fTray, "1`r`n", (New-Object System.Text.UTF8Encoding($false)))
            Ensure-Z2TrayIcon
            Show-Toast 'Иконка в трее включена и добавлена в автозапуск Windows (без окна UAC)' $false
        } else {
            $unregOk = [bool](Unregister-Z2TrayStartupTask)
            if (-not $unregOk) {
                Show-Toast 'Не удалось удалить задачу автозапуска из Планировщика (проверь права администратора).' $true
                Refresh-Dashboard
                return
            }
            if (Test-Path -LiteralPath $fTray) { Remove-Item -LiteralPath $fTray -Force -ErrorAction Stop }
            if (Test-Path -LiteralPath $fMin)  { Remove-Item -LiteralPath $fMin  -Force -ErrorAction Stop }
            if ($null -ne $ChkTrayStartMin) { $ChkTrayStartMin.IsChecked = $false }
            Dispose-Z2TrayIcon
            Show-Toast 'Иконка в трее отключена и убрана из автозапуска' $false
        }
    } catch {
        Show-Toast "Не удалось изменить настройку трея: $($_.Exception.Message)" $true
        Refresh-Dashboard
    }
})

if ($null -ne $ChkTrayStartMin) {
    $ChkTrayStartMin.Add_Click({
        $fMin = Join-Path $Root 'utils\tray_start_minimized.enabled'
        try {
            if ($ChkTrayStartMin.IsChecked) {
                [System.IO.File]::WriteAllText($fMin, "1`r`n", (New-Object System.Text.UTF8Encoding($false)))
                Show-Toast 'Котек будет запускаться сразу свёрнутым в трей' $false
            } else {
                if (Test-Path -LiteralPath $fMin) { Remove-Item -LiteralPath $fMin -Force -ErrorAction SilentlyContinue }
                Show-Toast 'Окно Котека будет открываться обычно при запуске' $false
            }
        } catch {
            Show-Toast "Не удалось сохранить настройку запуска в трее: $($_.Exception.Message)" $true
            Refresh-Dashboard
        }
    })
}

if ($null -ne $ChkTelemetry) {
    $ChkTelemetry.Add_Click({
        $fTel    = Join-Path $Root 'utils\telemetry.enabled'
        $fPrompt = Join-Path $Root 'utils\telemetry.prompted'
        $u8nb    = New-Object System.Text.UTF8Encoding($false)
        try {
            if ($ChkTelemetry.IsChecked) {
                [System.IO.File]::WriteAllText($fTel, "1`r`n", $u8nb)
                [System.IO.File]::WriteAllText($fPrompt, "2`r`n", $u8nb)
                Invoke-KotekThankYou
                Show-Toast 'Спасибо ♡ Анонимные отчёты включены!' $false
            } else {
                [IO.File]::Delete($fTel)
                if (Test-Path -LiteralPath $fTel -ErrorAction Stop) { throw 'Флаг отправки остался на диске.' }
                [System.IO.File]::WriteAllText($fPrompt, "2`r`n", $u8nb)
                Show-Toast 'Анонимные отчёты выключены.' $false
            }
        } catch {
            Show-Toast "Не удалось изменить настройку отчётов: $($_.Exception.Message)" $true
            Refresh-Dashboard
        }
    })
}

if ($null -ne $BtnTelemetryPreview) {
    $BtnTelemetryPreview.Add_Click({
        [void](Ensure-Z2ScriptLoaded 'telemetry_helper.ps1' $false)
        [void](Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)
        $sample = if (Get-Command Get-Z2TelemetryPreview -ErrorAction SilentlyContinue) { Get-Z2TelemetryPreview $Root } else { '{}' }
        [void](Show-Z2MessageDialog -Owner $win -Title 'Что отправляется в анонимном отчёте' -Message "Никаких личных данных, путей C:\Users, IP или списков сайтов. Пример JSON:`n`n$sample" -Kind 'Info' -Buttons 'OK' -AccentHex $AccentHex)
    })
}

$win.Add_Closing({
    param($s, $e)
    if ($script:StoppingTask) { $e.Cancel = $true; Show-Toast 'Завершается остановка задачи.' $true; return }
    $hasWatched = ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)
    if ($hasWatched -and ($script:ActiveTaskKind -eq 'selfupdate' -or (Test-Path -LiteralPath (Join-Path $Root '.update_in_progress')))) {
        $e.Cancel = $true
        Show-Toast 'Дождись завершения обновления.' $true
        return
    }
    $hasActiveTask = $hasWatched -or $script:BgOpBusy
    if (-not $script:ForceExitGui -and -not $script:ExitRequestedFromTray -and $ChkTrayMode.IsChecked) {
        $e.Cancel = $true
        Ensure-Z2TrayIcon
        if ($null -ne $script:RestoreUncloakTimer) {
            try { $script:RestoreUncloakTimer.Stop() } catch {}
            $script:RestoreUncloakTimer = $null
        }
        if (-not $hasActiveTask) { $script:CatTimer.Stop() }
        if ($null -ne $script:SnowTimer) { try { $script:SnowTimer.Stop() } catch {} }
        $script:WindowStateBeforeTray = if ($win.WindowState -eq 'Maximized') { 'Maximized' } else { 'Normal' }
        $win.Hide()
        $win.ShowInTaskbar = $false
        return
    }
    if (-not $script:ForceExitGui -and $hasActiveTask) {
        $taskDisp = if ($hasWatched -and $script:ActiveTaskLabel) { $script:ActiveTaskLabel } else { 'фоновая операция' }
        $qClose = "Сейчас выполняется задача «$taskDisp».`r`nПрервать её и закрыть окно?"
        [void](Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)
        $ansClose = Show-Z2MessageDialog -Owner $win -Title 'Активная задача' -Message $qClose -Kind 'Warning' -Buttons 'YesNo' -AccentHex $AccentHex
        if ($ansClose -ne 'Yes') {
            $script:ExitRequestedFromTray = $false
            $e.Cancel = $true
            return
        }
    }
    try { $script:CatTimer.Stop() } catch {}
    if ($null -ne $script:SnowTimer) { try { $script:SnowTimer.Stop() } catch {} }
    $script:PendingBgUiWork = $null
    Stop-Z2PendingSettingsApply
    Stop-Z2StartupBgWork
    Stop-Z2VpnBgWatch
    Stop-Z2AgBgProc
    if ($null -ne $script:WatchedProc) {
        $wasWatchedAlive = $false
        try { $wasWatchedAlive = (-not $script:WatchedProc.HasExited) } catch {}
        Stop-Z2ActiveTask $script:WatchedProc
        try { $script:WatchedProc.Dispose() } catch {}
        $script:WatchedProc = $null
        if ($wasWatchedAlive -and $script:ZapretWasRunningBeforeTask) {
            try { Start-Service -Name 'zapret' -ErrorAction SilentlyContinue } catch {}
        }
        $script:ZapretWasRunningBeforeTask = $false
    }
    Stop-Z2BgUiWork
    Close-Z2RunspacePool
    Dispose-Z2TrayIcon
    try { $script:WpfApp.Shutdown() } catch {}
})

$script:WpfApp = [System.Windows.Application]::Current
if ($null -eq $script:WpfApp) { $script:WpfApp = New-Object System.Windows.Application }
$script:WpfApp.ShutdownMode = [System.Windows.ShutdownMode]::OnExplicitShutdown

$script:WpfApp.Add_DispatcherUnhandledException({
    param($sender, $ev)
    try {
        $crashPath = Join-Path $env:TEMP 'z2_gui_crash.log'
        [System.IO.File]::AppendAllText($crashPath, "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $($ev.Exception.ToString())`r`n`r`n", [System.Text.Encoding]::UTF8)
        if ((Get-Command Send-Z2TelemetryEvent -ErrorAction SilentlyContinue) -and (Test-Z2TelemetryEnabled $Root)) {
            try {
                $crSnap = if (Get-Command Get-Z2TelemetrySnapshot -ErrorAction SilentlyContinue) { Get-Z2TelemetrySnapshot $Root } else { '' }
                $stTrace = if ($ev.Exception.StackTrace) { (($ev.Exception.StackTrace -split "`r?`n") | Select-Object -First 8) -join "`n" } else { '' }
                $crDet = "$($ev.Exception.Message)`n$stTrace`n$crSnap"
                Send-Z2TelemetryEventAsync -Event 'crash' -Strategy $script:ActiveStratName -Code $ev.Exception.GetType().Name -Detail $crDet
            } catch {}
        }
        [void](Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)
        [void](Show-Z2MessageDialog -Owner $win -Title 'Zapret2 Kotek — Ошибка интерфейса' -Message "Произошла непредвиденная ошибка:`n`n$($ev.Exception.Message)`n`nПодробности записаны в $crashPath" -Kind 'Error' -Buttons 'OK' -AccentHex $AccentHex)
    } catch {}
    $ev.Handled = $true
})

# Unified ContentRendered handler: sequential relocation (AutoStart) + foreign/Kotek service migration (ID 3.1, 3.8, 6.2)
$win.Add_ContentRendered({
    $previousStrategy = [string](Get-ItemProperty -LiteralPath 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -ErrorAction SilentlyContinue).'zapret-discord-youtube'
    if ($AutoStart -and [string]::IsNullOrWhiteSpace($previousStrategy)) {
        $needsMove = (-not $script:IsDevWorkspace) -and ($Root -notmatch '^(?i)C:\\Zapret2\\?$') -and (
            ($Root -match '(?i)\\(OneDrive(?: - [^\\]+)?|Temp)\\') -or
            ($Root -match '[\s()]') -or
            ($Root -match '[\u0400-\u04FF]')
        )
        try { $installedService = Get-Z2StrategyService $Root }
        catch { Show-Toast $_.Exception.Message $true; return }
        if ($needsMove -and $null -eq $installedService) {
            [void](Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)
            $mvAns = Show-Z2MessageDialog -Owner $win -Title 'Перенос в C:\Zapret2' -Message "Папка находится в ненадёжном пути:`n$Root`n`nПути во временных и облачных папках, с пробелами/скобками или кириллицей могут ломать службы Windows.`nПеренести Zapret2 Kotek в чистую папку C:\Zapret2 и продолжить настройку оттуда?" -Kind 'Question' -Buttons 'YesNo' -AccentHex $AccentHex
            if ($mvAns -eq 'Yes') {
                Set-Status 'Перенос сборки в C:\Zapret2...' '#D9B066'
                Invoke-Z2BgUiWork {
                    param($SrcRoot)
                    $targetRoot = 'C:\Zapret2'
                    try {
                        . (Join-Path $SrcRoot 'utils\common.ps1')
                        if (-not (Test-Path -LiteralPath $targetRoot)) { New-Item -ItemType Directory -Path $targetRoot -Force | Out-Null }
                        & "$env:SystemRoot\System32\robocopy.exe" (Format-Z2DirNoSlash $SrcRoot) $targetRoot /E /R:2 /W:1 /NFL /NDL /NJH /NJS /NC /NS /NP | Out-Null
                        return @{ Rc = $LASTEXITCODE; Target = $targetRoot }
                    } catch {
                        return @{ Rc = 16; Target = $targetRoot; Err = $_.Exception.Message }
                    }
                } @{ SrcRoot = $Root } {
                    param($res, $err)
                    $r = if ($res -is [System.Collections.IList] -and $res.Count -gt 0) { $res[0] } else { $res }
                    if ($r -and $null -ne $r.Rc -and $r.Rc -ge 0 -and $r.Rc -lt 8) {
                        $targetNoSlash = $r.Target.TrimEnd('\')
                        $newGui = Join-Path $targetNoSlash 'utils\gui_app.ps1'
                        $psFull = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
                        $script:ForceExitGui = $true
                        Exit-Z2GuiMutex
                        $env:Z2_ROOT = $targetNoSlash
                        Start-Process -FilePath $psFull -ArgumentList "-STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$newGui`" -Root `"$targetNoSlash`" -AutoStart" -WorkingDirectory $targetNoSlash
                        $win.Close()
                    } else {
                        $rcVal = if ($r) { $r.Rc } else { -1 }
                        Show-Toast "Ошибка переноса в C:\Zapret2 (robocopy код $rcVal) — продолжаю из текущей папки." $true
                        Run-ConsoleTool 'utils\auto_setup.ps1' '-NonInteractive -SkipUpdateCheck' $false 'Автонастройка' $BtnAutoSetup 'autosetup'
                    }
                }
                return
            }
        }
        Run-ConsoleTool 'utils\auto_setup.ps1' '-NonInteractive -SkipUpdateCheck' $false 'Автонастройка' $BtnAutoSetup 'autosetup'
        return
    }

    if ($script:IsDevWorkspace) { return }

    try {
        $imgPath = (Get-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'ImagePath' -ErrorAction SilentlyContinue).ImagePath
        if (-not [string]::IsNullOrWhiteSpace($imgPath)) {
            $exeMatch = [regex]::Match($imgPath, '^\s*"?([A-Za-z]:\\(?:[^"]+\\)?bin\\winws2\.exe)"?(?=\s|$)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
            if ($exeMatch.Success) {
                $svcRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent (Split-Path -Parent $exeMatch.Groups[1].Value))).TrimEnd('\') + '\'
                $curRoot = [System.IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
                if ($svcRoot -ine $curRoot) {
                    # Verify the other folder is actually Zapret2 Kotek (not a foreign Zapret 2 installation, ID 6.2)
                    if (Test-Path -LiteralPath $svcRoot) {
                        $isOtherKotek = (Test-Path -LiteralPath (Join-Path $svcRoot 'utils\gui_app.ps1')) -and (Test-Path -LiteralPath (Join-Path $svcRoot 'utils\kotek.ico'))
                        if (-not $isOtherKotek) { return }
                    } else {
                        # Old folder was moved/deleted: verify Kotek ownership via zapret registry metadata
                        $hasStratVal = $false
                        try {
                            $sv = (Get-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -ErrorAction SilentlyContinue).'zapret-discord-youtube'
                            $hasStratVal = -not [string]::IsNullOrWhiteSpace([string]$sv)
                        } catch {}
                        if (-not $hasStratVal) { return }
                    }

                    $msg = "Служба Zapret2 Kotek сейчас работает из другой папки:`r`n$svcRoot`r`n`r`nПеренести твои списки и настройки сюда, переключить службы на новую папку и включить прежнюю стратегию без автоподбора?`r`n$curRoot`r`n`r`n(Старую папку программа не удалит — сохрани её до проверки работы служб.)"
                    [void](Ensure-Z2ScriptLoaded 'gui_msg_dialog.ps1' $false)
                    $ans = Show-Z2MessageDialog -Owner $win -Title 'Zapret2 Kotek — обнаружена другая папка службы' -Message $msg -Kind 'Question' -Buttons 'YesNo' -DefaultResult 'No' -CloseResult 'No' -AccentHex $AccentHex
                    if ($ans -eq 'Yes') {
                        if (-not (Test-Z2GuiAdmin)) { return }
                        Set-Status 'Перенос настроек и переключение служб...' '#D9B066'
                        Invoke-Z2BgUiWork {
                            param($OldRoot, $NewRoot)
                            try {
                                . (Join-Path $NewRoot 'utils\common.ps1')
                                $progress = @{ Started = $false; Tasks = @() }
                                $wasTg = $false
                                $svcTgCheck = Get-Service -Name 'zapret-tgws' -ErrorAction SilentlyContinue
                                if ($null -ne $svcTgCheck) {
                                    $tgStartMode = 3
                                    try { $tgStartMode = [int](Get-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\zapret-tgws' -Name 'Start' -ErrorAction SilentlyContinue).Start } catch {}
                                    if ($svcTgCheck.Status -eq 'Running' -or $tgStartMode -eq 2) { $wasTg = $true }
                                    try { $svcTgCheck.Dispose() } catch {}
                                }
                                $oldStrat = ''
                                try { $oldStrat = (Get-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -ErrorAction SilentlyContinue).'zapret-discord-youtube' } catch {}

                                $ErrorActionPreference = 'Stop'
                                $files = [ordered]@{}
                                foreach ($baseDir in $OldRoot,$NewRoot) {
                                    foreach ($subDir in '.','utils','lists','bin','strategies','configs_archive') {
                                        $check = Join-Path $baseDir $subDir
                                        if ((Test-Path -LiteralPath $check) -and ((Get-Item -LiteralPath $check -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "[E102] Ссылка в пути: $check" }
                                    }
                                }
                                $oldExists = Test-Path -LiteralPath $OldRoot
                                if ($oldExists) {
                                    $oldHadNlmAuto = Test-Path -LiteralPath (Join-Path $OldRoot 'utils\nlm_auto.enabled')
                                    $migFiles = @(
                                        'lists\list-general-user.txt', 'lists\list-exclude-user.txt', 'lists\ipset-exclude-user.txt',
                                        'lists\list-auto.txt', 'lists\ai-custom-domains.txt', 'utils\tgws_proxy.conf', 'utils\strategy_scores.json',
                                        'utils\active_udp_fake.txt', 'utils\game_filter.enabled', 'utils\nlm_filter.enabled',
                                        'utils\nlm_filter.names', 'utils\tray_mode.enabled', 'utils\tray_start_minimized.enabled', 'utils\wf_priority.conf', 'utils\ai_bypass.conf', 'utils\ai_vpn_autopause.enabled', 'utils\ag_autopatch.enabled', 'utils\vpn_ifidx.custom', 'utils\winter_mode.conf', 'utils\last_hybrid.json', 'utils\telemetry.enabled', 'utils\telemetry.id', 'utils\telemetry.prompted',
                                        'utils\targets.txt', 'utils\autoupdate.mode',
                                        'bin\ACTIVE_DISCORD_UDP.bin', 'bin\ACTIVE_GAME_UDP.bin',
                                        'strategies\custom_auto_synthesized.bat', 'strategies\custom_built_for_me.bat'
                                    )
                                    $migFiles += @('utils\autohostlist.enabled','utils\warp_unblock.enabled','utils\kernel_filter.enabled','utils\youtube_ws.enabled','utils\vpn_ifidx.enabled','utils\browser_policy.applied','utils\browser_policy.backup.json')
                                    foreach ($variant in (Get-Z2GeneratedVariants $OldRoot)) {
                                        $migFiles += "configs_archive\$($variant.Name)"
                                        if ($variant.BaseName -like 'hybrid_*') { $migFiles += "utils\$($variant.BaseName).json" }
                                    }
                                    foreach ($mf in $migFiles) {
                                        $src = Join-Path $OldRoot $mf
                                        $dst = Join-Path $NewRoot $mf
                                        if (Test-Path -LiteralPath $src) {
                                            if ($oldHadNlmAuto -and $mf -like 'utils\nlm_filter.*') { continue }
                                            if ((Get-Item -LiteralPath $src -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "[E102] Ссылка: $src" }
                                            if ($mf -eq 'utils\browser_policy.backup.json' -and (Test-Path -LiteralPath $dst) -and (Get-FileHash -LiteralPath $src).Hash -ne (Get-FileHash -LiteralPath $dst).Hash) { throw '[E402] Конфликт резервных копий политик браузеров.' }
                                            $files[$dst] = [IO.File]::ReadAllBytes($src)
                                        } elseif ($mf.EndsWith('.enabled')) { $files[$dst] = $null }
                                    }
                                }
                                . (Join-Path $NewRoot 'utils\strategy_service.ps1')
                                $svcInfo = Get-CimInstance Win32_Service -Filter "Name='zapret' OR Name='zapret-tgws'"
                                $main = $svcInfo | Where-Object Name -eq 'zapret'
                                $tg = $svcInfo | Where-Object Name -eq 'zapret-tgws'
                                function Test-Image($Service,$Path) {
                                    $norm = [string]$Service.PathName
                                    if ($norm.StartsWith('\??\')) { $norm = $norm.Substring(4) }
                                    $norm = $norm.Replace('/', '\')
                                    return ($norm -match ('^\s*(?:"' + [regex]::Escape($Path) + '"|' + [regex]::Escape($Path) + ')(?:\s|$)'))
                                }
                                function Get-Z2LastErrLine($Lines) {
                                    $arr = @($Lines | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                                    $hit = @($arr | Where-Object { $_ -match '\[X\]|\[E\d{3}\]' })
                                    if ($hit.Count -gt 0) { return ($hit[-1].Trim() -replace '^\s*\[X\]\s*', '') }
                                    if ($arr.Count -gt 0) { return $arr[-1].Trim() }
                                    return ''
                                }
                                if (-not (Test-Image $main (Join-Path $OldRoot 'bin\winws2.exe'))) { throw '[E401] Путь службы zapret изменился.' }
                                if ($tg -and -not (Test-Image $tg (Join-Path $OldRoot 'bin\tg-ws-proxy.exe'))) { throw '[E401] Служба Telegram из другой установки.' }
                                $jobs = @{}
                                # -TaskPath raises an error when the root folder has no tasks at all.
                                foreach ($job in @(Get-ScheduledTask | Where-Object { $_.TaskPath -eq '\' -and $_.TaskName -in 'Zapret2KotekTray','Zapret2KotekAutoUpdate' })) {
                                    if (-not (Test-Z2OwnedTask $job $OldRoot $job.TaskName) -and -not (Test-Z2OwnedTask $job $NewRoot $job.TaskName)) { throw "[E402] Чужая задача $($job.TaskName)" }
                                    $jobs[$job.TaskName] = Export-ScheduledTask -TaskName $job.TaskName -TaskPath '\'
                                }
                                Set-Z2FileGroup $files {
                                    $batUse = Resolve-Z2PreviousStrategy $NewRoot $oldStrat
                                    if ($oldExists -and -not (Test-Path -LiteralPath $OldRoot)) { throw '[E104] Исходная папка исчезла.' }
                                    if ($jobs.ContainsKey('Zapret2KotekAutoUpdate')) {
                                        $modeFileMig = Join-Path $NewRoot 'utils\autoupdate.mode'
                                        $mode = if (Test-Path -LiteralPath $modeFileMig) { [IO.File]::ReadAllText($modeFileMig).Trim() } else { 'weekly' }
                                        if ($mode -notin 'onboot','weekly','twiceweekly','monthly') { $mode = 'weekly' }
                                    }
                                    $progress.Started = $true
                                    $applyOut = @(& (Join-Path $NewRoot 'utils\apply_strategy.ps1') -Root $NewRoot -BatPath $batUse -Migration -ExpectedService (Get-Z2StrategyServiceId $NewRoot $main.PathName) *>&1)
                                    if ($LASTEXITCODE -ne 0) {
                                        $det = Get-Z2LastErrLine $applyOut
                                        throw (Format-Z2Error 'E403' $(if ($det) { "$oldStrat — $det" } else { $oldStrat }))
                                    }
                                    if ($wasTg) {
                                        $env:Z2_ROOT = $NewRoot
                                        $tgOut = @(& (Join-Path $NewRoot 'utils\tgws_helper.ps1') ensure-service-silent *>&1)
                                        if ($LASTEXITCODE -ne 0) {
                                            $det = Get-Z2LastErrLine $tgOut
                                            throw (Format-Z2Error 'E404' $det)
                                        }
                                    } elseif ($tg) {
                                        $tgNewExe = Join-Path $NewRoot 'bin\tg-ws-proxy.exe'
                                        if (Test-Path -LiteralPath $tgNewExe) {
                                            $tgConfNew = Join-Path $NewRoot 'utils\tgws_proxy.conf'
                                            $tgPathNew = "`"$tgNewExe`" --service --config `"$tgConfNew`""
                                            $chgTg = Invoke-CimMethod -InputObject $tg -MethodName Change -Arguments @{ PathName = $tgPathNew } -ErrorAction Stop
                                            if ($chgTg.ReturnValue -ne 0) { throw (Format-Z2Error 'E404' "Change=$($chgTg.ReturnValue)") }
                                        }
                                    }
                                    foreach ($name in @('zapret','zapret-tgws')) {
                                        if ($name -eq 'zapret-tgws' -and -not $wasTg) { continue }
                                        $current = Get-CimInstance Win32_Service -Filter "Name='$name'"
                                        $exe = if ($name -eq 'zapret') { 'bin\winws2.exe' } else { 'bin\tg-ws-proxy.exe' }
                                        if ($current.State -ne 'Running' -or -not (Test-Image $current (Join-Path $NewRoot $exe))) { throw (Format-Z2Error 'E405' "$name (State=$($current.State))") }
                                    }
                                    foreach ($name in $jobs.Keys) {
                                        $progress.Tasks += $name
                                        if ($name -eq 'Zapret2KotekTray') {
                                            if (-not (Register-Z2TrayStartupTask $NewRoot $OldRoot)) { throw (Format-Z2Error 'E406' 'Register-Z2TrayStartupTask вернул false') }
                                        } else {
                                            $auOut = @(& (Join-Path $NewRoot 'utils\autoupdate_task.ps1') -Action enable -Root $NewRoot -Mode $mode -PreviousRoot $OldRoot *>&1)
                                            if ($LASTEXITCODE -ne 0) {
                                                $det = Get-Z2LastErrLine $auOut
                                                throw (Format-Z2Error 'E407' $det)
                                            }
                                        }
                                        if (-not (Test-Z2OwnedTask (Get-ScheduledTask -TaskName $name -TaskPath '\') $NewRoot $name)) {
                                            $cTask = if ($name -eq 'Zapret2KotekTray') { 'E406' } else { 'E407' }
                                            throw (Format-Z2Error $cTask "Не подтверждена задача $name")
                                        }
                                    }
                                } | Out-Null
                                Register-Z2UninstallEntry $NewRoot | Out-Null
                                $location = [string](Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Zapret2Kotek' -ErrorAction SilentlyContinue).InstallLocation
                                $locNorm = if ($location) { Format-Z2DirNoSlash $location } else { '' }
                                $newNorm = Format-Z2DirNoSlash $NewRoot
                                if ($locNorm -ine $newNorm) {
                                    $msgUninst = Format-Z2Error 'E408' 'Стратегия активна, но не обновилась запись удаления Windows'
                                    Write-Z2ErrorLog $NewRoot 'E408' $msgUninst
                                    return @{ Ok=$false; Reason=$msgUninst }
                                }
                                return @{ Ok = $true; Strategy = $oldStrat }
                            } catch {
                                $reason = $_.Exception.Message
                                $errCode = if ($reason -match '\[(E\d{3})\]') { $matches[1] } else { 'E403' }
                                Write-Z2ErrorLog $NewRoot $errCode $reason
                                if ($progress.Started) {
                                    foreach ($name in $progress.Tasks) {
                                        try { Register-ScheduledTask -TaskName $name -TaskPath '\' -Xml $jobs[$name] -Force -ErrorAction Stop | Out-Null }
                                        catch { $reason += " Не восстановлена задача $name." }
                                    }
                                    foreach ($before in $svcInfo) {
                                        try {
                                            $scRb = "$env:SystemRoot\System32\sc.exe"
                                            try {
                                                & $scRb failureflag $before.Name 0 >$null 2>&1
                                                & $scRb failure $before.Name reset= 0 actions= '""' >$null 2>&1
                                                $now = Get-CimInstance Win32_Service -Filter "Name='$($before.Name)'" -ErrorAction Stop
                                                if ($now.State -ne 'Stopped') {
                                                    Stop-Service -Name $before.Name -Force -ErrorAction Stop
                                                    $rbSc = Get-Service -Name $before.Name -ErrorAction SilentlyContinue
                                                    if ($null -ne $rbSc) {
                                                        try { $rbSc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(10)) } finally { try { $rbSc.Dispose() } catch {} }
                                                    }
                                                }
                                                $restore = Invoke-CimMethod -InputObject $now -MethodName Change -Arguments @{PathName=$before.PathName; StartMode=$before.StartMode.Replace('Auto','Automatic')} -ErrorAction Stop
                                                if ($restore.ReturnValue -ne 0) { throw 'Change' }
                                            } finally {
                                                if ($before.Name -eq 'zapret') {
                                                    & $scRb failure zapret reset= 60 actions= restart/2000/restart/5000/restart/10000 >$null 2>&1
                                                    & $scRb failureflag zapret 1 >$null 2>&1
                                                } elseif ($before.Name -eq 'zapret-tgws') {
                                                    & $scRb failure zapret-tgws reset= 60 actions= restart/1000/restart/3000/restart/5000 >$null 2>&1
                                                    & $scRb failureflag zapret-tgws 1 >$null 2>&1
                                                }
                                            }
                                            if ($before.State -eq 'Running') { Start-Service -Name $before.Name -ErrorAction Stop }
                                        } catch { $reason += " Не восстановлена служба $($before.Name)." }
                                    }
                                }
                                return @{ Ok = $false; Reason = $reason }
                            }
                        } @{ OldRoot = $svcRoot; NewRoot = $curRoot } {
                            param($res, $err)
                            Refresh-Dashboard
                            Load-Strategies $script:CurrentTab
                            $result = @($res)[-1]
                            if ($result.Ok -and -not $err) { Show-Toast "Перенос завершён. Активна стратегия $($result.Strategy)." $false }
                            else { Show-Toast "Перенос не завершён. $($result.Reason) $err" $true }
                        }
                        return
                    }
                }
            }
        }
    } catch {}
    try {
        $fPromptStart = Join-Path $Root 'utils\telemetry.prompted'
        if (-not (Test-Path -LiteralPath $fPromptStart)) {
            Invoke-Z2TelemetryPromptOnce
        }
    } catch {}
    Invoke-Z2TelemetrySoftRemind
})

# Lightweight wake timer: restores window from tray when second GUI instance signals EventWaitHandle
$script:WakeTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:WakeTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$script:WakeTimer.Add_Tick({
    if ($script:DyingBgList.Count -gt 0) {
        for ($di = $script:DyingBgList.Count - 1; $di -ge 0; $di--) {
            $dItem = $script:DyingBgList[$di]
            $dState = ''
            try { $dState = [string]$dItem.Ps.InvocationStateInfo.State } catch {}
            if ($dState -ne 'Running' -and $dState -ne 'Stopping') {
                try { $dItem.Ps.Dispose() } catch {}
                if ($null -ne $dItem.Rs) {
                    try { $dItem.Rs.Close() } catch {}
                    try { $dItem.Rs.Dispose() } catch {}
                }
                $script:DyingBgList.RemoveAt($di)
            }
        }
    }
    if ($null -ne $script:ShowWindowEvent) {
        try {
            if ($script:ShowWindowEvent.WaitOne(0)) {
                Restore-Z2WindowFromTray
            }
        } catch {}
    }

    # Poll asynchronous read-only VPN watcher runspace (keeps WPF UI thread completely non-blocking)
    if ($null -ne $script:VpnBgAr) {
        $vpnTimedOut = (([DateTime]::UtcNow - $script:VpnBgStartUtc).TotalSeconds -ge 15)
        if ($script:VpnBgAr.IsCompleted -or $vpnTimedOut) {
            $vPs = $script:VpnBgPs; $vRs = $script:VpnBgRs; $vAr = $script:VpnBgAr; $doneGen = $script:VpnBgGen
            $script:VpnBgPs = $null; $script:VpnBgRs = $null; $script:VpnBgAr = $null
            $vRes = $null
            if ($vpnTimedOut -and -not $vAr.IsCompleted) {
                try { [void]$vPs.BeginStop($null, $null) } catch {}
                $script:DyingBgList.Add(@{ Ps = $vPs; Rs = $vRs })
            } else {
                try {
                    $outColl = $vPs.EndInvoke($vAr)
                    if ($null -ne $outColl -and $outColl.Count -gt 0) { $vRes = $outColl[0] }
                } catch {} finally {
                    try { $vPs.Dispose() } catch {}
                    if ($null -ne $vRs) { try { $vRs.Close(); $vRs.Dispose() } catch {} }
                }
            }
            if ($null -ne $vRes -and $doneGen -eq $script:VpnOpGen) {
                $isFullNow = [bool]$vRes.IsFull
                $vpnLblNow = [string]$vRes.Label
                if ($script:AiVpnOverride -and -not $isFullNow) {
                    $script:AiVpnOverride = $false
                }
                if (-not $script:BgOpBusy -and ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited)) {
                    try {
                        $autoPauseOnNow = (Test-Path -LiteralPath (Join-Path $Root 'utils\ai_vpn_autopause.enabled') -PathType Leaf)
                        if ($script:AiPausedByVpn -and -not $isFullNow) {
                            $pDoms = if ($null -ne $script:AiPausedByVpnInfo -and $null -ne $script:AiPausedByVpnInfo.Domains) { [string[]]@($script:AiPausedByVpnInfo.Domains) } else { [string[]]@() }
                            $pIps  = if ($null -ne $script:AiPausedByVpnInfo -and $null -ne $script:AiPausedByVpnInfo.Ips) { [string[]]@($script:AiPausedByVpnInfo.Ips) } else { [string[]]@() }
                            if ($pDoms.Count -eq 0 -or $pIps.Count -eq 0) {
                                $script:AiPausedByVpn     = $false
                                $script:AiPausedByVpnInfo = $null
                                if (Get-Command Clear-Z2AiPausedVpnSnapshot -ErrorAction SilentlyContinue) { Clear-Z2AiPausedVpnSnapshot $Root }
                                Refresh-Dashboard
                            } else {
                                $opGenCapture = $script:VpnOpGen
                                Invoke-Z2BgUiWork {
                                    param($RootDir, $PausedDoms, $PausedIps, $GenId)
                                    try {
                                        . (Join-Path $RootDir 'utils\ai_bypass_helper.ps1') -Root $RootDir
                                        $rOk = [bool](Restore-Z2AiBypassFast $RootDir $PausedDoms $PausedIps)
                                        return @{ Ok = $rOk; Gen = $GenId }
                                    } catch { return @{ Ok = $false; Gen = $GenId } }
                                } @{ RootDir = $Root; PausedDoms = $pDoms; PausedIps = $pIps; GenId = $opGenCapture } {
                                    param($res, $err)
                                    $r = if ($res -is [System.Collections.IList] -and $res.Count -gt 0) { $res[0] } else { $res }
                                    if ($null -eq $r -or $r.Gen -ne $script:VpnOpGen) { return }
                                    $script:AiPausedByVpn     = $false
                                    $script:AiPausedByVpnInfo = $null
                                    if (Get-Command Clear-Z2AiPausedVpnSnapshot -ErrorAction SilentlyContinue) { Clear-Z2AiPausedVpnSnapshot $Root }
                                    Refresh-Dashboard
                                    if ($r.Ok) { Show-Toast 'Полный VPN отключён — «Обход ИИ» автоматически восстановлен.' $false }
                                    else { Show-Toast 'VPN отключён, но не удалось восстановить «Обход ИИ» — включи его вручную.' $true }
                                } 20
                            }
                        } elseif ($script:AiBypassActiveNow -and $autoPauseOnNow -and -not $script:AiVpnOverride -and $isFullNow -and (Test-Z2IsAdmin)) {
                            $opGenCapture = $script:VpnOpGen
                            Invoke-Z2BgUiWork {
                                param($RootDir, $VpnLabel, $GenId)
                                try {
                                    . (Join-Path $RootDir 'utils\ai_bypass_helper.ps1') -Root $RootDir
                                    $aiSnap = Get-Z2AiBypassState $RootDir
                                    if ($aiSnap.Active -and $aiSnap.Domains.Count -gt 0 -and $aiSnap.IpsList.Count -gt 0) {
                                        $domArr = [string[]]@($aiSnap.Domains)
                                        $ipArr  = [string[]]@($aiSnap.IpsList)
                                        [void](Save-Z2AiPausedVpnSnapshot $RootDir $domArr $ipArr)
                                        $remCnt = Disable-Z2AiBypass $RootDir
                                        if ($remCnt -ge 0 -and -not (Get-Z2AiBypassState $RootDir).Active) {
                                            return @{ Ok = $true; Domains = $domArr; Ips = $ipArr; Label = $VpnLabel; Gen = $GenId }
                                        }
                                        Clear-Z2AiPausedVpnSnapshot $RootDir
                                    }
                                    return @{ Ok = $false; Gen = $GenId }
                                } catch { return @{ Ok = $false; Gen = $GenId } }
                            } @{ RootDir = $Root; VpnLabel = $vpnLblNow; GenId = $opGenCapture } {
                                param($res, $err)
                                $r = if ($res -is [System.Collections.IList] -and $res.Count -gt 0) { $res[0] } else { $res }
                                if ($null -eq $r -or $r.Gen -ne $script:VpnOpGen -or -not $r.Ok) { return }
                                $script:AiPausedByVpn = $true
                                $script:AiPausedByVpnInfo = @{
                                    Domains = [string[]]@($r.Domains)
                                    Ips     = [string[]]@($r.Ips)
                                }
                                Refresh-Dashboard
                                Show-Toast "Обход ИИ поставлен на паузу (активен полный VPN: $($r.Label)) — вернётся сам после отключения VPN." $false
                            } 20
                        } elseif ($script:AiBypassActiveNow -and $isFullNow -ne $script:LastFullVpnState) {
                            $script:LastFullVpnState = $isFullNow
                            Refresh-Dashboard
                        }
                    } catch {}
                }
            }
        }
    }

    $script:VpnWatchTick++
    if (($script:VpnWatchTick % 10) -eq 0 -and $null -eq $script:VpnBgAr -and -not $script:BgOpBusy -and ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited)) {
        if ($script:AiPausedByVpn -or $script:AiBypassActiveNow -or $script:AiVpnOverride) {
            $aiHlp = Join-Path $Root 'utils\ai_bypass_helper.ps1'
            if (Test-Path -LiteralPath $aiHlp -PathType Leaf) {
                $vPsNew = $null
                try {
                    $vPsNew = [System.Management.Automation.PowerShell]::Create()
                    $vPsNew.RunspacePool = (Get-Z2RunspacePool -EnsureOpen)
                    [void]$vPsNew.AddScript(({
                        param($RootDir)
                        try {
                            . (Join-Path $RootDir 'utils\ai_bypass_helper.ps1') -Root $RootDir
                            $vpnTick = Get-Z2ActiveVpnInfo
                            return @{ IsFull = [bool]$vpnTick.IsFullTunnel; Label = [string]$vpnTick.Label }
                        } catch {
                            return $null
                        }
                    }).ToString(), $true)
                    [void]$vPsNew.AddParameter('RootDir', $Root)
                    $script:VpnBgGen = $script:VpnOpGen
                    $script:VpnBgAr  = $vPsNew.BeginInvoke()
                    $script:VpnBgPs  = $vPsNew
                    $script:VpnBgRs  = $null
                    $script:VpnBgStartUtc = [DateTime]::UtcNow
                } catch {
                    if ($null -ne $vPsNew) { try { $vPsNew.Dispose() } catch {} }
                }
            }
        }
    }
})
$script:WakeTimer.Start()

# Check the separate Helper repository even if the local build is unrecognized.
# The notifier uses metadata only and never invokes the installed module.
$script:AgReleaseTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:AgReleaseTimer.Interval = [TimeSpan]::FromSeconds(20)
$script:AgReleaseTimer.Add_Tick({
    try {
        $script:AgReleaseTimer.Interval = [TimeSpan]::FromMinutes(10)
        if ($script:AgDialogOpen) {
            $script:AgReleaseTimer.Interval = [TimeSpan]::FromSeconds(30)
            return
        }
        if (-not (Test-Path -LiteralPath (Join-Path $Root 'utils\ag_autopatch.enabled') -PathType Leaf)) { return }
        if (-not (Ensure-Z2ScriptLoaded 'gui_antigravity_dialog.ps1' $false)) { return }
        $pathAg = Find-Z2AntigravityModuleScript $Root
        if (-not $pathAg) { return }
        $checkAg = Update-Z2AgReleaseInfo
        if ($checkAg.Client) {
            $script:AgReleaseTimer.Interval = [TimeSpan]::FromSeconds(1)
            return
        }
        $script:AgReleaseTimer.Interval = [TimeSpan]::FromSeconds([Math]::Max(1, [Math]::Ceiling(($checkAg.Due - [DateTime]::UtcNow).TotalSeconds)))
        if ($checkAg.Failed -or -not $checkAg.Latest) { return }
        $localAg = Get-Z2AgModuleInfo $pathAg
        $remoteAg = $checkAg.Latest
        $keyAg = "$($remoteAg.Version)/$($remoteAg.Blob)"
        if ($checkAg.Notified -eq $keyAg) { return }
        $notesAg = @()
        if ($localAg.Version -and [version]$remoteAg.Version -gt [version]$localAg.Version) {
            $notesAg += "доступен Helper $($remoteAg.Version)"
        }
        if ($localAg.Blob -and $remoteAg.Blob -ne $localAg.Blob) { $notesAg += 'файл сигнатур отличается' }
        if ($notesAg.Count) {
            $checkAg.Notified = $keyAg
            Show-Toast ("Antigravity · " + ($notesAg -join ', ') + '. Подробности в обзоре.') $false
        }
    } catch {
        $script:AgReleaseTimer.Interval = [TimeSpan]::FromMinutes(10)
        Write-Verbose "Проверка обновлений Antigravity: $_"
    }
})
$script:AgReleaseTimer.Start()

# Background Google Antigravity auto-patch monitor (runs in windowed, tray, AutoStart, and DEV modes)
$script:AgAutoPatchTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:AgAutoPatchTimer.Interval = [TimeSpan]::FromSeconds(15)
$script:AgAutoPatchTimer.Add_Tick({
    try {
        if ($null -ne $script:AgBgProc) {
            if (-not $script:AgBgProc.HasExited) {
                if (([DateTime]::UtcNow - $script:AgBgStartUtc).TotalSeconds -ge 60) {
                    try {
                        $agPid = $script:AgBgProc.Id
                        & "$env:SystemRoot\System32\taskkill.exe" /PID $agPid /T /F >$null 2>&1
                    } catch {}
                    try { if (-not $script:AgBgProc.HasExited) { $script:AgBgProc.Kill(); [void]$script:AgBgProc.WaitForExit(500) } } catch {}
                    try { $script:AgBgProc.Dispose() } catch {}
                    $script:AgBgProc = $null
                    if ($script:AgBgOutFile -and (Test-Path -LiteralPath $script:AgBgOutFile -PathType Leaf)) {
                        Remove-Item -LiteralPath $script:AgBgOutFile -Force -ErrorAction SilentlyContinue
                    }
                    $script:AgBgOutFile = ''
                    $script:AgBgPhase   = ''
                    $script:AgAutoPatchTimer.Interval = [TimeSpan]::FromMinutes(10)
                }
                return
            }
            $agOut = ''
            if ($script:AgBgOutFile -and (Test-Path -LiteralPath $script:AgBgOutFile -PathType Leaf)) {
                try { $agOut = ([System.IO.File]::ReadAllText($script:AgBgOutFile, [System.Text.Encoding]::UTF8)).Trim() } catch {}
                if ($agOut) {
                    try {
                        $agLogFile = Join-Path $Root 'utils\ag_autopatch.log'
                        $agOutSafe = if (Get-Command Protect-Z2SensitiveText -ErrorAction SilentlyContinue) { Protect-Z2SensitiveText $agOut } else { $agOut }
                        [System.IO.File]::AppendAllText($agLogFile, "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')]`r`n$agOutSafe`r`n`r`n", (New-Object System.Text.UTF8Encoding($false)))
                    } catch {}
                }
                Remove-Item -LiteralPath $script:AgBgOutFile -Force -ErrorAction SilentlyContinue
            }
            $phase = $script:AgBgPhase
            $agExit = 0
            try { $agExit = $script:AgBgProc.ExitCode } catch {}
            $agResult = Get-Z2AgHelperResult $agOut $agExit
            try { $script:AgBgProc.Dispose() } catch {}
            $script:AgBgProc    = $null
            $script:AgBgOutFile = ''
            $script:AgBgPhase   = ''
            $script:AgAutoPatchTimer.Interval = [TimeSpan]::FromMinutes(10)

            if ($agResult -eq 'manager') {
                if (-not $script:AgNeedPatchToasted) {
                    $script:AgNeedPatchToasted = $true
                    Show-Toast 'Antigravity · Manager не прошёл проверку. Открой обзор для диагностики.' $true
                }
                return
            }
            if ($phase -eq 'status') {
                if ($agResult -eq 'error') { return }
                if ($agOut -match 'готов к патчу') {
                    if ($script:BgOpBusy -or $script:AgDialogOpen -or $script:AgAutoPatchBlocked -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) { return }
                    if (-not (Test-Z2IsAdmin)) {
                        $pfRx = '([A-Za-z]:\\Program Files(?: \(x86\))?\\).*готов к патчу'
                        if ($agOut -match $pfRx) {
                            Show-Toast 'Для обновления Antigravity в Program Files запусти Котека от имени администратора.' $true
                            $script:AgAutoPatchBlocked = $true
                            return
                        }
                    }
                    $agRunNow = New-Object System.Collections.Generic.List[string]
                    foreach ($pAg in (Get-Process -ErrorAction SilentlyContinue)) {
                        if ($pAg.ProcessName -like 'Antigravity*' -or $pAg.ProcessName -ieq 'agy') {
                            $agRunNow.Add($pAg.ProcessName)
                        } elseif ($pAg.ProcessName -like 'language_server*') {
                            $agPidKey = [string]$pAg.Id
                            try { $agPidKey = "$($pAg.Id)|$($pAg.StartTime.Ticks)" } catch {}
                            if ($script:AgLsPidCache.ContainsKey($agPidKey)) {
                                if ($script:AgLsPidCache[$agPidKey]) { $agRunNow.Add($pAg.ProcessName) }
                                continue
                            }
                            $agLsP = ''
                            try { $agLsP = [string]$pAg.MainModule.FileName } catch {}
                            if (-not $agLsP) {
                                $errBeforeAg = $Error.Count
                                try {
                                    $agCim = Get-CimInstance -ClassName Win32_Process -Filter ("ProcessId = " + [int]$pAg.Id) -ErrorAction SilentlyContinue
                                    if ($null -ne $agCim -and $agCim.ExecutablePath) { $agLsP = [string]$agCim.ExecutablePath }
                                } catch {} finally {
                                    while ($Error.Count -gt $errBeforeAg) { $Error.RemoveAt(0) }
                                }
                            }
                            $isAgLs = [bool]($agLsP -and ($agLsP -match '(?i)(Antigravity|[\\/]\.gemini[\\/])'))
                            $script:AgLsPidCache[$agPidKey] = $isAgLs
                            if ($isAgLs) {
                                $agRunNow.Add($pAg.ProcessName)
                            }
                        }
                    }
                    if ($agRunNow.Count -eq 0) {
                        $modP = if (Get-Command Find-Z2AntigravityModuleScript -ErrorAction SilentlyContinue) { Find-Z2AntigravityModuleScript $Root } else { '' }
                        if ($modP -and (Get-Command Start-Z2AgAsyncCmd -ErrorAction SilentlyContinue)) {
                            $jPatch = Start-Z2AgAsyncCmd $modP 'patch'
                            $script:AgBgProc     = $jPatch.Proc
                            $script:AgBgOutFile  = $jPatch.OutFile
                            $script:AgBgPhase    = 'patch'
                            $script:AgBgStartUtc = [DateTime]::UtcNow
                            $script:AgAutoPatchTimer.Interval = [TimeSpan]::FromMilliseconds(500)
                        }
                    } elseif (-not $script:AgNeedPatchToasted) {
                        $script:AgNeedPatchToasted = $true
                        Show-Toast 'Antigravity обновился — патч слетел. Закрой IDE, чтобы применить патч автоматически.' $true
                    }
                }
            } elseif ($phase -eq 'patch') {
                if ($agResult -eq 'complete') {
                    $script:AgNeedPatchToasted = $false
                    Show-Toast 'Antigravity обновился — патч применён автоматически' $false
                } else {
                    $script:AgAutoPatchBlocked = $true
                    Show-Toast 'Antigravity · Модуль не подтвердил результат. Проверь журнал в разделе «Приложение».' $true
                }
            }
            return
        }

        $script:AgAutoPatchTimer.Interval = [TimeSpan]::FromMinutes(10)
        if ($script:BgOpBusy -or $script:AgDialogOpen -or $script:AgAutoPatchBlocked -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) { return }
        if (-not (Test-Path -LiteralPath (Join-Path $Root 'utils\ag_autopatch.enabled') -PathType Leaf)) { return }
        [void](Ensure-Z2ScriptLoaded 'gui_antigravity_dialog.ps1' $false)
        $modScript = if (Get-Command Find-Z2AntigravityModuleScript -ErrorAction SilentlyContinue) { Find-Z2AntigravityModuleScript $Root } else { '' }
        if (-not $modScript -or -not (Get-Command Start-Z2AgAsyncCmd -ErrorAction SilentlyContinue)) { return }
        $jStat = Start-Z2AgAsyncCmd $modScript 'status -Offline'
        $script:AgBgProc     = $jStat.Proc
        $script:AgBgOutFile  = $jStat.OutFile
        $script:AgBgPhase    = 'status'
        $script:AgBgStartUtc = [DateTime]::UtcNow
        $script:AgAutoPatchTimer.Interval = [TimeSpan]::FromMilliseconds(500)
    } catch {
        $script:AgAutoPatchTimer.Interval = [TimeSpan]::FromMinutes(10)
    }
})
$script:AgAutoPatchTimer.Start()

# Soft background strategy degradation detector (20 min interval, first run >= 5 min after GUI start; notification only, never restarts zapret)
$script:HealthCheckTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:HealthCheckTimer.Interval = [TimeSpan]::FromMinutes(5)
$script:HealthCheckTimer.Add_Tick({
    try {
        if ($null -ne $script:HealthBgProc) {
            if (-not $script:HealthBgProc.HasExited) {
                if (([DateTime]::UtcNow - $script:HealthBgStartUtc).TotalSeconds -ge 25) {
                    try { $script:HealthBgProc.Kill(); [void]$script:HealthBgProc.WaitForExit(500) } catch {}
                    try { $script:HealthBgProc.Dispose() } catch {}
                    $script:HealthBgProc = $null
                    if ($script:HealthBgOutFile -and (Test-Path -LiteralPath $script:HealthBgOutFile -PathType Leaf)) {
                        Remove-Item -LiteralPath $script:HealthBgOutFile -Force -ErrorAction SilentlyContinue
                    }
                    $script:HealthBgOutFile = ''
                    $script:HealthCheckTimer.Interval = [TimeSpan]::FromMinutes(20)
                }
                return
            }

            $hOut = ''
            if ($script:HealthBgOutFile -and (Test-Path -LiteralPath $script:HealthBgOutFile -PathType Leaf)) {
                try { $hOut = ([System.IO.File]::ReadAllText($script:HealthBgOutFile, [System.Text.Encoding]::UTF8)).Trim() } catch {}
                Remove-Item -LiteralPath $script:HealthBgOutFile -Force -ErrorAction SilentlyContinue
            }
            try { $script:HealthBgProc.Dispose() } catch {}
            $script:HealthBgProc    = $null
            $script:HealthBgOutFile = ''
            $script:HealthCheckTimer.Interval = [TimeSpan]::FromMinutes(20)

            if ($hOut -in 'OK','NO_NET') {
                $script:HealthFailStreak = 0
                if ($hOut -eq 'OK') { $script:HealthWarnShown = $false }
            } elseif ($hOut -eq 'FAIL' -and -not $script:HealthWarnShown -and -not $script:BgOpBusy -and ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited)) {
                $svcChk = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
                $zStillRun = ($null -ne $svcChk -and $svcChk.Status -eq 'Running')
                if ($null -ne $svcChk) { try { $svcChk.Dispose() } catch {} }
                if ($zStillRun) {
                    $script:HealthFailStreak++
                    if ($script:HealthFailStreak -ge 2) {
                        $script:HealthWarnShown  = $true
                        $script:HealthFailStreak = 0
                        $notice = 'YouTube или Discord дважды не ответили. Открой «Стратегии» или запусти диагностику.'
                        Show-Toast $notice $true
                        if (-not $win.IsVisible -and $null -ne $script:TrayIcon) {
                            try { $script:TrayIcon.ShowBalloonTip(9000, 'Zapret2 Kotek', $notice, [Windows.Forms.ToolTipIcon]::Warning) } catch {}
                        }
                    }
                }
            }
            return
        }

        $script:HealthCheckTimer.Interval = [TimeSpan]::FromMinutes(20)
        if ($script:BgOpBusy -or ($null -ne $script:WatchedProc -and -not $script:WatchedProc.HasExited)) { return }

        $svcH = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
        $zRunH = ($null -ne $svcH -and $svcH.Status -eq 'Running')
        if ($null -ne $svcH) { try { $svcH.Dispose() } catch {} }
        if (-not $zRunH) {
            $script:HealthFailStreak = 0
            return
        }

        $tmpHealthOut = Join-Path $env:TEMP ("z2_health_{0}_{1}.txt" -f $PID, [Guid]::NewGuid().ToString('N').Substring(0, 8))
        $b64Out = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($tmpHealthOut))
        $probeScript = @"
`$ErrorActionPreference = 'SilentlyContinue'
`$outPath = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String('$b64Out'))
`$u8nb = New-Object System.Text.UTF8Encoding(`$false)
`$curl = "`$env:SystemRoot\System32\curl.exe"
if (-not (Test-Path -LiteralPath `$curl)) { `$curl = 'curl.exe' }
`$baseCode = ((& `$curl -q --noproxy '*' -4 -s -o NUL -w '%{http_code}' --max-time 4 'https://ya.ru' 2>`$null) | Out-String).Trim()
if (`$baseCode -notmatch '^(200|301|302|403)$') {
    [System.IO.File]::WriteAllText(`$outPath, 'NO_NET', `$u8nb)
    exit 0
}
`$ytCode = ((& `$curl -q --noproxy '*' -4 -s -o NUL -w '%{http_code}' --max-time 4 'https://www.youtube.com' 2>`$null) | Out-String).Trim()
`$dcCode = ((& `$curl -q --noproxy '*' -4 -s -o NUL -w '%{http_code}' --max-time 4 'https://discord.com' 2>`$null) | Out-String).Trim()
`$ytOk = (`$ytCode -match '^(200|204|301|302|307|308)$')
`$dcOk = (`$dcCode -match '^(200|204|301|302|307|308|403)$')
`$res = if (-not `$ytOk -or -not `$dcOk) { 'FAIL' } else { 'OK' }
[System.IO.File]::WriteAllText(`$outPath, `$res, `$u8nb)
"@
        $b64Probe = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($probeScript))
        $psiH = New-Object System.Diagnostics.ProcessStartInfo
        $psiH.FileName = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        $psiH.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand $b64Probe"
        $psiH.UseShellExecute = $false
        $psiH.CreateNoWindow = $true
        $script:HealthBgProc = [System.Diagnostics.Process]::Start($psiH)
        $script:HealthBgOutFile = $tmpHealthOut
        $script:HealthBgStartUtc = [DateTime]::UtcNow
        $script:HealthCheckTimer.Interval = [TimeSpan]::FromMilliseconds(500)
    } catch {
        $script:HealthCheckTimer.Interval = [TimeSpan]::FromMinutes(20)
    }
})
$script:HealthCheckTimer.Start()

$trayOn      = (Test-Path -LiteralPath (Join-Path $Root 'utils\tray_mode.enabled'))
$trayMinOn   = $trayOn -and (Test-Path -LiteralPath (Join-Path $Root 'utils\tray_start_minimized.enabled'))
# Manual launch from folder (without -StartInTray) ALWAYS opens in windowed mode; only startup task (-StartInTray) starts hidden
$startHidden = (-not $AutoStart) -and [bool]$StartInTray -and $trayMinOn
$script:LastResponsiveTier = ''
function Update-Z2ResponsiveLayout {
    try {
        $w = if ($win.ActualWidth -gt 0) { [double]$win.ActualWidth } elseif ($win.Width -gt 0 -and -not [double]::IsNaN($win.Width)) { [double]$win.Width } else { 1320.0 }
        $h = if ($win.ActualHeight -gt 0) { [double]$win.ActualHeight } elseif ($win.Height -gt 0 -and -not [double]::IsNaN($win.Height)) { [double]$win.Height } else { 980.0 }
        $sideW = if ($script:SideCollapsed) { 64.0 } else { 244.0 }
        $wsW = $w - $sideW
        $tier = if ($w -lt 960.0) { 'narrow' } elseif ($w -ge 1450.0) { 'wide' } else { 'normal' }
        $isNarrowCols = ($wsW -lt 860.0)
        $isHeroStacked = ($wsW -lt 820.0)
        $isShort = ($h -lt 710.0)
        $stateKey = "$tier|$isNarrowCols|$isHeroStacked|$isShort|$($script:SideCollapsed)"
        if ($stateKey -eq $script:LastResponsiveTier) { return }
        $script:LastResponsiveTier = $stateKey
        Update-Z2SidebarMascotLayout $isShort
        if ($null -ne $WorkspaceGrid) {
            if ($tier -eq 'narrow' -or $isShort) {
                $WorkspaceGrid.Margin = New-Object System.Windows.Thickness(18, $(if ($isShort) { 12 } else { 16 }), 18, 10)
            } elseif ($tier -eq 'wide') {
                $WorkspaceGrid.Margin = New-Object System.Windows.Thickness(38, 26, 38, 18)
            } else {
                $WorkspaceGrid.Margin = New-Object System.Windows.Thickness(30, 24, 30, 16)
            }
        }
        if ($null -ne $StratModesGrid) {
            $StratModesGrid.Columns = if ($isNarrowCols) { 2 } else { 4 }
            $StratModesGrid.Margin  = New-Object System.Windows.Thickness(-4, 0, -4, $(if ($isShort) { 4 } else { 8 }))
        }
        if ($null -ne $StratsHeaderGrid) {
            $StratsHeaderGrid.Margin = New-Object System.Windows.Thickness(0, 0, 0, $(if ($isShort) { 6 } else { 10 }))
        }
        if ($null -ne $PinnedActiveCard) {
            $PinnedActiveCard.Padding = New-Object System.Windows.Thickness(18, $(if ($isShort) { 8 } else { 12 }), 18, $(if ($isShort) { 8 } else { 12 }))
            $PinnedActiveCard.Margin  = New-Object System.Windows.Thickness(0, 0, 0, $(if ($isShort) { 8 } else { 12 }))
        }
        if ($null -ne $StratFilterRow) {
            $StratFilterRow.Margin = New-Object System.Windows.Thickness(0, 0, 0, $(if ($isShort) { 6 } else { 10 }))
        }
        if ($null -ne $CmbStratSort) {
            if ($isNarrowCols) {
                [System.Windows.Controls.Grid]::SetRow($CmbStratSort, 1)
                [System.Windows.Controls.Grid]::SetColumn($CmbStratSort, 0)
                $CmbStratSort.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Left
                $CmbStratSort.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0)
            } else {
                [System.Windows.Controls.Grid]::SetRow($CmbStratSort, 0)
                [System.Windows.Controls.Grid]::SetColumn($CmbStratSort, 2)
                $CmbStratSort.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Right
                $CmbStratSort.Margin = New-Object System.Windows.Thickness(0)
            }
        }
        if ($null -ne $ColAiAutoPause -and $null -ne $ChkAiVpnAutoPause) {
            if ($isNarrowCols) {
                $ColAiAutoPause.Width = New-Object System.Windows.GridLength(0)
                [System.Windows.Controls.Grid]::SetRow($ChkAiVpnAutoPause, 1)
                [System.Windows.Controls.Grid]::SetColumn($ChkAiVpnAutoPause, 0)
                [System.Windows.Controls.Grid]::SetColumnSpan($ChkAiVpnAutoPause, 3)
                $ChkAiVpnAutoPause.Margin = New-Object System.Windows.Thickness(0, 10, 0, 0)
            } else {
                $ColAiAutoPause.Width = [System.Windows.GridLength]::Auto
                [System.Windows.Controls.Grid]::SetRow($ChkAiVpnAutoPause, 0)
                [System.Windows.Controls.Grid]::SetColumn($ChkAiVpnAutoPause, 3)
                [System.Windows.Controls.Grid]::SetColumnSpan($ChkAiVpnAutoPause, 1)
                $ChkAiVpnAutoPause.Margin = New-Object System.Windows.Thickness(0)
            }
        }
        if ($null -ne $ColHeroActions -and $null -ne $PnlHeroActions) {
            if ($isHeroStacked) {
                $ColHeroActions.Width = New-Object System.Windows.GridLength(0)
                [System.Windows.Controls.Grid]::SetColumn($PnlHeroActions, 0)
                [System.Windows.Controls.Grid]::SetRow($PnlHeroActions, 1)
                $PnlHeroActions.Margin = New-Object System.Windows.Thickness(0, 12, 0, 0)
            } else {
                $ColHeroActions.Width = [System.Windows.GridLength]::Auto
                [System.Windows.Controls.Grid]::SetColumn($PnlHeroActions, 1)
                [System.Windows.Controls.Grid]::SetRow($PnlHeroActions, 0)
                $PnlHeroActions.Margin = New-Object System.Windows.Thickness(16, 0, 0, 0)
            }
        }
        # Rows with several buttons: the buttons go under the text on a narrow window
        foreach ($pnlActs in @($PnlTgActions, $PnlHomeAiActions, $PnlUdpActions)) {
            if ($null -eq $pnlActs) { continue }
            if ($isNarrowCols) {
                [System.Windows.Controls.Grid]::SetRow($pnlActs, 1)
                [System.Windows.Controls.Grid]::SetColumn($pnlActs, 0)
                [System.Windows.Controls.Grid]::SetColumnSpan($pnlActs, 3)
                $pnlActs.Margin = New-Object System.Windows.Thickness(0, 10, 0, 0)
            } else {
                [System.Windows.Controls.Grid]::SetRow($pnlActs, 0)
                [System.Windows.Controls.Grid]::SetColumn($pnlActs, 1)
                [System.Windows.Controls.Grid]::SetColumnSpan($pnlActs, 1)
                $pnlActs.Margin = New-Object System.Windows.Thickness(0)
            }
        }
        # Strategy table: tighter columns and no ping column (it stays in the row tooltip) on a narrow window
        $stratCols = if ($isNarrowCols) {
            @{ StratColYt = 58; StratColDc = 54; StratColHd = 44; StratColScore = 56; StratColPing = 0; StratColActs = 154; StratColApply = 94 }
        } else {
            @{ StratColYt = 78; StratColDc = 78; StratColHd = 56; StratColScore = 78; StratColPing = 84; StratColActs = 190; StratColApply = 104 }
        }
        foreach ($sk in $stratCols.Keys) { $win.Resources[$sk] = [System.Windows.GridLength]::new([double]$stratCols[$sk]) }
    } catch {}
}

$win.Add_SizeChanged({
    Update-Z2ResponsiveLayout
})

# Allow dragging the window by grabbing any empty non-interactive background area
$win.Add_MouseLeftButtonDown({
    param($s, $e)
    try {
        if ($e.LeftButton -ne [System.Windows.Input.MouseButtonState]::Pressed) { return }
        $dep = $e.OriginalSource -as [System.Windows.DependencyObject]
        while ($null -ne $dep) {
            if (($dep -is [System.Windows.Controls.Primitives.ButtonBase]) -or
                ($dep -is [System.Windows.Controls.Primitives.TextBoxBase]) -or
                ($dep -is [System.Windows.Controls.Primitives.Selector]) -or
                ($dep -is [System.Windows.Controls.Primitives.ScrollBar]) -or
                ($dep -is [System.Windows.Controls.Primitives.Thumb]) -or
                ($dep -is [System.Windows.Controls.Slider]) -or
                ($dep -is [System.Windows.Controls.ComboBoxItem]) -or
                ($dep -is [System.Windows.Controls.ListBoxItem])) {
                return
            }
            if ($dep -is [System.Windows.Media.Visual] -or $dep -is [System.Windows.Media.Media3D.Visual3D]) {
                $dep = [System.Windows.Media.VisualTreeHelper]::GetParent($dep)
            } else {
                $dep = [System.Windows.LogicalTreeHelper]::GetParent($dep)
            }
        }
        if ($win.WindowState -eq 'Maximized') { $script:DragOrigin = $e.GetPosition($win); return }
        $win.DragMove()
    } catch {}
})
$win.Add_MouseLeftButtonUp({ $script:DragOrigin = $null })
$win.Add_MouseMove({
    param($s, $e)
    if ($null -eq $script:DragOrigin) { return }
    if ($e.LeftButton -ne 'Pressed' -or $win.WindowState -ne 'Maximized') { $script:DragOrigin = $null; return }
    $pt = $e.GetPosition($win)
    if ([Math]::Abs($pt.X - $script:DragOrigin.X) -lt [Windows.SystemParameters]::MinimumHorizontalDragDistance -and
        [Math]::Abs($pt.Y - $script:DragOrigin.Y) -lt [Windows.SystemParameters]::MinimumVerticalDragDistance) { return }
    $script:DragOrigin = $null
    try {
        $offset = $pt.X / $win.ActualWidth
        $screen = $win.PointToScreen($pt)
        $dip = [Windows.PresentationSource]::FromVisual($win).CompositionTarget.TransformFromDevice.Transform($screen)
        $win.WindowState = 'Normal'
        $win.Left = $dip.X - $offset * $win.Width
        $win.Top = $dip.Y - [Math]::Min($pt.Y, 32)
        $win.DragMove()
    } catch {}
})

function Invoke-Z2DeferredStartupInit {
    if ($script:DeferredInitDone) { return }
    $script:DeferredInitDone = $true

    # Ensure empty user list files exist (moved from service.bat for fast direct launch)
    try {
        $listsDir = Join-Path $Root 'lists'
        if (-not (Test-Path -LiteralPath $listsDir)) { [void][System.IO.Directory]::CreateDirectory($listsDir) }
        $u8nbLists = New-Object System.Text.UTF8Encoding($false)
        foreach ($ulName in @('list-general-user.txt', 'list-exclude-user.txt', 'ipset-exclude-user.txt', 'list-auto.txt')) {
            $ulPath = Join-Path $listsDir $ulName
            if (-not (Test-Path -LiteralPath $ulPath)) {
                [System.IO.File]::WriteAllText($ulPath, '', $u8nbLists)
            }
        }
    } catch {}

    # Lazy-load 3 runtime helpers after window is already visible
    [void](Ensure-Z2ScriptLoaded 'browser_helper.ps1' $true)
    [void](Ensure-Z2ScriptLoaded 'ai_bypass_helper.ps1' $true)
    [void](Ensure-Z2ScriptLoaded 'telemetry_helper.ps1' $false)
    Sync-Z2AiModeComboItems

    if ($trayOn -or $StartInTray) {
        Ensure-Z2TrayIcon
    }

    # Skip heavy background startup sync during -AutoStart (auto_setup.ps1 takes over immediately)
    if ($AutoStart) { return }

    $genCapture = $script:StartupGen
    $sRs = $null
    $sPs = $null
    try {
        $sPs = [System.Management.Automation.PowerShell]::Create()
        $sPs.RunspacePool = (Get-Z2RunspacePool -EnsureOpen)
        [void]$sPs.AddScript(({
            param($RootDir, $TrayEnabled)
            $ErrorActionPreference = 'SilentlyContinue'
            $res = [ordered]@{
                NlmNeedRestart = $false
                VpnIfNamesText = ''
                IpStamp        = 0L
                IpCount        = -1
                IpTxt          = ''
                BpAppliedNames = @()
                BpMissingNames = @()
                AnyQuicOff     = $false
                AnyDohOn       = $false
                AiState        = $null
                VpnInfo        = $null
                DiskSnap       = $null
            }
            try {
                . (Join-Path $RootDir 'utils\common.ps1')
                $isAdm = Test-Z2IsAdmin

                # 0. Remove Mark of the Web (Zone.Identifier) early if archive was unpacked via Explorer
                if (Get-Command Unblock-Z2ProjectFiles -ErrorAction SilentlyContinue) {
                    Unblock-Z2ProjectFiles $RootDir
                }
                if ($isAdm) { [void](Repair-Z2AutoUpdateIdleStop $RootDir) }

                # 1. Auto-sync WinDivert hardware interface filter (restart zapret only on UI thread after safety check)
                $vpnIfSyncFlag = Join-Path $RootDir 'utils\vpn_ifidx.enabled'
                $nlmHlpSync    = Join-Path $RootDir 'utils\nlm_helper.ps1'
                if ((Test-Path -LiteralPath $vpnIfSyncFlag) -and (Test-Path -LiteralPath $nlmHlpSync)) {
                    $global:LASTEXITCODE = 0
                    & $nlmHlpSync -Action sync -Root $RootDir | Out-Null
                    if ($LASTEXITCODE -eq 10 -and $isAdm) {
                        $res.NlmNeedRestart = $true
                    }
                    $vpnIfNamesP = Join-Path $RootDir 'utils\vpn_ifidx.names'
                    if (Test-Path -LiteralPath $vpnIfNamesP) {
                        $res.VpnIfNamesText = ([string](Get-Content -LiteralPath $vpnIfNamesP -Raw -Encoding UTF8 -ErrorAction SilentlyContinue)).Trim()
                    }
                }

                # 2. Count ipset-all.txt lines off UI thread
                $ipFile = Join-Path $RootDir 'lists\ipset-all.txt'
                if (Test-Path -LiteralPath $ipFile) {
                    $fiIp = Get-Item -LiteralPath $ipFile -ErrorAction SilentlyContinue
                    if ($null -ne $fiIp) {
                        $sz = $fiIp.Length
                        if ($sz -eq 0) {
                            $res.IpTxt = 'IPSet: ANY'
                        } elseif ($sz -ge 64) {
                            $c = 0
                            foreach ($ln in [System.IO.File]::ReadLines($ipFile)) {
                                if ($ln.Length -gt 0 -and $ln[0] -ne '#') { $c++ }
                            }
                            $res.IpStamp = $fiIp.LastWriteTimeUtc.Ticks
                            $res.IpCount = $c
                            $res.IpTxt   = if ($c -ge 1000) { "IPSet: $([Math]::Round($c / 1000.0, 1))k" } else { "IPSet: $c" }
                        } else {
                            $res.IpTxt = 'IPSet: NONE'
                        }
                    }
                } else {
                    $res.IpTxt = 'IPSet: нет'
                }

                # 3. Browser QUIC/DoH states
                $bhP = Join-Path $RootDir 'utils\browser_helper.ps1'
                if (Test-Path -LiteralPath $bhP) {
                    try {
                        . $bhP -Root $RootDir
                        $brAll  = @(Get-Z2BrowserStates)
                        $brAuto = @($brAll | Where-Object { $_.Kind -ne 'manual' })
                        $res.BpAppliedNames = @($brAuto | Where-Object { $_.QuicOff } | ForEach-Object { $_.Name })
                        $res.BpMissingNames = @($brAuto | Where-Object { -not $_.QuicOff } | ForEach-Object { $_.Name })
                        $res.AnyQuicOff     = ($res.BpAppliedNames.Count -gt 0)
                        $res.AnyDohOn       = (@($brAuto | Where-Object { $_.DohOn }).Count -gt 0)
                    } catch {}
                }

                # 4. AI Bypass state + active VPN info
                $aiP = Join-Path $RootDir 'utils\ai_bypass_helper.ps1'
                if (Test-Path -LiteralPath $aiP) {
                    try {
                        . $aiP -Root $RootDir
                        $res.AiState = Get-Z2AiBypassState $RootDir
                        if (Get-Command Get-Z2ActiveVpnInfo -ErrorAction SilentlyContinue) {
                            $res.VpnInfo = Get-Z2ActiveVpnInfo
                        }
                        if ($null -ne $res.AiState -and -not $res.AiState.Active -and (Get-Command Get-Z2AiPausedVpnSnapshot -ErrorAction SilentlyContinue)) {
                            $res.DiskSnap = Get-Z2AiPausedVpnSnapshot $RootDir
                        }
                    } catch {}
                }

                # 5. Folder icon check (only rebuilds if missing or ReadOnly attr lost)
                if ($RootDir -notmatch '^[A-Za-z]:\\$') {
                    $fIcoChk = Join-Path $RootDir 'utils\kotek_folder.ico'
                    $fIniChk = Join-Path $RootDir 'desktop.ini'
                    $rootDirAttr = [System.IO.FileAttributes]0
                    try { $rootDirAttr = (Get-Item -LiteralPath (Format-Z2DirNoSlash $RootDir) -Force).Attributes } catch {}
                    $hasRo = (($rootDirAttr -band [System.IO.FileAttributes]::ReadOnly) -ne 0)
                    if ((-not (Test-Path -LiteralPath $fIcoChk)) -or (-not (Test-Path -LiteralPath $fIniChk)) -or (-not $hasRo)) {
                        if (Get-Command Set-Z2DesktopAndFolderIcons -ErrorAction SilentlyContinue) {
                            Set-Z2DesktopAndFolderIcons $RootDir -FolderOnly
                        }
                    }
                }

                # 6. Tray startup scheduled task (skips rewrite if path already matches)
                if ($TrayEnabled -and $isAdm) {
                    [void](Register-Z2TrayStartupTask $RootDir)
                }
            } catch {}
            return $res
        }).ToString(), $true)
        [void]$sPs.AddParameter('RootDir', $Root)
        [void]$sPs.AddParameter('TrayEnabled', [bool]$trayOn)
        $sAr = $sPs.BeginInvoke()
        $script:StartupBgPs = $sPs
        $script:StartupBgRs = $sRs
        $script:StartupBgAr = $sAr

        $tSt = New-Object System.Windows.Threading.DispatcherTimer
        $tSt.Interval = [TimeSpan]::FromMilliseconds(80)
        $tSt.Tag = @{ Ar = $sAr; Ps = $sPs; Rs = $sRs; Gen = $genCapture; StartedAt = [DateTime]::UtcNow }
        $script:StartupBgTimer = $tSt
        $tSt.Add_Tick({
            param($s, $e)
            $st = $s.Tag
            if ($null -eq $st) { $s.Stop(); return }
            $timedOut = (([DateTime]::UtcNow - $st.StartedAt).TotalSeconds -ge 30)
            if (-not $st.Ar.IsCompleted -and -not $timedOut) { return }
            $s.Stop()
            $resObj = $null
            $deferDispose = $false
            try {
                if ($timedOut -and -not $st.Ar.IsCompleted) {
                    try { [void]$st.Ps.BeginStop($null, $null) } catch {}
                    $deferDispose = $true
                } else {
                    $outC = $st.Ps.EndInvoke($st.Ar)
                    if ($null -ne $outC -and $outC.Count -gt 0) { $resObj = $outC[0] }
                }
            } catch {} finally {
                if ($deferDispose) {
                    $script:DyingBgList.Add(@{ Ps = $st.Ps; Rs = $st.Rs })
                } else {
                    try { $st.Ps.Dispose() } catch {}
                    if ($null -ne $st.Rs) { try { $st.Rs.Close(); $st.Rs.Dispose() } catch {} }
                }
                $s.Tag = $null
                if ([object]::ReferenceEquals($script:StartupBgTimer, $s)) { $script:StartupBgTimer = $null }
                if ([object]::ReferenceEquals($script:StartupBgPs, $st.Ps)) { $script:StartupBgPs = $null }
                if ([object]::ReferenceEquals($script:StartupBgRs, $st.Rs)) { $script:StartupBgRs = $null }
                $script:StartupBgAr = $null
            }

            # Ignore stale result if user already clicked an action or triggered Refresh-Dashboard
            if ($null -eq $resObj -or $st.Gen -ne $script:StartupGen) { return }

            try {
                $bc = $script:BrushConv
                if ($resObj.IpCount -ge 0) {
                    $script:CachedIpStamp = $resObj.IpStamp
                    $script:CachedIpCount = $resObj.IpCount
                }
                Load-UdpFakes $script:LastUdpFakeName

                if ($resObj.VpnIfNamesText -and $ChkNlmVpn.IsChecked) {
                    $cleanNms = @($resObj.VpnIfNamesText -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                    if ($cleanNms.Count -gt 0) {
                        $shortNms = if ($cleanNms.Count -gt 2) { ($cleanNms[0..1] -join ', ') + " и ещё $($cleanNms.Count - 2)" } else { ($cleanNms -join ', ') }
                        $TxtNlmStatus.Text = "Обход на: $shortNms (все VPN исключены)"
                        $TxtNlmStatus.ToolTip = "Интерфейсы обхода WinDivert: $($cleanNms -join ', ')"
                        $TxtNlmStatus.Foreground = $bc.ConvertFromString($AccentLightHex)
                    }
                }

                # Browser fix UI
                $bpAppliedNames = @($resObj.BpAppliedNames)
                $bpMissingNames = @($resObj.BpMissingNames)
                $anyQuicOff = [bool]$resObj.AnyQuicOff
                $anyDohOn   = [bool]$resObj.AnyDohOn
                if ($null -ne $ChkBrowserQuic) { $ChkBrowserQuic.IsChecked = $anyQuicOff }
                if ($bpAppliedNames.Count -gt 0) {
                    if ($bpMissingNames.Count -gt 0) {
                        $totBr = $bpAppliedNames.Count + $bpMissingNames.Count
                        $TxtBrowserFixState.Text = "QUIC выкл: $($bpAppliedNames -join ', ')  ·  Без фикса: $($bpMissingNames -join ', ')"
                        $TxtBrowserFixState.Foreground = $bc.ConvertFromString('#D9B066')
                        if ($null -ne $TxtBrowserFixBadge) { $TxtBrowserFixBadge.Text = "$($bpAppliedNames.Count) из $totBr"; $TxtBrowserFixBadge.Foreground = $bc.ConvertFromString('#D9B066') }
                        if ($null -ne $BdBrowserFixBadge)  { $BdBrowserFixBadge.Background = $bc.ConvertFromString('#2B2518') }
                    } else {
                        $TxtBrowserFixState.Text = "QUIC выкл для: $($bpAppliedNames -join ', ')"
                        $TxtBrowserFixState.Foreground = $bc.ConvertFromString($AccentLightHex)
                        if ($null -ne $TxtBrowserFixBadge) { $TxtBrowserFixBadge.Text = "Применён ($($bpAppliedNames.Count))"; $TxtBrowserFixBadge.Foreground = $bc.ConvertFromString($AccentLightHex) }
                        if ($null -ne $BdBrowserFixBadge)  { $BdBrowserFixBadge.Background = $bc.ConvertFromString($AccentSoftHex) }
                    }
                } else {
                    $TxtBrowserFixState.Text = 'Переводит браузеры на обычный протокол TCP — помогает с YouTube и смайлами 7TV'
                    $TxtBrowserFixState.Foreground = $bc.ConvertFromString('#9CA3AF')
                    if ($null -ne $TxtBrowserFixBadge) { $TxtBrowserFixBadge.Text = 'Выключен'; $TxtBrowserFixBadge.Foreground = $bc.ConvertFromString('#9CA3AF') }
                    if ($null -ne $BdBrowserFixBadge)  { $BdBrowserFixBadge.Background = $bc.ConvertFromString($accPal.SurfaceHigh) }
                }

                # AI bypass card + WakeTimer VPN state
                $aiSt = $resObj.AiState
                if ($null -ne $aiSt -and $null -ne $TxtAiStatusLine) {
                    if ($null -ne $CmbAiMode) {
                        $script:SuppressAiModeEvent = $true
                        try {
                            $aIdx = [Array]::IndexOf([string[]]$script:AiModeKeys, [string]$aiSt.Mode)
                            if ($aIdx -lt 0) { $aIdx = 0 }
                            $CmbAiMode.SelectedIndex = $aIdx
                        } catch {} finally {
                            $script:SuppressAiModeEvent = $false
                        }
                    }
                    $selSvcList = @($aiSt.Services)
                    $script:AiAppliedServicesStr = ($selSvcList -join ',')
                    $script:AiNeedsRestart = $false
                    foreach ($sid in @($script:AiServiceCheckMap.Keys)) {
                        $chk = $script:AiServiceCheckMap[$sid]
                        if ($null -ne $chk) { $chk.IsChecked = ($selSvcList -contains $sid) }
                    }
                    if ($null -ne $PnlAiPendingApply) { $PnlAiPendingApply.Visibility = 'Collapsed' }
                    Update-Z2AiSpecialHints
                    $vpnNowAi = $resObj.VpnInfo
                    $isFullVpnNow = ($null -ne $vpnNowAi -and [bool]$vpnNowAi.IsFullTunnel)
                    $script:LastFullVpnState = $isFullVpnNow
                    $script:AiBypassActiveNow = [bool]$aiSt.Active
                    if ($aiSt.Active) {
                        $script:AiPausedByVpn     = $false
                        $script:AiPausedByVpnInfo = $null
                        if (Get-Command Clear-Z2AiPausedVpnSnapshot -ErrorAction SilentlyContinue) {
                            Clear-Z2AiPausedVpnSnapshot $Root
                        }
                        $warnDoh = if ($anyDohOn) { ' · ⚠ DoH браузера мешает' } else { '' }
                        $warnVpn = if ($isFullVpnNow) { " · ⚠ полный VPN ($($vpnNowAi.Label)) — возможен двойной прокси" } else { '' }
                        $TxtAiStatusLine.Text = "Включён · $($aiSt.ActiveName) · $($aiSt.ServicesLabel) ($($aiSt.RuleCount) доменов)$warnDoh$warnVpn"
                        $TxtAiStatusLine.Foreground = if ($anyDohOn -or $isFullVpnNow) { $bc.ConvertFromString('#D9B066') } else { $bc.ConvertFromString($AccentLightHex) }
                        if ($null -ne $BtnAiToggle) { $BtnAiToggle.IsChecked = $true }
                    } else {
                        if (-not $script:AiPausedByVpn -and $null -ne $resObj.DiskSnap) {
                            $script:AiPausedByVpn = $true
                            $script:AiPausedByVpnInfo = @{
                                Domains = [string[]]@($resObj.DiskSnap.Domains)
                                Ips     = [string[]]@($resObj.DiskSnap.Ips)
                            }
                        }
                        if ($script:AiPausedByVpn) {
                            $vpnLblP = if ($isFullVpnNow) { $vpnNowAi.Label } else { 'VPN' }
                            $TxtAiStatusLine.Text = "На паузе (активен $vpnLblP) · вернётся сам после отключения VPN"
                            $TxtAiStatusLine.Foreground = $bc.ConvertFromString('#D9B066')
                            if ($null -ne $BtnAiToggle) { $BtnAiToggle.IsChecked = $true }
                        } else {
                            $TxtAiStatusLine.Text = if ($aiSt.ServicesLabel -and $aiSt.ServicesLabel -ne 'не выбрано') { "Выключен · выбрано: $($aiSt.ServicesLabel)" } else { 'Выключен' }
                            $TxtAiStatusLine.Foreground = $bc.ConvertFromString('#9CA3AF')
                            if ($null -ne $BtnAiToggle) { $BtnAiToggle.IsChecked = $false }
                        }
                    }
                }

                # Populate strategies list & quick-select ComboBox
                if ($script:CurrentItems.Count -eq 0) {
                    Load-Strategies $script:CurrentTab
                }

                # Restart zapret after nlm_helper sync ONLY if idle and no active task/watched proc
                if ($resObj.NlmNeedRestart -and -not $script:BgOpBusy -and ($null -eq $script:WatchedProc -or $script:WatchedProc.HasExited)) {
                    Invoke-Z2BgUiWork {
                        $sZSync = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
                        if ($null -eq $sZSync) { return @{ Ok = $true; Restarted = $false } }
                        try {
                            if ($sZSync.Status -eq 'Running') {
                                Restart-Service -Name 'zapret' -Force -ErrorAction Stop
                                return @{ Ok = $true; Restarted = $true }
                            }
                            return @{ Ok = $true; Restarted = $false }
                        } catch {
                            return @{ Ok = $false; Restarted = $false }
                        } finally {
                            try { $sZSync.Dispose() } catch {}
                        }
                    } @{} {
                        param($res, $err)
                        $r = if ($res -is [System.Collections.IList] -and $res.Count -gt 0) { $res[0] } else { $res }
                        if ($null -ne $r -and -not $r.Ok) {
                            Show-Toast 'Не удалось перезапустить службу zapret после обновления фильтра VPN.' $true
                        }
                    } 20
                }
            } catch {}
        })
        $tSt.Start()
    } catch {
        if ($null -ne $sPs) { try { $sPs.Dispose() } catch {} }
        if ($null -ne $sRs) { try { $sRs.Close(); $sRs.Dispose() } catch {} }
    }
}

Register-Z2WindowFit $win
Update-Z2ResponsiveLayout

if ($startHidden) {
    Ensure-Z2TrayIcon
    $win.ShowInTaskbar = $false
    $script:CatTimer.Stop()
    Apply-Z2WinterMode
} else {
    $win.Show()
    Apply-Z2WinterMode
}

# One-shot deferred startup timer (50 ms): guarantees init in BOTH windowed and -StartInTray modes
$script:DeferredInitTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:DeferredInitTimer.Interval = [TimeSpan]::FromMilliseconds(50)
$script:DeferredInitTimer.Add_Tick({
    param($s, $e)
    try { $s.Stop() } catch {}
    $script:DeferredInitTimer = $null
    Invoke-Z2DeferredStartupInit
})
$script:DeferredInitTimer.Start()

[void]$script:WpfApp.Run()
Stop-Z2StartupBgWork
$script:WakeTimer.Stop()
if ($null -ne $script:VpnBgPs) {
    try { [void]$script:VpnBgPs.BeginStop($null, $null) } catch {}
    $script:VpnBgPs = $null
    $script:VpnBgRs = $null
    $script:VpnBgAr = $null
}
if ($null -ne $script:HealthCheckTimer) {
    try { $script:HealthCheckTimer.Stop() } catch {}
}
if ($null -ne $script:HealthBgProc) {
    try { if (-not $script:HealthBgProc.HasExited) { $script:HealthBgProc.Kill(); [void]$script:HealthBgProc.WaitForExit(500) } } catch {}
    try { $script:HealthBgProc.Dispose() } catch {}
    $script:HealthBgProc = $null
}
if ($script:HealthBgOutFile -and (Test-Path -LiteralPath $script:HealthBgOutFile -PathType Leaf)) {
    Remove-Item -LiteralPath $script:HealthBgOutFile -Force -ErrorAction SilentlyContinue
}
if ($null -ne $script:AgReleaseTimer) { $script:AgReleaseTimer.Stop() }
if ($script:AgRelease.Client) { try { $script:AgRelease.Client.Dispose() } catch {} }
if ($null -ne $script:AgAutoPatchTimer) {
    try { $script:AgAutoPatchTimer.Stop() } catch {}
}
if ($null -ne $script:AgBgProc) {
    try { if (-not $script:AgBgProc.HasExited) { $script:AgBgProc.Kill(); [void]$script:AgBgProc.WaitForExit(500) } } catch {}
    try { $script:AgBgProc.Dispose() } catch {}
    $script:AgBgProc = $null
}
if ($script:AgBgOutFile -and (Test-Path -LiteralPath $script:AgBgOutFile -PathType Leaf)) {
    Remove-Item -LiteralPath $script:AgBgOutFile -Force -ErrorAction SilentlyContinue
}
$script:CatTimer.Stop()
if ($null -ne $script:SnowTimer) { try { $script:SnowTimer.Stop() } catch {} }
Dispose-Z2TrayIcon
Clear-Z2WindowDarkBackground
if ($null -ne $script:ShowWindowEvent) {
    try { $script:ShowWindowEvent.Dispose() } catch {}
    $script:ShowWindowEvent = $null
}
Exit-Z2GuiMutex
