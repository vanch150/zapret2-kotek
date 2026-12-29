#Requires -Version 5.1
# Offline regression tests for 2026-12-18 audit fixes. No live services, registry writes, NRPT or hosts changes.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$testDir = Join-Path ([IO.Path]::GetTempPath()) ('kotek-reg-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testDir)
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:checks = 0

function Assert-Reg([bool]$Cond, [string]$Label) {
    if (-not $Cond) { throw "Regression test failed: $Label" }
    $script:checks++
}

try {
    . (Join-Path $root 'utils\common.ps1')
    . (Join-Path $root 'utils\gui_log_dialog.ps1')
    . (Join-Path $root 'utils\telemetry_helper.ps1')
    . (Join-Path $root 'utils\gui_antigravity_dialog.ps1')
    . (Join-Path $root 'utils\gui_msg_dialog.ps1')

    # Exercise the actual filter function against a temporary tree without touching network adapters.
    & {
        $src = [IO.File]::ReadAllText((Join-Path $root 'utils\nlm_helper.ps1'))
        $ast = [scriptblock]::Create($src).Ast
        $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Update-Z2VpnIfIdxFilter' }, $true)
        . ([scriptblock]::Create($fn.Extent.Text))
        function Get-Z2NetAdaptersInfo { }
        $tree = Join-Path $testDir 'offline'
        [void][IO.Directory]::CreateDirectory((Join-Path $tree 'bin\filters'))
        [void][IO.Directory]::CreateDirectory((Join-Path $tree 'utils'))
        $filterPath = Join-Path $tree 'bin\filters\vpn_exclude.txt'
        [IO.File]::WriteAllText($filterPath, 'old')
        $result = Update-Z2VpnIfIdxFilter $tree
        Assert-Reg ($result.Changed -and $result.Removed -and !(Test-Path -LiteralPath $filterPath)) 'filter removal reports change'
        Assert-Reg (!(Update-Z2VpnIfIdxFilter $tree).Changed) 'repeated filter cleanup is idle'
    }
    & {
        $src = [IO.File]::ReadAllText((Join-Path $root 'utils\diag_report.ps1'))
        $start = $src.IndexOf('$checks = New-Object')
        $verify = [scriptblock]::Create($src.Substring($start, $src.IndexOf('# 2. Path check') - $start))
        $Root = $root
        $BuildManifest = ''
        . $verify
        Assert-Reg ($checks[0].status -eq 'OK') 'required files'
        $BuildManifest = Join-Path $testDir 'test.build.json'
        $files = foreach ($rf in $reqFiles) {
            @{ path=$rf.Replace('\','/'); sha256=(Get-FileHash -LiteralPath (Join-Path $Root $rf)).Hash }
        }
        foreach ($expected in 'OK','FAIL') {
            if ($expected -eq 'FAIL') { $files[0].sha256 = '0' * 64 }
            @{files=$files} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $BuildManifest -Encoding UTF8
            . $verify
            Assert-Reg ($checks[1].status -eq $expected) "manifest $expected"
        }
    }

    & {
        $demo = Join-Path $testDir 'lists-test'
        $lists = Join-Path $demo 'lists'
        [void][IO.Directory]::CreateDirectory($lists)
        [void][IO.Directory]::CreateDirectory((Join-Path $demo 'utils'))
        $eff = Join-Path $lists 'list-exclude.effective.txt'
        $auto = Join-Path $lists 'list-auto.txt'
        [IO.File]::WriteAllText((Join-Path $lists 'list-exclude.txt'), '')
        [IO.File]::WriteAllText($eff, 'obsolete.example')
        [IO.File]::WriteAllLines($auto, @('site.example.', 'SITE.EXAMPLE', 'foo.example'))
        & (Join-Path $root 'utils\sync_lists.ps1') -Root $demo
        Assert-Reg ([IO.File]::ReadAllText($eff) -eq '') 'clear stale effective exclude'
        Assert-Reg ([IO.File]::ReadAllLines($auto).Count -eq 2) 'dedup trailing dot'
        $stamp = [IO.File]::GetLastWriteTimeUtc($auto)
        & (Join-Path $root 'utils\sync_lists.ps1') -Root $demo
        Assert-Reg ([IO.File]::GetLastWriteTimeUtc($auto) -eq $stamp) 'idempotent list sync'
        $conf = Join-Path $demo 'utils\tgws_proxy.conf'
        [IO.File]::WriteAllText($conf, 'log_file=custom.log')
        Assert-Reg ((Get-Z2ProxyLogPath $demo) -eq (Join-Path $demo 'bin\logs\custom.log')) 'custom log path'
        [IO.File]::WriteAllText($conf, 'log_file=..\secret.txt')
        Assert-Reg ($null -eq (Get-Z2ProxyLogPath $demo)) 'reject log outside bin logs'
        $ast = [scriptblock]::Create([IO.File]::ReadAllText((Join-Path $root 'utils\ai_bypass_helper.ps1'))).Ast
        $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-Z2PublicIpv4' }, $true)
        . ([scriptblock]::Create($fn.Extent.Text))
        foreach ($ip in '192.0.2.1','198.51.100.10','203.0.113.254','198.19.1.1','224.1.1.1','240.0.0.1','255.255.255.255','010.0.0.1') {
            Assert-Reg (-not (Test-Z2PublicIpv4 $ip)) "reserved or ambiguous address $ip"
        }
        Assert-Reg (Test-Z2PublicIpv4 '1.1.1.1') 'valid public IPv4'
    }

    # --- #7: Cloudflare Worker domain & JSON secret redaction ---
    $sampleLog = @(
        '2026-12-18 12:00:00  INFO   route=cf-worker:my-secret.workers.dev ok',
        '2026-12-18 12:00:01  INFO   route=cf-worker-dns:my-secret.workers.dev ok',
        '2026-12-18 12:00:02  INFO   route=cf-worker-ws80:my-secret.workers.dev ok',
        '2026-12-18 12:00:03  INFO   route=cf-worker-ws80-dns:my-secret.workers.dev ok',
        'args: --cfproxy-worker-domain hidden.workers.dev --secret abcdef0123456789abcdef0123456789',
        '{"secret": "my-secret-val", "cfproxy_worker_domain": "json-hidden.workers.dev"}'
    ) -join "`r`n"
    $redCommon = Protect-Z2SensitiveText $sampleLog
    Assert-Reg (-not $redCommon.Contains('my-secret.workers.dev')) '#7 common cf-worker* redaction'
    Assert-Reg (-not $redCommon.Contains('hidden.workers.dev')) '#7 common cli --cfproxy-worker-domain redaction'
    Assert-Reg (-not $redCommon.Contains('my-secret-val')) '#7 common json secret redaction'
    Assert-Reg (-not $redCommon.Contains('json-hidden.workers.dev')) '#7 common json worker redaction'

    # Also test gui_log_dialog.ps1 & telemetry_helper.ps1 fallback paths directly
    $redLog = Format-Z2SanitizedLogText $sampleLog
    Assert-Reg (-not $redLog.Contains('my-secret.workers.dev')) '#7 gui_log_dialog redaction'
    $redTel = Remove-Z2SensitiveText $sampleLog
    Assert-Reg (-not $redTel.Contains('my-secret.workers.dev')) '#7 telemetry_helper redaction'

    # --- #12: hosts block replacement preserves neighboring lines ---
    $updateListsSrc = [IO.File]::ReadAllText((Join-Path $root 'utils\update_lists.ps1'), [Text.Encoding]::UTF8)
    $rxMatch = [regex]::Match($updateListsSrc, '\$cleaned\s*=\s*\[regex\]::Replace\(\$rawCur,\s*"([^"]+)",\s*""\)')
    Assert-Reg $rxMatch.Success '#12 hosts regex present in update_lists.ps1'
    $hostsRx = $rxMatch.Groups[1].Value

    $applyHosts = {
        param([string]$raw, [string[]]$lines)
        $cleaned = [regex]::Replace($raw, $hostsRx, '')
        $cleanedTrim = $cleaned.TrimEnd("`r", "`n")
        $blockBody = "# --- Zapret2 Auto-Updated Hosts ---`r`n" + ($lines -join "`r`n") + "`r`n# --- End Zapret2 Hosts ---`r`n"
        if ($cleanedTrim.Length -gt 0) { $cleanedTrim + "`r`n" + $blockBody } else { $blockBody }
    }

    $midInput = "127.0.0.1 localhost`r`n# --- Zapret2 Auto-Updated Hosts ---`r`n1.1.1.1 t.me`r`n# --- End Zapret2 Hosts ---`r`n10.0.0.1 myhost.local`r`n"
    $midOut = & $applyHosts $midInput @('2.2.2.2 t.me')
    Assert-Reg ($midOut -match '(?m)^127\.0\.0\.1 localhost\r?$') '#12 preserves line before block'
    Assert-Reg ($midOut -match '(?m)^10\.0\.0\.1 myhost\.local\r?$') '#12 preserves line after block'
    Assert-Reg (-not $midOut.Contains('localhost10.0.0.1')) '#12 does not glue neighboring lines'
    $midOut2 = & $applyHosts $midOut @('3.3.3.3 t.me')
    Assert-Reg ($midOut2 -match '(?m)^127\.0\.0\.1 localhost\r?$' -and $midOut2 -match '(?m)^10\.0\.0\.1 myhost\.local\r?$') '#12 idempotent on repeated run'

    $emptyOut = & $applyHosts '' @('2.2.2.2 t.me')
    Assert-Reg ($emptyOut.StartsWith('# --- Zapret2 Auto-Updated Hosts ---')) '#12 empty hosts starts cleanly'

    # --- #8: Long Antigravity output does not wrap at 120 chars ---
    $mockHelper = Join-Path $testDir 'mock_ag_helper.ps1'
    $longPath = 'C:\Users\SomeVeryLongUserName\AppData\Local\Programs\Antigravity\resources\app\extensions\antigravity\bin\language_server_windows_x64.exe'
    [IO.File]::WriteAllText($mockHelper, "param([string]`$Action)`r`nWrite-Host '[OK] [manager] $longPath — пропатчен'`r`nexit 0`r`n", (New-Object System.Text.UTF8Encoding($true)))
    $job = Start-Z2AgAsyncCmd $mockHelper 'status'
    try {
        [void]$job.Proc.WaitForExit(10000)
        $outTxt = [IO.File]::ReadAllText($job.OutFile, [Text.Encoding]::UTF8)
        Assert-Reg ((Get-Z2AgHelperResult $outTxt $job.Proc.ExitCode) -eq 'complete') '#8 long path parsed as complete without 120-char wrap'
    } finally {
        try { if (-not $job.Proc.HasExited) { $job.Proc.Kill() } } catch {}
        try { $job.Proc.Dispose() } catch {}
        if (Test-Path -LiteralPath $job.OutFile) { Remove-Item -LiteralPath $job.OutFile -Force -ErrorAction SilentlyContinue }
    }

    # --- #1 & #6: WPF dialogs (Password dialog uses .Fg + preserves Tag; MessageDialog CloseResult=Cancel) ---
    Add-Type -AssemblyName PresentationFramework
    $agDlgSrc = [IO.File]::ReadAllText((Join-Path $root 'utils\gui_antigravity_dialog.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg (-not $agDlgSrc.Contains('$pal.AccentFg')) '#1 AccentFg removed from gui_antigravity_dialog.ps1'
    Assert-Reg ($agDlgSrc.Contains('$pal.Fg')) '#1 pal.Fg used in Show-Z2AgPasswordDialog'

    # Exercise Show-Z2AgPasswordDialog offscreen without displaying
    function Set-Z2DialogChrome($Dialog, $OwnerWin) {
        $Dialog.Tag = @{ CapColor = 0x131417; Hwnd = [IntPtr]::Zero }
        $Dialog | Add-Member -Force -MemberType ScriptMethod -Name ShowDialog -Value {
            $script:pwDlgChecked = $true
            Assert-Reg ($this.Tag -is [hashtable] -and $this.Tag.ContainsKey('CapColor') -and $this.Tag.ContainsKey('Box')) '#1/#20 password dialog preserves chrome Tag'
            return $false
        }
    }
    $script:pwDlgChecked = $false
    $pwRes = Show-Z2AgPasswordDialog $null 'Test' 'Prompt' '#9FC7B8' 4
    Assert-Reg ($script:pwDlgChecked -and $pwRes -eq '') '#1 Show-Z2AgPasswordDialog instantiates cleanly without crash'

    # Exercise Show-Z2MessageDialog with CloseResult='Cancel' (closing without clicking Yes/No returns Cancel)
    function Set-Z2DialogChrome($Dialog, $OwnerWin) {
        $Dialog | Add-Member -Force -MemberType ScriptMethod -Name ShowDialog -Value {
            $script:msgDlgChecked = $true
            $btnNo = $this.FindName('BtnMsgNo')
            Assert-Reg (-not $btnNo.IsCancel) '#6 BtnMsgNo.IsCancel is false when CloseResult=Cancel'
            return $false
        }
    }
    $script:msgDlgChecked = $false
    $msgRes = Show-Z2MessageDialog -Title 'Test' -Message 'Conflict' -Kind Warning -Buttons YesNo -CloseResult 'Cancel'
    Assert-Reg ($script:msgDlgChecked -and $msgRes -eq 'Cancel') '#6 CloseResult=Cancel returns Cancel on close'

    # --- #17b: single case-sensitive regex replace ---
    $singleRep = ([regex]::new('abc')).Replace('abc ABC abc', 'X', 1)
    Assert-Reg ($singleRep -eq 'X ABC abc') '#17b single-count case-sensitive replace'

    # --- #64: TgWsProxyService.cs does not log raw invalid secret ---
    $csSrc = [IO.File]::ReadAllText((Join-Path $root 'utils\TgWsProxyService.cs'), [Text.Encoding]::UTF8)
    Assert-Reg (-not $csSrc.Contains('Invalid Secret ''"" + rawSecret') -and -not $csSrc.Contains('"Invalid Secret ''" + rawSecret')) '#64 invalid secret not logged verbatim'
    Assert-Reg ($csSrc.Contains('Invalid Secret (length=')) '#64 logs only length of invalid secret'

    # --- #74: Restore-AgCredFromPlainBytes rejects foreign targets ---
    $signInPath = Join-Path $root 'modules\antigravity\antigravity_signin.ps1'
    if (Test-Path -LiteralPath $signInPath) {
        . $signInPath
        $badEnv = [Text.Encoding]::UTF8.GetBytes('KAGYCRED2:{"version":2,"items":[{"target":"WindowsLive:target=evil","user":"u","blob":"AQID"}]}')
        $rejected = $false
        try { [void](Restore-AgCredFromPlainBytes $badEnv) } catch { $rejected = $true }
        Assert-Reg $rejected '#74 rejects non-Antigravity credential target'
    }

    # --- #99: Get-Z2TelemetrySnapshot anonymizes adapter names ---
    $snapRoot = Join-Path $testDir 'snap'
    [void][IO.Directory]::CreateDirectory((Join-Path $snapRoot 'bin'))
    [void][IO.Directory]::CreateDirectory((Join-Path $snapRoot 'utils'))
    [IO.File]::WriteAllText((Join-Path $snapRoot 'bin\service.conf'), "--wf-raw-filter=@vpn_exclude.txt`r`n", $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $snapRoot 'utils\vpn_ifidx.names'), "MyPrivateCorpVPN, HomeWiFi5G`r`n", $utf8NoBom)
    $snapTxt = Get-Z2TelemetrySnapshot $snapRoot
    Assert-Reg (-not $snapTxt.Contains('MyPrivateCorpVPN') -and -not $snapTxt.Contains('HomeWiFi5G')) '#99 raw adapter names excluded from telemetry snapshot'
    Assert-Reg ($snapTxt.Contains('WinDivert(n=2)')) '#99 anonymized adapter count emitted'

    $folder = Join-Path $testDir 'Копия с пробелами'
    $archive = Join-Path $folder 'configs_archive'
    [void][IO.Directory]::CreateDirectory($archive)
    $bat = Join-Path $archive 'general (ALT7).bat'
    [IO.File]::WriteAllText($bat,'old')
    Assert-Reg ((Resolve-Z2PreviousStrategy $folder 'general (ALT7)') -eq $bat) 'Migration uses the archived active strategy'
    foreach ($name in 'missing','..\general','') {
        $blocked = $false
        try { Resolve-Z2PreviousStrategy $folder $name | Out-Null } catch { $blocked = $true }
        Assert-Reg $blocked "No fallback for [$name]"
    }
    $added = Join-Path $folder 'added'
    $batch = [ordered]@{ $bat=[byte[]](65,66); $added=[byte[]](67,68) }
    try { Set-Z2FileGroup $batch { throw 'activation failed' } } catch {}
    Assert-Reg (([IO.File]::ReadAllText($bat) -eq 'old') -and -not [IO.File]::Exists($added)) 'Activation rollback'
    Set-Z2FileGroup $batch
    Assert-Reg (([IO.File]::ReadAllText($bat) -eq 'AB') -and ([IO.File]::ReadAllText($added) -eq 'CD')) 'Grouped write'
    $guiSource = [IO.File]::ReadAllText((Join-Path $root 'utils\gui_app.ps1'))
    $migration = $guiSource.Substring($guiSource.IndexOf('param($OldRoot, $NewRoot)')).Split([string[]]@('# Lightweight wake timer'),[StringSplitOptions]::None)[0]
    Assert-Reg ($migration.Contains('Resolve-Z2PreviousStrategy') -and -not $migration.Contains('auto_setup.ps1')) 'Migration does not run setup'

    # Run the actual GUI worker with isolated folders and in-memory Windows dependencies.
    & {
        $worker = [scriptblock]::Create($migration.Substring(0,$migration.IndexOf('} @{ OldRoot')))
        $old = Join-Path $testDir 'Старая папка'
        $new = Join-Path $testDir 'Новая папка'
        foreach ($base in $old,$new) {
            foreach ($sub in 'utils','lists','bin','strategies') { [void][IO.Directory]::CreateDirectory((Join-Path $base $sub)) }
        }
        Copy-Item -LiteralPath (Join-Path $root 'utils\common.ps1') -Destination (Join-Path $new 'utils')
        Copy-Item -LiteralPath (Join-Path $root 'utils\strategy_service.ps1') -Destination (Join-Path $new 'utils')
        $test = @{ Name='general (ALT7)'; Calls=0; Path=$old; Fail=$false }
        function Get-Service { param($Name,$ErrorAction) }
        function Get-ItemProperty {
            param($Path,$LiteralPath,$Name,$ErrorAction)
            return @{ 'zapret-discord-youtube'=$test.Name; InstallLocation=$new }
        }
        function Get-CimInstance {
            param($ClassName,$Filter,$ErrorAction)
            return [pscustomobject]@{Name='zapret'; PathName='"' + $test.Path + '\bin\winws2.exe" @conf'; State='Running'; StartMode='Auto'}
        }
        function Get-ScheduledTask { param($TaskPath) if ($TaskPath) { throw 'ObjectNotFound in an empty root folder' } }
        function Stop-Service { param($Name,$ErrorAction) }
        function Start-Service { param($Name,$ErrorAction) }
        function Invoke-CimMethod {
            param($InputObject,$MethodName,$Arguments,$ErrorAction)
            $test.Path = $old
            return @{ReturnValue=0}
        }
        [IO.File]::WriteAllText((Join-Path $new 'utils\apply_strategy.ps1'), @'
param($Root,$BatPath,[switch]$Migration,$ExpectedService)
if ($ExpectedService -cnotmatch '^[A-F0-9]{64}$') { throw 'No confirmed service during migration' }
$test.Calls++
$test.Path = $Root
if ($test.Fail -or -not $Migration -or [IO.Path]::GetFileNameWithoutExtension($BatPath) -ne $test.Name) { exit 1 }
exit 0
'@)
        [IO.File]::AppendAllText((Join-Path $new 'utils\common.ps1'), "\nfunction Register-Z2UninstallEntry {}\n".Replace('\n',[Environment]::NewLine))
        $dst = Join-Path $new 'utils\targets.txt'
        [IO.File]::WriteAllText($dst,'new')
        [IO.File]::WriteAllText((Join-Path $old 'utils\targets.txt'),'old')
        $result = & $worker $old $new
        Assert-Reg (-not $result.Ok -and $test.Calls -eq 0 -and [IO.File]::ReadAllText($dst) -eq 'new') 'Missing strategy leaves service and destination intact'
        [IO.File]::WriteAllText((Join-Path $new 'strategies\general (ALT7).bat'),'test')
        $test.Fail = $true
        $result = & $worker $old $new
        Assert-Reg (-not $result.Ok -and $test.Calls -eq 1 -and $test.Path -eq $old -and [IO.File]::ReadAllText($dst) -eq 'new') "Migration rollback $($result.Reason)"
        $test.Fail = $false
        $result = & $worker $old $new
        Assert-Reg ($result.Ok -and $result.Strategy -eq $test.Name -and $test.Calls -eq 2 -and [IO.File]::ReadAllText($dst) -eq 'old') "Active strategy migration $($result.Reason)"
        $test.Path = $old
        $result = & $worker ($old + '-moved') $new
        Assert-Reg (-not $result.Ok -and $test.Calls -eq 2) 'Service ownership rechecked'
        $test.Path = $old + '-moved'
        $result = & $worker $test.Path $new
        Assert-Reg ($result.Ok -and $test.Calls -eq 3) "Moved root $($result.Reason)"
    }

    # --- #102: pack_for_ai.ps1 excludes dev/build and stubs jpg ---
    if (Test-Path -LiteralPath (Join-Path $root 'dev\pack_for_ai.ps1')) {
        $packSrc = [IO.File]::ReadAllText((Join-Path $root 'dev\pack_for_ai.ps1'), [Text.Encoding]::UTF8)
        Assert-Reg ($packSrc.Contains("'dev/build'")) '#102 pack_for_ai excludes dev/build'
        Assert-Reg ($packSrc.Contains("'*.jpg'")) '#102 pack_for_ai stubs jpg'
    } else { Write-Host '[SKIP] #102 local pack_for_ai.ps1' }


    # --- #17c: Antigravity auto-backup condition parenthesizes Test-AgCredExists ---
    $agHelperPath = Join-Path $root 'modules\antigravity\antigravity_helper.ps1'
    if (Test-Path -LiteralPath $agHelperPath) {
        $agTokens = $null; $agParseErr = $null
        $agAst = [System.Management.Automation.Language.Parser]::ParseFile($agHelperPath, [ref]$agTokens, [ref]$agParseErr)
        $badCredCmds = @($agAst.FindAll({
            param($n)
            $n -is [System.Management.Automation.Language.CommandAst] -and
            $n.GetCommandName() -eq 'Test-AgCredExists' -and
            $n.CommandElements.Count -gt 1
        }, $true))
        Assert-Reg ($badCredCmds.Count -eq 0) '#17c Test-AgCredExists has no unparenthesized -and/-or arguments'
        $agHelperSrc = [IO.File]::ReadAllText($agHelperPath, [Text.Encoding]::UTF8)
        $goodCredMatches = [regex]::Matches($agHelperSrc, 'if\s*\(\(Test-AgCredExists\)\s*-and\s*\(\$lastSignIn\s*-eq\s*''success''\s*-or\s*-not\s*\(Test-AgLocalSessionBackupExists\)\)\)')
        Assert-Reg ($goodCredMatches.Count -ge 2) '#17c both diagnose and status/patch guard Backup-AgLocalSession properly'
    }

    # --- MotW / Security Warning: winws2.exe never launched via ShellExecute Start-Process ---
    foreach ($relScript in @('utils\auto_setup.ps1','utils\deep_optimize.ps1','utils\strategy_builder.ps1','utils\probe_one.ps1','utils\fake_selector.ps1')) {
        $srcTxt = [IO.File]::ReadAllText((Join-Path $root $relScript), [Text.Encoding]::UTF8)
        Assert-Reg ($srcTxt -notmatch 'Start-Process\s+[^\r\n]*\$[Ww]inwsExe') "MotW $relScript does not launch winws2.exe via ShellExecute Start-Process"
        Assert-Reg ($srcTxt -match 'Start-Z2WinwsProcess\b') "MotW $relScript uses Start-Z2WinwsProcess"
    }
    $commonSrc = [IO.File]::ReadAllText((Join-Path $root 'utils\common.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($commonSrc -match 'function Start-Z2WinwsProcess' -and $commonSrc -match '\$psi\.UseShellExecute\s*=\s*\$false' -and $commonSrc -match '\$psi\.CreateNoWindow\s*=\s*\$true') 'MotW Start-Z2WinwsProcess uses CreateProcess directly (UseShellExecute=$false)'

    # Verify Unblock-Z2ProjectFiles removes Zone.Identifier even in paths containing [brackets]
    $motwRoot = Join-Path $testDir 'motw[1]'
    [void][IO.Directory]::CreateDirectory((Join-Path $motwRoot 'bin'))
    [void][IO.Directory]::CreateDirectory((Join-Path $motwRoot 'utils'))
    [void][IO.Directory]::CreateDirectory((Join-Path $motwRoot 'strategies'))
    $motwExe  = Join-Path $motwRoot 'bin\winws2.exe'
    $motwBat  = Join-Path $motwRoot 'strategies\sample.bat'
    [IO.File]::WriteAllText($motwExe, 'stub', $utf8NoBom)
    [IO.File]::WriteAllText($motwBat, '@echo off', $utf8NoBom)
    Set-Content -LiteralPath $motwExe -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"
    Set-Content -LiteralPath $motwBat -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"
    Assert-Reg ($null -ne (Get-Item -LiteralPath $motwExe -Stream Zone.Identifier -ErrorAction SilentlyContinue)) 'MotW test setup attached Zone.Identifier'
    Unblock-Z2ProjectFiles -Root $motwRoot
    Assert-Reg ($null -eq (Get-Item -LiteralPath $motwExe -Stream Zone.Identifier -ErrorAction SilentlyContinue)) 'MotW Unblock-Z2ProjectFiles removes Zone.Identifier from bin\winws2.exe'
    Assert-Reg ($null -eq (Get-Item -LiteralPath $motwBat -Stream Zone.Identifier -ErrorAction SilentlyContinue)) 'MotW Unblock-Z2ProjectFiles removes Zone.Identifier from strategies\*.bat in bracket path'

    # --- #10: Third-party DoH preserved even when browser_policy.backup.json already exists ---
    $bhPath = Join-Path $root 'utils\browser_helper.ps1'
    . $bhPath -Root $testDir
    $brRoot = Join-Path $testDir 'br'
    [void][IO.Directory]::CreateDirectory((Join-Path $brRoot 'utils'))
    $bakJson = '{"Version":1,"SavedAt":"2026-12-18T00:00:00Z","Browsers":{"chrome":{"QuicAllowed":{"Exists":false,"Value":null,"Kind":""},"DnsOverHttpsMode":{"Exists":false,"Value":null,"Kind":""},"DnsOverHttpsTemplates":{"Exists":false,"Value":null,"Kind":""}}}}'
    [IO.File]::WriteAllText((Join-Path $brRoot 'utils\browser_policy.backup.json'), $bakJson, $utf8NoBom)

    $script:Z2BrowserCatalog = @(
        @{ Id = 'chrome'; Kind = 'chromium'; Name = 'Google Chrome'; Reg = 'MOCK:\Chrome'; Exe = @() }
    )
    $script:mockDohTpl = 'https://dns.nextdns.io/custom123'
    $script:mockRestoreCalls = New-Object System.Collections.Generic.List[string]
    function Test-Z2IsAdmin { return $true }
    function Test-Path {
        param([string]$LiteralPath, [string]$Path)
        $targetP = if ($LiteralPath) { $LiteralPath } else { $Path }
        if ($targetP -eq 'MOCK:\Chrome') { return $true }
        return (Microsoft.PowerShell.Management\Test-Path -LiteralPath $targetP)
    }
    function Get-ItemProperty {
        param([string]$Path, [string]$Name, $ErrorAction)
        if ($Path -eq 'MOCK:\Chrome') {
            return [PSCustomObject]@{ DnsOverHttpsMode = 'secure'; DnsOverHttpsTemplates = $script:mockDohTpl }
        }
        return $null
    }
    function Restore-Z2RegValue([string]$RegPath, [string]$Name, $Snap) {
        $script:mockRestoreCalls.Add("$RegPath::$Name")
        return $true
    }
    function Update-Z2BrowserMarker([string]$RootPath) {}

    # Third-party DoH added AFTER QUIC backup must NOT be cleared or overwritten
    [void](Disable-BrowserFix $true @('chrome') $brRoot $false $true)
    Assert-Reg ($script:mockRestoreCalls.Count -eq 0) '#10 third-party DoH preserved even with existing QUIC backup'

    # Legacy Kotek DoH template IS still cleaned up when ClearDoh=$true
    $script:mockDohTpl = 'https://dns.google/dns-query{?dns} https://cloudflare-dns.com/dns-query'
    [void](Disable-BrowserFix $true @('chrome') $brRoot $false $true)
    Assert-Reg ($script:mockRestoreCalls.Contains('MOCK:\Chrome::DnsOverHttpsTemplates')) '#10 legacy Kotek DoH template is still cleaned up'

    # --- Additional regressions for 3d358eb audit fixes ---
    # Set-Z2FileGroup creates missing parent directories automatically
    $nestedDir = Join-Path $testDir 'nested\sub\leaf.txt'
    Set-Z2FileGroup ([ordered]@{ $nestedDir = [Text.Encoding]::UTF8.GetBytes('hello') })
    Assert-Reg ([IO.File]::Exists($nestedDir) -and [IO.File]::ReadAllText($nestedDir) -eq 'hello') 'Set-Z2FileGroup creates missing parent dirs'

    # Test-Z2OwnedTask supports drive root D:\ and quoted Execute path
    $psExeFull = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $mockTrayTask = [pscustomobject]@{
        TaskPath = '\'
        TaskName = 'Zapret2KotekTray'
        Actions  = @([pscustomobject]@{
            Execute   = "`"$psExeFull`""
            Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "D:\utils\gui_app.ps1" -Root "D:\\" -StartInTray'
        })
    }
    Assert-Reg (Test-Z2OwnedTask $mockTrayTask 'D:\' 'Zapret2KotekTray') 'Test-Z2OwnedTask handles D:\ root and quoted Execute'
    Assert-Reg (Test-Z2OwnedTask $mockTrayTask 'D:' 'Zapret2KotekTray') 'Test-Z2OwnedTask handles D: root'
    Assert-Reg (-not (Test-Z2OwnedTask $mockTrayTask 'C:\Other' 'Zapret2KotekTray')) 'Test-Z2OwnedTask rejects foreign root'

    # Disable-BrowserFix returns [int] 0 on corrupted backup (not @())
    $corruptBrRoot = Join-Path $testDir 'br_corrupt'
    [void][IO.Directory]::CreateDirectory((Join-Path $corruptBrRoot 'utils'))
    [IO.File]::WriteAllText((Join-Path $corruptBrRoot 'utils\browser_policy.backup.json'), '{broken', $utf8NoBom)
    $corruptRet = Disable-BrowserFix $true @('chrome') $corruptBrRoot $true $false
    Assert-Reg (($corruptRet -is [int]) -and ($corruptRet -eq 0)) 'Disable-BrowserFix returns int 0 on corrupted backup'

    # gui_lists_dialog.ps1 uses CRLF join instead of Out-String
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $listsDlgSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\gui_lists_dialog.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg (-not $listsDlgSrc.Contains('Out-String -Width 65535')) 'gui_lists_dialog does not use Out-String'

    # gui_diag_dialog.ps1 allows INFO checks, includes ver/os, and uses Show-Z2MessageDialog
    $diagDlgSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\gui_diag_dialog.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($diagDlgSrc.Contains("'OK','WARN','FAIL','INFO'")) 'gui_diag_dialog allows INFO status'
    Assert-Reg ($diagDlgSrc.Contains('ver = $verStr') -and $diagDlgSrc.Contains('Show-Z2MessageDialog')) 'gui_diag_dialog includes ver/os and uses themed dialog'

    # pause_resume.ps1 guards $tgSvc null check before WaitForStatus
    $pauseSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\pause_resume.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($pauseSrc.Contains('$shouldStartTg -and $null -ne $tgSvc) { $tgSvc.WaitForStatus')) 'pause_resume guards tgSvc WaitForStatus'

    # uninstall.ps1 cleans pause_tgws.flag, uses $hasLegacyBlock, and guards Uninstall key removal
    $uninstSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\uninstall.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($uninstSrc.Contains("'utils\pause_tgws.flag'") -and $uninstSrc.Contains('$hasLegacyBlock') -and $uninstSrc.Contains('if (Test-Path -LiteralPath $uninstallKey)')) 'uninstall guards legacy hosts, pause flag, and registry key'

    # --- v1.3.6 Telegram WS Proxy stability regressions ---
    $tgSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\TgWsProxyService.cs'), [Text.Encoding]::UTF8)
    Assert-Reg ($tgSrc.Contains('_cfStallCooldownUntilMs') -and $tgSrc.Contains('MarkCfStalled(spec, CfStallCooldownMs)') -and $tgSrc.Contains('IsCfStalled(spec.BaseDomain, spec.Secure, nowMs)')) 'v1.3.6 TgWsProxy separates domain stall cooldown from per-target handshake cooldown'
    Assert-Reg ($tgSrc.Contains('PickUncooledAnycastIp(altDom, altSecure, altStart, MonotonicMs(), cached.TargetHost)') -and $tgSrc.Contains('PickUncooledAnycastIp(d, true, ipBase + i, nowRaceMs, null)')) 'v1.3.6 TgWsProxy rotates across all CleanCfAnycastIps and skips cooled IPs'
    Assert-Reg ($tgSrc.Contains('bool earlyDrop = !verified && (dnErr || (first == downTask && sentAny));') -and $tgSrc.Contains('bool midReqRst = dnErr && awaitingNow != 0;') -and $tgSrc.Contains('if (!ws.FromPool && ws.CfSpec != null && _running && !ct.IsCancellationRequested)')) 'v1.3.6 TgWsProxy rotates route immediately on early RST/drop, relayInit failure, and mid-request RST'
    Assert-Reg ($tgSrc.Contains('ReadUpgradeResponseAsync') -and $tgSrc.Contains('ReadFrameBytesAsync') -and -not $tgSrc.Contains('ReadLineAsciiAsync')) 'v1.3.6 TgWsProxy uses buffered stream-safe HTTP upgrade reader'

    $commonSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\common.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($commonSrc.Contains('Z2ShellFolderIconV2') -and $commonSrc.Contains('FindAlphaBounds') -and -not $commonSrc.Contains('.GetPixel(')) 'v1.3.6 Build-Z2PerchFolderIcon uses LockBits without GetPixel loops'

    $guiSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\gui_app.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($guiSrc.Contains('function Refresh-DashboardCore([switch]$Full)') -and $guiSrc.Contains('function Refresh-DashboardFast { Refresh-DashboardCore }') -and $guiSrc.Contains('function Refresh-Dashboard { Refresh-DashboardCore -Full }')) 'v1.3.6 gui_app unifies Refresh-DashboardFast and Refresh-Dashboard'

    $bscSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\build_service_conf.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($bscSrc.Contains('Z2_SKIP_SYNC_LISTS')) 'v1.3.6 build_service_conf supports Z2_SKIP_SYNC_LISTS for benchmark runs'

    $agHelpSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'modules\antigravity\antigravity_helper.ps1'), [Text.Encoding]::UTF8)
    $agSignSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'modules\antigravity\antigravity_signin.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($agHelpSrc.Contains('$maxSigBytes = 512 * 1024') -and $agHelpSrc.Contains('ResponseUri.Scheme -ine ''https''')) 'v1.3.6 Helper bounds remote signatures.json to 512 KB over HTTPS'
    Assert-Reg ($agSignSrc.Contains('if not isinstance(data, dict):') -and $agSignSrc.Contains('flow.request.path.split("?", 1)[0]') -and $agSignSrc.Contains('RedirectStandardError = $true')) 'v1.3.6 Helper tier-fix addon validates dict/query path and captures mitmdump stderr'

    $applySrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\apply_strategy.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($applySrc.Contains('failureflag zapret 0') -and $applySrc.Contains('$preStartSvc = Get-Service -Name ''zapret''')) 'v1.3.6 apply_strategy disarms SCM auto-restart before stopping zapret (prevents sc start 1056)'
    foreach ($scRel in @('utils\apply_strategy.ps1','utils\pause_resume.ps1','utils\tgws_helper.ps1','utils\gui_app.ps1')) {
        $scTxt = [IO.File]::ReadAllText((Join-Path $repoRoot $scRel), [Text.Encoding]::UTF8)
        Assert-Reg ((-not $scTxt.Contains('actions= ""')) -and $scTxt.Contains('actions= ''""''')) "v1.3.6 $scRel passes literal empty quotes to sc.exe failure actions="
    }
    $tgHelperSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\tgws_helper.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($tgHelperSrc.Contains('$failureDisarmed') -and $tgHelperSrc.Contains('$failureRestored') -and $tgHelperSrc.Contains('if ($failureDisarmed -and -not $failureRestored)')) 'v1.3.6 tgws_helper restores SCM failure policy on early exit'
    $rnTxt = [IO.File]::ReadAllText((Join-Path $repoRoot 'dev\RELEASE_NOTES.md'), [Text.Encoding]::UTF8)
    Assert-Reg ((-not $rnTxt.Contains('](docs/ERROR_CODES.md)')) -and $rnTxt.Contains('https://github.com/vanch150/zapret2-kotek/blob/main/docs/ERROR_CODES.md') -and (-not $rnTxt.Contains('повышена до 12 символов'))) 'v1.3.6 RELEASE_NOTES uses absolute ERROR_CODES URL and omits unreleased Helper change'

    # --- v1.3.6 Schedule migration (\Users\ + localized SYSTEM) and structured error codes ---
    Assert-Reg (Test-Z2IsSystemPrincipal 'SYSTEM') 'Test-Z2IsSystemPrincipal accepts SYSTEM'
    Assert-Reg (Test-Z2IsSystemPrincipal 'S-1-5-18') 'Test-Z2IsSystemPrincipal accepts S-1-5-18'
    Assert-Reg (Test-Z2IsSystemPrincipal 'NT AUTHORITY\SYSTEM') 'Test-Z2IsSystemPrincipal accepts NT AUTHORITY\SYSTEM'
    $localSysName = (New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')).Translate([System.Security.Principal.NTAccount]).Value
    $localSysShort = ($localSysName -split '\\')[-1]
    Assert-Reg (Test-Z2IsSystemPrincipal $localSysShort) "Test-Z2IsSystemPrincipal accepts localized SYSTEM ($localSysShort)"
    Assert-Reg (-not (Test-Z2IsSystemPrincipal 'Users')) 'Test-Z2IsSystemPrincipal rejects non-SYSTEM principal'

    $errCat = Get-Z2ErrorCatalog
    Assert-Reg ($errCat.Count -ge 20 -and $errCat.Contains('E407') -and $errCat.Contains('E202')) 'Get-Z2ErrorCatalog exposes structured E1xx-E5xx codes'
    Assert-Reg ((Format-Z2Error 'E407' 'test detail') -like '`[E407`]*test detail') 'Format-Z2Error formats code with detail'
    $errTestRoot = Join-Path $testDir 'err_log_root'
    Write-Z2ErrorLog $errTestRoot 'E407' 'secret=0123456789abcdef0123456789abcdef'
    $errLogPath = Join-Path $errTestRoot 'bin\logs\kotek_errors.log'
    Assert-Reg ((Test-Path -LiteralPath $errLogPath -PathType Leaf) -and ([IO.File]::ReadAllText($errLogPath) -match '\[E407\]') -and ([IO.File]::ReadAllText($errLogPath) -notmatch '0123456789abcdef0123456789abcdef')) 'Write-Z2ErrorLog writes sanitized coded error to bin\logs\kotek_errors.log'

    $auSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\autoupdate_task.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($auSrc.Contains('$isUserProfileRoot = ($RootTrim -match ''(?i)\\(Users|Downloads|Desktop)(\\|$)'')') -and $auSrc.Contains('Test-Z2IsSystemPrincipal') -and -not $auSrc.Contains('нужна отдельная защищённая папка вне профиля пользователя')) 'autoupdate_task allows user profile folders without /inheritance:r and supports localized SYSTEM principal'
    Assert-Reg (Test-Path -LiteralPath (Join-Path $repoRoot 'docs\ERROR_CODES.md') -PathType Leaf) 'docs\ERROR_CODES.md error reference exists'

    # --- 24.12.2026 audit, stage 1 ---
    function Get-RegNode([string]$Rel, [scriptblock]$Match) {
        $ast = [Management.Automation.Language.Parser]::ParseInput([IO.File]::ReadAllText((Join-Path $repoRoot $Rel), [Text.Encoding]::UTF8), [ref]$null, [ref]$null)
        return $ast.FindAll($Match, $true)
    }
    # Idle task must survive the user's return. The cmdlet only builds a local object, nothing is registered.
    & {
        $idle = @(Get-RegNode 'utils\autoupdate_task.ps1' { param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$idleSet' })
        $set = & ([scriptblock]::Create($idle[0].Right.Extent.Text))
        Assert-Reg ($set.RunOnlyIfIdle -and -not $set.IdleSettings.StopOnIdleEnd) 'S1 idle update is not stopped when the user returns'
    }
    & {
        $script:regSaved = 0
        $script:regTask = $null
        function Get-ScheduledTask { [CmdletBinding()] param($TaskPath, $TaskName) if ($null -eq $script:regTask) { throw 'no task' }; $script:regTask }
        function Set-ScheduledTask { [CmdletBinding()] param($InputObject) $script:regSaved++ }
        function New-RegTask([string]$Folder, [bool]$Stop) {
            [pscustomobject]@{ TaskPath = '\'; TaskName = 'Zapret2KotekAutoUpdate'
                Actions = @([pscustomobject]@{ Execute = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
                    Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Folder\utils\self_update.ps1`" -Silent" })
                Settings = [pscustomobject]@{ IdleSettings = [pscustomobject]@{ StopOnIdleEnd = $Stop } } }
        }
        Assert-Reg (-not (Repair-Z2AutoUpdateIdleStop 'D:\Kotek one') -and $script:regSaved -eq 0) 'S1 idle repair ignores a missing task'
        $script:regTask = New-RegTask 'D:\Other' $true
        Assert-Reg (-not (Repair-Z2AutoUpdateIdleStop 'D:\Kotek one') -and $script:regSaved -eq 0) 'S1 idle repair ignores a task of another folder'
        $script:regTask = New-RegTask 'D:\Kotek one' $true
        Assert-Reg ((Repair-Z2AutoUpdateIdleStop 'D:\Kotek one') -and $script:regSaved -eq 1 -and -not $script:regTask.Settings.IdleSettings.StopOnIdleEnd) 'S1 idle repair fixes an old task'
        Assert-Reg (-not (Repair-Z2AutoUpdateIdleStop 'D:\Kotek one') -and $script:regSaved -eq 1) 'S1 idle repair runs once'
    }
    # Path redaction outside of the user profile
    foreach ($redFn in 'Protect-Z2SensitiveText', 'Format-Z2SanitizedLogText', 'Remove-Z2SensitiveText') {
        $redOut = & $redFn 'at D:\Иван Петров\zapret\utils\a.ps1: line 7'
        Assert-Reg ($redOut -eq 'at <PATH>\a.ps1: line 7') "S1 $redFn hides a folder on another drive ($redOut)"
        $redOut = & $redFn 'C:\Users\Zz Чужой Человек\Desktop\k\b.log'
        Assert-Reg ($redOut -eq '<USER_DIR>\Desktop\k\b.log') "S1 $redFn hides a foreign profile with spaces ($redOut)"
    }
    Assert-Reg ((Protect-Z2SensitiveText "$repoRoot\utils\x y.ps1") -eq '<ROOT>\utils\x y.ps1') 'S1 install folder keeps the relative path'
    Assert-Reg ((Protect-Z2SensitiveText ($repoRoot.Replace('\', '\\') + '\\bin\\a.exe')) -eq '<ROOT>\\bin\\a.exe') 'S1 install folder with escaped slashes'
    Assert-Reg ((Protect-Z2SensitiveText ('--hostlist=/cygdrive/' + $repoRoot.Substring(0, 1).ToLowerInvariant() + $repoRoot.Substring(2).Replace('\', '/') + '/lists/a.txt')) -eq '--hostlist=<ROOT>/lists/a.txt') 'S1 install folder in cygwin form'
    foreach ($redKeep in 'https://example.com/a/b.txt', 'C:\Windows\System32\drivers\etc\hosts', 'C:\Program Files (x86)\App\a.exe', '12:30:01 [E407] tcp/443 ok 5/17', 'HKLM:\SOFTWARE\Zapret2') {
        Assert-Reg ((Protect-Z2SensitiveText $redKeep) -eq $redKeep) "S1 redaction keeps '$redKeep'"
    }
    # CIDR guard
    & {
        $fnCidr = @(Get-RegNode 'utils\update_lists.ps1' { param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-Z2ValidCidr' })
        . ([scriptblock]::Create($fnCidr[0].Extent.Text))
        foreach ($badNet in '0.0.0.0/0', '::/0', '128.0.0.0/1', '2000::/3') { Assert-Reg (-not (Test-Z2ValidCidr $badNet)) "S1 CIDR rejects $badNet" }
        foreach ($goodNet in '3.0.0.0/8', '1.2.3.4', '1.2.3.4/32', '2606:4700::/32') { Assert-Reg (Test-Z2ValidCidr $goodNet) "S1 CIDR accepts $goodNet" }
    }
    # hosts keeps the bytes of comments in a legacy code page, and Replace really works
    & {
        $fnAtomic = @(Get-RegNode 'utils\update_lists.ps1' { param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Write-Z2FileAtomic' })
        . ([scriptblock]::Create($fnAtomic[0].Extent.Text))
        function Move-Item { throw 'File.Replace failed, fallback used' }
        $hostsT = Join-Path $testDir 'hosts'
        foreach ($cpName in 1251, 866, 65001) {
            $orig = [Text.Encoding]::GetEncoding($cpName).GetBytes("# мой комментарий Ёё№`r`n127.0.0.1 localhost`r`n")
            [IO.File]::WriteAllBytes($hostsT, $orig)
            $h = Read-Z2HostsText $hostsT
            Write-Z2FileAtomic $hostsT ($h.Text + "1.2.3.4 t.me`r`n") $h.Encoding
            $now = [IO.File]::ReadAllBytes($hostsT)
            Assert-Reg ([BitConverter]::ToString($now, 0, $orig.Length) -eq [BitConverter]::ToString($orig) -and $now.Length -eq $orig.Length + 14) "S1 hosts bytes survive rewrite (cp$cpName)"
        }
        $lockH = [IO.File]::Open($hostsT, 'Open', 'ReadWrite', 'None')
        $lockErr = $false
        try { [void](Read-Z2HostsText $hostsT) } catch { $lockErr = $true } finally { $lockH.Dispose() }
        Assert-Reg $lockErr 'S1 locked hosts is an error, not an empty file'
        foreach ($hostsUser in 'utils\update_lists.ps1', 'utils\uninstall.ps1') {
            $hostsSrc = [IO.File]::ReadAllText((Join-Path $repoRoot $hostsUser), [Text.Encoding]::UTF8)
            Assert-Reg ($hostsSrc.Contains('Read-Z2HostsText $sysHosts') -and $hostsSrc -match '\$sysHosts, ?\$outLines, \$hostsNow\.Encoding|\$sysHosts \$finalHosts \$hostsEnc') "S1 $hostsUser keeps hosts encoding"
        }
    }
    # Uninstall reaches NRPT cleanup even when browser policies could not be reverted
    & {
        $unSrc = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\uninstall.ps1'), [Text.Encoding]::UTF8)
        $from = $unSrc.IndexOf('& $bpHelper -Action revert'); $to = $unSrc.IndexOf('DnsPolicyConfig')
        $early = @(Get-RegNode 'utils\uninstall.ps1' { param($n) $n -is [Management.Automation.Language.ExitStatementAst] } | Where-Object { $_.Extent.StartOffset -gt $from -and $_.Extent.StartOffset -lt $to })
        Assert-Reg ($from -gt 0 -and $to -gt $from -and $early.Count -eq 0) 'S1 uninstall does not exit before NRPT cleanup'
        $fin = $unSrc.IndexOf('if ($bpRevertFailed) { exit 1 }')
        Assert-Reg ($fin -gt $to -and $fin -lt $unSrc.LastIndexOf('Remove-Item -LiteralPath $uninstallKey')) 'S1 uninstall still reports the failed revert'
    }
    $guiS1 = [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\gui_app.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($guiS1.Contains('Get-KotekRunResult $taskKind $allLogLines') -and $guiS1.Contains('Лидер проверки · $short ($rating)') -and -not $guiS1.Contains('$bestRatioB')) 'benchmark leader uses the current run instead of ranking stale results'
    Assert-Reg (-not [IO.File]::ReadAllText((Join-Path $repoRoot 'utils\gui_layout.xaml'), [Text.Encoding]::UTF8).Contains('прокси и драйвер WinDivert')) 'S1 uninstall text does not promise driver removal'
    $vaPath = Join-Path $repoRoot 'dev\verify_audit.ps1'
    if (Test-Path -LiteralPath $vaPath) {
        Assert-Reg ([IO.File]::ReadAllText($vaPath, [Text.Encoding]::UTF8) -match '\. \$aiHelper -Root \$Root\s+\$Root = \$auditRoot') 'S1 verify_audit keeps its root for the git secret check'
    }

    Write-Output "Audit regressions OK ($script:checks checks)"
} catch {
    [Console]::Error.WriteLine($_.ToString())
    exit 1
} finally {
    $target = [IO.Path]::GetFullPath($testDir)
    if ([IO.Path]::GetDirectoryName($target) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and [IO.Path]::GetFileName($target) -match '^kotek-reg-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
    }
}
