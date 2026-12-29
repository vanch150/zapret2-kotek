#Requires -Version 5.1
# Called by update.tests.ps1. Run the scripts against in-memory services and temporary files.
param([Parameter(Mandatory=$true)][string]$TestDir)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.ServiceProcess
if ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($TestDir)) -ne [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\') -or
    [IO.Path]::GetFileName($TestDir) -notmatch '^kotek-tests-[0-9a-f]{32}$') { throw 'Expected the update test directory.' }
$sourceDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'utils'
$scripts = Join-Path $TestDir 'lifecycle\utils'
[void][IO.Directory]::CreateDirectory($scripts)
$bom = [Text.UTF8Encoding]::new($true)
$passed = 0

# Only load the root and logging functions, not platform integration code.
$library = [scriptblock]::Create([IO.File]::ReadAllText((Join-Path $sourceDir 'common.ps1'))).Ast
$helpers = $library.FindAll({
    param($n)
    $n -is [Management.Automation.Language.FunctionDefinitionAst] -and
        $n.Name -in 'Resolve-Z2Root','Get-Z2ErrorCatalog','Format-Z2Error','Write-Z2ErrorLog','Protect-Z2SensitiveText',
            'Get-Z2Version','Get-Z2BuildLabel','Compare-KotekVersion','Get-Z2StableUpdate'
}, $false)
if ($helpers.Count -ne 9) { throw 'Incomplete logging or release helpers' }
$commonText = @($helpers | ForEach-Object { $_.Extent.Text }) + 'function Test-Z2IsAdmin { return $true }'
[IO.File]::WriteAllLines((Join-Path $scripts 'common.ps1'), [string[]]$commonText, $bom)
[IO.File]::Copy((Join-Path $sourceDir 'update_files.ps1'), (Join-Path $scripts 'update_files.ps1'))
$pausePath = Join-Path $scripts 'pause_resume.ps1'
$pause = [IO.File]::ReadAllText((Join-Path $sourceDir 'pause_resume.ps1'))
$pause = $pause.Replace('"$env:SystemRoot\System32\sc.exe"', "'Invoke-MockSc'")
if ($pause.Contains('sc.exe') -or -not $pause.Contains('Invoke-MockSc')) { throw 'Unmocked service tool in pause script' }
[IO.File]::WriteAllText($pausePath, $pause, $bom)

function New-MockService([string]$Name, [string]$Status) {
    $mock = [pscustomobject]@{ Name=$Name; Status=$Status }
    Add-Member -InputObject $mock ScriptMethod Refresh {}
    Add-Member -InputObject $mock ScriptMethod Dispose {}
    Add-Member -InputObject $mock ScriptMethod WaitForStatus {
        param($Wanted, $Timeout)
        if ($this.Status -ne [string]$Wanted) { throw "Timeout waiting for $Wanted" }
    }
    return $mock
}
function Get-Service([string]$Name) { return $services[$Name] }
function Get-ItemProperty([string]$LiteralPath, [string]$Name) {
    $exe = if ($LiteralPath.EndsWith('\zapret')) { 'winws2.exe' } else { 'tg-ws-proxy.exe' }
    $base = if ($case -eq 'foreign') { $TestDir } else { $install }
    return @{ ImagePath = '"' + (Join-Path $base "bin\$exe") + '" --service' }
}
function Stop-Service([string]$Name, [switch]$Force) {
    $events.Add("stop $Name")
    if ($case -eq 'tg-stop-error' -or ($Name -eq 'zapret' -and $case -like 'main-stop-*')) { throw 'Mock stop failure' }
    $services[$Name].Status = 'Stopped'
}
function Start-Service([string]$Name) {
    $events.Add("start $Name")
    if ($case -in 'main-stop-tg-restart-error','start-error') { throw 'Mock start failure' }
    $services[$Name].Status = 'Running'
}
function Invoke-MockSc {}
function Start-Process { if ($args -notcontains 'Invoke-MockSc') { throw 'Unexpected process launch' } }
function Get-CimInstance {}
function Stop-Process { throw 'Unexpected process stop' }
function Start-Sleep {}

