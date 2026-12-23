#Requires -Version 5.1
# Read-only checks. Never expose raw logs, OAuth URLs or account identifiers.
function Find-Z2AgLanguageServerLog {
    $candidates = @(
        (Join-Path $env:APPDATA 'Antigravity\logs\language_server.log'),
        (Join-Path $env:APPDATA 'Antigravity IDE\logs\language_server.log'),
        (Join-Path $env:USERPROFILE 'scoop\persist\antigravity\logs\language_server.log')
    )
    foreach ($cand in $candidates) {
        if ($cand -and [IO.File]::Exists($cand)) { return $cand }
    }
    return $candidates[0]
}

function Get-Z2AgLoginStatus([string]$Path = (Find-Z2AgLanguageServerLog)) {
    if (-not [IO.File]::Exists($Path)) { return 'unknown' }
    try {
        $file = [IO.File]::Open($Path, 'Open', 'Read', ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $offset = [Math]::Max([long]0, $file.Length - 262144)
            [void]$file.Seek($offset, 'Begin')
            $reader = [IO.StreamReader]::new($file, [Text.Encoding]::UTF8)
            try {
                if ($offset) { [void]$reader.ReadLine() }
                $tail = $reader.ReadToEnd()
            } finally { $reader.Dispose() }
        } finally { $file.Dispose() }
    } catch { return 'unreadable' }

    $status = 'unknown'
    $attempt = ''
    foreach ($line in ($tail -split '\r?\n')) {
        if ($line -match 'Starting language server process with pid \d+') {
            $status = 'unknown'
            $attempt = ''
        } elseif ($line -match '\[auth-login\]\s+attempt=(\d+)\s+step=started\b') {
            $attempt = $Matches[1]
            $status = 'pending'
            $refusal = ''
        } elseif ($attempt -and $line -match 'Plans of the unified session:\s*(\d+) listed\b') {
            $refusal = ''
            if ($Matches[1] -eq '0') {
                if ($line -match 'UNSUPPORTED_LOCATION|not (?:currently )?available in your location') { $refusal = 'region' }
                elseif ($line -match 'VALIDATION_REQUIRED|verify your account') { $refusal = 'verify' }
                else { $refusal = 'no_plans' }
            }
        } elseif ($attempt -and $line -match '\[auth-login\]\s+attempt=(\d+)\s+.*\bdone\b' -and $Matches[1] -eq $attempt) {
            $attempt = ''
            if ($line -match '\boutcome=success\b') { $status = 'success' }
            elseif ($line -match '\bfailure_kind=(network|timeout|dns|connection_failed)\b') { $status = 'network' }
            elseif ($line -match '\bfailure_kind=(license_required|ineligible)\b') {
                $status = if ($refusal) { $refusal } else { 'eligibility' }
            } else { $status = 'failed' }
        } elseif ($line -match '\[auth-status\]\s+rpc=has_auth_token\s+has_token=true\b') {
            if ($status -ne 'success') { $status = 'present' }
        } elseif ($line -match 'You are not logged into Antigravity|No validated signed-in account|\[auth-status\].*\bhas_token=false\b') {
            if ($status -in @('unknown','present','success')) { $status = 'missing' }
        }
    }
    return $status
}

function Get-Z2AgLoginMessage([string]$Status) {
    switch ($Status) {
        'missing'     { 'Вход не выполнен. В Antigravity нажми Continue with Google и выбери аккаунт.' }
        'present'     { 'Приложение нашло токен. Доступ к сервису пока не подтверждён.' }
        'success'     { 'Последняя попытка входа в приложении прошла успешно.' }
        'pending'     { 'Вход начат. Заверши его в браузере и вернись в Antigravity.' }
        'region'      { 'Google отклонил вход по региону. Проверь страну выбранного аккаунта.' }
        'verify'      { 'Google просит подтвердить аккаунт. Нажми Verify в Antigravity.' }
        'no_plans'    { 'Google не предложил доступных тарифов. Проверь сообщение на экране Select plan.' }
        'eligibility' { 'Google не подтвердил доступ. Проверь требования к аккаунту в справке.' }
        'network'     { 'Ошибка соединения с Google. Проверь сеть и повтори вход.' }
        'failed'      { 'Попытка входа не удалась. Проверь сообщение в Antigravity.' }
        'unreadable'  { 'Журнал занят или недоступен. Повтори проверку позже.' }
        default       { 'В журнале нет результата входа. Открой Antigravity и проверь аккаунт.' }
    }
}

function Get-Z2AgHelperResult([string]$OutputText, [int]$ExitCode) {
    if ($ExitCode -ne 0 -or $OutputText -match '\[X\]') { return 'error' }
    if ($OutputText -match '(?im)^\[!\]\s+\[manager\]') { return 'manager' }
    if ($OutputText -match '(?im)^\[!\]\s+\[' -or $OutputText -match 'готов к патчу|сигнатура не найдена|неоднозначная сигнатура') { return 'partial' }
    if ($OutputText -match '(?im)^\[OK\]\s+\[(manager|extension|cli|ide)\].*пропатчен') { return 'complete' }
    return 'unknown'
}

