param(
    [string]$Root = ''
)
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
$ErrorActionPreference = 'SilentlyContinue'

$commonPath = Join-Path $PSScriptRoot 'common.ps1'
if (Test-Path -LiteralPath $commonPath) { . $commonPath }
$Root = if (Get-Command Resolve-Z2Root -ErrorAction SilentlyContinue) {
    Resolve-Z2Root $Root
} else {
    if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $env:Z2_ROOT }
    $cleanR = if ($null -ne $Root) { $Root.Trim().Trim('"').Trim() } else { '' }
    if ([string]::IsNullOrWhiteSpace($cleanR)) { $cleanR = Split-Path -Parent $PSScriptRoot }
    if ($cleanR -match '^[A-Za-z]:$') { $cleanR += '\' }
    try { [System.IO.Path]::GetFullPath($cleanR).TrimEnd('\', '/') + '\' } catch { $cleanR.TrimEnd('\', '/') + '\' }
}

if ([Environment]::UserInteractive -and -not [Console]::IsOutputRedirected) { try { Clear-Host } catch {} }
Write-Host ''
Write-Host '  ==================================================================' -ForegroundColor Cyan
Write-Host '                ПАУЗА / ВОЗОБНОВЛЕНИЕ ZAPRET2                       ' -ForegroundColor Cyan
Write-Host '  ==================================================================' -ForegroundColor Cyan

if (-not (Test-Z2IsAdmin)) {
    Write-Host '  [X] Требуются права администратора. Запустите PAUSE_RESUME.bat от имени администратора.' -ForegroundColor Red
    Write-Host ''
    exit 1
}

$svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
$tgSvc = Get-Service -Name 'zapret-tgws' -ErrorAction SilentlyContinue
$pauseStateFile = Join-Path $Root 'utils\pause_tgws.flag'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

try {
if (-not $svc) {
    Write-Host '  [!] Служба zapret не установлена. Сначала запустите !_START_KOTEK.bat.' -ForegroundColor Yellow
    Write-Host ''
    exit 1
}

. (Join-Path $PSScriptRoot 'update_files.ps1')
foreach ($service in $svc,$tgSvc) {
    if ($null -eq $service) { continue }
    $path = (Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$($service.Name)" -Name ImagePath -ErrorAction Stop).ImagePath
    if (-not (Test-Z2UpdateServicePath $Root $service.Name $path)) { Write-Host 'Служба другой установки.'; exit 1 }
}

$needFinishTgResume = $false
if ($svc.Status -eq 'Running' -and (Test-Path -LiteralPath $pauseStateFile)) {
    try {
        $existingFlag = ([System.IO.File]::ReadAllText($pauseStateFile, [System.Text.Encoding]::UTF8)).Trim()
        if ($existingFlag -eq '1' -and $null -ne $tgSvc -and $tgSvc.Status -ne 'Running') {
            $needFinishTgResume = $true
        }
    } catch {}
}

if ($svc.Status -eq 'Running' -and -not $needFinishTgResume) {
    Write-Host '  [*] Приостановка служб Zapret2...' -ForegroundColor Yellow

    # Remember whether zapret-tgws was running before pause
    $tgWasRunning = ($null -ne $tgSvc -and $tgSvc.Status -eq 'Running')
    $wroteFlag = $false
    try {
        [System.IO.File]::WriteAllText($pauseStateFile, $(if ($tgWasRunning) { '1' } else { '0' }), $utf8NoBom)
        $wroteFlag = $true
    } catch { Write-Host "Не удалось сохранить состояние паузы: $_"; exit 1 }
    if ($tgWasRunning) {
        try {
            Stop-Service -Name 'zapret-tgws' -Force -ErrorAction SilentlyContinue
            $tgSvc.Refresh()
            if ($tgSvc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                $tgSvc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(5))
            }
        } catch {
            if ($wroteFlag) { Remove-Item -LiteralPath $pauseStateFile -Force -ErrorAction SilentlyContinue }
            Write-Host "Telegram не остановлен: $_"; exit 1
        }
    }

    # 1) Disarm SCM auto-restart and stop zapret service and winws2 process belonging to this root cleanly before unloading drivers
    $scExe = "$env:SystemRoot\System32\sc.exe"
    try {
        & $scExe failureflag zapret 0 >$null 2>&1
        & $scExe failure zapret reset= 0 actions= '""' >$null 2>&1
        try {
            Stop-Service -Name 'zapret' -ErrorAction Stop
            $svc.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(10))
        } catch {
            $svc.Refresh()
            if ($wroteFlag -and $svc.Status -eq 'Running') {
                Remove-Item -LiteralPath $pauseStateFile -Force -ErrorAction SilentlyContinue
            }
            Write-Host "Служба не остановлена: $_"; exit 1
        }
        $ownWinwsExe = Join-Path $Root 'bin\winws2.exe'
        try {
            Get-CimInstance Win32_Process -Filter "Name='winws2.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -ieq $ownWinwsExe } | ForEach-Object {
                Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
            }
        } catch {}
    } finally {
        # Restore SCM recovery once stop+cleanup finished (or failed) so pause never permanently disables auto-restart across reboots/manual starts
        & $scExe failure zapret reset= 60 actions= restart/2000/restart/5000/restart/10000 >$null 2>&1
        & $scExe failureflag zapret 1 >$null 2>&1
    }

    # 2) Unload WinDivert and WinDivert14 drivers
    foreach ($drv in @('WinDivert', 'WinDivert14')) {
        Start-Process -FilePath $scExe -ArgumentList "stop $drv" -WindowStyle Hidden -Wait | Out-Null
    }

    # 3) Verify drivers are actually stopped before reporting [ПАУЗА]
    $stillLoaded = @()
    for ($i = 0; $i -lt 10; $i++) {
        $stillLoaded = @()
        foreach ($drv in @('WinDivert', 'WinDivert14')) {
            $q = (& $scExe query $drv 2>$null | Out-String)
            if ($q -match ':\s*\d+\s+(RUNNING|STOP_PENDING|START_PENDING)') {
                $stillLoaded += $drv
            }
        }
        if ($stillLoaded.Count -eq 0) { break }
        Start-Sleep -Milliseconds 300
    }

    Write-Host ''
    if ($stillLoaded.Count -eq 0) {
        Write-Host '  [ПАУЗА] Обход временно отключён (драйвер WinDivert выгружен).' -ForegroundColor Yellow
        Write-Host '  Банки, игры с жёсткими античитами и сайты работают напрямую.' -ForegroundColor Gray
    } else {
        Write-Host ("  [!] Служба zapret остановлена, но драйвер не выгружен: {0}" -f ($stillLoaded -join ', ')) -ForegroundColor Red
        Write-Host '  Возможно, другой процесс всё ещё удерживает WinDivert.' -ForegroundColor Gray
        exit 1
    }
    Write-Host '  Запустите PAUSE_RESUME.bat ещё раз, чтобы снова включить обход.' -ForegroundColor Cyan
} else {
    Write-Host '  [*] Возобновление служб Zapret2...' -ForegroundColor Cyan
    $scExeResume = "$env:SystemRoot\System32\sc.exe"
    & $scExeResume failure zapret reset= 60 actions= restart/2000/restart/5000/restart/10000 >$null 2>&1
    & $scExeResume failureflag zapret 1 >$null 2>&1
    if ($svc.Status -ne 'Running') {
        Start-Service -Name 'zapret' -ErrorAction SilentlyContinue
    }

    $shouldStartTg = $false
    if (Test-Path -LiteralPath $pauseStateFile) {
        try {
            $flag = ([System.IO.File]::ReadAllText($pauseStateFile, [System.Text.Encoding]::UTF8)).Trim()
            if ($flag -eq '1') { $shouldStartTg = $true }
            if ($flag -notin '0','1') { throw 'Некорректное состояние паузы.' }
        } catch { Write-Host "Не удалось прочитать состояние паузы: $_"; exit 1 }
    }
    try {
        $svc.WaitForStatus('Running',[TimeSpan]::FromSeconds(10))
        if ($shouldStartTg) {
            if ($null -eq $tgSvc) { throw 'Служба Telegram Proxy не найдена.' }
            Start-Service -Name 'zapret-tgws' -ErrorAction Stop
        }
        if ($shouldStartTg -and $null -ne $tgSvc) { $tgSvc.WaitForStatus('Running',[TimeSpan]::FromSeconds(10)) }
        $svc.Refresh()
        if ($svc.Status -ne 'Running') { throw 'zapret' }
        if (Test-Path -LiteralPath $pauseStateFile) { [IO.File]::Delete($pauseStateFile) }
    } catch { Write-Host "Возобновление не завершено. Повтори запуск: $_"; exit 1 }
    $svcNow = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    try {
        if ($svcNow -and $svcNow.Status -eq 'Running') {
            Write-Host ''
            Write-Host '  [АКТИВНО] Служба zapret снова запущена и работает!' -ForegroundColor Green
            if ($tgSvc) {
                $tgSvc.Refresh()
                Write-Host ("  Telegram WS Proxy: {0}" -f $tgSvc.Status) -ForegroundColor Gray
            }
        } else {
            Write-Host '  [X] Не удалось запустить службу zapret. Запустите !_START_KOTEK.bat или диагностику.' -ForegroundColor Red
            exit 1
        }
    } finally {
        if ($null -ne $svcNow) { try { $svcNow.Dispose() } catch {} }
    }
}
} finally {
    if ($null -ne $svc) { try { $svc.Dispose() } catch {} }
    if ($null -ne $tgSvc) { try { $tgSvc.Dispose() } catch {} }
}
Write-Host ''
exit 0