# Initial main and Telegram states, initial marker, expected exit, final marker, ordered calls.
foreach ($row in @(
    @('pause',                      'Running','Running','-',  0,'1','stop zapret-tgws,stop zapret'),
    @('pause-no-proxy',             'Running','Stopped','-',  0,'0','stop zapret'),
    @('main-stop-error',            'Running','Running','-',  1,'-','stop zapret-tgws,stop zapret,start zapret-tgws'),
    @('main-stop-tg-restart-error', 'Running','Running','-',  1,'1','stop zapret-tgws,stop zapret,start zapret-tgws'),
    @('main-stop-no-proxy',         'Running','Stopped','-',  1,'-','stop zapret'),
    @('tg-stop-error',              'Running','Running','-',  1,'-','stop zapret-tgws'),
    @('resume',                     'Stopped','Stopped','1',  0,'-','start zapret,start zapret-tgws'),
    @('resume-proxy-off',           'Stopped','Stopped','0',  0,'-','start zapret'),
    @('resume-proxy-removed',       'Stopped','Absent', '1',  0,'-','start zapret'),
    @('resume-proxy-on',            'Stopped','Running','1',  0,'-','start zapret'),
    @('retry-only-tg',              'Running','Stopped','1',  0,'-','start zapret-tgws'),
    @('start-error',                'Stopped','Stopped','1',  1,'1','start zapret'),
    @('corrupt',                    'Stopped','Stopped','bad',1,'bad',''),
    @('locked',                     'Stopped','Stopped','1',  1,'1',''),
    @('updating',                   'Running','Running','-',  1,'-',''),
    @('transition',                 'Running','StopPending','1',1,'1',''),
    @('foreign',                    'Running','Running','-',  1,'-','')
)) {
    $case,$main,$tg,$before,$exitCode,$after,$calls = $row
    $install = Join-Path $TestDir "lifecycle\$case"
    [void][IO.Directory]::CreateDirectory((Join-Path $install 'utils'))
    $marker = Join-Path $install 'utils\pause_tgws.flag'
    if ($before -ne '-') { [IO.File]::WriteAllText($marker, $before) }
    if ($case -eq 'updating') { [IO.File]::WriteAllText((Join-Path $install '.update_in_progress'), 'busy') }
    $services = @{ zapret=(New-MockService 'zapret' $main); 'zapret-tgws'=$(if ($tg -ne 'Absent') { New-MockService 'zapret-tgws' $tg }) }
    $events = New-Object System.Collections.Generic.List[string]
    $hold = if ($case -eq 'locked') { [IO.File]::Open($marker,'Open','ReadWrite','None') }
    try {
        $messages = & $pausePath -Root $install 6>&1
        $actual = $LASTEXITCODE
    } finally { if ($hold) { $hold.Dispose() } }
    $state = if ([IO.File]::Exists($marker)) { [IO.File]::ReadAllText($marker) } else { '-' }
    if ($actual -ne $exitCode -or $state -cne $after -or ($events -join ',') -cne $calls) {
        throw "Pause $case failed, rc=$actual, marker=$state, events=$events, messages=$messages"
    }
    if ($case -eq 'main-stop-error' -and $services['zapret-tgws'].Status -ne 'Running') { throw 'Telegram was left stopped' }
    Write-Host "[OK] pause/$case"
    $passed++
    if ($case -eq 'main-stop-tg-restart-error') {
        # A second click must finish the compensation instead of pausing the main service again.
        $case = 'retry-after-error'
        $events.Clear()
        $messages = & $pausePath -Root $install 6>&1
        if ($LASTEXITCODE -ne 0 -or [IO.File]::Exists($marker) -or ($events -join ',') -ne 'start zapret-tgws') {
            throw "Pause retry failed, events=$events, messages=$messages"
        }
        Write-Host "[OK] pause/$case"
        $passed++
    }
}

