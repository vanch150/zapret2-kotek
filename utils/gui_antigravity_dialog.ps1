# Zapret2 Kotek — Antigravity overview and optional module wizard
. (Join-Path $PSScriptRoot 'antigravity_status.ps1')

function Find-Z2AntigravityModuleScript([string]$Root) {
    $modRoot = Join-Path $Root 'modules'
    if (-not (Test-Path -LiteralPath $modRoot -PathType Container)) { return '' }
    $direct = Join-Path $modRoot 'antigravity\antigravity_helper.ps1'
    if (Test-Path -LiteralPath $direct -PathType Leaf) { return $direct }
    foreach ($f in (Get-ChildItem -LiteralPath $modRoot -Recurse -Filter 'antigravity_helper.ps1' -File -ErrorAction SilentlyContinue)) {
        return $f.FullName
    }
    return ''
}

function Find-Z2AntigravityExe {
    $standard = Join-Path $env:LOCALAPPDATA 'Programs\antigravity\Antigravity.exe'
    if (Test-Path -LiteralPath $standard -PathType Leaf) { return $standard }
    $roots = New-Object System.Collections.Generic.List[string]
    foreach ($cand in @(
        (Join-Path $env:LOCALAPPDATA 'Programs'),
        $env:LOCALAPPDATA,
        $env:ProgramFiles,
        ${env:ProgramFiles(x86)},
        (Join-Path $env:USERPROFILE 'scoop\apps')
    )) {
        if ($cand -and (Test-Path -LiteralPath $cand -PathType Container)) { $roots.Add($cand) }
    }
    foreach ($regRoot in @(
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )) {
        foreach ($item in (Get-ItemProperty -Path $regRoot -ErrorAction SilentlyContinue)) {
            if ($item.DisplayName -and ($item.DisplayName -match '(?i)Antigravity')) {
                if ($item.InstallLocation -and (Test-Path -LiteralPath $item.InstallLocation -PathType Container)) {
                    $roots.Add($item.InstallLocation)
                }
                if ($item.DisplayIcon) {
                    $ic = ([string]$item.DisplayIcon).Split(',')[0].Trim().Trim('"')
                    if ($ic -match '(?i)\\Antigravity(?: IDE)?\.exe$' -and (Test-Path -LiteralPath $ic -PathType Leaf)) {
                        return [System.IO.Path]::GetFullPath($ic)
                    }
                }
            }
        }
    }
    $exeNames = @('Antigravity.exe', 'Antigravity IDE.exe')
    foreach ($r in @($roots | Select-Object -Unique)) {
        foreach ($en in $exeNames) {
            $p1 = Join-Path $r $en
            if (Test-Path -LiteralPath $p1 -PathType Leaf) { return [System.IO.Path]::GetFullPath($p1) }
        }
        foreach ($sub in (Get-ChildItem -LiteralPath $r -Directory -Filter '*Antigravity*' -ErrorAction SilentlyContinue)) {
            foreach ($en in $exeNames) {
                $p2 = Join-Path $sub.FullName $en
                if (Test-Path -LiteralPath $p2 -PathType Leaf) { return [System.IO.Path]::GetFullPath($p2) }
                $p3 = Join-Path $sub.FullName ("current\$en")
                if (Test-Path -LiteralPath $p3 -PathType Leaf) { return [System.IO.Path]::GetFullPath($p3) }
            }
        }
    }
    return ''
}

function Start-Z2AgAsyncCmd([string]$ScriptPath, [string]$ActionArgs, [hashtable]$EnvVars = $null) {
    $outFile = Join-Path $env:TEMP ("z2_ag_out_" + [Guid]::NewGuid().ToString('N').Substring(0, 8) + ".txt")
    $escScript = $ScriptPath.Replace("'", "''")
    $escOut    = $outFile.Replace("'", "''")
    $innerCmd  = "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; `$OutputEncoding=[System.Text.Encoding]::UTF8; `$ec = 0; `$LASTEXITCODE = 0; try { & '$escScript' -Action $ActionArgs *>&1 | Out-File -LiteralPath '$escOut' -Encoding UTF8 -Width 4096; if (`$LASTEXITCODE) { `$ec = [int]`$LASTEXITCODE } } catch { (`$_.Exception.Message | Out-File -LiteralPath '$escOut' -Append -Encoding UTF8 -Width 4096); `$ec = 1 }; exit `$ec"
    $b64 = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($innerCmd))
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -EncodedCommand $b64"
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    if ($null -ne $EnvVars) {
        foreach ($ek in $EnvVars.Keys) {
            $psi.EnvironmentVariables[[string]$ek] = [string]$EnvVars[$ek]
        }
    }
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    [void]$proc.Start()
    return [PSCustomObject]@{ Proc = $proc; OutFile = $outFile }
}

function Show-Z2AgPasswordDialog($OwnerWin, [string]$Title, [string]$Prompt, [string]$AccentHex = '#9FC7B8', [int]$MinLen = 1) {
    $pal = Get-Z2AccentPalette $AccentHex
    $fgAccent = $pal.Fg
    $stylesXml = if (Get-Command Get-Z2DialogStyles -ErrorAction SilentlyContinue) { Get-Z2DialogStyles $AccentHex } else { '' }
    $pwXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="" Width="440" SizeToContent="Height" ResizeMode="NoResize"
        WindowStartupLocation="CenterOwner"
        Background="$($pal.SurfaceBg)" Foreground="#E5E7EB"
        FontFamily="Segoe UI Variable, Segoe UI, Arial">
    <Window.Resources>
        <ResourceDictionary>
            <!--Z2STYLES-->
        </ResourceDictionary>
    </Window.Resources>
    <StackPanel Margin="20,18,20,18">
        <TextBlock x:Name="TxtPwPrompt" Text="" FontSize="13" TextWrapping="Wrap" Margin="0,0,0,10"/>
        <Border Background="$($pal.SurfaceSubtle)" BorderBrush="$($pal.BorderSubtle)" BorderThickness="1" CornerRadius="8" Padding="2">
            <PasswordBox x:Name="PwdBox" FontSize="14" Padding="8,6" Background="Transparent" BorderThickness="0" Foreground="#F1F3F5" CaretBrush="#F1F3F5"/>
        </Border>
        <TextBlock x:Name="TxtPwErr" Text="" FontSize="12" TextWrapping="Wrap" Foreground="#F69A9A" Margin="0,6,0,0" Visibility="Collapsed"/>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
            <Button x:Name="BtnPwCancel" Content="Отмена" Style="{StaticResource Z2DlgSecBtn}" IsCancel="True" Margin="0,0,8,0"/>
            <Button x:Name="BtnPwOk" Content="Продолжить" Style="{StaticResource Z2DlgPrimaryBtn}" IsDefault="True"/>
        </StackPanel>
    </StackPanel>
</Window>
"@
    $pwXaml = $pwXaml.Replace('<!--Z2STYLES-->', $stylesXml)
    [xml]$pwXml = $pwXaml
    $pwReader = New-Object System.Xml.XmlNodeReader $pwXml
    $w = [Windows.Markup.XamlReader]::Load($pwReader)
    $w.Title = $Title
    Set-Z2DialogChrome -Dialog $w -OwnerWin $OwnerWin

    $lbl = $w.FindName('TxtPwPrompt')
    $pb = $w.FindName('PwdBox')
    $errLbl = $w.FindName('TxtPwErr')
    $btnOk = $w.FindName('BtnPwOk')
    $lbl.Text = $Prompt
    $bc = New-Object System.Windows.Media.BrushConverter
    if ($null -ne $btnOk -and $fgAccent) {
        try { $btnOk.Foreground = $bc.ConvertFromString($fgAccent) } catch {}
    }

    $ctx = [PSCustomObject]@{ Win = $w; Box = $pb; Err = $errLbl; MinLen = $MinLen; Value = '' }
    $btnOk.Tag = $ctx
    $btnOk.Add_Click({
        param($sender, $e)
        $c = $sender.Tag
        $v = [string]$c.Box.Password
        if ([string]::IsNullOrWhiteSpace($v) -or $v.Length -lt $c.MinLen) {
            $c.Err.Text = if ([string]::IsNullOrWhiteSpace($v)) { 'Пароль не может быть пустым или состоять из пробелов.' } else { "Минимальная длина пароля в символах — $($c.MinLen)." }
            $c.Err.Visibility = [System.Windows.Visibility]::Visible
            return
        }
        $c.Value = $v
        $c.Win.DialogResult = $true
        $c.Win.Close()
    })

    if ($w.Tag -is [hashtable]) {
        $w.Tag['Box'] = $pb
    } else {
        $w.Tag = @{ Box = $pb }
    }
    $w.Add_ContentRendered({ param($s, $e) try { if ($s.Tag -is [hashtable] -and $null -ne $s.Tag['Box']) { [void]$s.Tag['Box'].Focus() } } catch {} })
    $w.Add_Closed({
        param($s, $e)
        try {
            if ($s.Tag -is [hashtable] -and $s.Tag.ContainsKey('Hwnd') -and $s.Tag['Hwnd'] -ne [IntPtr]::Zero) {
                if (Get-Command Unregister-Z2WindowDarkBackground -ErrorAction SilentlyContinue) {
                    Unregister-Z2WindowDarkBackground $s.Tag['Hwnd']
                }
                $s.Tag['Hwnd'] = [IntPtr]::Zero
            }
        } catch {}
    })

    $ok = $w.ShowDialog()
    if ($ok -eq $true) { return $ctx.Value }
    return ''
}

