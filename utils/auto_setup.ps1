param(
    [string]$Root = '',
    [switch]$SkipUpdateCheck,
    [switch]$NonInteractive,
    [switch]$StrategyOnly
)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$commonPath = Join-Path $PSScriptRoot 'common.ps1'
if (Test-Path -LiteralPath $commonPath) { . $commonPath }
$Root = Resolve-Z2Root $Root
$env:Z2_ROOT = $Root
if (-not (Test-Z2IsAdmin)) {
    Write-Host '  [X] Требуются права администратора — запустите от имени администратора.' -ForegroundColor Red
    exit 1
}
if (Get-Command Unblock-Z2ProjectFiles -ErrorAction SilentlyContinue) { Unblock-Z2ProjectFiles $Root }

# Quick silent GitHub release check (1-click auto-update for family/friends)
if (-not $SkipUpdateCheck -and -not $StrategyOnly) {
    try {
        $rcFile = Join-Path $Root 'utils\repo.conf'
        $ghRepo = ''
        if (Test-Path -LiteralPath $rcFile) {
            foreach ($rl in (Get-Content -LiteralPath $rcFile)) {
                if ($rl -match '^\s*repo\s*=\s*(.+)$') { $ghRepo = $matches[1].Trim() }
            }
        }
        if ($ghRepo -and ($ghRepo -notlike 'OWNER/*')) {
            $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$ghRepo/releases/latest" -Headers @{ 'User-Agent' = 'Zapret2-Kotek-Updater' } -TimeoutSec 4 -ErrorAction Stop
            $latestTag = ([string]$rel.tag_name).Trim().TrimStart('v', 'V')
            $pa = @(([regex]::Matches($latestTag, '\d+') | ForEach-Object { [int]$_.Value })); $verFile = Join-Path $Root 'utils\version.txt'; $curVerStr = if (Test-Path -LiteralPath $verFile) { (Get-Content -LiteralPath $verFile -TotalCount 1).Trim() } else { '1.0.0' }; $pb = @(([regex]::Matches($curVerStr, '\d+') | ForEach-Object { [int]$_.Value })); $isNewer = $false; for ($vi=0; $vi -lt [Math]::Max($pa.Count,$pb.Count); $vi++) { $va = if ($vi -lt $pa.Count){$pa[$vi]}else{0}; $vb = if ($vi -lt $pb.Count){$pb[$vi]}else{0}; if ($va -gt $vb){$isNewer=$true; break}; if ($va -lt $vb){break} }
            if ($latestTag -and $isNewer) {
                Write-Host "  [ОБНОВЛЕНИЕ] (=^o^=) Найдена новая версия v$latestTag на GitHub — обновляюсь..." -ForegroundColor Cyan
                & (Join-Path $Root 'utils\self_update.ps1') -Root $Root -Repo $ghRepo
                if ($LASTEXITCODE -eq 0) {
                    & (Join-Path $Root 'utils\auto_setup.ps1') -Root $Root -SkipUpdateCheck -NonInteractive:$NonInteractive
                    exit $LASTEXITCODE
                }
            }
        }
    } catch {}
}


$ListsDir = Join-Path $Root 'lists'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$curlExe = "$env:SystemRoot\System32\curl.exe"; if (-not (Test-Path -LiteralPath $curlExe)) { $curlExe = "curl.exe" }

function Update-IpsetAndHosts([bool]$RestartServiceOnUpdate = $false) {
    $updScript = Join-Path $Root 'utils\update_lists.ps1'
    if (Test-Path -LiteralPath $updScript) {
        $global:LASTEXITCODE = 0
        if ($RestartServiceOnUpdate) {
            & $updScript -Root $Root
        } else {
            & $updScript -Root $Root -NoRestart
        }
        return ($LASTEXITCODE -eq 0)
    }
    return $false
}

if (-not [Console]::IsOutputRedirected) { try { Clear-Host } catch {} }
Write-Host ''
Write-Host '  ==================================================================' -ForegroundColor Cyan
$TestTargets = @(Get-Z2Targets -Root $Root -Mode 'CORE')
$TestUrls = @($TestTargets | ForEach-Object { $_.Url })
$ytTotal  = @($TestTargets | Where-Object { $_.Cat -eq 'YT' }).Count
$dcTotal  = @($TestTargets | Where-Object { $_.Cat -eq 'DC' }).Count
$verHdr = Get-Z2Version $Root
Write-Host "       ZAPRET2 KOTEK v$verHdr — АВТОНАСТРОЙКА (1 КЛИК)      " -ForegroundColor Cyan
Write-Host '  ==================================================================' -ForegroundColor Cyan
Write-Host '  Полный автомат: обновление списков IPSet и Hosts, подбор UDP-фейка,' -ForegroundColor Gray
Write-Host "  тест всех базовых стратегий по $($TestUrls.Count) целям из targets.txt, запуск служб и прокси Telegram" -ForegroundColor Gray
Write-Host '  ------------------------------------------------------------------'

$script:KotekTop = -1
try { $script:KotekTop = [Console]::CursorTop } catch {}
$script:KotekFrame = 0
$script:KotekSprites = @(
    @(
        '          /\_____/\      Котек берёт сеть под контроль!     ',
        '         /  o   o  \     Подбираем рабочую стратегию DPI    ',
        '        ( ==  ^  == )    под твоего провайдера...           ',
        '         )         (   ~                                    ',
        '        (  (     )  )                                       '
    ),
    @(
        '          /\_____/\      Котек берёт сеть под контроль!     ',
        '         /  -   -  \     Подбираем рабочую стратегию DPI    ',
        '        ( ==  ^  == )    под твоего провайдера...           ',
        '         )         (  ~                                     ',
        '        (  (     )  )                                       '
    ),
    @(
        '          /\_____/\      Котек тестирует стратегии!         ',
        '         /  ^   ^  \ /   Проверяем обход по всем целям      ',
        '        ( ==  w  == )    YouTube, Discord и Telegram...     ',
        '         )         (   ~                                    ',
        '        (  (     )  )                                       '
    ),
    @(
        '          /\_____/\      Котек на страже твоего интернета!  ',
        '         /  o   o  \ *   Подбираем лучшую стратегию DPI     ',
        '        ( ==  ^  == )    и настраиваем прокси Telegram...   ',
        '         )         (  ~                                     ',
        '        (  (     )  )                                       '
    )
)
function Update-Kotek([int]$forceFrame = -1) {
    if ($NonInteractive -or $script:KotekTop -lt 0) { return }
    $idx = if ($forceFrame -ge 0) { $forceFrame } else { ($script:KotekFrame++) % $script:KotekSprites.Count }
    $sp = $script:KotekSprites[$idx]
    try {
        $curL = [Console]::CursorLeft
        $curT = [Console]::CursorTop
        for ($r = 0; $r -lt $sp.Count; $r++) {
            [Console]::SetCursorPosition(0, $script:KotekTop + $r)
            Write-Host $sp[$r] -ForegroundColor Cyan -NoNewline
        }
        [Console]::SetCursorPosition($curL, $curT)
    } catch {}
}
if (-not $StrategyOnly) {
    foreach ($ln in $script:KotekSprites[0]) { Write-Host $ln -ForegroundColor Cyan }
    for ($k = 0; $k -lt 4; $k++) { Update-Kotek $k; Start-Sleep -Milliseconds 160 }
}