# Stop before download using simulated responses. No calls to GitHub or the list updater.
function Invoke-MockRelease {
    if ($case -eq 'offline') { throw 'Mock GitHub failure' }
    if ($case -eq 'bad-version') { return @{ tag_name='not-a-release' } }
    if ($case -eq 'unpublished') { return @{ tag_name='v2.0.0'; prerelease=$true; assets=@() } }
    return @{ tag_name='v2.0.0'; assets=@() }
}
$updatePath = Join-Path $scripts 'self_update.ps1'
$update = [IO.File]::ReadAllText((Join-Path $sourceDir 'self_update.ps1'))
$update = $update.Replace('Invoke-RestMethod ', 'Invoke-MockRelease ').Replace('Invoke-WebRequest ', 'Invoke-MockRelease ')
$update = $update.Replace('"$env:SystemRoot\System32\curl.exe"', "'missing-mock-curl'")
if ($update -match 'Invoke-(RestMethod|WebRequest)|curl\.exe') { throw 'Unmocked download tool' }
[IO.File]::WriteAllText($updatePath, $update, $bom)
foreach ($case in 'offline','bad-version','missing-assets') {
    $install = Join-Path $TestDir "lifecycle\$case"
    [void][IO.Directory]::CreateDirectory((Join-Path $install 'utils'))
    [IO.File]::WriteAllText((Join-Path $install 'utils\version.txt'), '1.0.0')
    $code = if ($case -eq 'offline') { 'E505' } else { 'E501' }
    $messages = & $updatePath -Root $install -Repo 'example/test' -Silent 6>&1
    if ($LASTEXITCODE -ne 1 -or -not ($messages -join ' ').Contains("[ОШИБКА] [$code]")) { throw "Missing $code for $case ($messages)" }
    $log = [IO.File]::ReadAllText((Join-Path $install 'bin\logs\kotek_errors.log'))
    if (-not $log.Contains("[$code]") -or $log.Contains('Неизвестная ошибка')) { throw "Incorrect log for $case" }
    Write-Host "[OK] updater/$case"
    $passed++
}

# A fixed GitHub response without assets proves which path was selected without a download.
foreach ($case in 'preview-to-stable','stable-current','older-remote','unpublished','stale-marker') {
    $install = Join-Path $TestDir "lifecycle\$case"
    [void][IO.Directory]::CreateDirectory((Join-Path $install 'utils'))
    $ver = if ($case -eq 'older-remote') { '2.0.1' } else { '2.0.0' }
    [IO.File]::WriteAllText((Join-Path $install 'utils\version.txt'), $ver)
    if ($case -ne 'stable-current') {
        $tag = if ($case -eq 'stale-marker') { '1.9.9-preview.1' } else { "$ver-preview.1" }
        [IO.File]::WriteAllText((Join-Path $install 'utils\preview.txt'), $tag)
    }
    $messages = @(& $updatePath -Root $install -Repo 'example/test' -Silent 6>&1) -join ' '
    if ($case -eq 'preview-to-stable') {
        if ($LASTEXITCODE -ne 1 -or $messages -notmatch 'отсутствуют обязательные ZIP') { throw 'Preview did not try to fetch the stable release' }
    } elseif ($case -eq 'unpublished') {
        if ($LASTEXITCODE -ne 1 -or $messages -notmatch 'E501' -or $messages -match 'отсутствуют обязательные ZIP') { throw 'Preview metadata accepted as a public release' }
    } elseif ($LASTEXITCODE -ne 0 -or $messages -notmatch 'нет более нового стабильного выпуска') { throw "Unwanted update in $case" }
    Write-Host "[OK] updater/$case"
    $passed++
}

