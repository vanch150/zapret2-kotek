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

    # --- #102: pack_for_ai.ps1 excludes dev/build and stubs jpg ---
    $packSrc = [IO.File]::ReadAllText((Join-Path $root 'dev\pack_for_ai.ps1'), [Text.Encoding]::UTF8)
    Assert-Reg ($packSrc.Contains("'dev/build'")) '#102 pack_for_ai excludes dev/build'
    Assert-Reg ($packSrc.Contains("'*.jpg'")) '#102 pack_for_ai stubs jpg'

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

    Write-Host "Audit regressions OK ($script:checks checks)"
} finally {
    $target = [IO.Path]::GetFullPath($testDir)
    if ([IO.Path]::GetDirectoryName($target) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and [IO.Path]::GetFileName($target) -match '^kotek-reg-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
    }
}