$preBenchSvc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
$wasRunningBeforeBench = ($null -ne $preBenchSvc -and $preBenchSvc.Status -eq 'Running')
if ($null -ne $preBenchSvc) { try { $preBenchSvc.Dispose() } catch {} }

# [0/5] Path Safety Check (Downloads / OneDrive / Spaces / Parens / Cyrillic)
$needsMove = (-not (Test-Path -LiteralPath (Join-Path $Root '.git'))) -and (-not (Test-Path -LiteralPath (Join-Path $Root 'dev'))) -and (-not $StrategyOnly) -and ($Root -notmatch '^(?i)C:\\Zapret2\\?$') -and (
    ($Root -match '(?i)\\(OneDrive(?: - [^\\]+)?|Temp)\\') -or
    ($Root -match '[\s()]') -or
    ($Root -match '[\u0400-\u04FF]')
)
if ($needsMove -and -not $NonInteractive) {
    Write-Host "`n  [ВНИМАНИЕ] Папка находится в ненадёжном пути:" -ForegroundColor Yellow
    Write-Host "             $Root" -ForegroundColor Gray
    Write-Host "             Пути в Загрузках, с пробелами/скобками или кириллицей часто ломают службы." -ForegroundColor Gray
    $mv = Read-Host '  Перенести и установить в чистую папку C:\Zapret2? [Д/н] (Enter = Да)'
    if ([string]::IsNullOrWhiteSpace($mv) -or $mv -notmatch '^[nNнН]') {
        $targetRoot = 'C:\Zapret2\'
        Write-Host '  [*] Остановка старых служб и копирование в C:\Zapret2...' -ForegroundColor Cyan
        foreach ($s in @('zapret', 'zapret2', 'zapret-tgws', 'WinDivert', 'WinDivert14')) {
            Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "stop $s" -WindowStyle Hidden -Wait | Out-Null
        }
        Get-Process -Name 'winws2','winws','tg-ws-proxy' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 400
        if (-not (Test-Path -LiteralPath $targetRoot)) { New-Item -ItemType Directory -Path $targetRoot -Force | Out-Null }
        $global:LASTEXITCODE = 0
        & "$env:SystemRoot\System32\robocopy.exe" (Format-Z2DirNoSlash $Root) (Format-Z2DirNoSlash $targetRoot) /E /R:2 /W:1 /NFL /NDL /NJH /NJS /NC /NS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) {
            Write-Host "  [!] Ошибка переноса файлов в C:\Zapret2 (robocopy exit=$LASTEXITCODE) — продолжаю из текущей папки." -ForegroundColor Yellow
        } else {
            $Root = $targetRoot
            $env:Z2_ROOT = $Root
            $ListsDir = Join-Path $Root 'lists'
            Write-Host '  [OK] Сборка перенесена в C:\Zapret2 (дальнейшая установка идёт оттуда)' -ForegroundColor Green
        }
    }
}