function Get-Z2AgModuleInfo([string]$ModulePath) {
    $info = [PSCustomObject]@{ Version = ''; Date = ''; Blob = '' }
    if (-not $ModulePath) { return $info }
    $dir = Split-Path -Parent $ModulePath
    try {
        $v = [IO.File]::ReadAllText((Join-Path $dir 'version.txt')).Trim()
        if ($v -match '^\d{1,5}\.\d{1,5}\.\d{1,5}$') { $info.Version = $v }
    } catch {}
    try {
        $path = Join-Path $dir 'signatures.json'
        if ([IO.FileInfo]::new($path).Length -gt 1048576) { return $info }
        $bytes = [IO.File]::ReadAllBytes($path)
        $data = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF) | ConvertFrom-Json -ErrorAction Stop
        if ($data.schema_version -ne 2 -or $data.updated_at -notmatch '^\d{4}-\d{2}-\d{2}$') { return $info }
        $info.Date = $data.updated_at
        # The Git blob ID is only a change indicator, never a trust decision.
        $normText = [Text.Encoding]::UTF8.GetString($bytes).Replace("`r`n", "`n")
        $hashBytes = [Text.Encoding]::UTF8.GetBytes($normText)
        $header = [Text.Encoding]::ASCII.GetBytes('blob ' + $hashBytes.Length + [char]0)
        $sha = [Security.Cryptography.SHA1]::Create()
        try {
            [void]$sha.TransformBlock($header, 0, $header.Length, $header, 0)
            [void]$sha.TransformFinalBlock($hashBytes, 0, $hashBytes.Length)
            $info.Blob = [BitConverter]::ToString($sha.Hash).Replace('-','').ToLowerInvariant()
        } finally { $sha.Dispose() }
    } catch {}
    return $info
}

function ConvertTo-Z2AgReleaseInfo([string]$Version, [string]$Tree) {
    $v = $Version.Trim()
    if ($v -notmatch '^\d{1,5}\.\d{1,5}\.\d{1,5}$') { throw 'Invalid version' }
    $response = $Tree | ConvertFrom-Json -ErrorAction Stop
    $files = @($response.tree | Where-Object { $_.path -ceq 'signatures.json' -and $_.type -eq 'blob' })
    if ($response.truncated -or $files.Count -ne 1 -or $files[0].sha -notmatch '^[0-9a-f]{40}$') { throw 'Invalid tree' }
    return [PSCustomObject]@{ Version = $v; Blob = [string]$files[0].sha }
}

# Poll on the WPF dispatcher. Request only version.txt and the directory index.
function Update-Z2AgReleaseInfo([switch]$Force) {
    if ($null -eq $script:AgRelease) {
        $script:AgRelease = [PSCustomObject]@{
            Due = [DateTime]::MinValue; Client = $null; VersionTask = $null; TreeTask = $null
            Latest = $null; Failed = $false; Checked = ''; Notified = ''
        }
    }
    $check = $script:AgRelease
    if (-not $check.Client -and -not $Force -and [DateTime]::UtcNow -lt $check.Due) { return $check }
    try {
        if (-not $check.Client) {
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            Add-Type -AssemblyName System.Net.Http -ErrorAction Stop
            $handler = [Net.Http.HttpClientHandler]::new()
            $handler.AllowAutoRedirect = $false
            $check.Client = [Net.Http.HttpClient]::new($handler)
            $check.Client.Timeout = [TimeSpan]::FromSeconds(10)
            $check.Client.MaxResponseContentBufferSize = 131072
            $check.Client.DefaultRequestHeaders.UserAgent.ParseAdd('Zapret2-Kotek/1.0')
            $check.VersionTask = $check.Client.GetStringAsync('https://raw.githubusercontent.com/vanch150/kotek-antigravity-helper/main/version.txt')
            $check.TreeTask = $check.Client.GetStringAsync('https://api.github.com/repos/vanch150/kotek-antigravity-helper/git/trees/main')
            return $check
        }
        if (-not ($check.VersionTask.IsCompleted -and $check.TreeTask.IsCompleted)) { return $check }
        $v = $check.VersionTask.GetAwaiter().GetResult()
        $tree = $check.TreeTask.GetAwaiter().GetResult()
        $check.Latest = ConvertTo-Z2AgReleaseInfo $v $tree
        $check.Checked = [DateTime]::Now.ToString('HH:mm')
        $check.Failed = $false
    } catch {
        $check.Failed = $true
    }
    if ($check.Client) { $check.Client.Dispose() }
    $check.Client = $check.VersionTask = $check.TreeTask = $null
    $check.Due = [DateTime]::UtcNow.AddMinutes(10)
    return $check
}
