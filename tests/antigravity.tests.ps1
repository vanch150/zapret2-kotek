#Requires -Version 5.1
param([string]$UtilsPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'utils'))
# Offline. No launcher, helper scripts, sign-in or live GitHub requests.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $UtilsPath 'gui_antigravity_dialog.ps1')
$testDir = Join-Path ([IO.Path]::GetTempPath()) ('kotek-ag-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testDir)
$log = Join-Path $testDir 'server.log'
$script:checks = 0
function Assert-AgTest($Actual, $Expected, [string]$Label) {
    if ($Actual -ne $Expected) { throw "$Label — expected [$Expected], got [$Actual]" }
    $script:checks++
}
function Test-AgLog([string[]]$Lines, [string]$Expected) {
    [IO.File]::WriteAllLines($log, $Lines)
    Assert-AgTest (Get-Z2AgLoginStatus $log) $Expected "log $Expected"
}
try {
    Assert-AgTest (Get-Z2AgLoginStatus $log) 'unknown' 'file absent'
    $start = '[auth-login] attempt=2 step=started'
    $region = 'Plans of the unified session: 0 listed, personal lookup PLAN_SOURCE_STATUS_OK refusal="UNSUPPORTED_LOCATION"'
    $done = '[auth-login] attempt=2 done outcome=failed failure_kind=ineligible'
    $missing = '[auth-status] rpc=has_auth_token has_token=false'
    $present = '[auth-status] rpc=has_auth_token has_token=true'
    $success = '[auth-login] attempt=2 done outcome=success'
    Test-AgLog @($missing,'Auth succeeded, refreshing features and managers','No validated signed-in account') 'missing'
    Test-AgLog @($present,'Auth succeeded, refreshing features and managers') 'present'
    Test-AgLog @($missing,$start,$success) 'success'
    Test-AgLog @($start,$success,$missing) 'missing'
    Test-AgLog @($start,$region,$done,$missing) 'region'
    Test-AgLog @($start,$region,$done,'Starting language server process with pid 1800',$missing) 'missing'
    Test-AgLog @($start,$region,$done,'[auth-login] attempt=3 step=started',$success) 'pending'
    Test-AgLog @($start,'[auth-login] attempt=2 done failure_kind=dns') 'network'
    Test-AgLog @($start,$done) 'eligibility'
    Test-AgLog @($start,($region.Replace('UNSUPPORTED_LOCATION','VALIDATION_REQUIRED')),$done) 'verify'
    Test-AgLog @($start,($region.Replace('UNSUPPORTED_LOCATION','other')),$done) 'no_plans'
    Test-AgLog @($start,'[auth-login] attempt=2 done failure_kind=other') 'failed'
    Test-AgLog @($missing,('x' * 270000),'unrelated') 'unknown'
    Assert-AgTest ((Get-Z2AgLoginMessage 'sensitive-placeholder') -match 'sensitive-placeholder') $false 'no echo'
    $cli = '[OK] [cli] agy.exe — уже пропатчен'
    $manager = '[!] [manager] language_server.exe — сигнатура не найдена'
    $nl = [Environment]::NewLine
    Assert-AgTest (Get-Z2AgHelperResult ($cli+$nl+$manager) 0) 'manager' 'partial success'
    Assert-AgTest (Get-Z2AgHelperResult ($cli+$nl+'[!] [ide] другая архитектура') 0) 'partial' 'mixed'
    Assert-AgTest (Get-Z2AgHelperResult $cli 1) 'error' 'process exit'
    Assert-AgTest (Get-Z2AgHelperResult '' 0) 'unknown' 'empty output'
    Assert-AgTest (Get-Z2AgHelperResult ($cli+$nl+'[X] failure') 0) 'error' 'error after success'
    Assert-AgTest (Get-Z2AgHelperResult '[OK] [manager] language_server.exe — пропатчен' 0) 'complete' 'clean'
    $tree = '{"tree":[{"path":"signatures.json","type":"blob","sha":"abcdef0123456789abcdef0123456789abcdef01"}]}'
    $latest = ConvertTo-Z2AgReleaseInfo '0.4.2' $tree
    Assert-AgTest $latest.Version '0.4.2' 'version'
    foreach ($bad in @('{}','not json',$tree.Replace('blob','tree'),$tree.Replace('abcdef','xyz'))) {
        $rejected = $false
        try { [void](ConvertTo-Z2AgReleaseInfo '0.4.2' $bad) } catch { $rejected = $true }
        Assert-AgTest $rejected $true 'reject invalid tree'
    }
    $rejected = $false
    try { [void](ConvertTo-Z2AgReleaseInfo '0.4.2 garbage' $tree) } catch { $rejected = $true }
    Assert-AgTest $rejected $true 'reject invalid version'
    $script:AgRelease = [PSCustomObject]@{ Due = [DateTime]::UtcNow.AddMinutes(10); Client = $null; Latest = $latest; Checked = '12:00'; Failed = $false }
    Assert-AgTest (Update-Z2AgReleaseInfo).Latest.Version '0.4.2' 'cached'
    $modDir = Join-Path $testDir 'modules\antigravity'
    [void][IO.Directory]::CreateDirectory($modDir)
    $helper = Join-Path $modDir 'antigravity_helper.ps1'
    [IO.File]::WriteAllText($helper, 'throw "should never execute"')
    [IO.File]::WriteAllText((Join-Path $modDir 'version.txt'), '0.4.0')
    [IO.File]::WriteAllText((Join-Path $modDir 'signatures.json'), '{"schema_version":2,"updated_at":"2026-12-13"}')
    $local = Get-Z2AgModuleInfo $helper
    Assert-AgTest $local.Version '0.4.0' 'local version'
    Assert-AgTest $local.Date '2026-12-13' 'local date'
    Assert-AgTest $local.Blob.Length 40 'git blob ID'
    Assert-AgTest (Get-Z2AgModuleInfo '').Version '' 'no helper'

    # Build the real WPF window and exercise navigation without showing it.
    Add-Type -AssemblyName PresentationFramework
    . (Join-Path $root 'utils\common.ps1')
    function Get-Z2AiBypassState { return $null }
    function Get-Z2AiBypassConf { return $null }
    function Find-Z2AntigravityExe { return $script:mockExe }
    function Get-AuthenticodeSignature { return [PSCustomObject]@{ Status = 'Valid'; SignerCertificate = @{ Subject = $script:publisher } } }
    function Start-Process([string]$FilePath) { $script:launched = $FilePath }
    function Get-Z2AgLoginStatus { return 'missing' }
    function Set-Z2DialogChrome($Dialog, $OwnerWin) {
        $Dialog | Add-Member -Force -MemberType ScriptMethod -Name ShowDialog -Value {
            $script:windowChecked = $true
            $this.Width = $this.MinWidth
            $this.Height = $this.MinHeight
            $this.Measure([Windows.Size]::new($this.Width,$this.Height))
            $this.Arrange([Windows.Rect]::new(0,0,$this.Width,$this.Height))
            $this.UpdateLayout()
            Assert-AgTest $this.FindName('PageStep4').Visibility 'Visible' 'overview first'
            Assert-AgTest $this.FindName('BtnWizNext').IsEnabled ([bool]$script:mockExe) 'launch independent of helper'
            Assert-AgTest ($this.FindName('TxtAgLogin').Text -match 'Continue with Google') $true 'login status'
            Assert-AgTest ($this.FindName('TxtAgLocal').Text -match $script:localPattern) $true 'local metadata'
            if ($script:mockExe) {
                $script:launched = ''
                $script:publisher = 'CN=Another publisher, O=Example'
                $this.FindName('BtnWizNext').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                Assert-AgTest $script:launched '' 'reject unknown publisher'
                $script:publisher = 'CN=Google LLC, O=Google LLC'
                $this.FindName('BtnWizNext').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                Assert-AgTest $script:launched $script:mockExe 'launch without helper'
            } else {
                Assert-AgTest ($this.FindName('TxtAgRemote').Text -match 'Доступен Helper 0\.4\.2') $true 'new release'
            }
            $back = $this.FindName('BtnWizBack')
            $back.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            Assert-AgTest $this.FindName($script:expectedPage).Visibility 'Visible' 'module settings'
            $returnButton = if ($script:expectedPage -eq 'PageStep3') { $this.FindName('BtnWizNext') } else { $back }
            $returnButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            Assert-AgTest $this.FindName('PageStep4').Visibility 'Visible' 'return to overview'
            $this.Close()
        }
    }
    $script:mockExe = ''
    $script:expectedPage = 'PageStep3'
    $script:localPattern = '0\.4\.0'
    $script:windowChecked = $false
    [void](Show-Z2AntigravityDialog $testDir $null)
    Assert-AgTest $script:windowChecked $true 'window created'
    $script:mockExe = Join-Path $PSHOME 'powershell.exe'
    $script:expectedPage = 'PageStep1'
    $script:localPattern = 'не установлен'
    [void](Show-Z2AntigravityDialog (Join-Path $testDir 'no-module') $null)
    Write-Host "Antigravity OK ($script:checks checks)"
} finally {
    $target = [IO.Path]::GetFullPath($testDir)
    if ([IO.Path]::GetDirectoryName($target) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and [IO.Path]::GetFileName($target) -match '^kotek-ag-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $target -Recurse -Force
    }
}