$probeConf = Join-Path $env:TEMP "z2_auto_$PID.conf"
$benchCompleted = $false
try {
$initialIpsetUpdated = $true
if (-not $StrategyOnly) {
# [1/5] System Prep, Legacy Zapret1/WinDivert Cleanup & Lists Auto-Update
Write-Host "`n  Шаг 1 из 5: Подготовка системы, очистка старых драйверов и обновление списков..." -ForegroundColor Yellow
$legacyFound = @()
if (Get-Service -Name 'zapret' -ErrorAction SilentlyContinue) {
    Stop-Service -Name 'zapret' -Force -ErrorAction SilentlyContinue
}
foreach ($oldSvc in @('zapret2', 'discordfix_zapret', 'winws1', 'GoodbyeDPI')) {
    if (Get-Service -Name $oldSvc -ErrorAction SilentlyContinue) {
        $legacyFound += $oldSvc
        Stop-Service -Name $oldSvc -Force -ErrorAction SilentlyContinue
        Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "delete $oldSvc" -WindowStyle Hidden -Wait | Out-Null
    }
}
Get-Process -Name 'winws2','winws','goodbyedpi' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300
foreach ($oldDrv in @('WinDivert', 'WinDivert14')) {
    Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "stop $oldDrv" -WindowStyle Hidden -Wait | Out-Null
    Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "delete $oldDrv" -WindowStyle Hidden -Wait | Out-Null
}
if ($legacyFound.Count -gt 0) {
    Write-Host ("        [OK] Убраны конфликтующие службы Zapret1/DPI: {0}" -f ($legacyFound -join ', ')) -ForegroundColor Green
}
& "$env:SystemRoot\System32\netsh.exe" interface tcp set global timestamps=enabled >$null 2>&1
$icaclsExe = "$env:SystemRoot\System32\icacls.exe"
$rootCleanAcl = Format-Z2DirNoSlash $Root
$asUtils = Join-Path $Root 'utils'
$asBin   = Join-Path $Root 'bin'
$asLogs  = Join-Path $asBin 'logs'
$asExe   = Join-Path $asBin 'tg-ws-proxy.exe'
$asConf  = Join-Path $asUtils 'tgws_proxy.conf'
if ($rootCleanAcl.Length -gt 3 -and $rootCleanAcl -notmatch '(?i)\\(Users|Downloads|Desktop|OneDrive|Temp)(\\|$)') {
    & $icaclsExe "$rootCleanAcl" /setowner "*S-1-5-32-544" /T /C /L /Q >$null 2>&1
    & $icaclsExe "$rootCleanAcl" /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" /grant:r "*S-1-5-32-544:(OI)(CI)F" /grant:r "*S-1-5-32-545:(OI)(CI)RX" /T /C /L /Q >$null 2>&1
    # Restore minimal NetworkService (*S-1-5-20) rights for zapret-tgws
    & $icaclsExe "$rootCleanAcl" /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1
    if (Test-Path -LiteralPath $asUtils) { & $icaclsExe "$asUtils" /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 }
    if (Test-Path -LiteralPath $asBin)   { & $icaclsExe "$asBin"   /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 }
    if (Test-Path -LiteralPath $asExe)   { & $icaclsExe "$asExe"   /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 }
    if (Test-Path -LiteralPath $asConf)  { & $icaclsExe "$asConf"  /L /grant:r "*S-1-5-20:(R)"  /Q >$null 2>&1 }
    if (Test-Path -LiteralPath $asBin) {
        if (-not (Test-Path -LiteralPath $asLogs)) { try { New-Item -ItemType Directory -Path $asLogs -Force | Out-Null } catch {} }
        if (Test-Path -LiteralPath $asLogs) {
            & $icaclsExe "$asLogs" /L /grant:r "*S-1-5-20:(OI)(CI)(M)" /Q >$null 2>&1
            Get-ChildItem -LiteralPath $asLogs -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
                if (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) { & $icaclsExe $_.FullName /L /reset /Q >$null 2>&1 }
            }
        }
    }
} elseif ($rootCleanAcl.Length -gt 3) {
    & $icaclsExe "$rootCleanAcl" /grant "*S-1-5-18:(OI)(CI)F" /grant "*S-1-5-32-544:(OI)(CI)F" /T /C /L /Q >$null 2>&1
    $asUtilsUsr = Join-Path $rootCleanAcl 'utils'
    $asBinUsr   = Join-Path $rootCleanAcl 'bin'
    $asLogsUsr  = Join-Path $asBinUsr 'logs'
    $asTgExeUsr = Join-Path $asBinUsr 'tg-ws-proxy.exe'
    $asTgCfgUsr = Join-Path $asUtilsUsr 'tgws_proxy.conf'
    & $icaclsExe "$rootCleanAcl" /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1
    if (Test-Path -LiteralPath $asUtilsUsr) { & $icaclsExe "$asUtilsUsr" /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 }
    if (Test-Path -LiteralPath $asBinUsr)   { & $icaclsExe "$asBinUsr"   /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 }
    if (Test-Path -LiteralPath $asTgExeUsr) { & $icaclsExe "$asTgExeUsr" /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 }
    if (Test-Path -LiteralPath $asTgCfgUsr) { & $icaclsExe "$asTgCfgUsr" /L /grant:r "*S-1-5-20:(R)"  /Q >$null 2>&1 }
    if (Test-Path -LiteralPath $asBinUsr) {
        if (-not (Test-Path -LiteralPath $asLogsUsr)) { try { New-Item -ItemType Directory -Path $asLogsUsr -Force | Out-Null } catch {} }
        if (Test-Path -LiteralPath $asLogsUsr) {
            $liUsr = Get-Item -LiteralPath $asLogsUsr -Force -ErrorAction SilentlyContinue
            if ($null -ne $liUsr -and (($liUsr.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0)) {
                & $icaclsExe "$asLogsUsr" /L /grant:r "*S-1-5-20:(OI)(CI)(M)" /Q >$null 2>&1
            }
        }
    }
} else {
    if (Test-Path -LiteralPath $asUtils) { & $icaclsExe "$asUtils" /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 }
    if (Test-Path -LiteralPath $asBin)   { & $icaclsExe "$asBin"   /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 }
    if (Test-Path -LiteralPath $asExe)   { & $icaclsExe "$asExe"   /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 }
    if (Test-Path -LiteralPath $asConf)  { & $icaclsExe "$asConf"  /L /grant:r "*S-1-5-20:(R)"  /Q >$null 2>&1 }
    if (Test-Path -LiteralPath $asBin) {
        if (-not (Test-Path -LiteralPath $asLogs)) { try { New-Item -ItemType Directory -Path $asLogs -Force | Out-Null } catch {} }
        if (Test-Path -LiteralPath $asLogs) {
            & $icaclsExe "$asLogs" /L /grant:r "*S-1-5-20:(OI)(CI)(M)" /Q >$null 2>&1
        }
    }
}

if (-not (Test-Path -LiteralPath $ListsDir)) { New-Item -ItemType Directory -Path $ListsDir -Force | Out-Null }
$pIpEx = Join-Path $ListsDir 'ipset-exclude-user.txt'
if (-not (Test-Path -LiteralPath $pIpEx) -or (Get-Item -LiteralPath $pIpEx).Length -eq 0) {
    [System.IO.File]::WriteAllText($pIpEx, "203.0.113.113/32`r`n", $utf8NoBom)
}
$pGenUser = Join-Path $ListsDir 'list-general-user.txt'
if (-not (Test-Path -LiteralPath $pGenUser) -or (Get-Item -LiteralPath $pGenUser).Length -eq 0) {
    [System.IO.File]::WriteAllText($pGenUser, "# Never leave this file empty`r`ndomain.example.abc`r`n", $utf8NoBom)
}
$pExUser = Join-Path $ListsDir 'list-exclude-user.txt'
if (-not (Test-Path -LiteralPath $pExUser) -or (Get-Item -LiteralPath $pExUser).Length -eq 0) {
    [System.IO.File]::WriteAllText($pExUser, "domain.example.abc`r`n", $utf8NoBom)
}
$pAuto = Join-Path $ListsDir 'list-auto.txt'
if (-not (Test-Path -LiteralPath $pAuto)) {
    [System.IO.File]::WriteAllText($pAuto, "", $utf8NoBom)
}
& $icaclsExe $pAuto /L /grant "*S-1-5-18:(M)" /grant "*S-1-5-32-544:(M)" /Q >$null 2>&1

[System.IO.File]::WriteAllText((Join-Path $Root 'utils\autohostlist.enabled'), "1`r`n", $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $Root 'utils\warp_unblock.enabled'), "1`r`n", $utf8NoBom)

$initialIpsetUpdated = Update-IpsetAndHosts $false


# [2/5] UDP Fake Optimization
Write-Host "`n  Шаг 2 из 5: Подбор оптимального UDP-фейка для голоса Discord и игр..." -ForegroundColor Yellow
& (Join-Path $Root 'utils\fake_selector.ps1') -Action auto -Root $Root

# [3/5] Benchmark Core Strategies
Write-Host "`n  Шаг 3 из 5: (=^.^=) Котек тестирует стратегии на вашем провайдере ($($TestUrls.Count) целей)..." -ForegroundColor Yellow
} else {
Write-Host "`n  [*] Быстрый подбор стратегии DPI ($($TestUrls.Count) целей, без изменения остальных настроек)..." -ForegroundColor Yellow
if (Get-Command Ensure-Z2TcpTimestamps -ErrorAction SilentlyContinue) { Ensure-Z2TcpTimestamps }
}
if ((Test-Path -LiteralPath (Join-Path $Root 'utils\vpn_ifidx.enabled')) -and (Test-Path -LiteralPath (Join-Path $Root 'utils\nlm_helper.ps1'))) {
    try {
        . (Join-Path $Root 'utils\nlm_helper.ps1') -Root $Root
        if (Get-Command Update-Z2VpnIfIdxFilter -ErrorAction SilentlyContinue) { [void](Update-Z2VpnIfIdxFilter $Root) }
    } catch {}
}
$syncListsScript = Join-Path $Root 'utils\sync_lists.ps1'
if (Test-Path -LiteralPath $syncListsScript -PathType Leaf) {
    try { & $syncListsScript -Root $Root } catch {}
}
Stop-Z2ServiceAndProcess -ServiceName 'zapret' -ServiceTimeoutSec 5 -ProcessTimeoutMs 3000

