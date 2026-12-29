param(
    [string]$Root = '',
    [switch]$Force,
    [switch]$DeleteFolder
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
$rootTrim = if (Get-Command Format-Z2DirNoSlash -ErrorAction SilentlyContinue) {
    Format-Z2DirNoSlash $Root
} else {
    if ($Root -match '^[A-Za-z]:[/\\]?$') { $Root.Substring(0, 2) + '\' } else { $Root.TrimEnd('\', '/') }
}
if (-not (Test-Z2IsAdmin)) {
    Write-Host '  [X] Требуются права администратора — запусти UNINSTALL.bat от имени администратора.' -ForegroundColor Red
    exit 1
}

function Get-ServiceImagePath([string]$ServiceName) {
    try {
        $regPath = "HKLM:\System\CurrentControlSet\Services\$ServiceName"
        if (Test-Path -LiteralPath $regPath) {
            return [string](Get-ItemProperty -Path $regPath -Name 'ImagePath' -ErrorAction SilentlyContinue).ImagePath
        }
    } catch {}
    return ''
}

function Test-ServiceBelongsToRoot([string]$ServiceName, [string]$RootPath) {
    $img = Get-ServiceImagePath $ServiceName
    if ([string]::IsNullOrWhiteSpace($img)) { return $false }
    $normImg = $img.Trim()
    if ($normImg.StartsWith('\??\')) { $normImg = $normImg.Substring(4) }
    $normImg = $normImg.Replace('/', '\')
    $file = if ($ServiceName -eq 'zapret-tgws') { 'tg-ws-proxy.exe' } else { 'winws2.exe' }
    $expected = [regex]::Escape((Join-Path $RootPath "bin\$file"))
    return $normImg -match ('^(?:"' + $expected + '"|' + $expected + ')(?:\s|$)')
}

$uninstallKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Zapret2Kotek'
$registered = [string](Get-ItemProperty -LiteralPath $uninstallKey -ErrorAction SilentlyContinue).InstallLocation
$regNorm = if (-not [string]::IsNullOrWhiteSpace($registered)) {
    if (Get-Command Format-Z2DirNoSlash -ErrorAction SilentlyContinue) { Format-Z2DirNoSlash $registered } else { $registered.TrimEnd('\', '/') }
} else { '' }
$scriptParentNorm = if (Get-Command Format-Z2DirNoSlash -ErrorAction SilentlyContinue) { Format-Z2DirNoSlash (Split-Path -Parent $PSScriptRoot) } else { (Split-Path -Parent $PSScriptRoot).TrimEnd('\', '/') }
try {
    foreach ($subdir in '.','utils','bin','bin\logs','bin\filters','lists') {
        $folder = Join-Path $Root $subdir
        if ((Test-Path -LiteralPath $folder -ErrorAction Stop) -and ((Get-Item -LiteralPath $folder -Force -ErrorAction Stop).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Ссылка в пути: $folder"
        }
    }
} catch {
    Write-Host "  [X] $_" -ForegroundColor Red
    exit 1
}
$isRegHere = ($regNorm -and ($regNorm -ieq $rootTrim))
$isRegOther = ($regNorm -and ($regNorm -ine $rootTrim))
$zSvcChk = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
$zExists = ($null -ne $zSvcChk)
if ($zSvcChk) { try { $zSvcChk.Dispose() } catch {} }
$tgSvcChk = Get-Service -Name 'zapret-tgws' -ErrorAction SilentlyContinue
$tgExists = ($null -ne $tgSvcChk)
if ($tgSvcChk) { try { $tgSvcChk.Dispose() } catch {} }
$zHere = $zExists -and (Test-ServiceBelongsToRoot 'zapret' $Root)
$tgHere = $tgExists -and (Test-ServiceBelongsToRoot 'zapret-tgws' $Root)
$isOtherSvc = ($zExists -and -not $zHere) -or ($tgExists -and -not $tgHere)
$hasOwnTask = $false
if (Get-Command Test-Z2OwnedTask -ErrorAction SilentlyContinue) {
    foreach ($tn in 'Zapret2KotekAutoUpdate','Zapret2KotekTray') {
        try {
            $tObj = Get-ScheduledTask -TaskPath '\' -TaskName $tn -ErrorAction Stop
            if (Test-Z2OwnedTask $tObj $Root $tn) { $hasOwnTask = $true; break }
        } catch {}
    }
}
$ownsGlobal = (-not $isRegOther) -and (-not $isOtherSvc) -and ($isRegHere -or $zHere -or $tgHere -or $hasOwnTask)
if ($rootTrim -ine $scriptParentNorm -or -not $ownsGlobal) {
    Write-Host 'Принадлежность установки не подтверждена. Системные настройки и файлы сохранены.' -ForegroundColor Yellow
    exit 1
}
Write-Host ''
Write-Host '  ==================================================================' -ForegroundColor Red
Write-Host '               УДАЛЕНИЕ СЛУЖБ ZAPRET2 KOTEK                   ' -ForegroundColor Red
Write-Host '  ==================================================================' -ForegroundColor Red
Write-Host "  Папка: $Root" -ForegroundColor Gray
Write-Host '  Будут удалены службы и задачи этой установки,' -ForegroundColor Gray
Write-Host '  а также откачены записи Zapret2 из системного файла hosts.' -ForegroundColor Gray
Write-Host '  ------------------------------------------------------------------'

# Instant 1-click uninstall without Enter confirmation

Write-Host "`n  [1/4] Остановка и удаление служб Windows..." -ForegroundColor Yellow
foreach ($svcName in @('zapret', 'zapret-tgws')) {
    if (-not (Test-ServiceBelongsToRoot $svcName $Root)) { continue }
    $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
    $svcExists = ($null -ne $svc)
    if ($svcExists) {
        try {
            if ($svc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                Stop-Service -Name $svcName -ErrorAction Stop
                $svc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(10))
            }
        } catch {
            Write-Host "        [!] Не удалось штатно остановить службу $svcName`: $_" -ForegroundColor Yellow
        } finally {
            try { $svc.Dispose() } catch {}
            $svc = $null
        }
        $procBin = if ($svcName -eq 'zapret-tgws') { 'tg-ws-proxy.exe' } else { 'winws2.exe' }
        $ownExe = Join-Path $Root "bin\$procBin"
        try {
            Get-CimInstance Win32_Process -Filter "Name='$procBin'" -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -ieq $ownExe } | ForEach-Object {
                Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
            }
        } catch {}
        Start-Sleep -Milliseconds 300
        $delRc = -1
        $delProc = Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList "delete $svcName" -WindowStyle Hidden -Wait -PassThru
        if ($null -ne $delProc) {
            try { $delRc = [int]$delProc.ExitCode } finally { try { $delProc.Dispose() } catch {} }
        }
        if ($delRc -eq 0 -or $delRc -eq 1060) {
            Write-Host "        [OK] Удалена служба: $svcName" -ForegroundColor Green
        } elseif ($delRc -eq 1072) {
            Write-Host "        [!] Служба $svcName помечена на удаление (исчезнет после перезагрузки)" -ForegroundColor Yellow
        } else {
            Write-Host "        [!] Не удалось удалить службу $svcName (sc delete код $delRc)" -ForegroundColor Yellow
            exit 1
        }
    }
}
foreach ($name in 'Zapret2KotekAutoUpdate','Zapret2KotekTray') {
    try {
        $task = Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction Stop
        if (Test-Z2OwnedTask $task $Root $name) {
            Unregister-ScheduledTask -TaskName $name -TaskPath '\' -Confirm:$false -ErrorAction Stop
        }
    } catch { Write-Host "Задача $name не найдена или недоступна." }
}
Write-Host '  [2/4] Общий драйвер WinDivert оставлен в системе.'
Write-Host "`n  [3/4] Откат изменений в системном файле hosts..." -ForegroundColor Yellow
$sysHosts = "$env:SystemRoot\System32\drivers\etc\hosts"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$hostsCleanedOk = $false
if (Test-Path -LiteralPath $sysHosts) {
    try {
        $hostsNow = Read-Z2HostsText $sysHosts
        if ($null -eq $hostsNow -or $null -eq $hostsNow.Text) { throw 'Не удалось прочитать системный файл hosts' }
        $lines = @($hostsNow.Text -split '\r\n|\n|\r')
        if ($lines[-1] -eq '') { $lines = @($lines | Select-Object -SkipLast 1) }
        $outLines = New-Object System.Collections.Generic.List[string]
        $inZapretBlock = $false
        $removedCount = 0
        $unmatchedOpen = $false
        $hasLegacyBlock = $false
        for ($li = 0; $li -lt $lines.Count; $li++) {
            $ln = $lines[$li]
            $t = $ln.Trim()
            if (-not $inZapretBlock -and $t -eq '# --- Zapret2 Auto-Updated Hosts ---') {
                $hasCloseMarker = $false
                for ($lj = $li + 1; $lj -lt $lines.Count; $lj++) {
                    if ($lines[$lj].Trim() -eq '# --- End Zapret2 Hosts ---') {
                        $hasCloseMarker = $true
                        break
                    }
                }
                if ($hasCloseMarker) {
                    $inZapretBlock = $true
                    $removedCount++
                    continue
                } else {
                    $unmatchedOpen = $true
                    $outLines.Add($ln)
                    continue
                }
            }
            if ($inZapretBlock) {
                if ($t -eq '# --- End Zapret2 Hosts ---') {
                    $inZapretBlock = $false
                    continue
                }
                $removedCount++
                continue
            }
            if ($t -eq '# Zapret2 Kotek auto-hosts') {
                $hasLegacyBlock = $true
                $outLines.Add($ln)
                continue
            }
            $outLines.Add($ln)
        }
        if ($hasLegacyBlock) {
            Write-Host '        [!] Старый блок hosts сохранён — проверь его вручную.' -ForegroundColor Yellow
        }
        if ($unmatchedOpen) {
            Write-Host '        [!] В hosts найден открывающий маркер Zapret2 без закрывающего — незакрытый блок пропущен' -ForegroundColor Yellow
        }
        if ($removedCount -gt 0) {
            [System.IO.File]::WriteAllLines($sysHosts, $outLines, $hostsNow.Encoding)
            & "$env:SystemRoot\System32\ipconfig.exe" /flushdns >$null 2>&1
            Write-Host "        [OK] Записи Zapret2 удалены из hosts (сброшен DNS-кеш)" -ForegroundColor Green
            if (-not $unmatchedOpen -and -not $hasLegacyBlock) { $hostsCleanedOk = $true }
        } elseif (-not $unmatchedOpen -and -not $hasLegacyBlock) {
            Write-Host '        [OK] Записей Zapret2 в hosts не обнаружено' -ForegroundColor Gray
            $hostsCleanedOk = $true
        }
    } catch {
        Write-Host "        [!] Не удалось автоматически очистить hosts: $_" -ForegroundColor Yellow
    }
} else {
    $hostsCleanedOk = $true
}
$hostsBak = "$env:SystemRoot\System32\drivers\etc\hosts.zapret2.bak"
if ($hostsCleanedOk -and (Test-Path -LiteralPath $hostsBak)) {
    Remove-Item -LiteralPath $hostsBak -Force -ErrorAction SilentlyContinue
}

$bpMarker = Join-Path $Root 'utils\browser_policy.applied'
$bpHelper = Join-Path $Root 'utils\browser_helper.ps1'
$bpRegFlag = $false
$bpRevertFailed = $false
try { $bpRegFlag = ((Get-ItemProperty -Path 'HKLM:\SOFTWARE\Zapret2' -Name 'BrowserPolicyApplied' -ErrorAction SilentlyContinue).BrowserPolicyApplied -eq 1) } catch {}
if (($bpRegFlag -or (Test-Path -LiteralPath $bpMarker)) -and (Test-Path -LiteralPath $bpHelper)) {
    $global:LASTEXITCODE = 0
    & $bpHelper -Action revert -Root $Root
    if ($LASTEXITCODE -eq 0) {
        Write-Host '        [OK] Политики QUIC в браузерах откачены к стандарту' -ForegroundColor Green
    } else {
        Write-Host '        [!] Не удалось полностью откатить политики браузеров. Проверь снимок в utils.' -ForegroundColor Yellow
        $bpRevertFailed = $true # finish NRPT cleanup first, report the failure at the end
    }
}

Write-Host "`n  [4/4] Очистка временных файлов в папке Zapret2..." -ForegroundColor Yellow
foreach ($rel in @('bin\service.conf', 'bin\logs\tg-ws-proxy.log', 'bin\logs\tg-ws-proxy.log.1', 'bin\tg-ws-proxy.log', 'bin\tg-ws-proxy.log.1', 'utils\.tgws_connected', 'utils\pause_tgws.flag', 'utils\autoupdate.mode', 'utils\diag_report.txt', 'utils\diag_report.json', 'utils\last_hybrid.json', 'lists\list-exclude.effective.txt', 'utils\ai_bypass.conf', 'utils\ai_paused_vpn.json', 'utils\ai_vpn_autopause.enabled', 'utils\ag_autopatch.enabled', 'utils\ag_autopatch.log', 'utils\youtube_ws.enabled', 'utils\winter_mode.conf', 'utils\nlm_auto.enabled', 'utils\nlm_filter.enabled', 'utils\nlm_filter.names', 'utils\vpn_ifidx.enabled', 'utils\vpn_ifidx.custom', 'utils\vpn_ifidx.names', 'bin\filters\vpn_exclude.txt', 'utils\kotek_folder.ico', 'utils\telemetry.enabled', 'utils\telemetry.id', 'utils\telemetry.state.json', 'utils\telemetry.prompted')) {
    $fp = Join-Path $Root $rel
    if (Test-Path -LiteralPath $fp) {
        Remove-Item -LiteralPath $fp -Force -ErrorAction SilentlyContinue
        if ($rel -eq 'utils\autoupdate.mode' -and (Test-Path -LiteralPath $fp)) {
            Write-Host '        [!] Не удалось удалить utils\autoupdate.mode. При повторной установке проверь автообновление вручную.' -ForegroundColor Yellow
        }
    }
}
# Keep HKLM:\SOFTWARE\Zapret2\TgWsSecret so Telegram Desktop reuses the same proxy without duplicates on reinstall
try {
    $nrptReg = 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters\DnsPolicyConfig'
    if (Test-Path -LiteralPath $nrptReg) {
        foreach ($subN in @(Get-ChildItem -LiteralPath $nrptReg -ErrorAction SilentlyContinue)) {
            $prN = Get-ItemProperty -LiteralPath $subN.PSPath -ErrorAction SilentlyContinue
            if ($null -ne $prN -and [string]$prN.Comment -eq 'Zapret2KotekAI') {
                Remove-Item -LiteralPath $subN.PSPath -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
    Get-DnsClientNrptRule -ErrorAction SilentlyContinue | Where-Object { $_.Comment -eq 'Zapret2KotekAI' } | ForEach-Object { Remove-DnsClientNrptRule -Name $_.Name -Force -Confirm:$false -ErrorAction SilentlyContinue }
} catch {}
& "$env:SystemRoot\System32\ipconfig.exe" /flushdns >$null 2>&1
Write-Host '        [OK] Временные конфиги, логи и правила NRPT (Обход ИИ) очищены' -ForegroundColor Green

Write-Host ''
Write-Host '  ==================================================================' -ForegroundColor Green
Write-Host '  Обработка завершена. Проверь предупреждения выше.'
if (Test-Path -LiteralPath (Join-Path $Root 'utils\browser_policy.backup.json')) {
    Write-Host "Снимок политик сохранён в $Root\utils. Не удаляй папку до восстановления." -ForegroundColor Yellow
    exit 1
}
if ($bpRevertFailed) { exit 1 }
if (Test-Path -LiteralPath $uninstallKey) {
    Remove-Item -LiteralPath $uninstallKey -Recurse -Force -ErrorAction Stop
}
Write-Host '  Папка сохранена. Проверь личные файлы перед удалением вручную.'
exit 0
