param(
    [string]$Root = ''
)
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $env:Z2_ROOT }
$cleanR = if ($null -ne $Root) { $Root.Trim().Trim('"').Trim() } else { '' }
if ([string]::IsNullOrWhiteSpace($cleanR)) { $cleanR = Split-Path -Parent $PSScriptRoot }
if ($cleanR -match '^[A-Za-z]:$') { $cleanR += '\' }
try { $Root = [System.IO.Path]::GetFullPath($cleanR).TrimEnd('\', '/') + '\' } catch { $Root = $cleanR.TrimEnd('\', '/') + '\' }

. (Join-Path $PSScriptRoot 'common.ps1')
$pendingFiles = [ordered]@{}
function Save-ListLines([string]$Target, $Lines) {
    $text = if ($Lines.Count) { ($Lines -join [Environment]::NewLine) + [Environment]::NewLine } else { '' }
    if ([IO.File]::Exists($Target) -and [IO.File]::ReadAllText($Target) -ceq $text) { return }
    $pendingFiles[$Target] = $utf8NoBom.GetBytes($text)
}
$ListsDir = Join-Path $Root 'lists'
if (-not (Test-Path -LiteralPath $ListsDir)) { exit 0 }

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$sysExPath   = Join-Path $ListsDir 'list-exclude.txt'
$effExPath   = Join-Path $ListsDir 'list-exclude.effective.txt'
$usrExPath   = Join-Path $ListsDir 'list-exclude-user.txt'
$sysIpExPath = Join-Path $ListsDir 'ipset-exclude.txt'
$usrIpExPath = Join-Path $ListsDir 'ipset-exclude-user.txt'
$usrGenPath  = Join-Path $ListsDir 'list-general-user.txt'
$autoPath    = Join-Path $ListsDir 'list-auto.txt'

function Read-Z2Domains([string]$Path) {
    $res = New-Object System.Collections.Generic.List[string]
    if (-not (Test-Path -LiteralPath $Path)) { return $res }
    foreach ($line in (Get-Content -LiteralPath $Path -Encoding UTF8 -ErrorAction Stop)) {
        $t = ($line -replace '\s*#.*$', '').Trim()
        if ($t) { $res.Add($t) }
    }
    return $res
}

function Normalize-Z2ListEntry([string]$Dom) {
    if ([string]::IsNullOrWhiteSpace($Dom)) { return '' }
    $s = $Dom.Trim().TrimStart('!').Trim()
    $exact = ''
    if ($s.StartsWith('^')) {
        $exact = '^'
        $s = $s.Substring(1).TrimStart('!')
    }
    $s = $s.Trim().Trim('.').ToLowerInvariant()
    if (-not $s) { return '' }
    return ($exact + $s)
}

function Test-Z2DomainCovered([string]$Candidate, [string[]]$RuleList) {
    if ([string]::IsNullOrWhiteSpace($Candidate)) { return $false }
    $c = (Normalize-Z2ListEntry $Candidate).TrimStart('^').Trim('.')
    if (-not $c) { return $false }
    foreach ($r in $RuleList) {
        if ([string]::IsNullOrEmpty($r)) { continue }
        if ($r.StartsWith('^')) {
            $rBare = $r.Substring(1)
            if ($rBare -and $c -eq $rBare) { return $true }
        } else {
            if ($c -eq $r -or $c.EndsWith('.' + $r)) { return $true }
        }
    }
    return $false
}

function Get-Z2DedupKey([string]$Entry) {
    if ([string]::IsNullOrWhiteSpace($Entry)) { return '' }
    $s = ($Entry -replace '\s*#.*$', '').Trim()
    if (-not $s) { return '' }
    $prefix = ''
    if ($s -match '^([!^]+)(.*)$') {
        $prefix = $matches[1]
        $s = $matches[2]
    }
    $s = $s.Trim().Trim('.').ToLowerInvariant()
    if (-not $s) { return '' }
    return ($prefix + $s)
}

function Deduplicate-Z2UserFile([string]$UserPath, [string]$SysPath, [string]$DefaultHeader) {
    if (-not (Test-Path -LiteralPath $UserPath) -or -not (Test-Path -LiteralPath $SysPath)) { return }
    $sysSet = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($s in (Read-Z2Domains $SysPath)) {
        $k = Get-Z2DedupKey $s
        if ($k) { [void]$sysSet.Add($k) }
    }
    if ($sysSet.Count -eq 0) { return }

    $rawLines = @(Get-Content -LiteralPath $UserPath -Encoding UTF8 -ErrorAction Stop)
    $out = New-Object System.Collections.Generic.List[string]
    $seen = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    $changed = $false
    foreach ($line in $rawLines) {
        if ($null -eq $line) { continue }
        $tr = $line.Trim()
        if (-not $tr) { continue }
        if ($tr.StartsWith('#')) { $out.Add($tr); continue }
        # Strip inline comments and normalize dot/case for comparison while preserving original trimmed line
        $key = Get-Z2DedupKey $tr
        if (-not $key) { continue }
        if ($sysSet.Contains($key)) { $changed = $true; continue }
        if ($seen.Add($key)) { $out.Add($tr) } else { $changed = $true }
    }
    if ($changed) {
        if ($out.Count -eq 0 -and $DefaultHeader) { $out.Add($DefaultHeader) }
        Save-ListLines $UserPath $out
    }
}

# 0. Safe migration: drop only exact duplicates already covered by system excludes (keeps all custom user entries)
Deduplicate-Z2UserFile $usrExPath   $sysExPath   '# Свои домены-исключения (по одному в строке)'
Deduplicate-Z2UserFile $usrIpExPath $sysIpExPath '# Свои IP/подсети-исключения (CIDR, по одной в строке)'

# 1. Build list-exclude.effective.txt = list-exclude.txt MINUS user overrides from list-general-user.txt
# Only exact matches or subdomains of user-added domain are removed (never strip parent domains like yandex.ru!)
$usrGenRaw = Read-Z2Domains $usrGenPath
$usrGenNorm = @($usrGenRaw | Where-Object { -not $_.StartsWith('!') } | ForEach-Object { Normalize-Z2ListEntry $_ } | Where-Object { $_ } | Select-Object -Unique)

$sysExRaw = Read-Z2Domains $sysExPath
$effLines = New-Object System.Collections.Generic.List[string]
foreach ($d in $sysExRaw) {
    if (-not (Test-Z2DomainCovered $d $usrGenNorm)) { $effLines.Add($d) }
}
if (Test-Path -LiteralPath $sysExPath -PathType Leaf) { Save-ListLines $effExPath $effLines }

# 2. Prune list-auto.txt: remove any domain covered by effective system excludes or user excludes
if (Test-Path -LiteralPath $autoPath) {
    $autoRaw = Read-Z2Domains $autoPath
    if ($autoRaw.Count -gt 0) {
        $usrExRaw = Read-Z2Domains $usrExPath
        $allExNorm = @(($effLines.ToArray() + @($usrExRaw)) | Where-Object { -not $_.StartsWith('!') } | ForEach-Object { Normalize-Z2ListEntry $_ } | Where-Object { $_ } | Select-Object -Unique)
        $cleanAuto = New-Object System.Collections.Generic.List[string]
        $seenAuto = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
        $changed = $false
        foreach ($ad in $autoRaw) {
            if (Test-Z2DomainCovered $ad $allExNorm) {
                $changed = $true
                continue
            }
            if ($seenAuto.Add($ad.TrimEnd("."))) { $cleanAuto.Add($ad) } else { $changed = $true }
        }
        if ($changed) {
            Save-ListLines $autoPath $cleanAuto
        }
    }
}

if ($pendingFiles.Count) { Set-Z2FileGroup $pendingFiles }