# Test both launch paths without requesting elevation or displaying a real dialog.
$recoverPath = Join-Path $scripts 'recover_update.ps1'
$recover = [IO.File]::ReadAllText((Join-Path $sourceDir 'recover_update.ps1'))
$recover = $recover -replace '(?s)\$principal = .*?(?=\. \(Join-Path \$PSScriptRoot ''update_files\.ps1''\))', ''
$recover = $recover -replace '(?m)^\s*\[void\]\[Windows\.Forms\.MessageBox\]::Show\([^\r\n]+', '        [IO.File]::WriteAllText($mockDialog, $message)'
if ($recover -match 'Start-Process|WindowsPrincipal|MessageBox' -or -not $recover.Contains('Restore-Z2InterruptedUpdate')) {
    throw 'Recovery mock did not replace platform interactions'
}
[IO.File]::WriteAllText($recoverPath, $recover, $bom)
$install = Split-Path -Parent $scripts
$marker = Join-Path $install '.update_in_progress'
$mockDialog = Join-Path $install 'message.txt'
[IO.File]::WriteAllText($marker, 'incomplete')
foreach ($shortcut in $false,$true) {
    $messages = & $recoverPath -ShowError:$shortcut 6>&1
    $expectedCode = if ($shortcut) { 2 } else { 1 }
    if ($LASTEXITCODE -ne $expectedCode -or -not ($messages -join ' ').Contains('[E506]') -or -not [IO.File]::Exists($marker)) {
        throw "Unexpected recovery status, shortcut=$shortcut, rc=$LASTEXITCODE, messages=$messages"
    }
    if ([IO.File]::Exists($mockDialog) -ne $shortcut -or ($shortcut -and -not [IO.File]::ReadAllText($mockDialog).Contains('!_START_KOTEK.bat'))) {
        throw 'Missing or unexpected recovery dialog'
    }
    $log = [IO.File]::ReadAllText((Join-Path $install 'bin\logs\kotek_errors.log'))
    if (-not $log.Contains('[E506]')) { throw 'Recovery failure was not logged' }
    Write-Host "[OK] recovery/shortcut=$shortcut"
    $passed++
}
$launcher = [IO.File]::ReadAllText((Join-Path $sourceDir 'launch_gui.vbs'))
if ($launcher.IndexOf('.update_in_progress') -lt 0 -or $launcher.IndexOf('gui_app.ps1') -lt $launcher.IndexOf('.update_in_progress') -or
    -not $launcher.Contains('-ShowError') -or -not $launcher.Contains('recRc <> 2')) { throw 'Incorrect shortcut recovery sequence' }
Write-Host '[OK] shortcut/recovery-before-gui'
$passed++

# Keep the real mode and ownership logic, but only expose an in-memory scheduler.
$Root = Join-Path $TestDir "schedule test's"
$auDir = Join-Path $Root 'utils'
[void][IO.Directory]::CreateDirectory($auDir)
$taskHelpers = $library.FindAll({
    param($n)
    $n -is [Management.Automation.Language.FunctionDefinitionAst] -and
        $n.Name -in 'Set-Z2FileGroup','Test-Z2OwnedTask','Test-Z2AutoUpdateTaskEnabled','Test-Z2InitialAutoUpdate',
            'Format-Z2DirNoSlash','Format-Z2CliPathArg'
}, $false)
if ($taskHelpers.Count -ne 6) { throw 'Incomplete scheduling helpers' }
$commonText += @($taskHelpers | ForEach-Object { $_.Extent.Text }) + 'function Get-Z2AutoUpdateTask { return $scheduler.Task }'
[IO.File]::WriteAllLines((Join-Path $auDir 'common.ps1'), [string[]]$commonText, $bom)
. (Join-Path $auDir 'common.ps1')
$auScript = Join-Path $auDir 'autoupdate_task.ps1'
$au = [IO.File]::ReadAllText((Join-Path $sourceDir 'autoupdate_task.ps1'))
$au = $au.Substring(0, $au.IndexOf('if ($Action -eq ''enable'') {'))
$au = $au.Replace('Get-ScheduledTask ', 'Get-MockSchedule ').Replace('Export-ScheduledTask ', 'Export-MockSchedule ').Replace('Unregister-ScheduledTask ', 'Unregister-MockSchedule ')
if ($au -match '-ScheduledTask|& \$IcaclsExe|schtasks\.exe') { throw 'Unexpected platform call in scheduling fixture' }
[IO.File]::WriteAllText($auScript, $au + 'Write-Host "[X] [E103] mock"; exit 1', $bom)
$scheduler = @{ Task=$null; Removed=0; Toast='' }
function Get-MockSchedule($TaskPath, $TaskName) {
    if ($TaskPath -and $null -eq $scheduler.Task) { throw 'ObjectNotFound in an empty root folder' }
    return $scheduler.Task
}
function Export-MockSchedule { return '<Task/>' }
function Unregister-MockSchedule { $scheduler.Removed++; $scheduler.Task = $null }

