#Requires -Version 5.1
# Offline update tests. No real network, services, registry, driver or user data.
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'utils\update_files.ps1')
# Load only version helpers for setup and the update transaction.
$common = [scriptblock]::Create([IO.File]::ReadAllText((Join-Path (Split-Path -Parent $PSScriptRoot) 'utils\common.ps1'))).Ast
$helpers = $common.FindAll({
    param($n)
    $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Get-Z2Version','Get-Z2BuildLabel','Get-Z2StableUpdate','Compare-KotekVersion'
}, $false)
if ($helpers.Count -ne 4) { throw 'Incomplete build label helpers' }
foreach ($helper in $helpers) { . ([scriptblock]::Create($helper.Extent.Text)) }
$base = [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\')
$testDir = Join-Path $base ('kotek-tests-' + [guid]::NewGuid().ToString('N'))
$utf = [Text.UTF8Encoding]::new($false)
$passed = 0
function Set-FixtureText([string]$Dir, [string]$Rel, [string]$Text) {
    $path = Join-Path $Dir $Rel
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path, $Text, $utf)
}
function Assert-Update([bool]$Condition, [string]$Label) {
    if (-not $Condition) { throw "Update test failed — $case / $Label" }
}
try {
    # Exercise the actual early update check without entering setup or downloading anything.
    $autoSource = [IO.File]::ReadAllText((Join-Path (Split-Path -Parent $PSScriptRoot) 'utils\auto_setup.ps1'))
    $start = $autoSource.IndexOf('# Quick silent GitHub')
    $end = $autoSource.IndexOf('$ListsDir = ', $start)
    $preflight = $autoSource.Substring($start, $end-$start).Replace('Invoke-RestMethod ', 'Invoke-MockSetupRelease ')
    if ($preflight -match 'Invoke-(RestMethod|WebRequest)|curl\.exe') { throw 'Unmocked release check' }
    $preflight = [scriptblock]::Create($preflight)
    $autoFixture = Join-Path $testDir 'auto'
    Set-FixtureText $autoFixture 'utils\version.txt' '1.3.8'
    Set-FixtureText $autoFixture 'utils\preview.txt' '1.3.8-preview.2'
    Set-FixtureText $autoFixture 'utils\repo.conf' 'repo=example/offline'
    Set-FixtureText $autoFixture 'utils\self_update.ps1' 'param($Root,$Repo) $check.Calls++; exit 1'
    function Invoke-MockSetupRelease { $check.Requests++; return $fakeRelease }
    foreach ($case in 'same','older','draft','preview','newer') {
        $check = @{Calls=0; Requests=0}
        $tag = switch ($case) { 'older' {'v1.3.7'} 'newer' {'v1.3.9'} default {'v1.3.8'} }
        $fakeRelease = @{tag_name=$tag; draft=($case -eq 'draft'); prerelease=($case -eq 'preview')}
        & { $Root = $autoFixture; $StrategyOnly = $SkipUpdateCheck = $switchOwner = $false; & $preflight }
        Assert-Update ($check.Requests -eq 1 -and $check.Calls -eq [int]($case -in 'same','newer')) 'automatic setup uses the installed channel'
        $passed++
    }
    $case = 'service paths'
    $sample = Join-Path $testDir 'Kotek Test'
    Assert-Update (Test-Z2UpdateServicePath $sample 'zapret' ('"' + $sample + '\bin\winws2.exe" @cfg')) 'quoted'
    Assert-Update (Test-Z2UpdateServicePath $sample 'zapret-tgws' ('"' + $sample + '\bin\tg-ws-proxy.exe" --service')) 'proxy'
    Assert-Update (-not (Test-Z2UpdateServicePath $sample 'zapret' ('"' + $sample + ' 2\bin\winws2.exe" @cfg'))) 'different root'
    Assert-Update (-not (Test-Z2UpdateServicePath $sample 'zapret' ($sample + '\bin\winws2.exe.bak'))) 'suffix'
    Write-Host "[OK] $case"
    $passed++
    foreach ($case in @('success','ipset-any','ipset-none','incomplete','missing-recovery','missing-owner-check','foreign-file','mismatch',
        'busy','stale','backup','stop','copy','start','rollback','rollback-stop','rollback-lock',
        'preview-stable','preview-placeholder','preview-newer','preview-archive','preview-whitespace',
        'preview-incomplete','preview-stale','preview-changed','preview-locked','preview-failed','preview-interrupted')) {
        $scenario = Join-Path $testDir $case
        $install = Join-Path $scenario "Kotek test's"
        $release = Join-Path $scenario 'release'
        $rb = Join-Path $install ('.rollback-' + [guid]::NewGuid().ToString('N'))
        $mark = Join-Path $install '.update_in_progress'
        $version = Join-Path $install 'utils\version.txt'
        $binary = Join-Path $install 'bin\winws2.exe'
        $personal = Join-Path $install 'utils\tgws_proxy.conf'
        $cfg = Join-Path $install 'bin\service.conf'
        $added = Join-Path $install 'utils\new.txt'
        $stalePreset = Join-Path $install 'strategies\rotated.bat'
        $journal = New-Object System.Collections.Generic.List[string]
        foreach ($rel in @('!_START_KOTEK.bat','UNINSTALL.bat','utils\service.bat','utils\common.ps1',
            'utils\self_update.ps1','utils\update_files.ps1','utils\recover_update.ps1','utils\strategy_service.ps1','utils\build_service_conf.ps1','utils\launch_gui.vbs',
            'utils\gui_app.ps1','utils\gui_layout.xaml','utils\tgws_helper.ps1','utils\TgWsProxyService.cs',
            'bin\winws2.exe','bin\cygwin1.dll','bin\WinDivert.dll','bin\WinDivert64.sys','lua\zapret-lib.lua',
            'lua\zapret-antidpi.lua','lua\zapret-auto.lua','lua\zapret-obfs.lua','lists\list-general.txt',
            'lists\list-google.txt','lists\ipset-all.txt','strategies\default.bat','configs_archive\rotated.bat',
            'utils\new.txt','lists\list-general-user.txt','utils\tgws_proxy.conf','utils\vpn_ifidx.enabled')) {
            Set-FixtureText $release $rel 'new'
        }
        Set-FixtureText $release 'utils\version.txt' '1.3.2'
        Set-FixtureText $release 'utils\targets.txt' 'YT|CORE|https://new.invalid'
        $fromPreview = $case -like 'preview-*'
        $fromVersion = if ($fromPreview -and $case -ne 'preview-newer') { '1.3.2' } else { '1.3.1' }
        Set-FixtureText $install 'utils\version.txt' $fromVersion
        $previewPath = Join-Path $install 'utils\preview.txt'
        if ($fromPreview) {
            $fromBuild = "$fromVersion-preview.2"
            Set-FixtureText $install 'utils\preview.txt' ($fromBuild + [Environment]::NewLine)
            switch ($case) {
                'preview-placeholder' { Set-FixtureText $release 'utils\preview.txt' '' }
                'preview-archive'     { Set-FixtureText $release 'utils\preview.txt' '1.3.2-preview.3' }
                'preview-whitespace'  { Set-FixtureText $release 'utils\preview.txt' ' ' }
                'preview-stale'       { [IO.File]::Delete($previewPath) }
                'preview-changed'     { Set-FixtureText $install 'utils\preview.txt' '1.3.2-preview.3' }
            }
            $beforeBuild = Get-Z2BuildLabel $install
        }
        Set-FixtureText $install 'utils\targets.txt' 'YT|CORE|https://mine.invalid'
        Set-FixtureText $install 'bin\winws2.exe' 'old'
        Set-FixtureText $install 'bin\service.conf' 'before'
        Set-FixtureText $install 'utils\tgws_proxy.conf' 'private'
        Set-FixtureText $install 'lists\list-general-user.txt' 'mine'
        Set-FixtureText $install 'strategies\mine.bat' 'custom'
        Set-FixtureText $install 'strategies\rotated.bat' 'old preset'
        $ipsetPath = Join-Path $install 'lists\ipset-all.txt'
        $ipsetBefore = if ($case -eq 'ipset-any') { '' } elseif ($case -in @('ipset-none','start')) { "203.0.113.113/32`r`n" } else { 'old list' }
        Set-FixtureText $install 'lists\ipset-all.txt' $ipsetBefore
        Set-FixtureText $install 'lists\ipset-all.txt.backup' 'old full list'
        $hold = $null
        $blockedFile = @{ Stream = $null }
        if ($case -in @('incomplete','preview-incomplete')) { [IO.File]::Delete((Join-Path $release 'lua\zapret-lib.lua')) }
        if ($case -eq 'missing-recovery') { [IO.File]::Delete((Join-Path $release 'utils\recover_update.ps1')) }
        if ($case -eq 'missing-owner-check') { [IO.File]::Delete((Join-Path $release 'utils\strategy_service.ps1')) }
        if ($case -eq 'foreign-file') { Set-FixtureText $release 'stray.txt' 'unexpected' }
        if ($case -eq 'mismatch') { Set-FixtureText $release 'utils\version.txt' '1.0.0' }
        if ($case -eq 'busy') { Set-FixtureText $install '.update_in_progress' 'previous' }
        if ($case -eq 'stale') { Set-FixtureText $install 'utils\version.txt' '1.3.3' }
        if ($case -eq 'backup') { $hold = [IO.File]::Open($personal, 'Open', 'ReadWrite', 'None') }
        if ($case -eq 'preview-locked') { $hold = [IO.File]::Open($previewPath, 'Open', 'ReadWrite', 'None') }
        $failure = ''
        $params = @{
            Root = $install
            Source = $release
            RollbackDir = $rb
            CurrentVersion = $fromVersion
            LatestTag = '1.3.2'
            StopServices = {
                $journal.Add('stop')
                if ($case -eq 'stop' -or ($case -in @('rollback-stop','preview-interrupted') -and $journal.Count -gt 1)) { throw 'stop failed' }
                if ($case -eq 'copy' -and $journal.Count -eq 1) {
                    [IO.File]::Delete((Join-Path $release 'utils\new.txt'))
                }
            }
            Activate = {
                $journal.Add('activate')
                Assert-Update ([IO.File]::ReadAllText($version) -eq $fromVersion) 'premature version write'
                Assert-Update (-not [IO.File]::Exists($previewPath)) 'preview not removed before activation'
                [IO.File]::WriteAllText($cfg, 'after')
                if ($case -eq 'rollback-lock') { $blockedFile.Stream = [IO.File]::Open($added, 'Open', 'ReadWrite', 'None') }
                if ($case -in @('start','rollback','rollback-stop','rollback-lock','preview-failed','preview-interrupted')) { throw 'service failed' }
            }
            RestartOld = {
                $journal.Add('restore')
                if ($case -eq 'rollback') { throw 'restart failure' }
            }
        }
        if ($fromPreview) { $params.CurrentBuild = $fromBuild }
        try { Invoke-Z2UpdateTransaction @params }
        catch {
            $failure = $_.Exception.Message
            if ($case -in @('incomplete','missing-recovery','missing-owner-check','foreign-file','mismatch','preview-archive','preview-whitespace','preview-incomplete')) {
                Assert-Update ($_.Exception -is [IO.InvalidDataException]) 'archive error type for E501'
            }
        } finally {
            if ($hold) { $hold.Dispose() }
            if ($blockedFile.Stream) { $blockedFile.Stream.Dispose() }
        }
        if ($case -in @('rollback-stop','rollback-lock','preview-interrupted')) {
            Assert-Update ($failure.Contains($rb) -and [IO.File]::Exists($mark)) 'retain recovery data'
            Assert-Update (($journal -join ',') -eq 'stop,activate,stop') 'never start a mixed installation'
            Assert-Update ([IO.File]::Exists($added)) 'unrestored file remains'
            if ($case -eq 'rollback-stop') {
                Assert-Update ([IO.File]::ReadAllText($binary) -eq 'new' -and [IO.File]::ReadAllText($cfg) -eq 'after') 'no writes while still running'
            }
            if ($case -eq 'preview-interrupted') {
                Assert-Update ([IO.File]::ReadAllText($mark).StartsWith("v$fromBuild -> v1.3.2")) 'journal identifies the preview'
                Assert-Update (-not [IO.File]::Exists($previewPath)) 'deferred recovery starts with no marker'
            }
            $recovered = @(Restore-Z2InterruptedUpdate $install 6>&1) -join ' '
            if ($case -eq 'preview-interrupted') { Assert-Update ($recovered.Contains("v$fromBuild")) 'recovered preview label' }
        }
        Assert-Update ([IO.File]::ReadAllText($personal) -eq 'private') 'Telegram'
        Assert-Update ([IO.File]::ReadAllText((Join-Path $install 'lists\list-general-user.txt')) -eq 'mine') 'personal list'
        Assert-Update ([IO.File]::ReadAllText((Join-Path $install 'strategies\mine.bat')) -eq 'custom') 'custom strategy'
        Assert-Update (-not [IO.File]::Exists((Join-Path $install 'utils\vpn_ifidx.enabled'))) 'disabled option'
        $targets = [IO.File]::ReadAllText((Join-Path $install 'utils\targets.txt'))
        Assert-Update ($targets.Contains('mine.invalid')) 'custom target'
        Assert-Update ([IO.File]::Exists($mark) -eq ($case -in @('busy','rollback'))) "update marker $failure"
        $specialMode = $case -in @('ipset-any','ipset-none')
        $success = $case -in @('success','preview-stable','preview-placeholder','preview-newer')
        $ipsetExpected = if ($success) { 'new' } else { $ipsetBefore }
        Assert-Update ([IO.File]::ReadAllText($ipsetPath) -ceq $ipsetExpected) 'IPSet mode'
        $ipsetBakExpected = if ($specialMode) { 'new' } else { 'old full list' }
        Assert-Update ([IO.File]::ReadAllText("$ipsetPath.backup") -ceq $ipsetBakExpected) 'saved full IPSet list'
        if ($success -or $specialMode) {
            Assert-Update (-not $failure) "unexpected failure $failure"
            Assert-Update (($journal -join ',') -eq 'stop,activate') 'order'
            Assert-Update ([IO.File]::ReadAllText($version) -eq '1.3.2') 'version'
            Assert-Update ((Get-Z2BuildLabel $install) -eq '1.3.2' -and -not [IO.File]::Exists($previewPath)) 'stable installation'
            Assert-Update ([IO.File]::ReadAllText($binary) -eq 'new') 'core'
            Assert-Update ($targets.Contains('new.invalid') -and [IO.File]::Exists($added) -and -not [IO.File]::Exists($stalePreset)) 'new files'
        } else {
            Assert-Update ([bool]$failure) 'expected error'
            $expected = if ($case -eq 'stale') { '1.3.3' } else { $fromVersion }
            if ($fromPreview) {
                Assert-Update ((Get-Z2BuildLabel $install) -eq $beforeBuild) 'preserve the actual build after failure'
                if ($case -in @('preview-stale','preview-changed','preview-locked')) {
                    Assert-Update ($failure.Contains('версия уже изменилась') -and -not [IO.Directory]::Exists($rb)) 'stale label rejected before backup'
                }
                if ($case -in @('preview-failed','preview-interrupted')) {
                    Assert-Update ([IO.File]::ReadAllText($previewPath) -ceq ($fromBuild + [Environment]::NewLine)) 'restore original marker'
                }
                if ($case -eq 'preview-failed') { Assert-Update ($failure.Contains("v$fromBuild")) 'rollback reports the full build' }
            }
            Assert-Update ([IO.File]::ReadAllText($version) -eq $expected) 'old version'
            Assert-Update ([IO.File]::ReadAllText($binary) -eq 'old' -and [IO.File]::ReadAllText($cfg) -eq 'before') 'old files'
            Assert-Update (-not $targets.Contains('new.invalid') -and -not [IO.File]::Exists($added) -and [IO.File]::Exists($stalePreset)) 'restored paths'
            if ($case -eq 'rollback') {
                Assert-Update ($failure.Contains($rb) -and [IO.File]::Exists((Join-Path $rb 'bin\winws2.exe'))) 'backup location'
            }
            if ($case -in @('start','rollback','preview-failed')) {
                Assert-Update (($journal -join ',') -eq 'stop,activate,stop,restore' -and $failure.Contains('service failed')) 'restart'
            } elseif ($case -in @('rollback-stop','rollback-lock','preview-interrupted')) {
                Assert-Update ($failure.Contains('service failed')) 'failed activation reported after deferred recovery'
            } elseif ($case -eq 'stop') {
                Assert-Update (($journal -join ',') -eq 'stop,restore') 'start original services after a failed stop'
            } elseif ($case -eq 'copy') {
                Assert-Update (($journal -join ',') -eq 'stop,stop,restore') 'partial copy'
            } else { Assert-Update ($journal.Count -eq 0) 'service stopped before validation' }
        }
        if ($case -eq 'rollback') {
            # Simulate the remaining mixed files after an interrupted rollback.
            [IO.File]::WriteAllText($binary,'mixed')
            [IO.File]::WriteAllText($added,'mixed')
            $original = [IO.File]::ReadAllBytes((Join-Path $rb 'bin\winws2.exe'))
            [IO.File]::WriteAllText((Join-Path $rb 'bin\winws2.exe'),'damaged')
            $blocked = $false
            try { Restore-Z2InterruptedUpdate $install } catch { $blocked = $true }
            Assert-Update ($blocked -and [IO.File]::Exists($mark) -and [IO.File]::ReadAllText($binary) -eq 'mixed') 'reject damaged backup before writing'
            [IO.File]::WriteAllBytes((Join-Path $rb 'bin\winws2.exe'),$original)
            # Trailing newline on READY marker must still recover cleanly.
            [IO.File]::AppendAllText($mark, "`r`n", [Text.UTF8Encoding]::new($false))
            Restore-Z2InterruptedUpdate $install
            Restore-Z2InterruptedUpdate $install
            Assert-Update (-not [IO.File]::Exists($mark) -and -not [IO.File]::Exists($added) -and [IO.File]::ReadAllText($binary) -eq 'old') 'idempotent recovery'

            # Pre-READY 2-line marker (updater died before any file replacement) must clean up cleanly.
            $preRb = Join-Path $install ('.rollback-' + [guid]::NewGuid().ToString('N'))
            [void][IO.Directory]::CreateDirectory($preRb)
            [IO.File]::WriteAllText($mark, "v1.3.1 -> v1.3.2`r`n$preRb`r`n", [Text.UTF8Encoding]::new($false))
            Restore-Z2InterruptedUpdate $install
            Assert-Update (-not [IO.File]::Exists($mark) -and -not [IO.Directory]::Exists($preRb) -and [IO.File]::ReadAllText($binary) -eq 'old') 'pre-READY cleanup'
        }
        Write-Host "[OK] $case"
        $passed++
    }
    $lifecycleCount = & (Join-Path $PSScriptRoot 'lifecycle.tests.ps1') -TestDir $testDir
    Assert-Update ($lifecycleCount -is [int] -and $lifecycleCount -gt 0) 'lifecycle tests completed'
    $passed += $lifecycleCount
} finally {
    if ((Test-Path -LiteralPath $testDir) -and (Resolve-Path -LiteralPath $testDir).Path -eq $testDir -and
        [IO.Path]::GetDirectoryName($testDir) -eq $base -and [IO.Path]::GetFileName($testDir) -match '^kotek-tests-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $testDir -Recurse -Force
    }
}
Write-Host "Update tests OK: $passed"