$Candidates = @(
    @{ File = 'general (ALT).bat';               Bonus = 0 },
    @{ File = 'general (ALT7).bat';              Bonus = 0 },
    @{ File = 'custom_tls_clone_autottl.bat';    Bonus = 0 },
    @{ File = 'custom_udplen_multidisorder.bat'; Bonus = 0 },
    @{ File = 'custom_wssize_antifreeze.bat';    Bonus = 0 },
    @{ File = 'custom_md5_disorder.bat';         Bonus = 0 },
    @{ File = 'general (ALT12).bat';             Bonus = 0 },
    @{ File = 'general (ALT14).bat';             Bonus = 0 },
    @{ File = 'general (EXP).bat';               Bonus = 0 },
    @{ File = 'general (FAKE TLS AUTO).bat';     Bonus = 0 },
    @{ File = 'custom_delayed_split.bat';        Bonus = 0 },
    @{ File = 'custom_valorant_end.bat';         Bonus = 0 },
    @{ File = 'custom_fakeddisorder_pad.bat';    Bonus = 0 },
    @{ File = 'custom_auto_circular.bat';        Bonus = 0 }
)

# Auto-discover any custom *.bat strategies in strategies\ (and fallback root)
$skipBats = @('1_AUTO_SETUP.bat','2_KOTEK.bat','!_START_KOTEK.bat','KOTEK.bat','AUTO_SETUP.bat','PAUSE_RESUME.bat','UNINSTALL.bat','DEEP_OPTIMIZE.bat','service.bat')
$knownFiles = @($Candidates | ForEach-Object { $_.File.ToLowerInvariant() })
$StratDir = Join-Path $Root 'strategies'
foreach ($searchDir in @($StratDir, $Root)) {
    if (-not (Test-Path -LiteralPath $searchDir)) { continue }
    Get-ChildItem -LiteralPath $searchDir -Filter '*.bat' -File | Sort-Object Name | ForEach-Object {
        if ($skipBats -notcontains $_.Name -and $knownFiles -notcontains $_.Name.ToLowerInvariant()) {
            $Candidates += @{ File = $_.Name; Bonus = 0 }
            $knownFiles += $_.Name.ToLowerInvariant()
        }
    }
}
$PrimaryCount = $Candidates.Count
$ArchDir = Join-Path $Root 'configs_archive'
$archBackups = @('custom_oob_ts.bat', 'general (ALT8).bat', 'general (FAKE TLS AUTO ALT2).bat')
if (Test-Path -LiteralPath $ArchDir) {
    foreach ($ab in $archBackups) {
        if ((Test-Path -LiteralPath (Join-Path $ArchDir $ab)) -and ($knownFiles -notcontains $ab.ToLowerInvariant())) {
            $Candidates += @{ File = $ab; Bonus = 0; IsArchive = $true }
            $knownFiles += $ab.ToLowerInvariant()
        }
    }
}

$TestTargets = @(Get-Z2Targets -Root $Root -Mode 'CORE')
$TestUrls = @($TestTargets | ForEach-Object { $_.Url })
$ytTotal  = @($TestTargets | Where-Object { $_.Cat -eq 'YT' }).Count
$dcTotal  = @($TestTargets | Where-Object { $_.Cat -eq 'DC' }).Count
$padHdr = 'X-Pad: ' + ('A' * 3072)

$BestFile = 'general (ALT).bat'
$BestPath = Join-Path $StratDir $BestFile
$BestScore = -1
$BestOkCount = 0; $BestYtOk = $false; $BestDcOk = $false; $BestFreezeOk = $false; $BestAvgMs = 9999

# Check if curl supports --parallel (-Z) for fast simultaneous probing
$curlHasParallel = $false
if (Test-Path -LiteralPath $curlExe) {
    $curlHelp = & $curlExe --help all 2>$null | Out-String
    if ($curlHelp -match '--parallel') { $curlHasParallel = $true }
}

$invCulture = [System.Globalization.CultureInfo]::InvariantCulture