$modePath = Join-Path $auDir 'autoupdate.mode'
if (-not (Test-Z2InitialAutoUpdate $Root $true) -or (Test-Z2InitialAutoUpdate $Root $false)) { throw 'Full setup must succeed before scheduling' }
$msg = & $auScript -Root $Root -Action disable *>&1
if ($LASTEXITCODE -ne 0 -or -not [IO.File]::Exists($modePath) -or (Test-Z2InitialAutoUpdate $Root $true)) {
    throw "Opt-out before first setup was lost ($msg)"
}
Write-Host '[OK] schedule/opt-out-before-install'
$passed++

$name = 'Zapret2KotekAutoUpdate'
$exe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $auDir 'self_update.ps1') + '" -Silent'
$cim = [pscustomobject]@{
    TaskName=$name; TaskPath='\'; State='Ready'; Settings=@{ Enabled=$true }
    Actions=@(@{ Execute=$exe; Arguments=$arguments })
}
$actions = [pscustomobject]@{ Count=1; First=@{ Path=$exe; Arguments=$arguments } }
Add-Member -InputObject $actions ScriptMethod Item { param($Index) if ($Index -ne 1) { throw 'COM index' }; return $this.First }
$com = [pscustomobject]@{ Path="\$name"; Enabled=$true; Definition=@{ Actions=$actions } }
[IO.File]::WriteAllText($modePath, 'monthly')
foreach ($kind in 'CIM','COM') {
    $scheduler.Task = if ($kind -eq 'CIM') { $cim } else { $com }
    foreach ($state in 'enabled','disabled','foreign') {
        $cim.Settings.Enabled = $com.Enabled = ($state -ne 'disabled')
        $pathArgs = if ($state -eq 'foreign') { $arguments.Replace($Root, $TestDir) } else { $arguments }
        $cim.Actions[0].Arguments = $actions.First.Arguments = $pathArgs
        $msg = & $auScript -Root $Root -Action status *>&1
        $expected = if ($state -eq 'enabled') { 'ON:monthly' } else { 'OFF' }
        if ($msg -ne $expected -or ($LASTEXITCODE -eq 0) -ne ($state -eq 'enabled')) { throw "Schedule $kind/$state was $msg" }
        if (Test-Z2InitialAutoUpdate $TestDir $true) { throw "Schedule $kind/$state would be overwritten" }
        Write-Host "[OK] schedule/$kind/$state"
        $passed++
    }
}

