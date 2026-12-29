# Windows PowerShell 5.1. Shared by manual apply, quick selection and full setup.
# Snapshot only the one named service. Never put its command line in process
# arguments, diagnostics or in a confirmation dialog.
function Get-Z2StrategyServiceId([string]$Root, [string]$ImagePath) {
    if (-not $ImagePath) { return 'absent' }
    $target = [IO.Path]::GetFullPath($Root).TrimEnd('\','/').ToUpperInvariant()
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($target + [char]0 + $ImagePath)
        return [BitConverter]::ToString($hash.ComputeHash($bytes)).Replace('-', '')
    } finally { $hash.Dispose() }
}

function Get-Z2StrategyService([string]$Root) {
    $svc = $null
    try {
        $svc = Get-Service -Name 'zapret' -ErrorAction Stop
        $status = [string]$svc.Status
    } catch {
        if ($_.FullyQualifiedErrorId -match '^NoServiceFoundForGivenName(?:,|$)') { return $null }
        throw '[E202] Не удалось проверить службу zapret. Изменения не внесены.'
    } finally { if ($null -ne $svc) { $svc.Dispose() } }
    if ($status -notin 'Running','Stopped') { throw '[E202] Состояние службы zapret меняется или недоступно. Повтори попытку позже.' }
    $serviceKey = 'HKLM:\System\CurrentControlSet\Services\zapret'
    try {
        $key = Get-ItemProperty -LiteralPath $serviceKey -ErrorAction Stop
        $image = [string]$key.ImagePath
        # The rollback must retain environment references in a REG_EXPAND_SZ.
        if ($key.PSProvider.Name -eq 'Registry') {
            $reg = Get-Item -LiteralPath $serviceKey -ErrorAction Stop
            try { $image = [string]$reg.GetValue('ImagePath', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) }
            finally { $reg.Dispose() }
        }
    } catch { throw '[E401] Не удалось прочитать путь службы zapret. Операция отменена.' }
    if ([string]::IsNullOrWhiteSpace($image) -or $image -match '[\r\n]') { throw '[E401] Не удалось определить путь службы zapret. Проверь её параметры в Windows.' }
    $cmd = [Environment]::ExpandEnvironmentVariables($image).Trim().Replace('/', '\')
    if ($cmd.StartsWith('\??\')) { $cmd = $cmd.Substring(4) }
    if ($cmd -notmatch '^(?:"(?<exe>[^"]+)"|(?<exe>[^"\s]+))(?=\s|$)') { throw '[E401] Не удалось определить программу службы zapret.' }
    $exe = $Matches.exe
    $conf = ''
    if ($cmd -match '^(?:"[^"]+"|[^\s"]+)\s+(?:@"(?<file>[^"]+)"|"@(?<file>[^"]+)"|@(?<file>[^\s"]+))$') { $conf = $Matches.file }
    $ourExe = [IO.Path]::GetFullPath((Join-Path $Root 'bin\winws2.exe'))
    $ourConf = [IO.Path]::GetFullPath((Join-Path $Root 'bin\service.conf'))
    $owned = [string]::Equals($exe, $ourExe, [StringComparison]::OrdinalIgnoreCase) -and
             [string]::Equals($conf, $ourConf, [StringComparison]::OrdinalIgnoreCase)
    $selection = $key.PSObject.Properties['zapret-discord-youtube']
    return [pscustomobject]@{
        Status=$status; ImagePath=$image; Owned=$owned; Program=$exe; Config=$conf
        Id=(Get-Z2StrategyServiceId $Root $image)
        Selection=if ($null -ne $selection) { [string]$selection.Value } else { $null }
    }
}

function Get-Z2AuthorizedStrategyService {
    param([string]$Root, [string]$ExpectedService = '', [scriptblock]$Ask)
    $service = Get-Z2StrategyService $Root
    $currentId = if ($null -eq $service) { 'absent' } else { $service.Id }
    if ($ExpectedService) {
        if ($ExpectedService -cne $currentId) { throw '[E401] Владелец службы zapret изменился. Проверь путь и повтори выбор.' }
    } elseif ($null -ne $service -and -not $service.Owned) {
        if (-not $Ask) { throw '[E401] Нужен выбор владельца службы zapret. Открой «Стратегии», нажми «Включить» и проверь путь в окне подтверждения.' }
        $details = "Сейчас служба zapret запускает другую программу или конфигурацию.`n$($service.Program)"
        if ($service.Config) { $details += "`nФайл настроек — $($service.Config)" }
        $target = [IO.Path]::GetFullPath((Join-Path $Root 'bin\winws2.exe'))
        $question = "$details`n`nПереключить службу на эту копию Котека?`n$target`n`nПредыдущая программа перестанет запускаться через службу zapret. Её файлы останутся на месте."
        if ((& $Ask $question) -cne 'Yes') { throw '[E401] Переключение службы отменено. Прежняя установка сохранена.' }
        # The modal dialog can outlive a change of owner in another process.
        return Get-Z2AuthorizedStrategyService -Root $Root -ExpectedService $currentId
    }
    return $service
}

# Another winws started outside the zapret service filters the same traffic and spoils
# measurements. The process of the service itself is managed only through SCM.
function Get-Z2OtherBypass([string]$Root) {
    try {
        $service = Get-CimInstance Win32_Service -Filter "Name='zapret'" -ErrorAction Stop
        $servicePid = if ($null -ne $service) { [long]$service.ProcessId } else { 0 }
        $found = @(Get-CimInstance Win32_Process -Filter "Name='winws2.exe' OR Name='winws.exe'" -ErrorAction Stop)
    } catch { throw '[E206] Не удалось проверить, запущен ли другой обход. Повтори попытку позже.' }
    $ourExe = [IO.Path]::GetFullPath((Join-Path $Root 'bin\winws2.exe'))
    foreach ($item in $found) {
        # A service wrapper can keep winws as a child process.
        if ($servicePid -gt 0 -and ($item.ProcessId -eq $servicePid -or $item.ParentProcessId -eq $servicePid)) { continue }
        [pscustomobject]@{
            Id=[string]$item.ProcessId
            Path=if ($item.ExecutablePath) { [string]$item.ExecutablePath } else { "$($item.Name) (путь недоступен)" }
            Own=[string]::Equals([string]$item.ExecutablePath, $ourExe, [StringComparison]::OrdinalIgnoreCase)
        }
    }
}

# Returns the process ids the user agreed to close as '12,34'. Nothing is closed here.
# The list stays a string because the window passes task arguments as text.
function Get-Z2BypassConsent {
    param([string]$Root, [string]$Allowed = '', [scriptblock]$Ask)
    $others = @(Get-Z2OtherBypass $Root | Where-Object { -not $_.Own })
    if (@($others | Where-Object { $_.Id -notin $Allowed.Split(',') }).Count -eq 0) { return $Allowed }
    $paths = @($others | ForEach-Object { $_.Path } | Sort-Object -Unique) -join "`n"
    if (-not $Ask) { throw "[E206] Работает другой обход. Закрой его и повтори. $($paths.Replace("`n", ', '))" }
    $question = "Кроме службы zapret работает другой обход.`n$paths`n`nВместе они мешают друг другу, и результат проверки будет неверным.`n`nЗакрыть его и продолжить? Котек не запустит его снова."
    if ((& $Ask $question) -cne 'Yes') { throw '[E206] Действие отменено. Другой обход продолжает работать.' }
    return @($others | ForEach-Object { $_.Id }) -join ','
}

function Stop-Z2OtherBypass {
    param([string]$Root, [string]$Allowed = '', [switch]$KeepOthers)
    $running = @(Get-Z2OtherBypass $Root)
    $unknown = @($running | Where-Object { -not $_.Own -and $_.Id -notin $Allowed.Split(',') })
    if ($unknown.Count -gt 0 -and -not $KeepOthers) {
        throw "[E206] Запущен другой обход. Закрой его и повтори. $(@($unknown | ForEach-Object { $_.Path } | Sort-Object -Unique) -join ', ')"
    }
    # Leftovers of an interrupted check in this folder need no question.
    $targets = @($running | Where-Object { $_.Own -or (-not $KeepOthers -and $_.Id -in $Allowed.Split(',')) })
    if ($targets.Count -eq 0) { return }
    foreach ($item in $targets) { Stop-Process -Id $item.Id -Force -ErrorAction SilentlyContinue }
    $ids = @($targets | ForEach-Object { $_.Id })
    for ($i = 0; $i -lt 15; $i++) {
        $left = @(Get-Z2OtherBypass $Root | Where-Object { $_.Id -in $ids })
        if ($left.Count -eq 0) { return }
        Start-Sleep -Milliseconds 200
    }
    throw "[E206] Не удалось закрыть другой обход. $(@($left | ForEach-Object { $_.Path } | Sort-Object -Unique) -join ', ')"
}

function Confirm-Z2ConsoleServiceChange([string]$Message) {
    Write-Host $Message -ForegroundColor Yellow
    $answer = Read-Host 'Продолжить? [да/Нет]'
    if ($answer -match '^\s*(да|д|yes|y)\s*$') { return 'Yes' }
    return 'No'
}

function Set-Z2StrategyServicePath([string]$From, [string]$To) {
    $service = Get-CimInstance Win32_Service -Filter "Name='zapret'" -ErrorAction Stop
    if ($null -eq $service -or $service.State -ne 'Stopped' -or $service.PathName -cne $From) {
        throw '[E401] Служба изменилась перед переключением. Повтори выбор.'
    }
    # Preserve the account, dependencies, start mode and failure actions.
    $change = Invoke-CimMethod -InputObject $service -MethodName Change -Arguments @{ PathName=$To } -ErrorAction Stop
    if ($null -eq $change -or $change.ReturnValue -ne 0) { throw '[E202] Не удалось изменить путь службы zapret.' }
    $after = Get-CimInstance Win32_Service -Filter "Name='zapret'" -ErrorAction Stop
    if ($after.PathName -cne $To) { throw '[E202] Не удалось подтвердить новый путь службы zapret.' }
}

function Restart-Z2PreviousStrategyService([string]$Root, $Previous) {
    if ($null -eq $Previous -or $Previous.Status -ne 'Running') { return }
    $current = Get-Z2AuthorizedStrategyService -Root $Root -ExpectedService $Previous.Id
    if ($current.Status -eq 'Running') { return }
    Start-Service -Name 'zapret' -ErrorAction Stop
    $svc = Get-Service -Name 'zapret' -ErrorAction Stop
    try { $svc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(10)) }
    finally { $svc.Dispose() }
    $current = Get-Z2AuthorizedStrategyService -Root $Root -ExpectedService $Previous.Id
    if ($current.Status -ne 'Running') { throw 'Прежняя служба не запустилась.' }
}

function Stop-Z2StrategyService([string]$Root, $Previous) {
    $id = if ($null -eq $Previous) { 'absent' } else { $Previous.Id }
    $service = Get-Z2AuthorizedStrategyService -Root $Root -ExpectedService $id
    if ($null -eq $service -or $service.Status -eq 'Stopped') { return }
    Stop-Service -Name 'zapret' -ErrorAction Stop
    $svc = Get-Service -Name 'zapret' -ErrorAction Stop
    try { $svc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(10)) }
    finally { $svc.Dispose() }
}
