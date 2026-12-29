param(
    [ValidateSet('enable', 'disable', 'status')]
    [string]$Action = 'status',
    [string]$Root = '',
    [string]$PreviousRoot = '',
    [ValidateSet('weekly', 'twiceweekly', 'monthly', 'onboot')]
    [string]$Mode = 'weekly'
)
$ErrorActionPreference = 'SilentlyContinue'
if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $env:Z2_ROOT }
if ([string]::IsNullOrWhiteSpace($Root)) { $Root = Split-Path -Parent $PSScriptRoot }
$rawRoot = ([string]$Root).Trim().Trim('"')
if ($rawRoot -match '^[A-Za-z]:$') { $rawRoot = $rawRoot + '\' }
try {
    $Root = [System.IO.Path]::GetFullPath($rawRoot).TrimEnd('\', '/') + '\'
} catch {
    $Root = $rawRoot.TrimEnd('\', '/') + '\'
}

$_commonPath = Join-Path $PSScriptRoot 'common.ps1'
if (Test-Path -LiteralPath $_commonPath) {
    try { . $_commonPath } catch {}
}
if (-not (Get-Command Test-Z2IsAdmin -ErrorAction SilentlyContinue)) {
    function Test-Z2IsAdmin {
        try {
            $id = [Security.Principal.WindowsIdentity]::GetCurrent()
            $pr = New-Object Security.Principal.WindowsPrincipal($id)
            return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        } catch { return $false }
    }
}

$TaskName   = 'Zapret2KotekAutoUpdate'
$ScriptPath = Join-Path $Root 'utils\self_update.ps1'
$ModeFile   = Join-Path $Root 'utils\autoupdate.mode'
$ValidModes = @('weekly', 'twiceweekly', 'monthly', 'onboot')
$PsExeFull  = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$IcaclsExe  = "$env:SystemRoot\System32\icacls.exe"

if ($Action -eq 'status') {
    if (Test-Z2AutoUpdateTaskEnabled (Get-Z2AutoUpdateTask) $Root) {
        $curM = 'weekly'
        if (Test-Path -LiteralPath $ModeFile) {
            $mv = ([string](Get-Content -LiteralPath $ModeFile -TotalCount 1)).Trim().ToLowerInvariant()
            if ($mv -in $ValidModes) { $curM = $mv }
        }
        Write-Output "ON:$curM"
        exit 0
    }
    Write-Output 'OFF'
    exit 1
}

try {
    # -TaskPath raises an error when the root folder has no tasks at all.
    $oldTask = Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskPath -eq '\' -and $_.TaskName -eq $TaskName }
    if ($oldTask) {
        if (-not (Test-Z2OwnedTask $oldTask $Root $TaskName) -and
            -not ($Action -eq 'enable' -and (Test-Z2OwnedTask $oldTask $PreviousRoot $TaskName))) {
            throw '[E402] Задача принадлежит другой папке.'
        }
        $oldXml = Export-ScheduledTask -TaskName $TaskName -TaskPath '\' -ErrorAction Stop
        if (-not $oldXml) { throw '[E409] Не удалось сохранить прежнее расписание.' }
    }
} catch {
    $errText = [string]$_
    $code = if ($errText -match '\[E402\]') { 'E402' } else { 'E409' }
    if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root $code $errText }
    Write-Host "[X] $errText"
    exit 1
}

if ($Action -eq 'disable') {
    if (-not (Test-Z2IsAdmin)) {
        if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E101' "disable $TaskName" }
        Write-Host "[X] [E101] Требуются права администратора для отключения задачи автообновления '$TaskName'." -ForegroundColor Red
        exit 1
    }
    try {
        # A first explicit opt-out must also survive a later full setup. Keep any selected interval.
        if (-not (Test-Path -LiteralPath $ModeFile -PathType Leaf -ErrorAction Stop)) {
            Set-Z2FileGroup @{ $ModeFile = [Text.Encoding]::UTF8.GetBytes($Mode) }
        }
        if ($oldTask) { Unregister-ScheduledTask -TaskName $TaskName -TaskPath '\' -Confirm:$false -ErrorAction Stop }
        if (-not (Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskPath -eq '\' -and $_.TaskName -eq $TaskName })) {
            Write-Output 'DISABLED'
            exit 0
        }
        throw "Не удалось удалить задачу планировщика '$TaskName'."
    } catch {
        $errText = [string]$_
        if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E409' $errText }
        Write-Host "[X] [E409] $errText" -ForegroundColor Red
    }
    exit 1
}

if ($Action -eq 'enable') {
    if (-not (Test-Z2IsAdmin)) {
        if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E101' "enable $TaskName" }
        Write-Host "[X] [E101] Требуются права администратора для включения задачи автообновления '$TaskName'." -ForegroundColor Red
        exit 1
    }
    $RootTrim = if ($Root.Length -gt 3) { $Root.TrimEnd('\', '/') } else { $Root }

    try {
        if ($RootTrim -ine (Split-Path -Parent $PSScriptRoot) -or $RootTrim -notmatch '^[A-Za-z]:\\' -or
            -not (Test-Path -LiteralPath $ScriptPath -PathType Leaf -ErrorAction Stop)) { throw '[E104] Недопустимый путь обновления.' }
        $cursor = $RootTrim
        while ($cursor) {
            if ((Get-Item -LiteralPath $cursor -Force -ErrorAction Stop).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "[E102] Ссылка в пути: $cursor" }
            $cursor = Split-Path -Parent $cursor
        }
    } catch {
        $errText = [string]$_
        $codePath = if ($errText -match '\[E102\]') { 'E102' } else { 'E104' }
        if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root $codePath $errText }
        Write-Host "[X] $errText" -ForegroundColor Red
        exit 1
    }
    $isForbiddenRoot = ($RootTrim -match '(?i)\\(OneDrive(?:\s*-|\\|$)|Temp(\\|$))')
    if (-not $isForbiddenRoot) {
        foreach ($envDir in @($env:OneDrive, $env:OneDriveConsumer, $env:OneDriveCommercial, $env:TEMP, $env:TMP)) {
            if ([string]::IsNullOrWhiteSpace($envDir)) { continue }
            $envNorm = $envDir.TrimEnd('\', '/')
            if ($envNorm -and ($RootTrim -ieq $envNorm -or $RootTrim.StartsWith($envNorm + '\', [System.StringComparison]::OrdinalIgnoreCase))) {
                $isForbiddenRoot = $true
                break
            }
        }
    }
    if ($isForbiddenRoot) {
        if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E103' $RootTrim }
        Write-Host "[X] [E103] Отказ: автообновление от SYSTEM запрещено из временной/облачной папки '$RootTrim'. Перенесите сборку в C:\Zapret2." -ForegroundColor Red
        exit 1
    }

    $utilsDirAu  = Join-Path $Root 'utils'
    $binDirAu    = Join-Path $Root 'bin'
    $tgLogsDirAu = Join-Path $binDirAu 'logs'
    $tgConfAu    = Join-Path $utilsDirAu 'tgws_proxy.conf'
    $tgExeAu     = Join-Path $binDirAu 'tg-ws-proxy.exe'

    # Per AI_CONTEXT.md: user profile folders (Documents, Desktop, Downloads) are allowed (only Temp/OneDrive are forbidden);
    # NEVER run /inheritance:r inside user profile folders (breaks user access) and NEVER run recursive icacls across a drive root (D:\).
    $isUserProfileRoot = ($RootTrim -match '(?i)\\(Users|Downloads|Desktop)(\\|$)')
    $isDriveRoot       = ($RootTrim.Length -le 3)
    if ($isUserProfileRoot) {
        try { & $IcaclsExe "$RootTrim" /grant "*S-1-5-18:(OI)(CI)F" /grant "*S-1-5-32-544:(OI)(CI)F" /T /C /L /Q >$null 2>&1 } catch {}
    } elseif ($isDriveRoot) {
        if (Test-Path -LiteralPath $utilsDirAu) {
            $global:LASTEXITCODE = 0
            & $IcaclsExe "$utilsDirAu" /setowner "*S-1-5-32-544" /T /C /L /Q >$null 2>&1
            $ownRc = $LASTEXITCODE
            $global:LASTEXITCODE = 0
            & $IcaclsExe "$utilsDirAu" /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" /grant:r "*S-1-5-32-544:(OI)(CI)F" /grant:r "*S-1-5-32-545:(OI)(CI)RX" /T /C /L /Q >$null 2>&1
            $aclRc = $LASTEXITCODE
            if ($ownRc -ne 0 -or $aclRc -ne 0) {
                if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E409' "icacls utils owner=$ownRc acl=$aclRc" }
                Write-Host "[X] [E409] Ошибка защиты прав доступа (icacls owner=$ownRc, acl=$aclRc) — задача SYSTEM не зарегистрирована." -ForegroundColor Red
                exit 1
            }
        }
    } else {
        $global:LASTEXITCODE = 0
        & $IcaclsExe "$RootTrim" /setowner "*S-1-5-32-544" /T /C /L /Q >$null 2>&1
        $ownRc = $LASTEXITCODE
        $global:LASTEXITCODE = 0
        & $IcaclsExe "$RootTrim" /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" /grant:r "*S-1-5-32-544:(OI)(CI)F" /grant:r "*S-1-5-32-545:(OI)(CI)RX" /T /C /L /Q >$null 2>&1
        $aclRc = $LASTEXITCODE
        if ($ownRc -ne 0 -or $aclRc -ne 0) {
            if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E409' "icacls owner=$ownRc acl=$aclRc" }
            Write-Host "[X] [E409] Ошибка защиты прав доступа (icacls owner=$ownRc, acl=$aclRc) — задача SYSTEM не зарегистрирована." -ForegroundColor Red
            exit 1
        }
    }

    # Restore minimal NetworkService (*S-1-5-20) rights so zapret-tgws service keeps working
    try { & $IcaclsExe "$RootTrim" /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 } catch {}
    if (Test-Path -LiteralPath $utilsDirAu) { try { & $IcaclsExe "$utilsDirAu" /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 } catch {} }
    if (Test-Path -LiteralPath $binDirAu)   { try { & $IcaclsExe "$binDirAu"   /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 } catch {} }
    if (Test-Path -LiteralPath $tgExeAu)    { try { & $IcaclsExe "$tgExeAu"    /L /grant:r "*S-1-5-20:(RX)" /Q >$null 2>&1 } catch {} }
    if (Test-Path -LiteralPath $tgConfAu)   { try { & $IcaclsExe "$tgConfAu"   /L /grant:r "*S-1-5-20:(R)"  /Q >$null 2>&1 } catch {} }
    if (Test-Path -LiteralPath $binDirAu) {
        if (-not (Test-Path -LiteralPath $tgLogsDirAu)) {
            try { New-Item -ItemType Directory -Path $tgLogsDirAu -Force | Out-Null } catch {}
        }
        if (Test-Path -LiteralPath $tgLogsDirAu) {
            $liAu = Get-Item -LiteralPath $tgLogsDirAu -Force -ErrorAction SilentlyContinue
            if ($null -ne $liAu -and (($liAu.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0)) {
                try { & $IcaclsExe "$tgLogsDirAu" /L /grant:r "*S-1-5-20:(OI)(CI)(M)" /Q >$null 2>&1 } catch {}
                try {
                    Get-ChildItem -LiteralPath $tgLogsDirAu -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
                        if (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
                            & $IcaclsExe $_.FullName /L /reset /Q >$null 2>&1
                        }
                    }
                } catch {}
            }
        }
    }

    # Verify symlinks everywhere, and strict SYSTEM/Administrators-only ACLs on dedicated hardened folders outside user profiles.
    try {
        $checkPaths = if ($isDriveRoot) { @($utilsDirAu, $ScriptPath, (Join-Path $utilsDirAu 'common.ps1'), (Join-Path $utilsDirAu 'update_files.ps1')) }
                      else { @($RootTrim, $utilsDirAu, $ScriptPath, (Join-Path $utilsDirAu 'common.ps1'), (Join-Path $utilsDirAu 'update_files.ps1')) }
        foreach ($path in $checkPaths) {
            if ((Get-Item -LiteralPath $path -Force -ErrorAction Stop).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "[E102] Ссылка: $path" }
            if (-not $isUserProfileRoot) {
                $acl = Get-Acl -LiteralPath $path -ErrorAction Stop
                $trusted = 'S-1-5-18','S-1-5-32-544'
                if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trusted) { throw "[E409] Небезопасный владелец: $path" }
                foreach ($rule in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
                    if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $trusted -and
                        ([int]$rule.FileSystemRights -band 0xD0156)) { throw "[E409] Доступ на запись: $path" }
                }
            }
        }
    } catch {
        $errText = [string]$_
        $codeAcl = if ($errText -match '\[E102\]') { 'E102' } else { 'E409' }
        if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root $codeAcl $errText }
        Write-Host "[X] $errText" -ForegroundColor Red
        exit 1
    }

    $argsStr = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`" -Silent"
    $attempted = $false
    try {
        $ErrorActionPreference = 'Stop'
        $act  = New-ScheduledTaskAction -Execute $PsExeFull -Argument $argsStr -WorkingDirectory $RootTrim
        $prin = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        $idleSet = New-ScheduledTaskSettingsSet -RunOnlyIfIdle -DontStopOnIdleEnd -IdleDuration (New-TimeSpan -Minutes 10) -IdleWaitTimeout (New-TimeSpan -Hours 12) -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RunOnlyIfNetworkAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
        if ($Mode -eq 'onboot') {
            $trig = New-ScheduledTaskTrigger -AtStartup
            $trig.Delay = 'PT30S'
            $set  = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RunOnlyIfNetworkAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
            $desc = 'Auto-update for Zapret2 Kotek 30 seconds after Windows startup'
        } elseif ($Mode -eq 'twiceweekly') {
            $trig = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Wednesday,Sunday -At '04:00'
            $set  = $idleSet
            $desc = 'Twice-weekly silent idle auto-update for Zapret2 Kotek (app + IPSet/Hosts)'
        } elseif ($Mode -eq 'monthly') {
            $trig = New-ScheduledTaskTrigger -Once -At '04:00' -RepetitionInterval (New-TimeSpan -Days 30) -RepetitionDuration (New-TimeSpan -Days 3650)
            $set  = $idleSet
            $desc = 'Monthly silent idle auto-update for Zapret2 Kotek (app + IPSet/Hosts)'
        } else {
            $trig = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At '04:00'
            $set  = $idleSet
            $desc = 'Weekly silent idle auto-update for Zapret2 Kotek (app + IPSet/Hosts)'
        }
        $attempted = $true
        Register-ScheduledTask -TaskPath '\' -TaskName $TaskName -Action $act -Trigger $trig -Settings $set -Principal $prin -Description $desc -Force -ErrorAction Stop | Out-Null
        $actual = Get-ScheduledTask -TaskPath '\' -TaskName $TaskName -ErrorAction Stop
        $sysOk = if (Get-Command Test-Z2IsSystemPrincipal -ErrorAction SilentlyContinue) {
            Test-Z2IsSystemPrincipal ([string]$actual.Principal.UserId)
        } else {
            ([string]$actual.Principal.UserId) -in @('SYSTEM','S-1-5-18','NT AUTHORITY\SYSTEM')
        }
        if (-not (Test-Z2OwnedTask $actual $Root $TaskName) -or -not $sysOk -or
            -not $actual.Settings.Enabled -or $actual.Description -ne $desc -or @($actual.Triggers).Count -ne 1 -or
            $actual.Triggers[0].CimClass.CimClassName -ne $trig.CimClass.CimClassName) { throw "[E409] Проверка задачи не пройдена (UserId=$($actual.Principal.UserId))." }
        Set-Z2FileGroup @{ $ModeFile = [Text.Encoding]::UTF8.GetBytes($Mode) }
        Write-Output "ENABLED:$Mode"
        exit 0
    } catch {
        $regErr = [string]$_
        if (Get-Command Write-Z2ErrorLog -ErrorAction SilentlyContinue) { Write-Z2ErrorLog $Root 'E409' $regErr }
        Write-Host "[X] $regErr"
        if ($attempted) {
            try {
                $now = Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskPath -eq '\' -and $_.TaskName -eq $TaskName }
                if ($now -and -not (Test-Z2OwnedTask $now $Root $TaskName)) { throw 'Путь задачи изменился.' }
                if ($oldTask) { Register-ScheduledTask -TaskName $TaskName -TaskPath '\' -Xml $oldXml -Force -ErrorAction Stop | Out-Null }
                elseif ($now) { Unregister-ScheduledTask -TaskName $TaskName -TaskPath '\' -Confirm:$false -ErrorAction Stop }
            } catch { Write-Host "[X] Не удалось подтвердить восстановление расписания: $_" }
        }
    }
    Write-Host "[X] [E409] Не удалось зарегистрировать задачу планировщика '$TaskName'." -ForegroundColor Red
    exit 1
}