$catFrames = @('(=^.^=) .  ', '(=^.^=) .. ', '(=^.^=) ...', '(=-.-=) ...', '(=-.-=)  ~ ', '(=^.^=)    ')
$catStep = 0
foreach ($cand in $Candidates) {
    $catStep++
    $cf = $catFrames[$catStep % $catFrames.Count]
    Write-Host ("`r  {0} [{1}/{2}] Проверяю {3,-34}" -f $cf, $catStep, $Candidates.Count, $cand.File) -NoNewline -ForegroundColor Cyan
    $batPath = Join-Path $StratDir $cand.File
    if (-not (Test-Path -LiteralPath $batPath)) { $batPath = Join-Path $ArchDir $cand.File }
    if (-not (Test-Path -LiteralPath $batPath)) { $batPath = Join-Path $Root $cand.File }
    if (-not (Test-Path -LiteralPath $batPath)) { continue }

    $env:Z2_ROOT = $Root
    $env:Z2_BAT = $batPath
    $env:Z2_CONF = $probeConf
    $env:Z2_AUTOHOST = '0'
    $env:Z2_SKIP_NLM_AUTO = '1'
    $env:Z2_SKIP_SYNC_LISTS = '1'
    $env:BIN = Join-Path $Root 'bin\'
    $env:LISTS = Join-Path $Root 'lists\'
    $env:LUA = Join-Path $Root 'lua\'
    $env:DISCORD_FAKE = Join-Path $Root 'bin\ACTIVE_DISCORD_UDP.bin'
    $env:GAME_FAKE = Join-Path $Root 'bin\ACTIVE_GAME_UDP.bin'
    $env:GameFilter = '12'
    $env:GameFilterTCP = '12'
    $env:GameFilterUDP = '12'

    try {
        $global:LASTEXITCODE = 0
        & (Join-Path $Root 'utils\build_service_conf.ps1')
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $probeConf)) { throw "exit $LASTEXITCODE" }
    } catch {
        Write-Host ("        - {0,-28} : Ошибка сборки конфига" -f $cand.File) -ForegroundColor Red
        continue
    }

    $winwsExe = Join-Path $Root 'bin\winws2.exe'
    $proc = $null
    try {
        $proc = Start-Z2WinwsProcess -WinwsExe $winwsExe -ConfPath $probeConf
    } catch {}
    if ($NonInteractive) {
        Write-Host ("[{0}/{1}] Тестирую {2}..." -f $catStep, $Candidates.Count, $cand.File)
        Start-Sleep -Milliseconds 650
    } else {
        $animFrames = @('(=^.^=) .  ', '(=^.^=) .. ', '(=^.^=) ...', '(=-.-=) ...', '(=-.-=)  ~ ', '(=^.^=)    ')
        for ($af = 0; $af -lt 6; $af++) {
            $fr = $animFrames[$af % $animFrames.Count]
            Update-Kotek
            Write-Host ("`r  {0} [{1}/{2}] Тестирую {3,-34}" -f $fr, $catStep, $Candidates.Count, $cand.File) -NoNewline -ForegroundColor Cyan
            Start-Sleep -Milliseconds 280
        }
    }
    if ($null -eq $proc -or $proc.HasExited) {
        if ($null -ne $proc) { try { $proc.Dispose() } catch {} }
        Write-Host ("`r" + (" " * 78) + "`r") -NoNewline
        Write-Host ("        - {0,-28} : [X] winws2.exe упал при старте" -f $cand.File) -ForegroundColor Red
        Stop-Z2ServiceAndProcess -ServiceName 'zapret' -ServiceTimeoutSec 5 -ProcessTimeoutMs 3000
        continue
    }

    $okCount = 0
    $ytHits = 0
    $dcHits = 0
    $totalMs = 0.0
    $rawLines = @()

    $heavyRx = 'speed\.cloudflare\.com|^https?://www\.youtube\.com/?$|i\.ytimg\.com/.+maxresdefault\.jpg'
    $curlFmt = '%{url_effective}|%{http_code}|%{time_total}|%{size_download}|%{exitcode}|%{speed_download}'
    if ($curlHasParallel) {
        $cArgs = @('-q', '-Z', '--parallel-max', '20')
        for ($ui = 0; $ui -lt $TestUrls.Count; $ui++) {
            if ($ui -gt 0) { $cArgs += '-:' }
            $u = $TestUrls[$ui]
            $tLim = if ($u -match $heavyRx) { '6' } else { '4' }
            $cArgs += @('--noproxy', '*', '-4', '-s', '--max-time', $tLim, '-w', ($curlFmt + '\n'), '-o', 'NUL')
            if ($u -eq 'https://one.one.one.one' -or $u -eq 'https://cloudflare-dns.com') {
                $cArgs += @('-H', $padHdr)
            }
            $cArgs += $u
        }
        try {
            $codesOut = & $curlExe @cArgs 2>$null
            $rawLines = ($codesOut -split "`r?`n")
        } catch {}
    } else {
        foreach ($u in $TestUrls) {
            try {
                $tLim = if ($u -match $heavyRx) { '6' } else { '4' }
                $one = if ($u -eq 'https://one.one.one.one' -or $u -eq 'https://cloudflare-dns.com') {
                    & $curlExe -q --noproxy '*' -4 -s -H $padHdr -o NUL -w $curlFmt --max-time $tLim $u 2>$null
                } else {
                    & $curlExe -q --noproxy '*' -4 -s -o NUL -w $curlFmt --max-time $tLim $u 2>$null
                }
                if ($one) { $rawLines += $one }
            } catch {}
        }
    }

    $cfFreezeOk = $false; $ytPageOk = $false; $ytImgOk = $false; $ytFreezeOk = $false; $canaryOk = $false
    foreach ($line in $rawLines) {
        $tr = $line.Trim()
        if (-not $tr) { continue }
        $parts = $tr -split '\|'
        if ($parts.Count -lt 3) { continue }
        $uEff = $parts[0].ToLowerInvariant()
        $code = $parts[1].Trim()
        $tStr = $parts[2].Trim().Replace(',', '.')
        $dlBytes = 0L
        if ($parts.Count -ge 4) { [void][long]::TryParse($parts[3].Trim(), [ref]$dlBytes) }
        $secVal = 0.0
        [void][double]::TryParse($tStr, [System.Globalization.NumberStyles]::Float, $invCulture, [ref]$secVal)
        $isHeavy = ($uEff -match $heavyRx)
        $targetMax = if ($isHeavy) { 6.0 } else { 4.0 }
        $exitOk = $true
        if ($parts.Count -ge 5 -and $parts[4].Trim() -match '^\d+$') {
            $exitOk = ($parts[4].Trim() -eq '0')
        } elseif ($secVal -ge ($targetMax - 0.15)) {
            $exitOk = $false
        }
        $spdBytes = 0.0
        if ($parts.Count -ge 6) { [void][double]::TryParse($parts[5].Trim().Replace(',', '.'), [System.Globalization.NumberStyles]::Float, $invCulture, [ref]$spdBytes) }
        if (-not $exitOk) { continue }
        if ($code -match '^(200|204|301|302|307|308|400|403|404)$') {
            if ($uEff -match 'redirector\.googlevideo\.com' -and $code -notmatch '^(200|204|301|302)$') { continue }
            if ($uEff -match '^https?://www\.youtube\.com/?$' -and $code -eq '200' -and $dlBytes -lt 65536) { continue }
            if ($uEff -match 'speed\.cloudflare\.com') {
                $cfMin = if ($uEff -match '262144') { 200000L } else { 50000L }
                if ($dlBytes -lt $cfMin) { continue }
                $cfFreezeOk = $true
            }
            $okCount++
            $totalMs += ($secVal * 1000.0)
            if ($uEff -match '^https?://www\.youtube\.com/?$' -and $code -eq '200' -and $dlBytes -ge 65536) {
                $ytPageOk = $true
            }
            if ($uEff -match 'i\.ytimg\.com/.+maxresdefault\.jpg' -and $code -eq '200' -and $dlBytes -ge 40960 -and $spdBytes -ge 40000) {
                $ytImgOk = $true
            }
            if ($uEff -match 'youtube\.com|ytimg\.com|ggpht\.com|googleapis\.com|googlevideo\.com') { $ytHits++ }
            if ($uEff -match 'discord\.com|discordapp\.com|discord\.gg') { $dcHits++ }
            if ($uEff -match 'githubusercontent\.com|github\.com') { $canaryOk = $true }
        }
    }
    $ytFreezeOk = ($ytPageOk -and $ytImgOk)
    $freezeOk = ($cfFreezeOk -and $ytFreezeOk)

    if ($null -ne $proc) {
        if (-not $proc.HasExited) {
            try { $proc.Kill(); [void]$proc.WaitForExit(3000) } catch {}
        }
        try { $proc.Dispose() } catch {}
    }
    Stop-Z2ServiceAndProcess -ServiceName 'zapret' -ServiceTimeoutSec 5 -ProcessTimeoutMs 3000

    $avgMs = if ($okCount -gt 0) { [int][Math]::Round($totalMs / $okCount) } else { 3000 }
    $ytOk = ($ytHits -ge 2 -and $ytFreezeOk)
    $dcOk = ($dcHits -ge 2)
    $speedBonus = [Math]::Max(0, [int][Math]::Round(30.0 - ($avgMs / 50.0)))
    $canaryPen = if (-not $canaryOk -and $okCount -ge 4) { -25 } else { 0 }
    $score = ($okCount * 20) + ($(if ($ytOk) { 45 } else { 0 })) + ($(if ($ytFreezeOk) { 35 } else { 0 })) + ($(if ($dcOk) { 35 } else { 0 })) + ($(if ($cfFreezeOk) { 30 } else { 0 })) + $speedBonus + $(if ($okCount -gt 0) { $cand.Bonus } else { 0 }) + $canaryPen

    $ytLbl = if ($ytOk) { 'OK  ' } else { 'FAIL' }
    $dcLbl = if ($dcOk) { 'OK  ' } else { 'FAIL' }
    $frLbl = if ($freezeOk) { 'OK  ' } else { 'SLOW' }
    Write-Host ("`r" + (" " * 78) + "`r") -NoNewline
    Write-Host ("        - {0,-28} : {1,2}/{2} | YT:{3} DC:{4} | 16-20KB:{5} | ~{6,4} мс" -f $cand.File, $okCount, $TestUrls.Count, $ytLbl, $dcLbl, $frLbl, $avgMs) -ForegroundColor Gray

    try {
        $scFile = Join-Path $Root 'utils\strategy_scores.json'
        $scMap = @{}
        if (Test-Path -LiteralPath $scFile) {
            try { $prevSc = Get-Content -LiteralPath $scFile -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop } catch { $prevSc = $null }
            if ($prevSc) { foreach ($pr in $prevSc.PSObject.Properties) { $scMap[$pr.Name] = $pr.Value } }
        }
        $scMap[$cand.File] = [PSCustomObject]@{ ok=$okCount; total=$TestUrls.Count; ms=$avgMs; yt=$ytOk; dc=$dcOk; ytHits=$ytHits; ytTotal=$ytTotal; dcHits=$dcHits; dcTotal=$dcTotal; freeze=$freezeOk; ytF=$ytFreezeOk; cfF=$cfFreezeOk; ts=(Get-Date -Format 'yyyy-MM-dd HH:mm') }
        $scTmp = "$scFile.tmp_$PID"
        [System.IO.File]::WriteAllText($scTmp, ($scMap | ConvertTo-Json -Depth 4), $utf8NoBom)
        Move-Item -LiteralPath $scTmp -Destination $scFile -Force -ErrorAction Stop
    } catch {
        if ($scTmp -and (Test-Path -LiteralPath $scTmp)) { Remove-Item -LiteralPath $scTmp -Force -ErrorAction SilentlyContinue }
    }
    if ($score -gt $BestScore) {
        $BestScore = $score
        $BestFile = $cand.File
        $BestPath = $batPath
        $BestOkCount = $okCount
        $BestYtOk = $ytOk
        $BestDcOk = $dcOk
        $BestFreezeOk = $freezeOk
        $BestAvgMs = $avgMs
    }
    # Fast early-exit in StrategyOnly mode: stop immediately as soon as a >=90% HD OK strategy is found
    if ($StrategyOnly -and $catStep -le $PrimaryCount) {
        $minFastOk = [int][Math]::Ceiling($TestUrls.Count * 0.90)
        if ($BestOkCount -ge $minFastOk -and $BestYtOk -and $BestDcOk -and $BestFreezeOk) {
            Write-Host ("        [БЫСТРО] Отличная стратегия найдена сразу (${BestFile}: $BestOkCount/$($TestUrls.Count), HD OK, ~${BestAvgMs} мс) — остальные не требуются.") -ForegroundColor Green
            break
        }
    }
    # Smart 2-stage: after primary strategies, stop early if we already found an ideal >=85% match with HD OK
    if ($catStep -eq $PrimaryCount -and $Candidates.Count -gt $PrimaryCount) {
        $minIdealOk = [int][Math]::Ceiling($TestUrls.Count * 0.85)
        if ($BestOkCount -ge $minIdealOk -and $BestYtOk -and $BestDcOk -and $BestFreezeOk) {
            Write-Host ("        [БЫСТРО] Найдена отличная стратегия (${BestFile}: $BestOkCount/$($TestUrls.Count), HD: OK, ~${BestAvgMs} мс) — архивные стратегии не требуются.") -ForegroundColor Green
            break
        } else {
            Write-Host '        [*] Основные стратегии не дали 85%+ с 64КБ — подключаю резервные из configs_archive\...' -ForegroundColor Yellow
        }
    }
}
$benchCompleted = $true
} finally {
    $env:Z2_SKIP_NLM_AUTO = $null
    $env:Z2_SKIP_SYNC_LISTS = $null
    Stop-Z2ServiceAndProcess -ServiceName 'zapret' -ServiceTimeoutSec 5 -ProcessTimeoutMs 3000
    if (Test-Path -LiteralPath $probeConf) { Remove-Item -LiteralPath $probeConf -Force -ErrorAction SilentlyContinue }
    if (-not $benchCompleted -and $wasRunningBeforeBench) {
        Start-Service -Name 'zapret' -ErrorAction SilentlyContinue
    }
}