function Expand-Z2AntigravityZipSafe([string]$ZipPath, [string]$DestDir) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    $destFull = [System.IO.Path]::GetFullPath($DestDir).TrimEnd('\', '/')
    $destPrefix = $destFull + [System.IO.Path]::DirectorySeparatorChar
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        $fileEntries = New-Object System.Collections.Generic.List[object]
        $helperPaths = New-Object System.Collections.Generic.List[string]
        foreach ($e in $zip.Entries) {
            $norm = ([string]$e.FullName).Replace('\', '/').TrimStart('/')
            if (-not $norm -or $norm.EndsWith('/')) { continue }
            $fileEntries.Add([PSCustomObject]@{ Entry = $e; Norm = $norm })
            if ([System.IO.Path]::GetFileName($norm) -ieq 'antigravity_helper.ps1') {
                $helperPaths.Add($norm)
            }
        }
        if ($helperPaths.Count -eq 0) {
            return $false
        }
        # Strip common wrapper directory (e.g., GitHub source archive kotek-antigravity-helper-main/)
        $stripPrefix = ''
        $hp = $helperPaths[0]
        $slashIdx = $hp.LastIndexOf('/')
        if ($slashIdx -gt 0) {
            $candPrefix = $hp.Substring(0, $slashIdx + 1)
            $allMatch = $true
            foreach ($fe in $fileEntries) {
                if (-not $fe.Norm.StartsWith($candPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $allMatch = $false; break
                }
            }
            if ($allMatch) { $stripPrefix = $candPrefix }
        }

        # Validate every destination path stays strictly inside $DestDir (Zip-Slip protection)
        $plan = New-Object System.Collections.Generic.List[object]
        foreach ($fe in $fileEntries) {
            $rel = if ($stripPrefix) { $fe.Norm.Substring($stripPrefix.Length) } else { $fe.Norm }
            if (-not $rel) { continue }
            $targetPath = [System.IO.Path]::GetFullPath((Join-Path $destFull ($rel -replace '/', '\')))
            if (-not $targetPath.StartsWith($destPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "Небезопасный путь в архиве: $($fe.Norm)"
            }
            $plan.Add([PSCustomObject]@{ Entry = $fe.Entry; Target = $targetPath })
        }

        if (-not (Test-Path -LiteralPath $destFull -PathType Container)) {
            [void][System.IO.Directory]::CreateDirectory($destFull)
        }
        foreach ($item in $plan) {
            $parent = [System.IO.Path]::GetDirectoryName($item.Target)
            if ($parent -and -not (Test-Path -LiteralPath $parent -PathType Container)) {
                [void][System.IO.Directory]::CreateDirectory($parent)
            }
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($item.Entry, $item.Target, $true)
        }
        return $true
    } finally {
        $zip.Dispose()
    }
}

function Get-Z2DownloadsDir {
    try {
        $usf = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -ErrorAction SilentlyContinue
        $raw = if ($null -ne $usf) { [string]$usf.'{374DE290-123F-4565-9164-39C4925E467B}' } else { '' }
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            $exp = [Environment]::ExpandEnvironmentVariables($raw)
            if (Test-Path -LiteralPath $exp -PathType Container) { return $exp }
        }
    } catch {}
    try {
        $sf = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders' -ErrorAction SilentlyContinue
        $raw2 = if ($null -ne $sf) { [string]$sf.'{374DE290-123F-4565-9164-39C4925E467B}' } else { '' }
        if (-not [string]::IsNullOrWhiteSpace($raw2) -and (Test-Path -LiteralPath $raw2 -PathType Container)) { return $raw2 }
    } catch {}
    $fb = Join-Path $env:USERPROFILE 'Downloads'
    if (Test-Path -LiteralPath $fb -PathType Container) { return $fb }
    return $env:USERPROFILE
}

function Show-Z2AntigravityDialog([string]$Root, $OwnerWin, [string]$AccentHex = '#9FC7B8') {
    if (-not (Get-Command Get-Z2DialogStyles -ErrorAction SilentlyContinue)) {
        $commonPath = Join-Path $Root 'utils\common.ps1'
        if (Test-Path -LiteralPath $commonPath) { . $commonPath }
    }
    if (-not (Get-Command Get-Z2AiBypassState -ErrorAction SilentlyContinue) -or -not (Get-Command Get-Z2AiBypassConf -ErrorAction SilentlyContinue)) {
        $aiHelperPath = Join-Path $Root 'utils\ai_bypass_helper.ps1'
        if (Test-Path -LiteralPath $aiHelperPath) {
            try { . $aiHelperPath -Root $Root } catch {}
        }
    }
    $pal        = Get-Z2AccentPalette $AccentHex
    $accent     = $pal.Accent
    $accentText = $pal.Text
    $releaseUrl = 'https://github.com/vanch150/kotek-antigravity-helper/releases/latest'

    $dlgXamlStr = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Google Antigravity — Zapret2 Kotek"
        Width="820" Height="680" MinWidth="720" MinHeight="600"
        WindowStartupLocation="CenterOwner" ResizeMode="CanResize"
        Background="#121316" Foreground="#D4D7DD" FontFamily="Segoe UI Variable, Segoe UI, Arial">
    <Window.Resources>
        <!--Z2STYLES-->
    </Window.Resources>

    <Grid Margin="20,18">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- Stepper Header (clickable step pills) -->
        <StackPanel Grid.Row="0" Margin="0,0,0,14">
            <TextBlock Text="Google Antigravity" FontSize="19" FontWeight="SemiBold" Foreground="#F1F3F5"/>
            <Grid x:Name="AgSteps" Margin="0,10,0,0">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Border x:Name="PillStep1" Grid.Column="0" Background="{StaticResource AccentSoftBrush}" BorderThickness="0" CornerRadius="8" Padding="8,7" Margin="0,0,6,0" Cursor="Hand" ToolTip="Перейти к настройке SmartDNS / сети">
                    <TextBlock x:Name="LblPill1" Text="1. Сеть" FontSize="12" FontWeight="SemiBold" Foreground="{StaticResource AccentTextBrush}" HorizontalAlignment="Center"/>
                </Border>
                <Border x:Name="PillStep2" Grid.Column="1" Background="{StaticResource SurfaceSubtleBrush}" BorderThickness="0" CornerRadius="8" Padding="8,7" Margin="0,0,6,0" Cursor="Hand" ToolTip="Перейти к установке или обновлению модуля Helper">
                    <TextBlock x:Name="LblPill2" Text="2. Модуль" FontSize="12" Foreground="#8A91A0" HorizontalAlignment="Center"/>
                </Border>
                <Border x:Name="PillStep3" Grid.Column="2" Background="{StaticResource SurfaceSubtleBrush}" BorderThickness="0" CornerRadius="8" Padding="8,7" Margin="0,0,6,0" Cursor="Hand" ToolTip="Перейти к патчу, входу AI Pro и сессиям">
                    <TextBlock x:Name="LblPill3" Text="3. Патч и вход" FontSize="12" Foreground="#8A91A0" HorizontalAlignment="Center"/>
                </Border>
                <Border x:Name="PillStep4" Grid.Column="3" Background="{StaticResource SurfaceSubtleBrush}" BorderThickness="0" CornerRadius="8" Padding="8,7" Cursor="Hand" ToolTip="Перейти к обзору статуса и запуску">
                    <TextBlock x:Name="LblPill4" Text="4. Обзор" FontSize="12" Foreground="#8A91A0" HorizontalAlignment="Center"/>
                </Border>
            </Grid>
        </StackPanel>

        <!-- Main Step Content Area -->
        <Border Grid.Row="1" Background="{StaticResource SurfaceCardBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="12" Padding="18,16" Margin="0,0,0,14">
            <Grid>
                <!-- PAGE 1: Network Bypass -->
                <StackPanel x:Name="PageStep1" Visibility="Visible">
                    <TextBlock Text="Шаг 1 · Сетевой обход (SmartDNS)" FontSize="16" FontWeight="SemiBold" Foreground="#F1F3F5"/>
                    <TextBlock Text="SmartDNS меняет сетевые настройки для доменов Antigravity. Доступ к сервису зависит от выбранного аккаунта Google." FontSize="13" Foreground="#9CA3AF" Margin="0,6,0,14" TextWrapping="Wrap"/>

                    <Border Background="{StaticResource SurfaceSubtleBrush}" CornerRadius="10" Padding="14,12" Margin="0,0,0,14">
                        <StackPanel>
                            <TextBlock x:Name="TxtStep1Status" Text="Проверяю статус «Обхода ИИ»..." FontSize="14" FontWeight="SemiBold" Foreground="#D9B066" TextWrapping="Wrap"/>
                            <TextBlock x:Name="TxtStep1Sub" Text="" FontSize="12" Foreground="#9CA3AF" Margin="0,4,0,0" TextWrapping="Wrap"/>
                        </StackPanel>
                    </Border>

                    <StackPanel Orientation="Horizontal">
                        <Button x:Name="BtnStep1Enable" Content="Включить сетевой обход" Style="{StaticResource Z2DlgPrimaryBtn}" Margin="0,0,10,0"/>
                        <Button x:Name="BtnStep1SkipVpn" Content="У меня уже свой VPN →" Style="{StaticResource Z2DlgSecBtn}"/>
                    </StackPanel>
                    <TextBlock x:Name="TxtStep1Err" Text="" FontSize="12" Foreground="#F69A9A" Margin="0,10,0,0" TextWrapping="Wrap"/>
                </StackPanel>

                <!-- PAGE 2: Install Module -->
                <StackPanel x:Name="PageStep2" Visibility="Collapsed">
                    <TextBlock Text="Шаг 2 · Подключение Kotek Antigravity Helper" FontSize="16" FontWeight="SemiBold" Foreground="#F1F3F5"/>
                    <TextBlock Text="Модуль выпускается отдельно. Для запуска приложения и проверки входа достаточно встроенного обзора Kotek." FontSize="13" Foreground="#9CA3AF" Margin="0,6,0,14" TextWrapping="Wrap"/>

                    <Border Background="{StaticResource SurfaceSubtleBrush}" CornerRadius="10" Padding="14,12" Margin="0,0,0,14">
                        <StackPanel>
                            <TextBlock x:Name="TxtStep2Status" Text="Модуль пока не установлен" FontSize="14" FontWeight="SemiBold" Foreground="#D9B066" TextWrapping="Wrap"/>
                            <TextBlock x:Name="TxtStep2Path" Text="Ожидаю распаковку в modules\antigravity\ (проверяется автоматически)..." FontSize="12" Foreground="#9CA3AF" Margin="0,4,0,0" TextWrapping="Wrap"/>
                        </StackPanel>
                    </Border>

                    <StackPanel Orientation="Horizontal">
                        <Button x:Name="BtnStep2Download" Content="1. Скачать ZIP ↗" Style="{StaticResource Z2DlgPrimaryBtn}" Margin="0,0,8,0"/>
                        <Button x:Name="BtnStep2PickZip" Content="2. Указать ZIP..." Style="{StaticResource Z2DlgSecBtn}" Margin="0,0,8,0"/>
                        <Button x:Name="BtnStep2OpenDir" Content="Папка modules\" Style="{StaticResource Z2DlgSecBtn}"/>
                    </StackPanel>
                    <TextBlock x:Name="TxtStep2Msg" Text="" FontSize="12" Foreground="#9CA3AF" Margin="0,6,0,0" TextWrapping="Wrap"/>
                </StackPanel>

                <!-- PAGE 3: Apply Patch, Sign-In & Sessions (3 Clear Numbered Cards — zero random clicking) -->
                <Grid x:Name="PageStep3" Visibility="Collapsed">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition x:Name="RowStep3Log" Height="Auto"/>
                    </Grid.RowDefinitions>

                    <ScrollViewer Grid.Row="0" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Margin="0,0,0,8">
                        <StackPanel>
                            <Border x:Name="BdStep3DnsNote" Background="{StaticResource SurfaceSubtleBrush}" CornerRadius="8" Padding="10,7" Margin="0,0,0,6" Visibility="Collapsed">
                                <TextBlock Text="SmartDNS выключен (подходит со своим VPN) · к настройке SmartDNS можно перейти по вкладке «1. Сеть» сверху" FontSize="12" Foreground="#9CA3AF" TextWrapping="Wrap"/>
                            </Border>

                            <!-- Card 1: Patch & Launch (Single Primary CTA!) -->
                            <Border Background="{StaticResource SurfaceSubtleBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="10" Padding="12,7" Margin="0,0,0,6">
                                <StackPanel>
                                    <TextBlock Text="1. Патч приложения (с бэкапом *.agybak)" FontSize="14" FontWeight="SemiBold" Foreground="#F1F3F5"/>
                                    <TextBlock x:Name="TxtStep3ProcWarn" Text="Проверяю запущенные процессы Antigravity..." FontSize="12.5" Foreground="#9CA3AF" Margin="0,2,0,5" TextWrapping="Wrap"/>
                                    <WrapPanel Orientation="Horizontal" Margin="0,0,0,4">
                                        <Button x:Name="BtnStep3Patch" Content="Применить патч" Style="{StaticResource Z2DlgPrimaryBtn}" Margin="0,0,8,6"/>
                                        <Button x:Name="BtnStep3LaunchAg" Content="Запустить Antigravity" Style="{StaticResource Z2DlgSecBtn}" Visibility="Collapsed" Margin="0,0,8,6"/>
                                        <Button x:Name="BtnStep3CloseAg" Content="Закрыть Antigravity" Style="{StaticResource Z2DlgSecBtn}" Visibility="Collapsed" Margin="0,0,8,6"/>
                                        <Button x:Name="BtnStep3Status" Content="Статус патча" Style="{StaticResource Z2DlgSecBtn}" Margin="0,0,8,6"/>
                                        <Button x:Name="BtnStep3Restore" Content="Откатить (.agybak)" Style="{StaticResource Z2DlgSecBtn}" Margin="0,0,0,6"/>
                                    </WrapPanel>
                                    <Border Height="1" Background="{StaticResource BorderSubtleBrush}" Margin="0,1,0,5"/>
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="*"/>
                                            <ColumnDefinition Width="Auto"/>
                                        </Grid.ColumnDefinitions>
                                        <CheckBox x:Name="ChkAgAutoPatch" Grid.Column="0" Content="Авто-патч после обновлений" Style="{StaticResource Z2DlgCheckBox}" VerticalAlignment="Center" ToolTip="Фоновая проверка версии Helper на GitHub каждые 10 минут и автопатч при закрытом Antigravity"/>
                                        <Button x:Name="BtnStep3Shortcut" Grid.Column="1" Content="Ярлык с авто-патчем" Style="{StaticResource Z2DlgSecBtn}" Padding="11,5" FontSize="12" ToolTip="Создать на Рабочем столе ярлык «Antigravity (Котек)», который перед запуском IDE проверяет и при необходимости применяет патч"/>
                                    </Grid>
                                </StackPanel>
                            </Border>

                            <!-- Card 2: Google Account Sign-In Helpers -->
                            <Border x:Name="BdStep3LoginCard" Visibility="Collapsed" Background="{StaticResource SurfaceSubtleBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="10" Padding="12,7" Margin="0,0,0,6">
                                <StackPanel>
                                    <TextBlock Text="2. Вход в Google (если ошибка Select plan или завис вход)" FontSize="14" FontWeight="SemiBold" Foreground="#F1F3F5"/>
                                    <TextBlock Text="Для подписки Pro выбери «Вход AI Pro». Если вход завис, попробуй сброс через CLI." FontSize="12" Foreground="#9CA3AF" Margin="0,2,0,5" TextWrapping="Wrap"/>
                                    <WrapPanel Orientation="Horizontal">
                                        <Button x:Name="BtnStep3ProLogin" Content="Вход AI Pro (tier-fix)" Style="{StaticResource Z2DlgSecBtn}" BorderBrush="{StaticResource AccentBorderBrush}" BorderThickness="1" Foreground="{StaticResource AccentTextBrush}" Visibility="Collapsed" Margin="0,0,8,4" ToolTip="Вход для аккаунтов с подпиской Google AI Pro в обход ошибки Select plan (добавляет корневой CA mitmproxy в CurrentUser\Root для локального прокси входа)"/>
                                        <Button x:Name="BtnStep3CliLogin" Content="Сброс и вход через CLI" Style="{StaticResource Z2DlgSecBtn}" Visibility="Collapsed" Margin="0,0,8,4" ToolTip="Сбросить залипший кэш/токен входа и авторизоваться через официальный подписанный Google CLI"/>
                                        <Button x:Name="BtnStep3Diagnose" Content="Проверить вход" Style="{StaticResource Z2DlgSecBtn}" Visibility="Collapsed" Margin="0,0,0,4" ToolTip="Проверить итог последнего входа Google и наличие токена gemini:antigravity"/>
                                    </WrapPanel>
                                </StackPanel>
                            </Border>

                            <!-- Card 3: Session Backup & Transfer -->
                            <Border x:Name="BdStep3SessCard" Visibility="Collapsed" Background="{StaticResource SurfaceSubtleBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="10" Padding="12,7">
                                <StackPanel>
                                    <TextBlock Text="3. Сессия аккаунта (бэкап и перенос на другой ПК)" FontSize="14" FontWeight="SemiBold" Foreground="#F1F3F5"/>
                                    <TextBlock Text="Экспорт сохраняет сессию в зашифрованный файл .agysess для переноса на другой ПК." FontSize="12" Foreground="#9CA3AF" Margin="0,2,0,5" TextWrapping="Wrap"/>
                                    <WrapPanel Orientation="Horizontal">
                                        <Button x:Name="BtnStep3RestoreSess" Content="Вернуть из бэкапа" Style="{StaticResource Z2DlgSecBtn}" Visibility="Collapsed" Margin="0,0,8,4" ToolTip="Восстановить сохранённую рабочую сессию gemini:antigravity из защищённого локального бэкапа DPAPI"/>
                                        <Button x:Name="BtnStep3ExportSess" Content="Экспорт (.agysess)" Style="{StaticResource Z2DlgSecBtn}" Visibility="Collapsed" Margin="0,0,8,4" ToolTip="Зашифровать рабочую сессию gemini:antigravity паролем в файл .agysess для переноса на другой ПК"/>
                                        <Button x:Name="BtnStep3ImportSess" Content="Импорт (.agysess)" Style="{StaticResource Z2DlgSecBtn}" Visibility="Collapsed" Margin="0,0,0,4" ToolTip="Загрузить рабочую сессию из зашифрованного файла .agysess (с другого ПК) в обход экрана Select plan"/>
                                    </WrapPanel>
                                </StackPanel>
                            </Border>
                        </StackPanel>
                    </ScrollViewer>

                    <Grid Grid.Row="1" Margin="2,0,2,6">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock x:Name="TxtStep3Hint" Grid.Column="0" Text="" FontSize="12.5" FontWeight="SemiBold" Foreground="#9CA3AF" TextWrapping="Wrap" VerticalAlignment="Center"/>
                        <Button x:Name="BtnStep3CancelJob" Grid.Column="1" Content="Отмена" Style="{StaticResource Z2DlgSecBtn}" Padding="10,4" FontSize="12" Margin="8,0,0,0" Visibility="Collapsed"/>
                    </Grid>

                    <Border x:Name="BdAgLog" Grid.Row="2" Visibility="Collapsed" Height="138" Background="{StaticResource SurfaceSubtleBrush}" CornerRadius="10" Padding="10,8">
                        <TextBox x:Name="TxtAgLog" IsReadOnly="True" Background="Transparent" BorderThickness="0" Foreground="#CBD5E1" FontFamily="Consolas" FontSize="12" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" AcceptsReturn="True" Text="Выбери действие в карточках выше — результат появится здесь."/>
                    </Border>
                </Grid>

                <!-- Native overview is independent of the optional helper. -->
                <ScrollViewer x:Name="PageStep4" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                    <StackPanel>
                        <TextBlock x:Name="TxtStep4Title" FontSize="17" FontWeight="SemiBold" Foreground="{StaticResource AccentTextBrush}"/>
                        <TextBlock x:Name="TxtAgPath" ToolTip="{Binding Text, RelativeSource={RelativeSource Self}}" TextTrimming="CharacterEllipsis" Foreground="#9CA3AF" FontSize="12" Margin="0,4,0,14"/>

                        <!-- Card 1: Login Status -->
                        <Border Background="{StaticResource SurfaceSubtleBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="10" Padding="15,13" Margin="0,0,0,12">
                            <StackPanel>
                                <TextBlock Text="Вход в приложение" FontSize="14" FontWeight="SemiBold" Foreground="#F1F3F5"/>
                                <TextBlock x:Name="TxtAgLogin" FontSize="14" TextWrapping="Wrap" Foreground="#D4D7DD" Margin="0,6,0,6"/>
                                <TextBlock Text="Статус обновляется по журналу Antigravity. Kotek не сбрасывает сессию при запуске." FontSize="12" Foreground="#9CA3AF" TextWrapping="Wrap"/>
                                <WrapPanel Margin="0,12,0,0">
                                    <Button x:Name="BtnAgHelp" Content="Справка Google ↗" Style="{StaticResource Z2DlgSecBtn}" Margin="0,0,8,0"/>
                                    <Button x:Name="BtnAgCountry" Content="Страна аккаунта ↗" Style="{StaticResource Z2DlgSecBtn}"/>
                                </WrapPanel>
                            </StackPanel>
                        </Border>

                        <!-- Card 2: Helper Module Status & Updates -->
                        <Border Background="{StaticResource SurfaceSubtleBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="10" Padding="15,13">
                            <StackPanel>
                                <TextBlock Text="Kotek Antigravity Helper" Foreground="#F1F3F5" FontSize="14" FontWeight="SemiBold" Margin="0,0,0,6"/>
                                <TextBlock x:Name="TxtAgLocal" FontSize="13" Foreground="#D4D7DD" TextWrapping="Wrap"/>
                                <TextBlock x:Name="TxtAgRemote" FontSize="13" Foreground="#9CA3AF" TextWrapping="Wrap" Margin="0,5,0,8"/>
                                <TextBlock x:Name="TxtAgMonitor" FontSize="12" Foreground="#9CA3AF" TextWrapping="Wrap" Margin="0,0,0,10"/>
                                <WrapPanel>
                                    <Button x:Name="BtnAgCheck" Content="Проверить обновления" Style="{StaticResource Z2DlgSecBtn}" Margin="0,0,8,0"/>
                                    <Button x:Name="BtnAgReleases" Content="Выпуски на GitHub ↗" Style="{StaticResource Z2DlgSecBtn}"/>
                                </WrapPanel>
                            </StackPanel>
                        </Border>

                        <TextBlock x:Name="TxtAgLaunch" FontSize="13" Foreground="#D9B066" TextWrapping="Wrap" Margin="2,12,0,0"/>
                    </StackPanel>
                </ScrollViewer>
            </Grid>
        </Border>

        <!-- Wizard Navigation Footer -->
        <Grid Grid.Row="2">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Button x:Name="BtnWizBack" Grid.Column="0" Content="← Назад" Style="{StaticResource Z2DlgSecBtn}" Visibility="Collapsed"/>
            <StackPanel Grid.Column="2" Orientation="Horizontal">
                <Button x:Name="BtnWizCancel" Content="Закрыть" Style="{StaticResource Z2DlgSecBtn}" IsCancel="True" Margin="0,0,8,0"/>
                <Button x:Name="BtnWizNext" Content="Далее →" Style="{StaticResource Z2DlgPrimaryBtn}"/>
            </StackPanel>
        </Grid>
    </Grid>
</Window>
'@

    $dlgXamlStr = $dlgXamlStr.Replace('<!--Z2STYLES-->', (Get-Z2DialogStyles $accent))
    [xml]$dx = $dlgXamlStr
    $dr = New-Object System.Xml.XmlNodeReader $dx
    $dlg = $null
    try {
        $dlg = [Windows.Markup.XamlReader]::Load($dr)
    } finally {
        $dr.Close()
    }
    Set-Z2DialogChrome -Dialog $dlg -OwnerWin $OwnerWin

    $bc = New-Object System.Windows.Media.BrushConverter
    $PillStep1 = $dlg.FindName('PillStep1'); $LblPill1 = $dlg.FindName('LblPill1')
    $PillStep2 = $dlg.FindName('PillStep2'); $LblPill2 = $dlg.FindName('LblPill2')
    $PillStep3 = $dlg.FindName('PillStep3'); $LblPill3 = $dlg.FindName('LblPill3')
    $PillStep4 = $dlg.FindName('PillStep4'); $LblPill4 = $dlg.FindName('LblPill4')

    $PageStep1 = $dlg.FindName('PageStep1')
    $PageStep2 = $dlg.FindName('PageStep2')
    $PageStep3 = $dlg.FindName('PageStep3')
    $PageStep4 = $dlg.FindName('PageStep4')

    $TxtStep1Status   = $dlg.FindName('TxtStep1Status')
    $TxtStep1Sub      = $dlg.FindName('TxtStep1Sub')
    $BtnStep1Enable   = $dlg.FindName('BtnStep1Enable')
    $BtnStep1SkipVpn  = $dlg.FindName('BtnStep1SkipVpn')
    $TxtStep1Err      = $dlg.FindName('TxtStep1Err')

    $TxtStep2Status   = $dlg.FindName('TxtStep2Status')
    $TxtStep2Path     = $dlg.FindName('TxtStep2Path')
    $BtnStep2Download = $dlg.FindName('BtnStep2Download')
    $BtnStep2PickZip  = $dlg.FindName('BtnStep2PickZip')
    $BtnStep2OpenDir  = $dlg.FindName('BtnStep2OpenDir')
    $TxtStep2Msg      = $dlg.FindName('TxtStep2Msg')

    $BdStep3DnsNote   = $dlg.FindName('BdStep3DnsNote')
    $BdStep3LoginCard = $dlg.FindName('BdStep3LoginCard')
    $BdStep3SessCard  = $dlg.FindName('BdStep3SessCard')
    $TxtStep3ProcWarn = $dlg.FindName('TxtStep3ProcWarn')
    $BtnStep3Patch    = $dlg.FindName('BtnStep3Patch')
    $BtnStep3CloseAg  = $dlg.FindName('BtnStep3CloseAg')
    $BtnStep3LaunchAg = $dlg.FindName('BtnStep3LaunchAg')
    $BtnStep3Status      = $dlg.FindName('BtnStep3Status')
    $BtnStep3Diagnose    = $dlg.FindName('BtnStep3Diagnose')
    $BtnStep3ProLogin    = $dlg.FindName('BtnStep3ProLogin')
    $BtnStep3CliLogin    = $dlg.FindName('BtnStep3CliLogin')
    $BtnStep3RestoreSess = $dlg.FindName('BtnStep3RestoreSess')
    $BtnStep3ExportSess  = $dlg.FindName('BtnStep3ExportSess')
    $BtnStep3ImportSess  = $dlg.FindName('BtnStep3ImportSess')
    $BtnStep3Restore     = $dlg.FindName('BtnStep3Restore')
    $ChkAgAutoPatch   = $dlg.FindName('ChkAgAutoPatch')
    $BtnStep3Shortcut = $dlg.FindName('BtnStep3Shortcut')
    $TxtStep3Hint     = $dlg.FindName('TxtStep3Hint')
    $BtnStep3CancelJob = $dlg.FindName('BtnStep3CancelJob')
    $BdAgLog          = $dlg.FindName('BdAgLog')
    $TxtAgLog         = $dlg.FindName('TxtAgLog')
    $TxtStep4Title    = $dlg.FindName('TxtStep4Title')
    $AgSteps          = $dlg.FindName('AgSteps')
    $TxtAgPath        = $dlg.FindName('TxtAgPath')
    $TxtAgLogin       = $dlg.FindName('TxtAgLogin')
    $TxtAgLocal       = $dlg.FindName('TxtAgLocal')
    $TxtAgRemote      = $dlg.FindName('TxtAgRemote')
    $TxtAgMonitor     = $dlg.FindName('TxtAgMonitor')
    $TxtAgLaunch      = $dlg.FindName('TxtAgLaunch')
    $BtnAgCheck       = $dlg.FindName('BtnAgCheck')
    $BtnAgHelp        = $dlg.FindName('BtnAgHelp')
    $BtnAgCountry     = $dlg.FindName('BtnAgCountry')
    $BtnAgReleases    = $dlg.FindName('BtnAgReleases')

    $BtnWizBack   = $dlg.FindName('BtnWizBack')
    $BtnWizCancel = $dlg.FindName('BtnWizCancel')
    $BtnWizNext   = $dlg.FindName('BtnWizNext')
    if ($null -ne $TxtStep4Title) { $TxtStep4Title.Foreground = $bc.ConvertFromString($accentText) }

    $agAutoPatchFlag = Join-Path $Root 'utils\ag_autopatch.enabled'
    if ($null -ne $ChkAgAutoPatch) {
        $ChkAgAutoPatch.IsChecked = (Test-Path -LiteralPath $agAutoPatchFlag -PathType Leaf)
    }

    $state = [PSCustomObject]@{
        Step       = 4
        Exe        = Find-Z2AntigravityExe
        LogStamp   = -1
        Changed    = $false
        AiOk       = $false
        ModulePath = ''
        AgRunning  = $false
        Busy       = $false
        JobProc    = $null
        JobOutFile = ''
        JobKind    = ''
        JobAct     = ''
    }

    $pills = @($PillStep1, $PillStep2, $PillStep3, $PillStep4)
    $lbls  = @($LblPill1, $LblPill2, $LblPill3, $LblPill4)
    $pages = @($PageStep1, $PageStep2, $PageStep3, $PageStep4)

    $refreshOverview = {
        param([switch]$Force)
        if ($Force) { $state.Exe = Find-Z2AntigravityExe }
        $exe = $state.Exe
        $found = $exe -and [IO.File]::Exists($exe)
        $BtnWizNext.IsEnabled = [bool]$found
        if ($found) {
            $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe).ProductVersion -replace '^(\d+\.\d+\.\d+)\.0$','$1'
            $running = Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($exe)) -ErrorAction SilentlyContinue |
                Where-Object { $_.MainWindowHandle -ne 0 -and $_.Path -eq $exe } | Select-Object -First 1
            $caption = if ($running) { 'окно открыто' } else { 'окно закрыто' }
            $TxtStep4Title.Text = "Antigravity $version  ·  $caption"
            $TxtAgPath.Text = $exe
        } else {
            $TxtStep4Title.Text = 'Antigravity не найден'
            $TxtAgPath.Text = 'Установи приложение и нажми «Проверить обновления».'
        }
        $log = if (Get-Command Find-Z2AgLanguageServerLog -ErrorAction SilentlyContinue) { Find-Z2AgLanguageServerLog } else { Join-Path $env:APPDATA 'Antigravity\logs\language_server.log' }
        $stamp = [IO.File]::GetLastWriteTimeUtc($log).Ticks
        if ($Force -or $state.LogStamp -ne $stamp) {
            $status = Get-Z2AgLoginStatus $log
            $TxtAgLogin.Text = Get-Z2AgLoginMessage $status
            $color = switch ($status) {
                'success' { $accentText }
                'unknown' { '#CBD5E1' }
                default   { '#D9B066' }
            }
            $TxtAgLogin.Foreground = $bc.ConvertFromString($color)
            if ($status -ne 'unreadable') { $state.LogStamp = $stamp }
        }
        $state.ModulePath = Find-Z2AntigravityModuleScript $Root
        $info = Get-Z2AgModuleInfo $state.ModulePath
        $TxtAgLocal.Text = if (-not $state.ModulePath) {
            'Модуль не установлен. Запуск и проверка входа работают без него.'
        } else {
            $ver = if ($info.Version) { $info.Version } else { 'версия неизвестна' }
            $date = if ($info.Date) { $info.Date } else { 'нет данных' }
            "На этом ПК  ·  Helper $ver  ·  Сигнатуры $date"
        }
        $TxtAgMonitor.Text = if (-not $state.ModulePath) { '' }
            elseif ($ChkAgAutoPatch.IsChecked) { 'Сверка с GitHub каждые 10 минут, пока Kotek запущен. Файл сигнатур при сверке не меняется.' }
            else { 'Сверка с GitHub каждые 10 минут, пока открыт обзор. Файл сигнатур при сверке не меняется.' }
        if (-not ($state.ModulePath -or $Force -or $script:AgRelease)) {
            $TxtAgRemote.Text = 'При необходимости можно проверить версию модуля на GitHub.'
            return
        }
        $check = Update-Z2AgReleaseInfo -Force:$Force
        $BtnAgCheck.IsEnabled = -not $check.Client
        $TxtAgRemote.Text = if ($check.Client) {
            'Проверяю версию и список файлов на GitHub…'
        } elseif ($check.Failed) {
            'Не удалось проверить GitHub. Локальные файлы сохранены.'
        } else {
            $remote = $check.Latest
            $note = if (-not $info.Blob) { '' }
                    elseif ($info.Blob -eq $remote.Blob) { '  ·  Сигнатуры совпадают' }
                    else { '  ·  Файл сигнатур отличается' }
            $update = if ($info.Version -and [version]$remote.Version -gt [version]$info.Version) { 'Доступен ' } else { '' }
            "GitHub в $($check.Checked)  ·  ${update}Helper $($remote.Version)$note"
        }
    }

    $refreshChecks = {
        if ($state.Step -eq 4) { & $refreshOverview; return }
        # Step 1 check
        $state.AiOk = $false
        if (Get-Command Get-Z2AiBypassState -ErrorAction SilentlyContinue) {
            try {
                $aiSt = Get-Z2AiBypassState $Root
                if ($null -ne $aiSt -and $aiSt.Active -and (@($aiSt.Services) -contains 'antigravity')) {
                    $state.AiOk = $true
                    $TxtStep1Status.Text = "✓ Сетевой обход активен ($($aiSt.ActiveName))"
                    $TxtStep1Status.Foreground = $bc.ConvertFromString($accentText)
                    $TxtStep1Sub.Text = 'Домены Google Antigravity уже идут через SmartDNS. Можно переходить к Шагу 2.'
                    $BtnStep1Enable.Content = 'Перезапустить обход'
                } else {
                    $TxtStep1Status.Text = 'Сетевой обход Antigravity пока выключен'
                    $TxtStep1Status.Foreground = $bc.ConvertFromString('#D9B066')
                    $TxtStep1Sub.Text = 'Нажми кнопку ниже — Котек добавит Google Antigravity в «Обход ИИ» и включит SmartDNS.'
                    $BtnStep1Enable.Content = 'Включить сетевой обход'
                }
            } catch {}
        }

        # Step 2 check
        $modPath = Find-Z2AntigravityModuleScript $Root
        $state.ModulePath = $modPath
        if ($modPath) {
            $TxtStep2Status.Text = '✓ Модуль найден и готов к работе'
            $TxtStep2Status.Foreground = $bc.ConvertFromString($accentText)
            $TxtStep2Path.Text = $modPath
        } else {
            $TxtStep2Status.Text = 'Модуль пока не установлен'
            $TxtStep2Status.Foreground = $bc.ConvertFromString('#D9B066')
            $TxtStep2Path.Text = 'Ожидаю распаковку в modules\antigravity\ (проверяется автоматически каждые 1.5 сек)...'
        }

        # Step 3 process check (only poll processes when Step 3 is active)
        if ($state.Step -eq 3) {
        if ($null -eq $state.LsPidCache) {
            $state | Add-Member -NotePropertyName LsPidCache -NotePropertyValue @{} -Force
        }
        $livePids = @{}
        $running = New-Object System.Collections.Generic.List[string]
        foreach ($p in (Get-Process -Name Antigravity*, agy, language_server* -ErrorAction SilentlyContinue)) {
            try {
                if ($p.ProcessName -like 'Antigravity*' -or $p.ProcessName -ieq 'agy') {
                    $running.Add($p.ProcessName)
                } elseif ($p.ProcessName -like 'language_server*') {
                    $pidKey = [string]$p.Id
                    try { $pidKey = "$($p.Id)|$($p.StartTime.Ticks)" } catch {}
                    $livePids[$pidKey] = $true
                    if ($state.LsPidCache.ContainsKey($pidKey)) {
                        if ($state.LsPidCache[$pidKey]) { $running.Add($p.ProcessName) }
                        continue
                    }
                    $lsPath = ''
                    try { $lsPath = [string]$p.MainModule.FileName } catch {}
                    if (-not $lsPath) {
                        $errBeforeLs = $Error.Count
                        try {
                            $lsCim = Get-CimInstance -ClassName Win32_Process -Filter ("ProcessId = " + [int]$p.Id) -ErrorAction SilentlyContinue
                            if ($null -ne $lsCim -and $lsCim.ExecutablePath) { $lsPath = [string]$lsCim.ExecutablePath }
                        } catch {} finally {
                            while ($Error.Count -gt $errBeforeLs) { $Error.RemoveAt(0) }
                        }
                    }
                    $isAgLs = [bool]($lsPath -and ($lsPath -match '(?i)(Antigravity|[\\/]\.gemini[\\/])'))
                    $state.LsPidCache[$pidKey] = $isAgLs
                    if ($isAgLs) {
                        $running.Add($p.ProcessName)
                    }
                }
            } finally { $p.Dispose() }
        }
        foreach ($oldKey in @($state.LsPidCache.Keys)) { if (-not $livePids.ContainsKey($oldKey)) { $state.LsPidCache.Remove($oldKey) } }
        $state.AgRunning = ($running.Count -gt 0)
        if ($state.AgRunning) {
            $TxtStep3ProcWarn.Text = "⚠ Запущены процессы: $(($running | Select-Object -Unique) -join ', ') — закрой их или нажми «Закрыть и пропатчить»."
            $TxtStep3ProcWarn.Foreground = $bc.ConvertFromString('#D9B066')
            $BtnStep3Patch.Content = 'Закрыть и пропатчить'
            $BtnStep3CloseAg.Visibility = 'Visible'
        } else {
            $TxtStep3ProcWarn.Text = '✓ Процессы Antigravity закрыты — можно безопасно применять патч.'
            $TxtStep3ProcWarn.Foreground = $bc.ConvertFromString($accentText)
            $BtnStep3Patch.Content = 'Применить патч'
            $BtnStep3CloseAg.Visibility = 'Collapsed'
        }
        }
        if ($null -ne $BdStep3DnsNote) {
            $BdStep3DnsNote.Visibility = if ($state.AiOk) { 'Collapsed' } else { 'Visible' }
        }
        $hasSignInHelper = $false
        if ($state.ModulePath) {
            $siCand = Join-Path (Split-Path -Parent $state.ModulePath) 'antigravity_signin.ps1'
            $hasSignInHelper = (Test-Path -LiteralPath $siCand -PathType Leaf)
        }
        $hasLocalSessBak = Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'KotekAntigravity\session.dpapi') -PathType Leaf
        if ($null -ne $BdStep3LoginCard)    { $BdStep3LoginCard.Visibility    = if ($hasSignInHelper) { 'Visible' } else { 'Collapsed' } }
        if ($null -ne $BdStep3SessCard)     { $BdStep3SessCard.Visibility     = if ($hasSignInHelper) { 'Visible' } else { 'Collapsed' } }
        if ($null -ne $BtnStep3Diagnose)    { $BtnStep3Diagnose.Visibility    = if ($hasSignInHelper) { 'Visible' } else { 'Collapsed' } }
        if ($null -ne $BtnStep3ProLogin)    { $BtnStep3ProLogin.Visibility    = if ($hasSignInHelper) { 'Visible' } else { 'Collapsed' } }
        if ($null -ne $BtnStep3CliLogin)    { $BtnStep3CliLogin.Visibility    = if ($hasSignInHelper) { 'Visible' } else { 'Collapsed' } }
        if ($null -ne $BtnStep3RestoreSess) { $BtnStep3RestoreSess.Visibility = if ($hasSignInHelper -and $hasLocalSessBak) { 'Visible' } else { 'Collapsed' } }
        if ($null -ne $BtnStep3ExportSess)  { $BtnStep3ExportSess.Visibility  = if ($hasSignInHelper) { 'Visible' } else { 'Collapsed' } }
        if ($null -ne $BtnStep3ImportSess)  { $BtnStep3ImportSess.Visibility  = if ($hasSignInHelper) { 'Visible' } else { 'Collapsed' } }
        $BtnStep3LaunchAg.Visibility = if ($state.Exe -and -not $state.AgRunning) { 'Visible' } else { 'Collapsed' }
    }

    $renderStep = {
        & $refreshChecks
        $s = $state.Step
        for ($i = 0; $i -lt 4; $i++) {
            $pages[$i].Visibility = if (($i + 1) -eq $s) { 'Visible' } else { 'Collapsed' }
            $stepDone = if ($i -eq 0) { [bool]$state.AiOk }
                        elseif ($i -eq 1) { -not [string]::IsNullOrWhiteSpace($state.ModulePath) }
                        elseif ($i -eq 2) { ($s -gt 3) -and (-not [string]::IsNullOrWhiteSpace($state.ModulePath)) }
                        else { $false }
            if (($i + 1) -eq $s) {
                $pills[$i].Background  = $dlg.Resources['AccentSoftBrush']
                $lbls[$i].Foreground   = $dlg.Resources['AccentTextBrush']
                $lbls[$i].FontWeight   = [System.Windows.FontWeights]::SemiBold
            } elseif (($i + 1) -lt $s -and $stepDone) {
                $pills[$i].Background  = $dlg.Resources['SurfaceHighBrush']
                $lbls[$i].Foreground   = $bc.ConvertFromString($accentText)
                $lbls[$i].FontWeight   = [System.Windows.FontWeights]::Normal
            } else {
                $pills[$i].Background  = $dlg.Resources['SurfaceSubtleBrush']
                $lbls[$i].Foreground   = $bc.ConvertFromString('#8A91A0')
                $lbls[$i].FontWeight   = [System.Windows.FontWeights]::Normal
            }
        }

        $AgSteps.Visibility = if ($s -eq 4) { 'Collapsed' } else { 'Visible' }
        $BtnWizBack.Visibility = 'Visible'
        $BtnWizBack.Content = if ($s -eq 4) {
            if ($state.ModulePath) { 'Патч и вход (модуль)' } else { 'Настроить сеть и модуль' }
        } elseif ($s -eq 1) { '← К обзору' } elseif ($s -eq 3) { '← Модуль' } else { '← Назад' }
        if ($s -eq 1) {
            $BtnWizNext.Content   = 'Далее →'
            $BtnWizNext.IsEnabled = $true
        } elseif ($s -eq 2) {
            $BtnWizNext.Content   = 'Далее →'
            $BtnWizNext.IsEnabled = (-not [string]::IsNullOrWhiteSpace($state.ModulePath))
        } elseif ($s -eq 3) {
            $BtnWizNext.Content   = 'К обзору →'
            $BtnWizNext.IsEnabled = $true
        } else {
            $BtnWizNext.Content   = 'Открыть Antigravity'
        }
    }

    for ($pi = 0; $pi -lt 4; $pi++) {
        $pills[$pi].Tag = [PSCustomObject]@{ TargetStep = ($pi + 1); State = $state; Render = $renderStep; Refresh = $refreshChecks }
        $pills[$pi].Add_MouseLeftButtonUp({
            param($sender, $e)
            $t = $sender.Tag
            if ($null -eq $t -or $t.State.Busy) { return }
            $dst = [int]$t.TargetStep
            if ($dst -eq 3) {
                & $t.Refresh
                if ([string]::IsNullOrWhiteSpace($t.State.ModulePath)) { $dst = 2 }
            }
            $t.State.Step = $dst
            & $t.Render
        })
    }

    $setBusyUi = {
        param([bool]$IsBusy)
        $state.Busy = $IsBusy
        $BtnStep1Enable.IsEnabled   = (-not $IsBusy)
        if ($null -ne $BtnStep1SkipVpn) { $BtnStep1SkipVpn.IsEnabled = (-not $IsBusy) }
        $BtnStep3Patch.IsEnabled    = (-not $IsBusy)
        $BtnStep3CloseAg.IsEnabled  = (-not $IsBusy)
        $BtnStep3LaunchAg.IsEnabled = (-not $IsBusy)
        $BtnStep3Status.IsEnabled   = (-not $IsBusy)
        if ($null -ne $BtnStep3Diagnose)    { $BtnStep3Diagnose.IsEnabled    = (-not $IsBusy) }
        if ($null -ne $BtnStep3ProLogin)    { $BtnStep3ProLogin.IsEnabled    = (-not $IsBusy) }
        if ($null -ne $BtnStep3CliLogin)    { $BtnStep3CliLogin.IsEnabled    = (-not $IsBusy) }
        if ($null -ne $BtnStep3RestoreSess) { $BtnStep3RestoreSess.IsEnabled = (-not $IsBusy) }
        if ($null -ne $BtnStep3ExportSess)  { $BtnStep3ExportSess.IsEnabled  = (-not $IsBusy) }
        if ($null -ne $BtnStep3ImportSess)  { $BtnStep3ImportSess.IsEnabled  = (-not $IsBusy) }
        $BtnStep3Restore.IsEnabled  = (-not $IsBusy)
        $BtnStep3Shortcut.IsEnabled = (-not $IsBusy)
        if ($null -ne $BtnStep3CancelJob) {
            $BtnStep3CancelJob.Visibility = if ($IsBusy -and $state.JobKind -eq 'step3') { 'Visible' } else { 'Collapsed' }
        }
        $BtnWizBack.IsEnabled       = (-not $IsBusy)
        if ($IsBusy) { $BtnWizNext.IsEnabled = $false }
    }

    # Fast 250ms UI timer: polls non-blocking background job + refreshes Step 2/3 every ~1.5s
    $tickCounter = [PSCustomObject]@{ N = 0 }
    $wizTimer = New-Object System.Windows.Threading.DispatcherTimer
    $wizTimer.Interval = [TimeSpan]::FromMilliseconds(250)
    $wizTimer.Add_Tick({
        try {
        if ($state.Busy -and $null -ne $state.JobProc) {
            if (-not $state.JobProc.HasExited) {
                if ($state.JobKind -eq 'step3') {
                    $elSec = if ($null -ne $state.PSObject.Properties['JobStartUtc'] -and $null -ne $state.JobStartUtc) {
                        [int][Math]::Max(0, ([DateTime]::UtcNow - $state.JobStartUtc).TotalSeconds)
                    } else { 0 }
                    $TxtStep3Hint.Text = "Выполняется... ($elSec сек)"
                    if ($state.JobOutFile -and (Test-Path -LiteralPath $state.JobOutFile -PathType Leaf)) {
                        try {
                            $fsTail = [IO.File]::Open($state.JobOutFile, 'Open', 'Read', ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
                            try {
                                $tailLen = [Math]::Min($fsTail.Length, [long]8192)
                                if ($tailLen -gt 0) {
                                    $null = $fsTail.Seek(-$tailLen, [IO.SeekOrigin]::End)
                                    $bufTail = New-Object byte[] $tailLen
                                    $readN = $fsTail.Read($bufTail, 0, [int]$tailLen)
                                    $liveTxt = [Text.Encoding]::UTF8.GetString($bufTail, 0, $readN).Trim()
                                    if ($liveTxt) {
                                        if ($null -ne $BdAgLog) { $BdAgLog.Visibility = 'Visible' }
                                        $TxtAgLog.Text = $liveTxt
                                    }
                                }
                            } finally { $fsTail.Dispose() }
                        } catch {}
                    }
                }
                return
            }
            if ($state.JobProc.HasExited) {
                $exitCode = 0
                try { $exitCode = $state.JobProc.ExitCode } catch {}
                $outTxt = ''
                if ($state.JobOutFile -and (Test-Path -LiteralPath $state.JobOutFile -PathType Leaf)) {
                    try { $outTxt = ([System.IO.File]::ReadAllText($state.JobOutFile, [System.Text.Encoding]::UTF8)).Trim() } catch {}
                    Remove-Item -LiteralPath $state.JobOutFile -Force -ErrorAction SilentlyContinue
                }
                $kind = $state.JobKind
                $act  = $state.JobAct
                try { $state.JobProc.Dispose() } catch {}
                $state.JobProc = $null
                $state.JobOutFile = ''
                & $setBusyUi $false

                if ($kind -eq 'step1') {
                    if ($exitCode -eq 0) { $state.Changed = $true }
                    if ($exitCode -ne 0 -and $outTxt) { $TxtStep1Err.Text = $outTxt }
                    & $renderStep
                } elseif ($kind -eq 'step3') {
                    $TxtAgLog.Text = if ($outTxt) { $outTxt } else { '(пустой вывод)' }
                    $hasErr = ($exitCode -ne 0) -or ($outTxt -match '\[X\]')
                    $loginCode = ''
                    if ($outTxt -match '\[AG_LOGIN=([a-z_]+)\]') { $loginCode = $Matches[1] }

                    if ($act -like 'diagnose*' -or $act -like 'login*' -or $act -like 'relogin*') {
                        $state.LogStamp = -1
                        switch ($loginCode) {
                        'failed' { $TxtStep3Hint.Text = 'Вход не выполнен. Проверь журнал.'; $TxtStep3Hint.Foreground = $bc.ConvertFromString('#F69A9A') }
                        'pending' { $TxtStep3Hint.Text = 'Вход ещё не завершён.'; $TxtStep3Hint.Foreground = $bc.ConvertFromString('#D9B066') }
                        'unreadable' { $TxtStep3Hint.Text = 'Не удалось прочитать журнал входа.'; $TxtStep3Hint.Foreground = $bc.ConvertFromString('#D9B066') }
                            'success' {
                                $TxtStep3Hint.Text = 'Вход в Google подтверждён и сохранён в бэкап! Запусти или перезапусти Antigravity.'
                                $TxtStep3Hint.Foreground = $bc.ConvertFromString($accentText)
                            }
                            'region' {
                                $TxtStep3Hint.Text = 'Google отклонил вход по региону (можно перенести рабочую сессию через «Импорт сессии» или проверить страну аккаунта в логе).'
                                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#D9B066')
                            }
                            'verify' {
                                $TxtStep3Hint.Text = 'Google просит подтвердить аккаунт — нажми Verify в окне Antigravity.'
                                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#D9B066')
                            }
                            'no_plans' {
                                $TxtStep3Hint.Text = 'Для аккаунта нет доступных тарифов — проверь экран Select plan.'
                                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#D9B066')
                            }
                            'eligibility' {
                                $TxtStep3Hint.Text = 'Google отклонил запрос доступа — проверь сообщение в окне Antigravity.'
                                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#D9B066')
                            }
                            'timeout' {
                                $TxtStep3Hint.Text = 'Время ожидания входа в браузере истекло (3 мин). Повтори вход.'
                                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#F69A9A')
                            }
                            'network' {
                                $TxtStep3Hint.Text = 'Ошибка сети при соединении с Google. Проверь SmartDNS или VPN.'
                                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#F69A9A')
                            }
                            default {
                                if ($hasErr) {
                                    $TxtStep3Hint.Text = 'Вход не подтверждён — смотри подробности в логе ниже.'
                                    $TxtStep3Hint.Foreground = $bc.ConvertFromString('#F69A9A')
                                } else {
                                    $TxtStep3Hint.Text = 'Проверка входа завершена — смотри результат в логе ниже.'
                                    $TxtStep3Hint.Foreground = $bc.ConvertFromString('#9CA3AF')
                                }
                            }
                        }
                    } elseif ($act -like 'export-session*' -or $act -like 'import-session*' -or $act -like 'restore-session*' -or $act -like 'backup-session*') {
                        $state.LogStamp = -1
                        if ($hasErr -or ($outTxt -notmatch '\[OK\]')) {
                            $TxtStep3Hint.Text = 'Операция с сессией не выполнена — смотри ошибку в логе ниже.'
                            $TxtStep3Hint.Foreground = $bc.ConvertFromString('#F69A9A')
                        } else {
                            $TxtStep3Hint.Text = if ($act -like 'export-session*') {
                                'Сессия зашифрована и сохранена в .agysess! Перенеси файл на второй ПК и нажми там «Импорт сессии».'
                            } elseif ($act -like 'import-session*') {
                                'Сессия импортирована! Запускай Antigravity — он откроется без экрана Select plan.'
                            } else {
                                if ($act -like 'backup-session*') { 'Копия сессии сохранена.' } else { 'Сессия успешно восстановлена! Можно запускать Antigravity.' }
                            }
                            $TxtStep3Hint.Foreground = $bc.ConvertFromString($accentText)
                        }
                    } else {
                        $result = Get-Z2AgHelperResult $outTxt $exitCode
                        if ($result -eq 'error') {
                            $TxtStep3Hint.Text = 'Операция остановлена — смотри лог ниже.'
                            $TxtStep3Hint.Foreground = $bc.ConvertFromString('#F69A9A')
                        } elseif ($result -eq 'manager') {
                            $TxtStep3Hint.Text = 'Manager не прошёл проверку. Результат CLI не подтверждает работу приложения.'
                            $TxtStep3Hint.Foreground = $bc.ConvertFromString('#D9B066')
                        } elseif ($act -like 'patch*' -and $result -ne 'complete') {
                            $TxtStep3Hint.Text = 'Модуль не подтвердил результат для всех компонентов. Проверь журнал.'
                            $TxtStep3Hint.Foreground = $bc.ConvertFromString('#D9B066')
                        } elseif ($act -like 'patch*') {
                            $TxtStep3Hint.Text = 'Обработка файлов завершена. Статус входа доступен в обзоре.'
                            $TxtStep3Hint.Foreground = $bc.ConvertFromString($accentText)
                        } elseif ($act -like 'close*') {
                            if ($outTxt -match '\[OK\].*Все процессы Antigravity закрыты') {
                                $TxtStep3Hint.Text = 'Процессы Antigravity закрыты.'
                                $TxtStep3Hint.Foreground = $bc.ConvertFromString($accentText)
                            } else {
                                $TxtStep3Hint.Text = 'Проверь статус процессов в логе ниже.'
                                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#D9B066')
                            }
                        } elseif ($act -like 'restore*' -and $outTxt -match '\[OK\].*Восстановлен') {
                            $TxtStep3Hint.Text = 'Оригинальные файлы восстановлены из бэкапов *.agybak.'
                            $TxtStep3Hint.Foreground = $bc.ConvertFromString($accentText)
                        } elseif ($act -like 'restore*' -and $outTxt -match 'Бэкапы \*\.agybak.*не найдены') {
                            $TxtStep3Hint.Text = 'Резервные копии *.agybak не найдены — все файлы оригинальные.'
                            $TxtStep3Hint.Foreground = $bc.ConvertFromString('#9CA3AF')
                        } elseif ($act -like 'restore*' -and $outTxt -match '(?i)(устарел|не совпад|пропущ)') {
                            $TxtStep3Hint.Text = 'Часть бэкапов *.agybak пропущена (устарели после обновления IDE) — смотри лог ниже.'
                            $TxtStep3Hint.Foreground = $bc.ConvertFromString('#D9B066')
                        } else {
                            $TxtStep3Hint.Text = 'Проверка завершена.'
                            $TxtStep3Hint.Foreground = $bc.ConvertFromString('#9CA3AF')
                        }
                    }
                    & $renderStep
                }
            }
            return
        }

        $tickCounter.N++
        if (($tickCounter.N % 6) -ne 0) { return }
        if ($state.Step -eq 4) { & $refreshOverview; return }
        if ($state.Step -eq 2 -or $state.Step -eq 3) {
            $hadMod = (-not [string]::IsNullOrWhiteSpace($state.ModulePath))
            & $refreshChecks
            if ($state.Step -eq 2) {
                $BtnWizNext.IsEnabled = (-not [string]::IsNullOrWhiteSpace($state.ModulePath))
                if (-not $hadMod -and $state.ModulePath) {
                    $TxtStep2Msg.Text = 'Модуль обнаружен автоматически! Нажми «Далее →».'
                    $TxtStep2Msg.Foreground = $bc.ConvertFromString($accentText)
                }
            }
        }
        } catch {}
    })
    $dlg.Add_Closed({
        try { $wizTimer.Stop() } catch {}
        if ($null -ne $script:AgRelease -and $script:AgRelease.Client -and -not $ChkAgAutoPatch.IsChecked) {
            try { $script:AgRelease.Client.Dispose() } catch {}
            $script:AgRelease = $null
        }
        if ($null -ne $state.JobProc) {
            try {
                if (-not $state.JobProc.HasExited) {
                    $jpid = $state.JobProc.Id
                    try { & "$env:SystemRoot\System32\taskkill.exe" /PID $jpid /T /F >$null 2>&1 } catch {}
                    if (-not $state.JobProc.HasExited) {
                        $state.JobProc.Kill()
                    }
                    [void]$state.JobProc.WaitForExit(1500)
                }
            } catch {}
            try { $state.JobProc.Dispose() } catch {}
            $state.JobProc = $null
        }
        if ($state.JobOutFile -and (Test-Path -LiteralPath $state.JobOutFile -PathType Leaf)) {
            Remove-Item -LiteralPath $state.JobOutFile -Force -ErrorAction SilentlyContinue
        }
        $state.JobOutFile = ''
    })

    $BtnStep1Enable.Add_Click({
        if ($state.Busy) { return }
        $aiP = Join-Path $Root 'utils\ai_bypass_helper.ps1'
        if (-not (Test-Path -LiteralPath $aiP -PathType Leaf)) { return }
        $TxtStep1Err.Text = ''
        $TxtStep1Status.Text = 'Включаю сетевой обход Antigravity (подожди 3–5 сек)...'
        $TxtStep1Status.Foreground = $bc.ConvertFromString('#9CA3AF')
        try {
            $cfg = Get-Z2AiBypassConf $Root
            $svcs = New-Object System.Collections.Generic.List[string]
            foreach ($s in ($cfg.Services -split '[,;\s]+')) {
                $t = $s.Trim().ToLowerInvariant()
                if ($t -and -not ($svcs -contains $t)) { $svcs.Add($t) }
            }
            if (-not ($svcs -contains 'antigravity')) { $svcs.Add('antigravity') }
            $svcStr = ($svcs -join ',')
            $modeArg = if ($cfg.Mode) { $cfg.Mode } else { 'auto' }
            $escMode = ([string]$modeArg).Replace("'", "''")
            $escSvc  = ([string]$svcStr).Replace("'", "''")
            $job = Start-Z2AgAsyncCmd $aiP "enable -Provider '$escMode' -Services '$escSvc'"
            $state.JobProc    = $job.Proc
            $state.JobOutFile = $job.OutFile
            $state.JobKind    = 'step1'
            $state.JobAct     = 'enable'
            & $setBusyUi $true
        } catch {
            $TxtStep1Err.Text = "Ошибка: $($_.Exception.Message)"
            & $setBusyUi $false
            & $renderStep
        }
    })

    if ($null -ne $BtnStep1SkipVpn) {
        $BtnStep1SkipVpn.Add_Click({
            if ($state.Busy) { return }
            & $refreshChecks
            if (-not [string]::IsNullOrWhiteSpace($state.ModulePath)) {
                $state.Step = 3
            } else {
                $state.Step = 2
            }
            & $renderStep
        })
    }

    $BtnStep2Download.Add_Click({
        try { Start-Process $releaseUrl } catch {}
    })

    $BtnStep2PickZip.Add_Click({
        try {
            $ofd = New-Object Microsoft.Win32.OpenFileDialog
            $ofd.Title = 'Выбери скачанный архив kotek-antigravity-helper*.zip'
            $ofd.Filter = 'ZIP архивы (*.zip)|*.zip|Все файлы (*.*)|*.*'
            $dlDir = Get-Z2DownloadsDir
            if ($dlDir -and (Test-Path -LiteralPath $dlDir)) { $ofd.InitialDirectory = $dlDir }
            if ($ofd.ShowDialog($dlg) -eq $true) {
                $destDir = Join-Path $Root 'modules\antigravity'
                $extracted = Expand-Z2AntigravityZipSafe $ofd.FileName $destDir
                & $refreshChecks
                if ($extracted -and $state.ModulePath) {
                    $TxtStep2Msg.Text = 'Архив успешно распакован! Перехожу к Шагу 3...'
                    $TxtStep2Msg.Foreground = $bc.ConvertFromString($accentText)
                    $state.Step = 3
                    & $renderStep
                } else {
                    $TxtStep2Msg.Text = 'В выбранном архиве не найден antigravity_helper.ps1.'
                    $TxtStep2Msg.Foreground = $bc.ConvertFromString('#F69A9A')
                }
            }
        } catch {
            $TxtStep2Msg.Text = "Не удалось распаковать архив: $($_.Exception.Message)"
            $TxtStep2Msg.Foreground = $bc.ConvertFromString('#F69A9A')
        }
    })

    $BtnStep2OpenDir.Add_Click({
        $targetDir = Join-Path $Root 'modules\antigravity'
        try {
            if (-not (Test-Path -LiteralPath $targetDir -PathType Container)) {
                New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
            }
            Start-Process 'explorer.exe' -ArgumentList "`"$targetDir`""
        } catch {}
    })

    $runStep3 = {
        param([string]$Act, [string]$HintText = '', [hashtable]$EnvVars = $null)
        if ($state.Busy) { return }
        & $refreshChecks
        if (-not $state.ModulePath) { return }
        $TxtStep3Hint.Text = if ($HintText) { $HintText } else { 'Ожидаю ответ модуля…' }
        $TxtStep3Hint.Foreground = $bc.ConvertFromString('#9CA3AF')
        if ($null -ne $BdAgLog) { $BdAgLog.Visibility = 'Visible' }
        $TxtAgLog.Text = 'Выполняется операция...'
        try {
            $job = Start-Z2AgAsyncCmd $state.ModulePath $Act $EnvVars
            $state.JobProc    = $job.Proc
            $state.JobOutFile = $job.OutFile
            $state.JobKind    = 'step3'
            $state.JobAct     = $Act
            $state | Add-Member -NotePropertyName JobStartUtc -NotePropertyValue ([DateTime]::UtcNow) -Force
            & $setBusyUi $true
        } catch {
            $TxtStep3Hint.Text = "Ошибка запуска: $($_.Exception.Message)"
            $TxtStep3Hint.Foreground = $bc.ConvertFromString('#F69A9A')
            & $setBusyUi $false
        }
    }

    if ($null -ne $BtnStep3CancelJob) {
        $BtnStep3CancelJob.Add_Click({
            if ($null -ne $state.JobProc) {
                try {
                    if (-not $state.JobProc.HasExited) {
                        $jpid = $state.JobProc.Id
                        try { & "$env:SystemRoot\System32\taskkill.exe" /PID $jpid /T /F >$null 2>&1 } catch {}
                        if (-not $state.JobProc.HasExited) {
                            try { $state.JobProc.Kill() } catch {}
                        }
                    }
                } catch {}
                try { $state.JobProc.Dispose() } catch {}
                $state.JobProc = $null
            }
            if ($state.JobOutFile -and (Test-Path -LiteralPath $state.JobOutFile -PathType Leaf)) {
                Remove-Item -LiteralPath $state.JobOutFile -Force -ErrorAction SilentlyContinue
            }
            $state.JobOutFile = ''
            & $setBusyUi $false
            $TxtStep3Hint.Text = 'Операция отменена пользователем.'
            $TxtStep3Hint.Foreground = $bc.ConvertFromString('#9CA3AF')
        })
    }

    $confirmCloseAgIfRunning = {
        param([string]$Title, [string]$ActionDesc)
        & $refreshChecks
        if (-not $state.AgRunning) { return 'ok' }
        $cMsg = "Google Antigravity сейчас запущен.`r`nСохрани открытые файлы перед закрытием.`r`n`r`nЗакрыть процессы Antigravity и $ActionDesc?"
        $confirmed = $false
        if (Get-Command Show-Z2MessageDialog -ErrorAction SilentlyContinue) {
            $ans = Show-Z2MessageDialog -Owner $dlg -Title $Title -Message $cMsg -Kind 'Warning' -Buttons 'YesNo' -AccentHex $accent
            $confirmed = ($ans -eq 'Yes')
        } else {
            $ans = [System.Windows.MessageBox]::Show($dlg, $cMsg, $Title, [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
            $confirmed = ($ans -eq [System.Windows.MessageBoxResult]::Yes)
        }
        if (-not $confirmed) { return 'cancel' }
        return 'force'
    }

    $BtnStep3Patch.Add_Click({
        if ($state.Busy) { return }
        & $refreshChecks
        if ($state.AgRunning) {
            $cMsg = "Google Antigravity сейчас запущен.`r`nСохрани открытые файлы в IDE перед закрытием.`r`n`r`nЗакрыть процессы Antigravity и применить патч?"
            $confirmed = $false
            if (Get-Command Show-Z2MessageDialog -ErrorAction SilentlyContinue) {
                $ans = Show-Z2MessageDialog -Owner $dlg -Title 'Закрыть и пропатчить Antigravity' -Message $cMsg -Kind 'Warning' -Buttons 'YesNo' -AccentHex $accent
                $confirmed = ($ans -eq 'Yes')
            } else {
                $ans = [System.Windows.MessageBox]::Show($dlg, $cMsg, 'Закрыть и пропатчить Antigravity', [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
                $confirmed = ($ans -eq [System.Windows.MessageBoxResult]::Yes)
            }
            if (-not $confirmed) { return }
            & $runStep3 'patch -ForceClose'
        } else {
            & $runStep3 'patch'
        }
    })
    $BtnStep3CloseAg.Add_Click({ & $runStep3 'close -Offline' })
    $launchApp = {
        $agExe = Find-Z2AntigravityExe
        $hint = if ($state.Step -eq 4) { $TxtAgLaunch } else { $TxtStep3Hint }
        try {
            if (-not $agExe) { throw 'Приложение Antigravity не найдено.' }
            $sig = Get-AuthenticodeSignature -LiteralPath $agExe -ErrorAction Stop
            if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '^CN=Google LLC,') {
                throw 'Не удалось подтвердить подпись Google LLC. Проверь установку Antigravity.'
            }
            Start-Process -FilePath $agExe -WorkingDirectory (Split-Path -Parent $agExe) -ErrorAction Stop
            $hint.Text = 'Команда запуска отправлена. Заверши вход в окне Antigravity.'
            $hint.Foreground = $bc.ConvertFromString($accentText)
        } catch {
            $hint.Text = $_.Exception.Message
            $hint.Foreground = $bc.ConvertFromString('#F69A9A')
        }
    }
    $BtnStep3LaunchAg.Add_Click($launchApp)
    $BtnAgCheck.Add_Click({ & $refreshOverview -Force })
    $BtnAgHelp.Add_Click({ Start-Process 'https://antigravity.google/docs/faq/' })
    $BtnAgCountry.Add_Click({ Start-Process 'https://policies.google.com/terms' })
    $BtnAgReleases.Add_Click({ Start-Process $releaseUrl })
    $BtnStep3Status.Add_Click({  & $runStep3 'status'  })
    if ($null -ne $BtnStep3Diagnose) { $BtnStep3Diagnose.Add_Click({ & $runStep3 'diagnose' 'Проверяю журнал последнего входа и токен gemini:antigravity...' }) }
    if ($null -ne $BtnStep3ProLogin) {
        $BtnStep3ProLogin.Add_Click({
            if ($state.Busy) { return }
            $fc = & $confirmCloseAgIfRunning 'Вход Google AI Pro (tier-fix)' 'сбросить залипший кэш и запустить вход для Google AI Pro'
            if ($fc -eq 'cancel') { return }
            $actArg = if ($fc -eq 'force') { 'login-pro -ForceClose' } else { 'login-pro' }
            & $runStep3 $actArg 'Запускаю tier-fix вход для Google AI Pro (подтверди сертификат mitmproxy при первом запуске и выбери аккаунт в браузере)...'
        })
    }
    if ($null -ne $BtnStep3CliLogin) {
        $BtnStep3CliLogin.Add_Click({
            if ($state.Busy) { return }
            $fc = & $confirmCloseAgIfRunning 'Сброс и вход через CLI' 'сбросить залипший кэш входа и запустить вход через CLI'
            if ($fc -eq 'cancel') { return }
            $actArg = if ($fc -eq 'force') { 'relogin -ForceClose' } else { 'relogin' }
            & $runStep3 $actArg 'Сбрасываю залипший кэш и запускаю вход через Google CLI (выбери аккаунт в открывшемся браузере)...'
        })
    }
    if ($null -ne $BtnStep3RestoreSess) {
        $BtnStep3RestoreSess.Add_Click({
            if ($state.Busy) { return }
            $fc = & $confirmCloseAgIfRunning 'Восстановить сессию' 'восстановить рабочую сессию из локального бэкапа'
            if ($fc -eq 'cancel') { return }
            $actArg = if ($fc -eq 'force') { 'restore-session -ForceClose' } else { 'restore-session' }
            & $runStep3 $actArg 'Восстанавливаю рабочую сессию gemini:antigravity из локального бэкапа...'
        })
    }
    if ($null -ne $BtnStep3ExportSess) {
        $BtnStep3ExportSess.Add_Click({
            if ($state.Busy) { return }
            try {
                $sfd = New-Object Microsoft.Win32.SaveFileDialog
                $sfd.Title = 'Сохранить зашифрованную сессию Antigravity (.agysess)'
                $sfd.Filter = 'Сессия Antigravity (*.agysess)|*.agysess|Все файлы (*.*)|*.*'
                $sfd.FileName = 'antigravity_session.agysess'
                $sfd.InitialDirectory = [Environment]::GetFolderPath('Desktop')
                if ($sfd.ShowDialog($dlg) -ne $true) { return }
                $pw = Show-Z2AgPasswordDialog $dlg 'Пароль для экспорта сессии' 'Придумай пароль (от 12 символов), чтобы зашифровать файл сессии .agysess:' $accent 12
                if (-not $pw) { return }
                & $runStep3 'export-session -SessionFile $env:KOTEK_AG_SESS_FILE' 'Шифрую и сохраняю рабочую сессию...' @{ KOTEK_AG_SESS_PASS = $pw; KOTEK_AG_SESS_FILE = $sfd.FileName }
            } catch {
                $TxtStep3Hint.Text = "Ошибка экспорта: $($_.Exception.Message)"
                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#F69A9A')
            }
        })
    }
    if ($null -ne $BtnStep3ImportSess) {
        $BtnStep3ImportSess.Add_Click({
            if ($state.Busy) { return }
            try {
                $ofd2 = New-Object Microsoft.Win32.OpenFileDialog
                $ofd2.Title = 'Выбери файл сессии Antigravity (.agysess)'
                $ofd2.Filter = 'Сессия Antigravity (*.agysess)|*.agysess|Все файлы (*.*)|*.*'
                $ofd2.InitialDirectory = [Environment]::GetFolderPath('Desktop')
                if ($ofd2.ShowDialog($dlg) -ne $true) { return }
                $fc = & $confirmCloseAgIfRunning 'Импорт сессии Antigravity' 'импортировать сессию из .agysess'
                if ($fc -eq 'cancel') { return }
                $pw = Show-Z2AgPasswordDialog $dlg 'Пароль от файла сессии' 'Введи пароль, заданный при экспорте файла .agysess:' $accent 1
                if (-not $pw) { return }
                $actArg = if ($fc -eq 'force') { 'import-session -ForceClose -SessionFile $env:KOTEK_AG_SESS_FILE' } else { 'import-session -SessionFile $env:KOTEK_AG_SESS_FILE' }
                & $runStep3 $actArg 'Расшифровываю и импортирую сессию gemini:antigravity...' @{ KOTEK_AG_SESS_PASS = $pw; KOTEK_AG_SESS_FILE = $ofd2.FileName }
            } catch {
                $TxtStep3Hint.Text = "Ошибка импорта: $($_.Exception.Message)"
                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#F69A9A')
            }
        })
    }
    $BtnStep3Restore.Add_Click({
        $answer = & $confirmCloseAgIfRunning 'Откат патча' 'восстановить исходные файлы'
        if ($answer -eq 'cancel') { return }
        if ($answer -eq 'force') { & $runStep3 'restore -ForceClose' } else { & $runStep3 'restore' }
    })

    if ($null -ne $ChkAgAutoPatch) {
        $ChkAgAutoPatch.Add_Click({
            try {
                if ([bool]$ChkAgAutoPatch.IsChecked) {
                    [System.IO.File]::WriteAllText($agAutoPatchFlag, '', (New-Object System.Text.UTF8Encoding($false)))
                    $TxtStep3Hint.Text = 'Авто-патч после обновлений включён.'
                    $TxtStep3Hint.Foreground = $bc.ConvertFromString($accentText)
                } else {
                    if (Test-Path -LiteralPath $agAutoPatchFlag -PathType Leaf) {
                        Remove-Item -LiteralPath $agAutoPatchFlag -Force -ErrorAction Stop
                    }
                    $TxtStep3Hint.Text = 'Авто-патч после обновлений выключен.'
                    $TxtStep3Hint.Foreground = $bc.ConvertFromString('#9CA3AF')
                }
             } catch {
                $ChkAgAutoPatch.IsChecked = Test-Path -LiteralPath $agAutoPatchFlag -PathType Leaf
                $TxtStep3Hint.Text = "Не удалось изменить авто-патч: $($_.Exception.Message)"
                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#F69A9A')
            }
        })
    }

    if ($null -ne $BtnStep3Shortcut) {
        $BtnStep3Shortcut.Add_Click({
            & $refreshChecks
            if (-not $state.ModulePath) {
                $TxtStep3Hint.Text = 'Модуль antigravity_helper.ps1 не найден.'
                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#F69A9A')
                return
            }
            $agExe = Find-Z2AntigravityExe
            if (-not $agExe) {
                $TxtStep3Hint.Text = 'Не найден Antigravity.exe / Antigravity IDE.exe — установи IDE и повтори.'
                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#D9B066')
                return
            }
            try {
                $modDir  = Join-Path $Root 'modules\antigravity'
                if (-not (Test-Path -LiteralPath $modDir -PathType Container)) {
                    New-Item -ItemType Directory -Path $modDir -Force | Out-Null
                }
                $vbsPath = Join-Path $modDir 'launch_patched.vbs'
                $escMod  = $state.ModulePath.Replace("'", "''")
                $escExe  = $agExe.Replace("'", "''")
                $needAdmin = ($agExe -match '(?i)\\Program Files(?: \(x86\))?\\' -or $modDir -match '(?i)\\Program Files(?: \(x86\))?\\')
                $launchVerified = "try { `$sig = Get-AuthenticodeSignature -LiteralPath '$escExe'; if (`$sig.Status -eq 'Valid' -and `$null -ne `$sig.SignerCertificate -and (`$sig.SignerCertificate.GetNameInfo('SimpleName', `$false) -eq 'Google LLC' -or `$sig.SignerCertificate.Subject -match '^CN=Google LLC,')) { Start-Process -FilePath '$escExe' } } catch {}"
                if ($needAdmin) {
                    $psBody = "try { `$o = (& '$escMod' -Action status -Offline *>&1 | Out-String -Width 4096); if (`$o -match 'готов к патчу') { `$arg = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File ""' + '$escMod' + '"" -Action patch -Offline'; Start-Process -FilePath 'powershell.exe' -ArgumentList `$arg -Verb RunAs -WindowStyle Hidden -Wait } } catch {} finally { $launchVerified }"
                } else {
                    $psBody = "try { `$o = (& '$escMod' -Action status -Offline *>&1 | Out-String -Width 4096); if (`$o -match 'готов к патчу') { & '$escMod' -Action patch -Offline | Out-Null } } catch {} finally { $launchVerified }"
                }
                $b64     = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($psBody))
                $vbsCode = "Set sh = CreateObject(""WScript.Shell"")`r`nsh.Run ""powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -EncodedCommand $b64"", 0, False`r`n"
                [System.IO.File]::WriteAllText($vbsPath, $vbsCode, (New-Object System.Text.UTF8Encoding($false)))

                $deskDir = [Environment]::GetFolderPath('Desktop')
                $lnkPath = Join-Path $deskDir 'Antigravity (Котек).lnk'
                $wsh = New-Object -ComObject WScript.Shell
                $sc  = $wsh.CreateShortcut($lnkPath)
                $sc.TargetPath       = "$env:SystemRoot\System32\wscript.exe"
                $sc.Arguments        = "`"$vbsPath`""
                $sc.WorkingDirectory = (Split-Path -Parent $agExe)
                $sc.IconLocation     = "$agExe,0"
                $sc.Description      = 'Google Antigravity (авто-патч Zapret2 Kotek)'
                $sc.Save()

                $TxtStep3Hint.Text = 'Ярлык «Antigravity (Котек)» создан на Рабочем столе.'
                $TxtStep3Hint.Foreground = $bc.ConvertFromString($accentText)
            } catch {
                $TxtStep3Hint.Text = "Не удалось создать ярлык: $($_.Exception.Message)"
                $TxtStep3Hint.Foreground = $bc.ConvertFromString('#F69A9A')
            }
        })
    }

    $BtnWizBack.Add_Click({
        if ($state.Step -eq 4) {
            $state.Step = if ($state.ModulePath) { 3 } else { 1 }
        } elseif ($state.Step -eq 1) {
            $state.Step = 4
        } else { $state.Step-- }
        & $renderStep
    })

    $BtnWizNext.Add_Click({
        if ($state.Step -lt 4) {
            $state.Step++
            & $renderStep
        } else {
            & $launchApp
        }
    })

    $BtnWizCancel.Add_Click({ $dlg.Close() })

    & $renderStep
    $wizTimer.Start()
    [void]$dlg.ShowDialog()
    return $state.Changed
}
