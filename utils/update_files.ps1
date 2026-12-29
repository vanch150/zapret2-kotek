# Windows PowerShell 5.1. All file operations use paths from the verified release.
function Test-Z2UpdateServicePath([string]$Root, [string]$Name, [string]$ImagePath) {
    $exe = if ($Name -eq 'zapret') { 'bin\winws2.exe' } elseif ($Name -eq 'zapret-tgws') { 'bin\tg-ws-proxy.exe' } else { return $false }
    $expected = [IO.Path]::GetFullPath((Join-Path $Root $exe))
    $cmd = [Environment]::ExpandEnvironmentVariables($ImagePath).Trim().Replace('/', '\')
    $pattern = [regex]::Escape($expected)
    return ($cmd -match ('^(?:"' + $pattern + '"|' + $pattern + ')(?:\s|$)'))
}

function Test-Z2ReleaseRoot([string]$Dir, [string]$ExpectedVersion) {
    if ($ExpectedVersion -notmatch '^\d+\.\d+\.\d+$') { return $false }
    foreach ($rel in @(
        '!_START_KOTEK.bat', 'UNINSTALL.bat', 'utils\version.txt', 'utils\service.bat', 'utils\common.ps1',
        'utils\self_update.ps1', 'utils\update_files.ps1', 'utils\recover_update.ps1', 'utils\strategy_service.ps1', 'utils\build_service_conf.ps1', 'utils\launch_gui.vbs',
        'utils\gui_app.ps1', 'utils\gui_layout.xaml', 'utils\tgws_helper.ps1', 'utils\TgWsProxyService.cs',
        'bin\winws2.exe', 'bin\cygwin1.dll', 'bin\WinDivert.dll', 'bin\WinDivert64.sys',
        'lua\zapret-lib.lua', 'lua\zapret-antidpi.lua', 'lua\zapret-auto.lua', 'lua\zapret-obfs.lua',
        'lists\list-general.txt', 'lists\list-google.txt', 'lists\ipset-all.txt'
    )) {
        $file = Get-Item -LiteralPath (Join-Path $Dir $rel) -Force -ErrorAction SilentlyContinue
        if ($null -eq $file -or $file.PSIsContainer -or $file.Length -eq 0) { return $false }
    }
    $presets = @(Get-ChildItem -LiteralPath (Join-Path $Dir 'strategies') -Filter '*.bat' -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Length -gt 0 })
    if ($presets.Count -eq 0) { return $false }
    try {
        # A stable ZIP can include a zero-byte file for users extracting over a preview.
        $previewPath = Join-Path $Dir 'utils\preview.txt'
        if (Test-Path -LiteralPath $previewPath -ErrorAction Stop) {
            $preview = Get-Item -LiteralPath $previewPath -Force -ErrorAction Stop
            if ($preview.PSIsContainer -or $preview.Length -ne 0) { return $false }
        }
        return ([IO.File]::ReadAllText((Join-Path $Dir 'utils\version.txt')).Trim() -ceq $ExpectedVersion)
    } catch { return $false }
}