if ($BestScore -lt 0 -or $BestOkCount -le 0) {
    Write-Host "`n  [X] Ни одна стратегия не смогла запуститься во время тестирования!" -ForegroundColor Red
    if ($wasRunningBeforeBench) {
        Write-Host '  [*] Восстанавливаю прежнюю службу zapret...' -ForegroundColor Yellow
        Start-Service -Name 'zapret' -ErrorAction SilentlyContinue
    }
    exit 1
}

$bestPct = if ($TestUrls.Count -gt 0) { [int][Math]::Round(100.0 * $BestOkCount / $TestUrls.Count) } else { 0 }
Write-Host "`n        [ЛУЧШАЯ] Выбрана стратегия: $BestFile ($BestOkCount/$($TestUrls.Count) · $bestPct%)" -ForegroundColor $(if ($bestPct -ge 85) { 'Green' } else { 'Yellow' })
try {
    $resObj = [PSCustomObject]@{ strategy = $BestFile; ok = $BestOkCount; total = $TestUrls.Count; pct = $bestPct }
    Set-Z2FileGroup @{ (Join-Path $Root 'utils\last_autosetup.json') = [Text.Encoding]::UTF8.GetBytes(($resObj | ConvertTo-Json -Compress)) }
} catch {}

# [4/5] Install & Start zapret Windows Service with Winner Strategy
# NLM VPN auto-exclusion is opt-in since v1.1.1 (do not auto-enable during setup)
if ($StrategyOnly) {
    Write-Host "`n  [*] Применяю лучшую стратегию ($BestFile) в службу 'zapret'..." -ForegroundColor Yellow
} else {
    Write-Host "`n  Шаг 4 из 5: (=^o^=) Котек ставит службу 'zapret' ($BestFile)..." -ForegroundColor Yellow
}
$gfFile = Join-Path $Root 'utils\game_filter.enabled'
$gfTcp = '12'; $gfUdp = '12'; $gfMode = 'disabled'; $tcpR = '1024-65535'; $udpR = '1024-65535'
if (Test-Path -LiteralPath $gfFile) {
    foreach ($gl in (Get-Content -LiteralPath $gfFile)) {
        if ($gl -match '^(?i)mode=(.+)$') { $gfMode = $matches[1].Trim() }
        elseif ($gl -match '^(?i)tcp=(.+)$') { $tcpR = $matches[1].Trim() }
        elseif ($gl -match '^(?i)udp=(.+)$') { $udpR = $matches[1].Trim() }
    }
    if ($gfMode -ieq 'all') { $gfTcp = $tcpR; $gfUdp = $udpR }
    elseif ($gfMode -ieq 'tcp') { $gfTcp = $tcpR }
    elseif ($gfMode -ieq 'udp') { $gfUdp = $udpR }
}
$env:GameFilterTCP = $gfTcp
$env:GameFilterUDP = $gfUdp
$env:GameFilter = if ($gfTcp -ne '12') { $gfTcp } else { $gfUdp }
$winwsExe = Join-Path $Root 'bin\winws2.exe'
$confWin  = Join-Path $Root 'bin\service.conf'
$tmpConfA = Join-Path $Root "bin\service.conf.tmp_$PID"
$bakConfA = Join-Path $Root "bin\service.conf.bak_$PID"
$hadOldConfA = Test-Path -LiteralPath $confWin
$env:Z2_ROOT = $Root
$env:Z2_BAT = if ($BestPath -and (Test-Path -LiteralPath $BestPath)) { $BestPath } else { Join-Path $StratDir $BestFile }
$env:Z2_CONF = $tmpConfA
$env:Z2_AUTOHOST = if ($StrategyOnly) { if (Test-Path -LiteralPath (Join-Path $Root 'utils\autohostlist.enabled')) { '1' } else { '0' } } else { '1' }
$env:BIN = Join-Path $Root 'bin\'
$env:LISTS = Join-Path $Root 'lists\'
$env:LUA = Join-Path $Root 'lua\'
$env:DISCORD_FAKE = Join-Path $Root 'bin\ACTIVE_DISCORD_UDP.bin'
$env:GAME_FAKE = Join-Path $Root 'bin\ACTIVE_GAME_UDP.bin'
$zapretOk = $false
$confBuildFailed = $false
$stText = 'NOT_INSTALLED'
$stratShort = [System.IO.Path]::GetFileNameWithoutExtension($BestFile)
try {
    $global:LASTEXITCODE = 0
    & (Join-Path $Root 'utils\build_service_conf.ps1')
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tmpConfA)) {
        Write-Host "        [X] ОШИБКА сборки bin\service.conf для $BestFile (код $LASTEXITCODE)" -ForegroundColor Red
        $confBuildFailed = $true
        throw 'Z2_CONF_BUILD_FAIL'
    }

    $svcZPre = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    $svcZExists = ($null -ne $svcZPre)
    if ($svcZPre) { try { $svcZPre.Dispose() } catch {} }
    Stop-Z2ServiceAndProcess -ServiceName 'zapret' -ServiceTimeoutSec 5 -ProcessTimeoutMs 3000

    if ($hadOldConfA) { Copy-Item -LiteralPath $confWin -Destination $bakConfA -Force -ErrorAction Stop }
    Move-Item -LiteralPath $tmpConfA -Destination $confWin -Force -ErrorAction Stop

    $binEscaped = "\`"$winwsExe\`" @\`"$confWin\`""
    $zDepend = if (Get-Command Get-Z2ZapretDepend -ErrorAction SilentlyContinue) { Get-Z2ZapretDepend } else { 'BFE/nlasvc' }
    if ($svcZExists) {
        $pCfgA = Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "config zapret binPath= `"$binEscaped`" DisplayName= `"zapret`" start= auto depend= $zDepend" -WindowStyle Hidden -Wait -PassThru
        $cfgRc = if ($null -ne $pCfgA) { $pCfgA.ExitCode } else { 1 }
        if ($null -ne $pCfgA) { try { $pCfgA.Dispose() } catch {} }
        if ($cfgRc -ne 0) {
            Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "create zapret binPath= `"$binEscaped`" DisplayName= `"zapret`" start= auto depend= $zDepend" -WindowStyle Hidden -Wait | Out-Null
        }
    } else {
        Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "create zapret binPath= `"$binEscaped`" DisplayName= `"zapret`" start= auto depend= $zDepend" -WindowStyle Hidden -Wait | Out-Null
    }
    Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "description zapret `"Zapret2 DPI bypass software (winws2)`"" -WindowStyle Hidden -Wait | Out-Null
    Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "failure zapret reset= 60 actions= restart/2000/restart/5000/restart/10000" -WindowStyle Hidden -Wait | Out-Null
    Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "failureflag zapret 1" -WindowStyle Hidden -Wait | Out-Null
    Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "start zapret" -WindowStyle Hidden -Wait | Out-Null

    for ($w = 0; $w -lt 10; $w++) {
        $svcZapret = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
        $winwsProc = Get-Process -Name 'winws2' -ErrorAction SilentlyContinue
        $stText = if ($null -ne $svcZapret) { [string]$svcZapret.Status } else { 'NOT_INSTALLED' }
        $isUp = ($null -ne $svcZapret -and $svcZapret.Status -eq 'Running' -and $null -ne $winwsProc)
        if ($null -ne $svcZapret) { try { $svcZapret.Dispose() } catch {} }
        if ($isUp) {
            $zapretOk = $true
            break
        }
        Start-Sleep -Milliseconds 300
    }

    if ($zapretOk) {
        & "$env:SystemRoot\System32\reg.exe" add "HKLM\System\CurrentControlSet\Services\zapret" /v zapret-discord-youtube /t REG_SZ /d $stratShort /f >$null 2>&1
        Write-Host "        [OK] Служба 'zapret' установлена и ЗАПУЩЕНА (winws2.exe активен)." -ForegroundColor Green
    } else {
        Write-Host "        [X] ОШИБКА: Служба 'zapret' не запущена (статус: $stText)!" -ForegroundColor Red
        Write-Host "            Попробуйте перенести папку в C:\Zapret2 и отключить конфликтующий антивирус/VPN." -ForegroundColor Yellow
    }
} catch {
    if ($_.Exception.Message -ne 'Z2_CONF_BUILD_FAIL') {
        Write-Host ("        [X] ОШИБКА при установке службы 'zapret': {0}" -f $_.Exception.Message) -ForegroundColor Red
    }
    $zapretOk = $false
} finally {
    if (Test-Path -LiteralPath $tmpConfA) { Remove-Item -LiteralPath $tmpConfA -Force -ErrorAction SilentlyContinue }
    if ($zapretOk) {
        if (Test-Path -LiteralPath $bakConfA) { Remove-Item -LiteralPath $bakConfA -Force -ErrorAction SilentlyContinue }
    } else {
        Stop-Z2ServiceAndProcess -ServiceName 'zapret' -ServiceTimeoutSec 5 -ProcessTimeoutMs 3000
        if ($hadOldConfA -and (Test-Path -LiteralPath $bakConfA)) {
            Move-Item -LiteralPath $bakConfA -Destination $confWin -Force -ErrorAction SilentlyContinue
            Write-Host "            Выполнен откат к прежней конфигурации bin\service.conf." -ForegroundColor Yellow
        }
        if ($wasRunningBeforeBench) {
            Start-Service -Name 'zapret' -ErrorAction SilentlyContinue
        }
    }
}
if ($confBuildFailed) { exit 1 }

if ($zapretOk -and -not $initialIpsetUpdated) {
    Start-Sleep -Milliseconds 600
    Write-Host "        [*] Докачка свежего списка IPSet и Hosts через активный обход..." -ForegroundColor Cyan
    [void](Update-IpsetAndHosts $true)
}

if ($StrategyOnly) {
    if ($zapretOk) {
        Write-Host "  [OK] Быстрый подбор завершён: $BestFile ($BestOkCount/$($TestUrls.Count) · $bestPct% · ~${BestAvgMs} мс)." -ForegroundColor Green
        exit 0
    } else {
        Write-Host "  [X] Не удалось запустить службу zapret для $BestFile." -ForegroundColor Red
        exit 1
    }
}

# [5/5] Install & Start Telegram WS Proxy Service + Live Post-Install Smoke Test
Write-Host "`n  Шаг 5 из 5: (=^-^=) Котек настраивает Telegram Proxy (127.0.0.1:1443) и контрольный тест..." -ForegroundColor Yellow
$tgAction = if ($NonInteractive) { 'ensure-service-silent' } else { 'ensure-service' }
& (Join-Path $Root 'utils\tgws_helper.ps1') $tgAction
$tgDisabled = $false
$tgConfChk = Join-Path $Root 'utils\tgws_proxy.conf'
if (Test-Path -LiteralPath $tgConfChk) {
    $rcChk = [string](Get-Content -LiteralPath $tgConfChk -Raw -Encoding UTF8 -ErrorAction SilentlyContinue)
    if ($rcChk -match '(?m)^enabled=0\s*$') { $tgDisabled = $true }
}
$svcTgws = Get-Service -Name 'zapret-tgws' -ErrorAction SilentlyContinue
$tgwsOk = $tgDisabled -or ($null -ne $svcTgws -and $svcTgws.Status -eq 'Running')

