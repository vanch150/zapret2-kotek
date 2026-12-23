param(
    [string]$Root = '',
    [Parameter(Mandatory=$true)][string]$BatPath,
    [switch]$PreserveStopped,
    [switch]$Migration
)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'

$commonPath = Join-Path $PSScriptRoot 'common.ps1'
if (Test-Path -LiteralPath $commonPath) { . $commonPath }
if (-not (Get-Command Test-Z2IsAdmin -ErrorAction SilentlyContinue)) {
    function Test-Z2IsAdmin {
        try {
            $id = [Security.Principal.WindowsIdentity]::GetCurrent()
            $pr = New-Object Security.Principal.WindowsPrincipal($id)
            return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        } catch { return $false }
    }
}
$Root = if (Get-Command Resolve-Z2Root -ErrorAction SilentlyContinue) {
    Resolve-Z2Root $Root
} else {
    if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $env:Z2_ROOT }
    $cleanR = if ($null -ne $Root) { $Root.Trim().Trim('"').Trim() } else { '' }
    if ([string]::IsNullOrWhiteSpace($cleanR)) { $cleanR = Split-Path -Parent $PSScriptRoot }
    if ($cleanR -match '^[A-Za-z]:$') { $cleanR += '\' }
    try { [System.IO.Path]::GetFullPath($cleanR).TrimEnd('\', '/') + '\' } catch { $cleanR.TrimEnd('\', '/') + '\' }
}
if (-not (Test-Z2IsAdmin)) {
    if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E101' 'apply_strategy.ps1' }
    Write-Host '[X] [E101] Требуются права администратора для установки стратегии и управления службой zapret.'
    exit 1
}

if (-not (Test-Path -LiteralPath $BatPath)) {
    if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E104' $BatPath }
    Write-Host "[X] [E104] Стратегия не найдена: $BatPath"
    exit 1
}

$batName    = [System.IO.Path]::GetFileName($BatPath)
$stratShort = [System.IO.Path]::GetFileNameWithoutExtension($BatPath)
Write-Host "Сборка конфигурации для $batName..."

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

$confWin = Join-Path $Root 'bin\service.conf'
$tmpConf = Join-Path $Root "bin\service.conf.tmp_$PID"
$bakConf = Join-Path $Root "bin\service.conf.bak_$PID"

$env:GameFilterTCP = $gfTcp; $env:GameFilterUDP = $gfUdp
$env:GameFilter = if ($gfTcp -ne '12') { $gfTcp } else { $gfUdp }
$env:Z2_SKIP_NLM_AUTO = $null
$env:Z2_SKIP_SYNC_LISTS = $null
$env:Z2_YOUTUBE_WS = $null
$env:Z2_ROOT = $Root; $env:Z2_BAT = $BatPath; $env:Z2_CONF = $tmpConf
$env:Z2_AUTOHOST = if (Test-Path -LiteralPath (Join-Path $Root 'utils\autohostlist.enabled')) { '1' } else { '0' }
$env:BIN = Join-Path $Root 'bin\'; $env:LISTS = Join-Path $Root 'lists\'; $env:LUA = Join-Path $Root 'lua\'
$env:DISCORD_FAKE = Join-Path $Root 'bin\ACTIVE_DISCORD_UDP.bin'
$env:GAME_FAKE = Join-Path $Root 'bin\ACTIVE_GAME_UDP.bin'

$existingSvc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
$svcExists   = ($null -ne $existingSvc)
$wasRunning  = ($svcExists -and $existingSvc.Status -eq 'Running')
if ($null -ne $existingSvc) { try { $existingSvc.Dispose() } catch {} }

$installedNewService = $false
$serviceStopped = $false
$hadOldConf = $false
$exitCode = 1

try {
    $global:LASTEXITCODE = 0
    try {
        & (Join-Path $Root 'utils\build_service_conf.ps1')
    } catch {
        if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E201' "$batName — $($_.Exception.Message)" }
        Write-Host "[X] [E201] Ошибка сборки конфига для $batName"
        exit 1
    }
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tmpConf)) {
        if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E201' "$batName (код $LASTEXITCODE)" }
        Write-Host "[X] [E201] Ошибка сборки service.conf для $batName (код $LASTEXITCODE)"
        exit 1
    }

    if (Get-Command Ensure-Z2TcpTimestamps -ErrorAction SilentlyContinue) { Ensure-Z2TcpTimestamps }
    $scExe = "$env:SystemRoot\System32\sc.exe"
    $serviceStopped = $true
    if ($svcExists) {
        # Disarm SCM failure recovery before stopping so winws2 non-zero exit / kill cannot auto-restart zapret mid-swap (sc start: 1056)
        & $scExe failureflag zapret 0 >$null 2>&1
        & $scExe failure zapret reset= 0 actions= '""' >$null 2>&1
    }
    if ($Migration) {
        $migOldImg = ''
        try { $migOldImg = [string](Get-ItemProperty -LiteralPath 'HKLM:\System\CurrentControlSet\Services\zapret' -Name 'ImagePath' -ErrorAction SilentlyContinue).ImagePath } catch {}
        $migSvc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
        if ($null -ne $migSvc) {
            try {
                if ($migSvc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                    if ($migSvc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::StopPending) {
                        Stop-Service -Name 'zapret' -ErrorAction Stop
                    }
                    $migSvc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(10))
                }
            } finally {
                try { $migSvc.Dispose() } catch {}
            }
        }
        $migExeMatch = [regex]::Match($migOldImg.Replace('/', '\'), '^\s*"?([A-Za-z]:\\(?:[^"]+\\)?bin\\winws2\.exe)"?(?=\s|$)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($migExeMatch.Success) {
            $migExe = $migExeMatch.Groups[1].Value
            try {
                Get-CimInstance Win32_Process -Filter "Name='winws2.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -ieq $migExe } | ForEach-Object {
                    Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
                }
            } catch {}
        }
    }
    else { Stop-Z2ServiceAndProcess -ServiceName 'zapret' -ServiceTimeoutSec 5 -ProcessTimeoutMs 3000 }

    $hadOldConf = Test-Path -LiteralPath $confWin
    if ($hadOldConf) {
        Copy-Item -LiteralPath $confWin -Destination $bakConf -Force -ErrorAction Stop
    }
    Move-Item -LiteralPath $tmpConf -Destination $confWin -Force -ErrorAction Stop

    Write-Host "Запуск службы zapret ($batName)..."
    $winwsExe   = Join-Path $Root 'bin\winws2.exe'
    $binEscaped = "\`"$winwsExe\`" @\`"$confWin\`""

    $zDepend = if (Get-Command Get-Z2ZapretDepend -ErrorAction SilentlyContinue) { Get-Z2ZapretDepend } else { 'BFE/nlasvc' }
    if ($PreserveStopped -and -not $wasRunning) {
        $cfgOk = $true
        if ($svcExists) {
            $pCfgP = Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "config zapret binPath= `"$binEscaped`" start= auto depend= $zDepend" -WindowStyle Hidden -Wait -PassThru
            $cfgRc = if ($null -ne $pCfgP) { $pCfgP.ExitCode } else { 1 }
            if ($null -ne $pCfgP) { try { $pCfgP.Dispose() } catch {} }
            if ($cfgRc -ne 0) {
                $cfgOk = $false
                Write-Host "[X] Не удалось обновить параметры службы zapret (sc config=$cfgRc) — откатываю прежнюю конфигурацию..."
            }
        }
        if ($cfgOk) {
            if ($svcExists) {
                & $scExe failure zapret reset= 60 actions= restart/2000/restart/5000/restart/10000 >$null 2>&1
                & $scExe failureflag zapret 1 >$null 2>&1
                & "$env:SystemRoot\System32\reg.exe" add "HKLM\System\CurrentControlSet\Services\zapret" /v zapret-discord-youtube /t REG_SZ /d $stratShort /f >$null 2>&1
            }
            $installedNewService = $true
            Write-Host "[OK] Конфигурация обновлена (служба zapret остаётся на паузе): $batName"
            $exitCode = 0
        } else {
            $installedNewService = $false
            $exitCode = 1
        }
    } else {
        function Invoke-StrategySc([string]$Arguments) {
            $proc = Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList $Arguments -WindowStyle Hidden -Wait -PassThru -ErrorAction Stop
            try {
                if ($proc.ExitCode -ne 0) {
                    $scMsg = "[E202] sc.exe $($Arguments.Split(' ')[0]): $($proc.ExitCode)"
                    if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E202' $scMsg }
                    throw $scMsg
                }
            } finally { $proc.Dispose() }
        }
        if ($svcExists) {
            Invoke-StrategySc "config zapret binPath= `"$binEscaped`" start= auto depend= $zDepend"
        } else {
            Invoke-StrategySc "create zapret binPath= `"$binEscaped`" DisplayName= `"zapret`" start= auto depend= $zDepend"
        }
        Invoke-StrategySc "description zapret `"Zapret2 Kotek DPI bypass software (winws2)`""
        # Guard against any external/late SCM restart before starting with the updated binPath
        $preStartSvc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
        if ($null -ne $preStartSvc) {
            try {
                if ($preStartSvc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                    if ($preStartSvc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::StopPending) {
                        Stop-Service -Name 'zapret' -Force -ErrorAction SilentlyContinue
                    }
                    try { $preStartSvc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(10)) } catch {}
                }
            } finally {
                try { $preStartSvc.Dispose() } catch {}
            }
        }
        Invoke-StrategySc "failure zapret reset= 60 actions= restart/2000/restart/5000/restart/10000"
        Invoke-StrategySc "failureflag zapret 1"
        Invoke-StrategySc "start zapret"

        $startedOk = $false
        for ($w = 0; $w -lt 10; $w++) {
            $scNow = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
            if ($null -ne $scNow -and $scNow.Status -eq 'Running') {
                $startedOk = $true
                try { $scNow.Dispose() } catch {}
                break
            }
            if ($null -ne $scNow) { try { $scNow.Dispose() } catch {} }
            Start-Sleep -Milliseconds 300
        }

        if ($startedOk) {
            try {
                $running = Get-CimInstance Win32_Service -Filter "Name='zapret'" -ErrorAction Stop
                $runningProcess = Get-Process -Id $running.ProcessId -ErrorAction Stop
                try {
                    $startedOk = (-not $runningProcess.HasExited -and $runningProcess.Path -ieq [IO.Path]::GetFullPath($winwsExe))
                } finally { $runningProcess.Dispose() }
            } catch { $startedOk = $false }
        }
        $installedNewService = $startedOk
        if ($installedNewService) {
            & "$env:SystemRoot\System32\reg.exe" add "HKLM\System\CurrentControlSet\Services\zapret" /v zapret-discord-youtube /t REG_SZ /d $stratShort /f >$null 2>&1
            $stalePauseFlag = Join-Path $Root 'utils\pause_tgws.flag'
            if (Test-Path -LiteralPath $stalePauseFlag) { Remove-Item -LiteralPath $stalePauseFlag -Force -ErrorAction SilentlyContinue }
            Write-Host "[OK] Установлена стратегия: $batName"
            $exitCode = 0
        } else {
            if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E203' "Служба zapret не запустилась со стратегией $batName" }
            Write-Host "[X] [E203] Служба zapret не запустилась со стратегией $batName — откатываю прежнюю конфигурацию..."
            if ($Migration) {
                $migSvc2 = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
                if ($null -ne $migSvc2) {
                    try {
                        if ($migSvc2.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                            Stop-Service -Name 'zapret' -ErrorAction Stop
                            $migSvc2.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(10))
                        }
                    } finally {
                        try { $migSvc2.Dispose() } catch {}
                    }
                }
            }
            else { Stop-Z2ServiceAndProcess -ServiceName 'zapret' -ServiceTimeoutSec 5 -ProcessTimeoutMs 3000 }
            if ($hadOldConf -and (Test-Path -LiteralPath $bakConf)) {
                Move-Item -LiteralPath $bakConf -Destination $confWin -Force -ErrorAction SilentlyContinue
            }
            $exitCode = 1
        }
    }
} finally {
    if (Test-Path -LiteralPath $tmpConf) { Remove-Item -LiteralPath $tmpConf -Force -ErrorAction SilentlyContinue }
    if (-not $installedNewService -and $hadOldConf -and (Test-Path -LiteralPath $bakConf)) {
        Move-Item -LiteralPath $bakConf -Destination $confWin -Force -ErrorAction SilentlyContinue
    } elseif (Test-Path -LiteralPath $bakConf) {
        Remove-Item -LiteralPath $bakConf -Force -ErrorAction SilentlyContinue
    }
    if (-not $installedNewService -and $svcExists) {
        & "$env:SystemRoot\System32\sc.exe" failure zapret reset= 60 actions= restart/2000/restart/5000/restart/10000 >$null 2>&1
        & "$env:SystemRoot\System32\sc.exe" failureflag zapret 1 >$null 2>&1
    }
    if (-not $installedNewService -and $serviceStopped -and $wasRunning) {
        Start-Service -Name 'zapret' -ErrorAction SilentlyContinue
    }
}
exit $exitCode