function Merge-Z2UpdateTargets([string]$srcBak, [string]$dstFp) {
    $newTgtLines = @(Get-Content -LiteralPath $dstFp -Encoding UTF8 -ErrorAction Stop)
    $oldTgtLines = @(Get-Content -LiteralPath $srcBak -Encoding UTF8 -ErrorAction Stop)
    $haveUrls = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    $mergedTgt = New-Object System.Collections.Generic.List[string]
    foreach ($ol in $oldTgtLines) {
        $olUpd = $ol
        if ($olUpd -match '(?i)https://i\.ytimg\.com/favicon\.ico\s*$') {
            $olUpd = $olUpd -replace '(?i)https://i\.ytimg\.com/favicon\.ico', 'https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg'
        } elseif ($olUpd -match '(?i)https://speed\.cloudflare\.com/__down\?bytes=65536\s*$') {
            $olUpd = $olUpd -replace '(?i)bytes=65536', 'bytes=262144'
        }
        $mergedTgt.Add($olUpd)
        if ($olUpd -match '^[^#]*\|(https?://\S+)') { [void]$haveUrls.Add($matches[1].Trim()) }
    }
    foreach ($nl in $newTgtLines) {
        if ($nl -match '^[^#]*\|(https?://\S+)') {
            if ($haveUrls.Add($matches[1].Trim())) { $mergedTgt.Add($nl) }
        }
    }
    [System.IO.File]::WriteAllLines($dstFp, $mergedTgt, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-Z2UpdatePlan([string]$Root, [string]$Source) {
    $ErrorActionPreference = 'Stop'
    $preserveRel = @(
        'lists\list-general-user.txt',
        'lists\list-exclude-user.txt',
        'lists\ipset-exclude-user.txt',
        'lists\list-auto.txt',
        'lists\ai-custom-domains.txt',
        'utils\tgws_proxy.conf',
        'utils\strategy_scores.json',
        'utils\active_udp_fake.txt',
        'utils\autohostlist.enabled',
        'utils\warp_unblock.enabled',
        'utils\game_filter.enabled',
        'lists\ipset-all.txt.backup',
        'utils\browser_policy.backup.json',
        'utils\browser_policy.applied',
        'utils\nlm_filter.init',
        'utils\last_autosetup.json',
        'utils\last_hybrid.json',
        'utils\telemetry.state.json',
        'utils\vpn_ifidx.enabled',
        'utils\vpn_ifidx.custom',
        'utils\vpn_ifidx.names',
        'utils\.tgws_connected',
        'utils\repo.conf',
        'utils\autoupdate.mode',
        'utils\targets.txt',
        'utils\kernel_filter.enabled',
        'utils\tray_mode.enabled',
        'utils\tray_start_minimized.enabled',
        'utils\ai_bypass.conf',
        'utils\ai_vpn_autopause.enabled',
        'utils\ai_paused_vpn.json',
        'utils\ag_autopatch.enabled',
        'utils\youtube_ws.enabled',
        'utils\winter_mode.conf',
        'utils\telemetry.enabled',
        'utils\telemetry.id',
        'utils\telemetry.prompted',
        'utils\wf_priority.conf',
        'utils\release_pubkey.xml',
        'bin\ACTIVE_DISCORD_UDP.bin',
        'bin\ACTIVE_GAME_UDP.bin',
        'strategies\custom_auto_synthesized.bat',
        'strategies\custom_built_for_me.bat',
        'custom_auto_synthesized.bat'
    )
    $boolFlagsToTrack = @('utils\autohostlist.enabled', 'utils\warp_unblock.enabled', 'utils\kernel_filter.enabled', 'utils\vpn_ifidx.enabled', 'utils\telemetry.enabled', 'utils\game_filter.enabled', 'utils\tray_mode.enabled', 'utils\tray_start_minimized.enabled')
    $installed = Test-Path -LiteralPath (Join-Path $Root 'utils\version.txt') -PathType Leaf
    $plan = [ordered]@{}
    $base = [IO.Path]::GetFullPath($Source).TrimEnd('\') + '\'
    foreach ($file in (Get-ChildItem -LiteralPath $Source -Recurse -File -Force)) {
        $rel = $file.FullName.Substring($base.Length)
        if ($rel -notmatch '^(bin|utils|lists|strategies|configs_archive|lua)\\' -and
            $rel -notin @('!_START_KOTEK.bat','UNINSTALL.bat','README.md','LICENSE','THIRD_PARTY_NOTICES.md')) {
            throw [IO.InvalidDataException]::new("В архиве неожиданный файл $rel")
        }
        if ($rel -eq 'utils\version.txt') { continue } # commit last
        if ($rel -eq 'utils\preview.txt') { continue } # remove the installed marker via the rollback plan
        $target = Join-Path $Root $rel
        if ($installed -and $rel -in $boolFlagsToTrack) { continue }
        if ($rel -in $preserveRel -and (Test-Path -LiteralPath $target -PathType Leaf)) {
            if ($rel -eq 'utils\targets.txt') {
                Merge-Z2UpdateTargets $target $file.FullName
            } elseif ($rel -eq 'utils\repo.conf') {
                $rc = [IO.File]::ReadAllText($target)
                if (-not [string]::IsNullOrWhiteSpace($rc) -and $rc -notlike '*OWNER/*') { continue }
            } else { continue }
        }
        if ($rel -eq 'lists\ipset-all.txt' -and (Test-Path -LiteralPath $target -PathType Leaf) -and
            (Get-Item -LiteralPath $target).Length -lt 64 -and
            [IO.File]::ReadAllText($target).Trim() -in @('', '203.0.113.113/32')) {
            # IPSet mode any/none lives in this file: keep it and refresh the saved full list,
            # the same way update_lists.ps1 does.
            $rel = 'lists\ipset-all.txt.backup'
        }
        $plan[$rel] = $file.FullName
    }

    # Legacy paths are part of the same rollback as regular file replacements.
    $legacy = @('DEEP_OPTIMIZE.bat','1_AUTO_SETUP.bat','2_KOTEK.bat','KOTEK.bat','service.bat',
                'README_ZAPRET2_RU.txt','AUTO_SETUP.bat','PAUSE_RESUME.bat','utils\preview.txt')
    $oldSynth = Join-Path $Root 'custom_auto_synthesized.bat'
    $newSynth = 'strategies\custom_auto_synthesized.bat'
    if (Test-Path -LiteralPath $oldSynth -PathType Leaf) {
        if (-not (Test-Path -LiteralPath (Join-Path $Root $newSynth))) {
            $plan[$newSynth] = $oldSynth
            $legacy += 'custom_auto_synthesized.bat'
        }
    }
    if (-not $plan.Contains('bin\tg-ws-proxy.exe')) { $legacy += 'bin\tg-ws-proxy.exe' }
    foreach ($item in (Get-ChildItem -LiteralPath (Join-Path $Source 'strategies') -Filter '*.bat' -File)) {
        if ($item.Name -notin @('!_START_KOTEK.bat', 'UNINSTALL.bat')) { $legacy += $item.Name }
    }
    $archive = Join-Path $Source 'configs_archive'
    if (Test-Path -LiteralPath $archive) {
        foreach ($item in (Get-ChildItem -LiteralPath $archive -Filter '*.bat' -File)) {
            $active = 'strategies\' + $item.Name
            if (-not $plan.Contains($active) -and $active -notin $preserveRel) { $legacy += $active }
        }
    }
    foreach ($rel in $legacy) {
        if ((Test-Path -LiteralPath (Join-Path $Root $rel) -PathType Leaf) -and -not $plan.Contains($rel)) {
            $plan[$rel] = $null
        }
    }
    $plan['utils\version.txt'] = Join-Path $Source 'utils\version.txt'
    return $plan
}

function Copy-Z2UpdateFile([string]$From, [string]$To) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($To))
    if ([IO.File]::Exists($To)) {
        $tmp = "$To.$([guid]::NewGuid().ToString('N')).tmp"
        try {
            [IO.File]::Copy($From,$tmp)
            [IO.File]::Replace($tmp,$To,"$tmp.old")
        } finally {
            [IO.File]::Delete($tmp)
            [IO.File]::Delete("$tmp.old")
        }
    } else { [IO.File]::Copy($From,$To) }
}

function Invoke-Z2UpdateTransaction {
    param(
        [string]$Root, [string]$Source, [string]$RollbackDir,
        [string]$CurrentVersion, [string]$LatestTag,
        [scriptblock]$StopServices, [scriptblock]$Activate, [scriptblock]$RestartOld,
        [string[]]$RunningServices = @(), [string[]]$OwnedServices = @(),
        [string]$CurrentBuild = ''
    )
    $ErrorActionPreference = 'Stop'
    if (-not (Test-Z2ReleaseRoot $Source $LatestTag)) { throw [IO.InvalidDataException]::new('Неполный архив или версия архива не совпадает с тегом.') }
    $marker = Join-Path $Root '.update_in_progress'
    $lock = $null
    $keepBackup = $false
    $started = $false
    $changed = New-Object System.Collections.Generic.List[string]
    $extra = @('bin\service.conf', 'bin\filters\vpn_exclude.txt', 'bin\tg-ws-proxy.exe', 'bin\tg-ws-proxy.sha256',
        'utils\tgws_proxy.conf','utils\.tgws_connected','utils\vpn_ifidx.enabled','utils\vpn_ifidx.names',
        'utils\nlm_auto.enabled','utils\nlm_filter.enabled','utils\nlm_filter.names',
        'lists\list-auto.txt','lists\list-exclude.effective.txt','lists\list-exclude-user.txt','lists\ipset-exclude-user.txt',
        'strategies\custom_auto_synthesized.bat')
    try {
        try {
            $lock = [IO.File]::Open($marker, 'CreateNew', 'Write', 'None')
        } catch {
            throw "Невозможно начать обновление. Проверьте права на папку и не осталось ли незавершённое обновление ($marker)."
        }
        $versionFile = Join-Path $Root 'utils\version.txt'
        # A competing update may have promoted a preview without changing version.txt.
        if (((Test-Path -LiteralPath $versionFile) -and [IO.File]::ReadAllText($versionFile).Trim() -ne $CurrentVersion) -or
            ($CurrentBuild -and (Get-Z2BuildLabel $Root) -cne $CurrentBuild)) {
            throw 'Установленная версия уже изменилась. Повторите проверку.'
        }
        if (-not $CurrentBuild) { $CurrentBuild = $CurrentVersion }
        $info = [Text.Encoding]::UTF8.GetBytes(("v{0} -> v{1}{2}{3}{2}" -f $CurrentBuild,$LatestTag,[Environment]::NewLine,$RollbackDir))
        $lock.Write($info, 0, $info.Length)
        $lock.Flush()
        $plan = Get-Z2UpdatePlan $Root $Source
        $paths = @(@($plan.Keys) + $extra | Sort-Object -Unique)
        [void][IO.Directory]::CreateDirectory($RollbackDir)
        $absent = New-Object System.Collections.Generic.List[string]
        foreach ($rel in $paths) {
            $path = Join-Path $Root $rel
            $part = $Root
            foreach ($segment in $rel.Split('\')) {
                $part = Join-Path $part $segment
                if ((Test-Path -LiteralPath $part) -and ((Get-Item -LiteralPath $part -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw "Ссылка в пути обновления $rel"
                }
            }
            if (Test-Path -LiteralPath $path) {
                Copy-Z2UpdateFile $path (Join-Path $RollbackDir $rel)
            } else { $absent.Add($rel) }
        }
        [IO.File]::WriteAllLines((Join-Path $RollbackDir '_new-files.txt'), $absent.ToArray(), [Text.UTF8Encoding]::new($false))

        # Flush a complete inventory before any stop or replacement. Marker removal commits.
        $inventory = foreach ($rel in $paths) {
            $hash = if ($absent.Contains($rel)) { '-' } else { (Get-FileHash -LiteralPath (Join-Path $RollbackDir $rel) -Algorithm SHA256).Hash }
            [pscustomobject]@{ Path=$rel; Hash=$hash }
        }
        $record = @{ Root=[IO.Path]::GetFullPath($Root).TrimEnd('\'); Files=$inventory; Running=$RunningServices; Owned=$OwnedServices; CurrentBuild=$CurrentBuild }
        $manifest = Join-Path $RollbackDir '_rollback.json'
        [IO.File]::WriteAllText($manifest, ($record | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
        $digest = (Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash
        $ready = [Text.Encoding]::UTF8.GetBytes("READY $digest")
        $lock.Write($ready,0,$ready.Length)
        $lock.Flush($true)
        $started = $true
        & $StopServices
        foreach ($rel in $plan.Keys) {
            if ($rel -eq 'utils\version.txt') { continue }
            $changed.Add($rel)
            $dest = Join-Path $Root $rel
            if ($null -eq $plan[$rel]) { [IO.File]::Delete($dest) }
            else { Copy-Z2UpdateFile $plan[$rel] $dest }
        }
        foreach ($rel in $extra) { if (-not $changed.Contains($rel)) { $changed.Add($rel) } }
        & $Activate
        $changed.Add('utils\version.txt')
        Copy-Z2UpdateFile $plan['utils\version.txt'] $versionFile
    } catch {
        if (-not $started) { throw }
        $cause = $_.Exception.Message
        $errors = New-Object System.Collections.Generic.List[string]
        # If stopping failed after activation, the new files can still be in use.
        # Never mix versions or start the old services on a partial rollback.
        if ($changed.Count -gt 0) {
            try { & $StopServices } catch { $errors.Add($_.Exception.Message) }
        }
        if ($errors.Count -eq 0) {
            foreach ($rel in $changed) {
                try {
                    $dest = Join-Path $Root $rel
                    if ($absent.Contains($rel)) {
                        if (Test-Path -LiteralPath $dest -PathType Leaf) { [IO.File]::Delete($dest) }
                    } else {
                        $backup = Join-Path $RollbackDir $rel
                        if ((Test-Path -LiteralPath $dest -PathType Leaf) -and
                            (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash) { continue }
                        Copy-Z2UpdateFile $backup $dest
                    }
                } catch { $errors.Add("$rel — $($_.Exception.Message)") }
            }
        }
        if ($errors.Count -eq 0) {
            try { & $RestartOld } catch { $errors.Add($_.Exception.Message) }
        }
        if ($errors.Count -gt 0) {
            $keepBackup = $true
            throw "Ошибка обновления — $cause. Откат не завершён ($($errors -join ', ')). Сохранена копия $RollbackDir"
        }
        throw "Ошибка обновления — $cause. Восстановлена версия v$CurrentBuild."
    } finally {
        if ($null -ne $lock) {
            $lock.Dispose()
            if (-not $keepBackup) { [IO.File]::Delete($marker) }
        }
    }
}

function Restore-Z2InterruptedUpdate([string]$Root) {
    $ErrorActionPreference = 'Stop'
    $rootFull = [IO.Path]::GetFullPath($Root)
    $rootNoSlash = $rootFull.TrimEnd('\')
    $rootNorm = if ($rootNoSlash.Length -eq 2 -and $rootNoSlash[1] -eq ':') { $rootNoSlash + '\' } else { $rootNoSlash }
    $marker = Join-Path $rootNorm '.update_in_progress'
    if (-not (Test-Path -LiteralPath $marker)) { return }
    $cleanupPreReadyDir = $null
    $stream = [IO.File]::Open($marker,'Open','Read','None')
    try {
        $reader = [IO.StreamReader]::new($stream)
        $rawText = $reader.ReadToEnd().TrimEnd("`r", "`n")
        $lines = $rawText -split '\r?\n'
        $rbPattern = '^' + [regex]::Escape($rootNoSlash) + '\\\.rollback-[0-9a-f]{32}$'
        # Pre-READY marker (2 lines only): updater died before modifying any program file.
        if ($lines.Count -eq 2 -and $lines[0] -match '^v.+ -> v.+$' -and $lines[1] -match $rbPattern) {
            $preDir = $lines[1]
            if (Test-Path -LiteralPath $preDir) {
                $preAttr = (Get-Item -LiteralPath $preDir -Force).Attributes
                if ($preAttr -band [IO.FileAttributes]::ReparsePoint) { throw "Ссылка: $preDir" }
                $cleanupPreReadyDir = $preDir
            }
        } else {
            if ($lines.Count -ne 3 -or $lines[2] -notmatch '^READY ([0-9A-F]{64})$') { throw 'Неполный журнал обновления. Сохраните папку для ручной проверки.' }
            $digest = $Matches[1]
            $dir = $lines[1]
            if ($dir -notmatch $rbPattern) { throw 'Неверный каталог копии.' }
            $manifest = Join-Path $dir '_rollback.json'
            foreach ($path in $rootNorm,$dir,$manifest) {
                if ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Ссылка: $path" }
            }
            if ((Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash -ne $digest) { throw 'Повреждён журнал обновления.' }
            $record = [IO.File]::ReadAllText($manifest) | ConvertFrom-Json
            if ($record.Root -ine $rootNoSlash -or 'utils\version.txt' -notin $record.Files.Path) { throw 'Неполная копия.' }
            foreach ($item in $record.Files) {
                $rel = $item.Path
                if ($rel -match '(^\\|[:/]|(^|\\)\.{1,2}(\\|$)|[. ](\\|$))' -or -not $rel) { throw "Недопустимый путь $rel" }
                foreach ($part in $rootNorm,$dir) {
                    $cursor = $part
                    foreach ($segment in $rel.Split('\')) {
                        $cursor = Join-Path $cursor $segment
                        if ((Test-Path -LiteralPath $cursor) -and ((Get-Item -LiteralPath $cursor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Ссылка: $cursor" }
                    }
                }
                if ($item.Hash -ne '-' -and (Get-FileHash -LiteralPath (Join-Path $dir $rel) -Algorithm SHA256).Hash -ne $item.Hash) { throw "Повреждена копия $rel" }
            }
            foreach ($name in $record.Owned) {
                if ($name -notin 'zapret','zapret-tgws') { throw 'Неизвестная служба.' }
                $cmd = (Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$name" -Name ImagePath).ImagePath
                if (-not (Test-Z2UpdateServicePath $rootNorm $name $cmd)) { throw "Чужая служба $name" }
            }
            foreach ($name in $record.Owned) {
                $scStop = Get-Service -Name $name -ErrorAction Stop
                try {
                    if ($scStop.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                        Stop-Service -Name $name -ErrorAction Stop
                        $scStop.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(10))
                    }
                } finally {
                    try { $scStop.Dispose() } catch {}
                }
            }
            foreach ($item in $record.Files) {
                $dest = Join-Path $rootNorm $item.Path
                if ($item.Hash -eq '-') {
                    if ([IO.File]::Exists($dest)) { [IO.File]::Delete($dest) }
                } elseif (-not [IO.File]::Exists($dest) -or (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash -ne $item.Hash) {
                    Copy-Z2UpdateFile (Join-Path $dir $item.Path) $dest
                    if ((Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash -ne $item.Hash) { throw "Ошибка восстановления $dest" }
                }
            }
            foreach ($name in $record.Owned) {
                if ($name -in $record.Running) {
                    Start-Service -Name $name -ErrorAction Stop
                    $scStart = Get-Service -Name $name -ErrorAction Stop
                    try {
                        $scStart.WaitForStatus('Running',[TimeSpan]::FromSeconds(10))
                    } finally {
                        try { $scStart.Dispose() } catch {}
                    }
                }
            }
        }
    } finally { $stream.Dispose() }
    if ($null -ne $cleanupPreReadyDir) {
        if (Test-Path -LiteralPath $cleanupPreReadyDir) {
            Remove-Item -LiteralPath $cleanupPreReadyDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        [IO.File]::Delete($marker)
        Write-Host 'Очищена незавершённая подготовка обновления (файлы программы не менялись).'
        return
    }
    [IO.File]::Delete($marker)
    $build = if ($record.PSObject.Properties['CurrentBuild']) { " v$($record.CurrentBuild)" } else { '' }
    Write-Host "Восстановлена предыдущая версия$build. Копия сохранена в $dir"
}