# Live Smoke Test through running services
$ytLive = $false; $dcLive = $false; $tgPortLive = $false
if (Test-Path -LiteralPath $curlExe) {
    $ytCode = & $curlExe -q --noproxy '*' -4 -s -o NUL -w '%{http_code}' --max-time 4 'https://www.youtube.com' 2>$null
    if ($ytCode -match '^(200|204|301|302|307|308)$') { $ytLive = $true }
    $dcCode = & $curlExe -q --noproxy '*' -4 -s -o NUL -w '%{http_code}' --max-time 4 'https://discord.com' 2>$null
    if ($dcCode -match '^(200|204|301|302|307|308)$') { $dcLive = $true }
}
$tgHost = '127.0.0.1'; $tgPort = 1443
$tgConf = Join-Path $Root 'utils\tgws_proxy.conf'
if (Test-Path -LiteralPath $tgConf) {
    foreach ($tl in (Get-Content -LiteralPath $tgConf)) {
        if ($tl -match '^(?i)host=(.+)$') { $tgHost = $matches[1].Trim() }
        elseif ($tl -match '^(?i)port=(\d+)$') { $tgPort = [int]$matches[1] }
    }
}
try {
    $tc = New-Object System.Net.Sockets.TcpClient
    $ar = $tc.BeginConnect($tgHost, $tgPort, $null, $null)
    if ($ar.AsyncWaitHandle.WaitOne(800, $false) -and $tc.Connected) { $tgPortLive = $true }
    $tc.Close()
} catch {}