# Execute the real WPF handler synchronously with a mock status bar and toast.
$gui = [scriptblock]::Create([IO.File]::ReadAllText((Join-Path $sourceDir 'gui_app.ps1'))).Ast
$handler = $gui.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Set-Z2AutoUpdateAsync' }, $false)
. ([scriptblock]::Create($handler.Extent.Text))
function Set-Status {}
function Show-Toast([string]$Text) { $scheduler.Toast = $Text }
function Refresh-Dashboard {}
function Sync-AutoDoneUpdBtn {}
function Invoke-Z2BgUiWork($Worker, $Params, $Callback) { $out = & $Worker @Params; & $Callback $out $null }
$scheduler.Task = $cim
Set-Z2AutoUpdateAsync $false 'monthly'
if ($scheduler.Toast -notmatch '\[E402\]' -or $scheduler.Removed -ne 0) { throw "Foreign schedule incorrectly handled ($($scheduler.Toast))" }
$scheduler.Task = $null
Set-Z2AutoUpdateAsync $true 'monthly'
if ($scheduler.Toast -notmatch '\[E103\]') { throw "Missing path error in toast: $($scheduler.Toast)" }
Write-Host '[OK] schedule/error-codes-in-gui'
$passed++

$cim.Actions[0].Arguments = $arguments
$scheduler.Task = $cim
Set-Z2AutoUpdateAsync $false 'monthly'
if ($scheduler.Removed -ne 1 -or $null -ne $scheduler.Task -or [IO.File]::ReadAllText($modePath) -ne 'monthly' -or
    (Test-Z2InitialAutoUpdate $Root $true)) { throw 'Previous interval or disabled state was lost' }
Write-Host '[OK] schedule/preserve-last-interval'
$passed++

# Run only the uninstaller's flat file list inside the fixture. The rest of the
# script (machine services, system settings and registry) is never evaluated.
$uninstallAst = [scriptblock]::Create([IO.File]::ReadAllText((Join-Path $sourceDir 'uninstall.ps1'))).Ast
$loops = @($uninstallAst.FindAll({
    param($n)
    $n -is [Management.Automation.Language.ForEachStatementAst] -and $n.Variable.VariablePath.UserPath -eq 'rel'
}, $false))
if ($loops.Count -ne 1) { throw 'Expected one uninstall file cleanup loop' }
$paths = $loops[0].Condition.SafeGetValue()
if (@($paths | Where-Object { $_ -notmatch '^(bin|utils|lists)\\([a-z0-9_-]+\\)?[a-z0-9._-]+$' -or $_.EndsWith('\..') }).Count) {
    throw 'Unsafe path in uninstall fixture'
}
$unexpected = $loops[0].Body.FindAll({
    param($n)
    $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -notin 'Join-Path','Test-Path','Remove-Item','Write-Host'
}, $true)
if ($unexpected.Count) { throw 'Unexpected action in uninstall fixture' }
$cleanup = [scriptblock]::Create($loops[0].Extent.Text)
$otherMode = Join-Path $scripts 'autoupdate.mode'
[IO.File]::WriteAllText($otherMode, 'weekly')
$held = [IO.File]::Open($modePath, 'Open', 'Read', 'Read')
try {
    $msg = @(& $cleanup 6>&1) -join ' '
    if ($msg -notmatch '\[!\].*autoupdate\.mode' -or (Test-Z2InitialAutoUpdate $Root $true)) { throw 'Locked preference lost or not reported' }
} finally { $held.Dispose() }
Write-Host '[OK] schedule/locked-preference'
$passed++
& $cleanup
if ([IO.File]::Exists($modePath) -or -not (Test-Z2InitialAutoUpdate $Root $true) -or (Test-Z2InitialAutoUpdate $Root $false)) {
    throw 'Only successful fresh setup after uninstall may schedule updates'
}
if ([IO.File]::ReadAllText($otherMode) -ne 'weekly') { throw 'Cleanup changed another installation' }
Write-Host '[OK] schedule/reinstall-after-uninstall'
$passed++
$scheduler.Task = $cim
if (Test-Z2InitialAutoUpdate $Root $true) { throw 'Existing task must still prevent rescheduling after cleanup' }
Write-Host '[OK] schedule/existing-task-after-uninstall'
return ($passed + 1)
