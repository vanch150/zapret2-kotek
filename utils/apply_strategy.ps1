param(
    [string]$Root = '',
    [Parameter(Mandatory=$true)][string]$BatPath,
    [switch]$PreserveStopped,
    [switch]$Migration,
    [switch]$PromptForSwitch,
    [string]$ExpectedService = '',
    [string]$StopBypass = ''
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
$attemptId = [guid]::NewGuid().ToString('N')
$tmpConf = "$confWin.tmp_$attemptId"
$bakConf = "$confWin.bak_$attemptId"

$selectionKey = 'HKLM:\System\CurrentControlSet\Services\zapret'
$selectionName = 'zapret-discord-youtube'
$scExe = "$env:SystemRoot\System32\sc.exe"
$winwsExe = Join-Path $Root 'bin\winws2.exe'

function Get-StrategySelection($Key = (Get-ItemProperty -LiteralPath $selectionKey -ErrorAction Stop)) {
    # A missing property, an empty string and a failed read are different states.
    $property = $key.PSObject.Properties[$selectionName]
    if ($null -ne $property) { return [string]$property.Value }
    return $null
}

function Set-StrategySelection($Value) {
    if ($null -eq $Value) {
        Remove-ItemProperty -LiteralPath $selectionKey -Name $selectionName -ErrorAction Stop
    } else {
        New-ItemProperty -LiteralPath $selectionKey -Name $selectionName -PropertyType String -Value $Value -Force -ErrorAction Stop | Out-Null
    }
    if (-not [object]::Equals((Get-StrategySelection), $Value)) {
        throw 'Не удалось подтвердить выбранное имя стратегии.'
    }
}

function Invoke-StrategySc([string]$Arguments) {
    $proc = Start-Process -FilePath $scExe -ArgumentList $Arguments -WindowStyle Hidden -Wait -PassThru -ErrorAction Stop
    try {
        if ($proc.ExitCode -ne 0) { throw "[E202] sc.exe $($Arguments.Split(' ')[0]): $($proc.ExitCode)" }
    } finally { $proc.Dispose() }
}

function Disable-StrategyRecovery {
    # Pass literal empty quotes to sc.exe on Windows PowerShell 5.1.
    & $scExe failureflag zapret 0 >$null 2>&1
    if ($LASTEXITCODE -ne 0) { throw "[E202] sc.exe failureflag: $LASTEXITCODE" }
    & $scExe failure zapret reset= 0 actions= '""' >$null 2>&1
    if ($LASTEXITCODE -ne 0) { throw "[E202] sc.exe failure: $LASTEXITCODE" }
}

function Enable-StrategyRecovery {
    Invoke-StrategySc 'failure zapret reset= 60 actions= restart/2000/restart/5000/restart/10000'
    Invoke-StrategySc 'failureflag zapret 1'
}

function Test-StrategyRunning {
    $svc = Get-Service -Name 'zapret' -ErrorAction Stop
    try {
        $svc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(5))
        $running = Get-CimInstance Win32_Service -Filter "Name='zapret'" -ErrorAction Stop
        $runningProcess = Get-Process -Id $running.ProcessId -ErrorAction Stop
        try {
            return (-not $runningProcess.HasExited -and $runningProcess.Path -ieq [IO.Path]::GetFullPath($winwsExe))
        } finally { $runningProcess.Dispose() }
    } catch { return $false }
    finally { $svc.Dispose() }
}