Write-Host ("        Контроль YouTube  : {0}" -f $(if ($ytLive) { '[OK] Доступен' } else { '[!] Не отвечает (проверьте отключение QUIC в браузере)' })) -ForegroundColor $(if ($ytLive) { 'Green' } else { 'Yellow' })
Write-Host ("        Контроль Discord  : {0}" -f $(if ($dcLive) { '[OK] Доступен' } else { '[!] Не отвечает' })) -ForegroundColor $(if ($dcLive) { 'Green' } else { 'Yellow' })
Write-Host ("        Контроль TG Proxy : {0}" -f $(if ($tgDisabled) { "[INFO] Отключён (enabled=0)" } elseif ($tgPortLive) { "[OK] ${tgHost}:${tgPort} слушает" } else { "[X] Порт $tgPort не отвечает" })) -ForegroundColor $(if ($tgDisabled) { 'Yellow' } elseif ($tgPortLive) { 'Green' } else { 'Red' })

if ($zapretOk -and -not $ytLive) {
    if ($NonInteractive) {
        Write-Host '        [*] Контрольный тест YouTube не прошёл — автоматически включаю режим совместимости браузера (без QUIC)...' -ForegroundColor Yellow
        & (Join-Path $Root 'utils\browser_helper.ps1') -Action enable -Root $Root
    } else {
        & (Join-Path $Root 'utils\browser_helper.ps1') -Action prompt -Root $Root
    }
}

Write-Host ''
try { & (Join-Path $Root 'utils\autoupdate_task.ps1') -Action enable -Root $Root | Out-Null } catch {}
try { . (Join-Path $Root 'utils\common.ps1'); Register-Z2UninstallEntry $Root } catch {}
if ($zapretOk -and $tgwsOk) {
    Write-Host '  ==================================================================' -ForegroundColor Green
    Write-Host '          /\_____/\      КОТЕК ВСЁ НАСТРОИЛ! ГОТОВО!' -ForegroundColor Green
    Write-Host $(if ($tgDisabled) { '         /  ^   ^  \  *  Обход DPI активен (Telegram Proxy отключён)' } else { '         /  ^   ^  \  *  Обход DPI и Telegram Proxy активны' }) -ForegroundColor Green
    Write-Host '        ( ==  w  == )    Можно закрывать окно и пользоваться!' -ForegroundColor Green
    Write-Host '         )         (  ~' -ForegroundColor Green
    Write-Host '        (  (     )  )' -ForegroundColor Green
    Write-Host '  ==================================================================' -ForegroundColor Green
    Write-Host "  Папка установки      : $Root"
    Write-Host "  Активная стратегия   : $BestFile"
    Write-Host '  Служба zapret        : ЗАПУЩЕНА (winws2.exe)'
    Write-Host $(if ($tgDisabled) { "  Telegram Desktop     : ОТКЛЮЧЁН (enabled=0)" } else { "  Telegram Desktop     : ПРОКСИ АКТИВЕН (${tgHost}:${tgPort})" })
    Write-Host '  Управление и удаление: !_START_KOTEK.bat (главное окно GUI)'
    Write-Host '  ==================================================================' -ForegroundColor Green
} else {
    Write-Host '  ==================================================================' -ForegroundColor Red
    Write-Host '              АВТОНАСТРОЙКА ЗАВЕРШЕНА С ОШИБКАМИ!                   ' -ForegroundColor Red
    Write-Host '  ==================================================================' -ForegroundColor Red
    Write-Host ("  Служба zapret        : {0}" -f $(if ($zapretOk) { 'ЗАПУЩЕНА' } else { 'НЕ ЗАПУЩЕНА (ошибка!)' }))
    Write-Host ("  Служба zapret-tgws   : {0}" -f $(if ($tgwsOk) { 'ЗАПУЩЕНА' } else { 'НЕ ЗАПУЩЕНА (ошибка!)' }))
    Write-Host '  Откройте !_START_KOTEK.bat --cli -> 10, чтобы скопировать отчёт диагностики.' -ForegroundColor Yellow
    Write-Host '  ==================================================================' -ForegroundColor Red
    exit 1
}
Write-Host ''

exit 0