$exitCode = 1
$changedConf = $false
$serviceStopped = $false
$serviceCreated = $false
$startAttempted = $false
$selectionAttempted = $false
$hadOldConf = $false
$recoveryTouched = $false
$svcExists = $false
$wasRunning = $false
$switchOwner = $false
$pathAttempted = $false
$newCommand = '"' + $winwsExe + '" @"' + $confWin + '"'
$previousName = $null
try {
    . (Join-Path $PSScriptRoot 'strategy_service.ps1')
    $ask = if ($PromptForSwitch) { ${function:Confirm-Z2ConsoleServiceChange} } else { $null }
    $before = Get-Z2AuthorizedStrategyService -Root $Root -ExpectedService $ExpectedService -Ask $ask
    if ($Migration -and $null -eq $before) { throw '[E401] Исходная служба переноса не найдена.' }
    $ExpectedService = if ($null -eq $before) { 'absent' } else { $before.Id }
    # Reapplying settings must not interrupt anything else. Migration stops its old copy itself.
    if (-not $PreserveStopped -and -not $Migration) {
        $StopBypass = Get-Z2BypassConsent -Root $Root -Allowed $StopBypass -Ask $ask
    }
    Write-Host "Сборка конфигурации для $batName..."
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

    # Recheck after building, immediately before changing the service.
    $snapshot = Get-Z2AuthorizedStrategyService -Root $Root -ExpectedService $ExpectedService
    if ($before.Status -ne $snapshot.Status -or $before.ImagePath -ine $snapshot.ImagePath -or
        -not [object]::Equals($before.Selection, $snapshot.Selection)) {
        throw '[E202] Служба zapret изменилась во время сборки. Повтори применение.'
    }
    if (-not $Migration) { Stop-Z2OtherBypass -Root $Root -Allowed $StopBypass -KeepOthers:$PreserveStopped }
    $svcExists = $null -ne $snapshot
    $wasRunning = $snapshot.Status -eq 'Running'
    $previousName = $snapshot.Selection
    $hadOldConf = Test-Path -LiteralPath $confWin -PathType Leaf -ErrorAction Stop
    if (Get-Command Ensure-Z2TcpTimestamps -ErrorAction SilentlyContinue) { Ensure-Z2TcpTimestamps }
    $switchOwner = $svcExists -and -not $snapshot.Owned -and -not $Migration
    if ($svcExists -and -not $switchOwner) {
        $recoveryTouched = $true
        Disable-StrategyRecovery
    }
    $serviceStopped = $true
    if (-not $Migration) {
        Stop-Z2StrategyService -Root $Root -Previous $snapshot
    } else {
        $migOldImg = $snapshot.ImagePath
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

    if ($hadOldConf) {
        [IO.File]::Replace($tmpConf, $confWin, $bakConf)
    } else {
        [IO.File]::Move($tmpConf, $confWin)
    }
    $changedConf = $true

    Write-Host "Запуск службы zapret ($batName)..."
    $binEscaped = "\`"$winwsExe\`" @\`"$confWin\`""

    $keepStopped = $PreserveStopped -and -not $wasRunning
    if ($switchOwner) {
        $pathAttempted = $true
        Set-Z2StrategyServicePath -From $snapshot.ImagePath -To $newCommand
    } elseif ($svcExists -and $Migration) {
        Invoke-StrategySc "config zapret binPath= `"$binEscaped`""
    } elseif (-not $svcExists -and -not $keepStopped) {
        $zDepend = if (Get-Command Get-Z2ZapretDepend -ErrorAction SilentlyContinue) { Get-Z2ZapretDepend } else { 'BFE/nlasvc' }
        Invoke-StrategySc "create zapret binPath= `"$binEscaped`" DisplayName= `"zapret`" start= auto depend= $zDepend"
        $serviceCreated = $true
        Invoke-StrategySc "description zapret `"Zapret2 Kotek DPI bypass software (winws2)`""
    }
    if (-not $keepStopped) {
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
        if (-not $switchOwner) { Enable-StrategyRecovery }
        $startAttempted = $true
        Invoke-StrategySc 'start zapret'
        if (-not (Test-StrategyRunning)) { throw "[E203] Служба zapret не запустилась со стратегией $batName." }
    } elseif ($svcExists -and -not $switchOwner) {
        Enable-StrategyRecovery
    }
    if ($svcExists -or $serviceCreated) {
        $selectionAttempted = $true
        Set-StrategySelection $stratShort
    }
    $exitCode = 0
    if ($keepStopped) {
        Write-Host "[OK] Конфигурация обновлена (служба zapret остаётся на паузе): $batName"
    } else {
        $stalePauseFlag = Join-Path $Root 'utils\pause_tgws.flag'
        if (Test-Path -LiteralPath $stalePauseFlag) { Remove-Item -LiteralPath $stalePauseFlag -Force -ErrorAction SilentlyContinue }
        Write-Host "[OK] Установлена стратегия: $batName"
    }
} catch {
    $exitCode = 1
    $failure = $_.Exception.Message
    $errorCode = if ($failure -match '^\[(E\d{3})\]') { $Matches[1] } else { 'E202' }
    if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root $errorCode $failure }
    if ($failure -match '^\[E\d{3}\]') { Write-Host "[X] $failure" }
    else { Write-Host "[X] [$errorCode] Не удалось применить $batName. $failure" }

    $problems = New-Object System.Collections.Generic.List[string]
    if ($startAttempted) {
        if (-not $switchOwner) {
            try { Disable-StrategyRecovery } catch { $problems.Add($_.Exception.Message) }
        }
        try {
            if ($switchOwner) {
                $active = Get-CimInstance Win32_Service -Filter "Name='zapret'" -ErrorAction Stop
                if ($active.PathName -cne $newCommand) { throw 'Путь службы изменился во время запуска.' }
            }
            $current = Get-Service -Name 'zapret' -ErrorAction Stop
            try {
                if ($current.Status -notin 'Stopped','StopPending') { Stop-Service -Name 'zapret' -ErrorAction Stop }
                $current.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(10))
            } finally { $current.Dispose() }
        } catch { $problems.Add("Остановка службы: $($_.Exception.Message)") }
    }

    if ($pathAttempted) {
        try {
            # Recovery actions of the other installation are kept, so Windows can start the
            # crashed service again between the stop above and the change of its path.
            for ($try = 1; ; $try++) {
                $active = Get-CimInstance Win32_Service -Filter "Name='zapret'" -ErrorAction Stop
                if ($active.PathName -ceq $snapshot.ImagePath) { break }
                if ($active.PathName -cne $newCommand) { throw '[E401] Путь службы изменила другая программа.' }
                try {
                    if ($active.State -ne 'Stopped') {
                        Stop-Service -Name 'zapret' -ErrorAction Stop
                        $again = Get-Service -Name 'zapret' -ErrorAction Stop
                        try { $again.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(10)) }
                        finally { $again.Dispose() }
                    }
                    Set-Z2StrategyServicePath -From $newCommand -To $snapshot.ImagePath
                    break
                } catch {
                    if ($try -ge 4) { throw }
                    Start-Sleep -Milliseconds 700
                }
            }
        } catch { $problems.Add("Прежний путь службы не подтверждён. $($_.Exception.Message)") }
    }
    # Keep the backup until both the old selection and the service state have been verified.
    if ($changedConf -or [IO.File]::Exists($bakConf)) {
        try {
            if ($hadOldConf) {
                # Stage on the same volume so even a failed restore cannot truncate the live file.
                [IO.File]::Copy($bakConf, $tmpConf, $true)
                if ([IO.File]::Exists($confWin)) {
                    [IO.File]::Replace($tmpConf, $confWin, [NullString]::Value)
                } else {
                    [IO.File]::Move($tmpConf, $confWin)
                }
                if (-not [Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes($bakConf), [IO.File]::ReadAllBytes($confWin))) {
                    throw 'Восстановленный файл отличается от резервной копии.'
                }
            } else {
                [IO.File]::Delete($confWin)
            }
        } catch { $problems.Add("service.conf: $($_.Exception.Message)") }
    }
    if ($selectionAttempted) {
        try {
            # Read-back can be the step that failed. In that case still try the known good value.
            try { $matchesBefore = [object]::Equals((Get-StrategySelection), $previousName) }
            catch { $matchesBefore = $false }
            if (-not $matchesBefore) { Set-StrategySelection $previousName }
        } catch { $problems.Add("Прежний выбор «$previousName»: $($_.Exception.Message)") }
    }
    if ($serviceCreated) {
        # Only the failed first installation may remove the service it just created.
        try { Invoke-StrategySc 'delete zapret' } catch { $problems.Add($_.Exception.Message) }
    }
    if ($recoveryTouched) {
        try { Enable-StrategyRecovery } catch { $problems.Add($_.Exception.Message) }
    }
    # Migration restores the old service path and state in its own outer transaction.
    if ($serviceStopped -and $switchOwner -and $wasRunning) {
        try { Restart-Z2PreviousStrategyService -Root $Root -Previous $snapshot }
        catch { $problems.Add("Перезапуск прежней программы. $($_.Exception.Message)") }
    } elseif ($serviceStopped -and $wasRunning -and -not $Migration -and $problems.Count -eq 0) {
        try {
            if (-not $hadOldConf -or -not [IO.File]::Exists($confWin)) { throw 'Прежний service.conf отсутствует.' }
            Start-Service -Name 'zapret' -ErrorAction Stop
            if (-not (Test-StrategyRunning)) { throw 'Не удалось подтвердить запуск прежней службы.' }
        } catch { $problems.Add("Перезапуск: $($_.Exception.Message)") }
    }
    if ($problems.Count -gt 0) {
        $exitCode = 2
        $detail = $problems -join ' '
        if ([IO.File]::Exists($bakConf)) { $detail += " Резервная копия: $bakConf" }
        if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E205' $detail }
        Write-Host "[X] [E205] Восстановление не завершено. $detail"
    } elseif ($changedConf -and -not $Migration) {
        Write-Host '[*] Изменения отменены. Прежнее состояние службы восстановлено.'
    }
} finally {
    if (Test-Path -LiteralPath $tmpConf) { Remove-Item -LiteralPath $tmpConf -Force -ErrorAction SilentlyContinue }
    if ($exitCode -ne 2 -and (Test-Path -LiteralPath $bakConf)) {
        Remove-Item -LiteralPath $bakConf -Force -ErrorAction SilentlyContinue
    }
}
exit $exitCode
