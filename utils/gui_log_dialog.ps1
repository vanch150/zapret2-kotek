# Zapret2 Kotek — Compact Log Viewer Dialog (utils/gui_log_dialog.ps1)

function Read-Z2LogTail {
    param(
        [string]$Path,
        [int]$MaxLines = 300
    )
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction Stop)) {
        return ''
    }
    if ($MaxLines -lt 1) { $MaxLines = 300 }
    $queue = New-Object 'System.Collections.Generic.Queue[string]'
    $fs = $null
    try {
        $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        # Logs are UTF-8. Start close to EOF so opening a long log does not freeze
        # the UI. Legacy UTF-16/32 BOMs still require decoding from the beginning.
        $window = 65536L
        if ($fs.ReadByte() -in 0,254,255) { $window = $fs.Length }
        do {
            $queue.Clear()
            $start = [Math]::Max(0L, $fs.Length - $window)
            $fs.Position = $start
            $reader = [IO.StreamReader]::new($fs, [Text.Encoding]::UTF8, ($start -eq 0), 4096, $true)
            try {
                # The offset may split a line or an encoded character.
                if ($start -gt 0) { [void]$reader.ReadLine() }
                while ($null -ne ($line = $reader.ReadLine())) {
                    if ($queue.Count -ge $MaxLines) { [void]$queue.Dequeue() }
                    $queue.Enqueue($line)
                }
            } finally { $reader.Dispose() }
            $window *= 2
        } while ($start -gt 0 -and $queue.Count -lt $MaxLines)
    } catch {
        throw "Не удалось прочитать файл журнала: $($_.Exception.Message)"
    } finally {
        if ($null -ne $fs) { $fs.Dispose() }
    }
    return ($queue.ToArray() -join "`r`n")
}

function Read-Z2LogSource($Source, [int]$TailLines) {
    $parts = New-Object System.Collections.Generic.List[string]
    $errors = New-Object System.Collections.Generic.List[string]
    foreach ($key in 'Path','Extra','Fallback') {
        $path = $Source.$key
        if (-not $path) { continue }
        $limit = if ($key -eq 'Extra') { 120 } elseif ($key -eq 'Fallback') { 80 } else { $TailLines }
        try {
            $part = Read-Z2LogTail -Path $path -MaxLines $limit
            $part = $part -replace '(?m)^[ \t]*\[Z2_(?:AUTO|BENCH|HYBRID|BUILT|KEEP)\][^\r\n]*\r?\n?', ''
            if ([string]::IsNullOrWhiteSpace($part)) { continue }
            if ($key -ne 'Path') { $part = "--- $([IO.Path]::GetFileName($path)) ---`r`n$part" }
            $parts.Add($part)
        } catch {
            # One locked file must not hide the rest of the diagnostics.
            $errors.Add($_.Exception.Message)
        }
    }
    return [PSCustomObject]@{ Text = $parts -join "`r`n`r`n"; Error = $errors -join "`r`n" }
}

function Format-Z2SanitizedLogText([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    if (-not (Get-Command Protect-Z2SensitiveText -ErrorAction SilentlyContinue)) {
        $commonP = Join-Path $PSScriptRoot 'common.ps1'
        if (Test-Path -LiteralPath $commonP) { . $commonP }
    }
    if (Get-Command Protect-Z2SensitiveText -ErrorAction SilentlyContinue) {
        return (Protect-Z2SensitiveText $Text)
    }
    $r = $Text
    if (-not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
        $r = [regex]::Replace($r, "(?i)$([regex]::Escape($env:USERPROFILE))", '<USER_DIR>')
    }
    $r = [regex]::Replace($r, '(?i)[A-Za-z]:[/\\]Users[/\\][^/\\\r\n"''\s]+', '<USER_DIR>')
    $r = [regex]::Replace($r, '(?i)%USERPROFILE%', '<USER_DIR>')
    $r = [regex]::Replace($r, '(?i)(secret\s*[:=]\s*)[^\s&"''\r\n]+', '$1<REDACTED>')
    $r = [regex]::Replace($r, '(?i)(cfproxy_(?:worker_)?domain\s*[:=]\s*)[^\s&"''\r\n]+', '$1<REDACTED>')
    $r = [regex]::Replace($r, '(?i)(--cfproxy(?:-worker)?-domain(?:\s+|=))[^\s"''\r\n]+', '$1<REDACTED>')
    $r = [regex]::Replace($r, '(?i)(--secret(?:\s+|=))[^\s"''\r\n]+', '$1<REDACTED>')
    $r = [regex]::Replace($r, '(?i)(cf-worker(?:-ws80)?(?:-dns)?:)[^\s)\]"'',\r\n]+', '$1<REDACTED>')
    $r = [regex]::Replace($r, '(?i)(ingest_key\s*[:=]\s*)[^\s&"''\r\n]+', '$1<REDACTED>')
    $r = [regex]::Replace($r, '(?i)(x-kotek-key\s*[:=]\s*)[^\s&"''\r\n]+', '$1<REDACTED>')
    $r = [regex]::Replace($r, '(?i)("(?:secret|cfproxy_(?:worker_)?domain|ingest_key|x-kotek-key)"\s*:\s*")[^"]+(")', '$1<REDACTED>$2')
    $r = [regex]::Replace($r, '[0-9a-fA-F]{32,}', '<REDACTED>')
    $r = [regex]::Replace($r, '://[^@\s]+@', '://<REDACTED>@')
    return $r
}

function Show-Z2LogDialog {
    param(
        [string]$Root,
        $OwnerWin = $null,
        [string]$AccentHex = '#9FC7B8',
        [int]$TailLines = 300
    )

    try { Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue } catch {}
    try { Add-Type -AssemblyName PresentationCore -ErrorAction SilentlyContinue } catch {}
    try { Add-Type -AssemblyName WindowsBase -ErrorAction SilentlyContinue } catch {}

    if (-not (Get-Command Get-Z2DialogStyles -ErrorAction SilentlyContinue)) {
        $commonPath = Join-Path $Root 'utils\common.ps1'
        if (Test-Path -LiteralPath $commonPath) { . $commonPath }
    }

    $pal        = Get-Z2AccentPalette $AccentHex
    $accent     = $pal.Accent
    $accentText = $pal.Text

    if ($TailLines -lt 1) { $TailLines = 300 }
    $tgLog    = Get-Z2ProxyLogPath $Root
    $taskLog  = Get-Z2TaskLogPath $Root
    $updLog   = Join-Path $Root 'utils\autoupdate.log'
    $errLog   = Join-Path $Root 'bin\logs\kotek_errors.log'
    $agLog    = Join-Path $Root 'utils\ag_autopatch.log'
    $crashLog = Join-Path $env:TEMP 'z2_gui_crash.log'

    $sources = [ordered]@{
        'tg'   = [PSCustomObject]@{ Title = 'Telegram Proxy';   Path = $tgLog;   Fallback = '';        Extra = '' }
        'task' = [PSCustomObject]@{ Title = 'Последняя задача'; Path = $taskLog; Fallback = '';        Extra = '' }
        'upd'  = [PSCustomObject]@{ Title = 'Обновления / сбои'; Path = $updLog;  Fallback = $crashLog; Extra = $errLog }
        'ag'   = [PSCustomObject]@{ Title = 'Antigravity';      Path = $agLog;   Fallback = '';        Extra = '' }
    }

    $dlgXamlStr = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Журнал — Zapret2 Kotek"
        Width="660" Height="540" MinWidth="520" MinHeight="420"
        WindowStartupLocation="CenterOwner" ResizeMode="CanResize"
        Background="#121316" Foreground="#D4D7DD" FontFamily="Segoe UI Variable, Segoe UI, Arial">
    <Window.Resources>
        <!--Z2STYLES-->
    </Window.Resources>

    <Grid Margin="18,16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Grid.Row="0" Margin="0,0,0,10">
            <TextBlock Text="Журнал работы" FontSize="16" FontWeight="SemiBold" Foreground="#F1F3F5"/>
            <TextBlock x:Name="TxtLogMeta" Text="Последние 300 строк · секреты и пути пользователя скрываются автоматически" FontSize="12" Foreground="#8A91A0" Margin="0,3,0,0"/>
        </StackPanel>

        <WrapPanel Grid.Row="1" Orientation="Horizontal" Margin="0,0,0,10">
            <Button x:Name="BtnLogTabTg" Content="Telegram Proxy" Style="{StaticResource Z2DlgTabActive}" Margin="0,0,8,0"/>
            <Button x:Name="BtnLogTabTask" Content="Последняя задача" Style="{StaticResource Z2DlgTabInactive}" Margin="0,0,8,0"/>
            <Button x:Name="BtnLogTabUpd" Content="Обновления / сбои" Style="{StaticResource Z2DlgTabInactive}" Margin="0,0,8,0"/>
            <Button x:Name="BtnLogTabAg" Content="Antigravity" Style="{StaticResource Z2DlgTabInactive}"/>
        </WrapPanel>

        <Border Grid.Row="2" Background="{StaticResource SurfaceCardBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="12" Padding="12,10">
            <TextBox x:Name="TxtLogBody" IsReadOnly="True" AcceptsReturn="True" TextWrapping="Wrap"
                     Background="Transparent" BorderThickness="0" Foreground="#CBD5E1"
                     FontFamily="Consolas, Cascadia Mono, Courier New" FontSize="12"
                     VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"/>
        </Border>

        <TextBlock x:Name="TxtLogHint" Grid.Row="3" Text="Перед копированием секреты, токены и пути C:\Users автоматически маскируются." FontSize="12" Foreground="#8A91A0" Margin="2,8,2,8" TextWrapping="Wrap"/>

        <Grid Grid.Row="4">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="1" Orientation="Horizontal">
                <Button x:Name="BtnLogCopy" Content="Скопировать журнал" Style="{StaticResource Z2DlgPrimaryBtn}" Margin="0,0,8,0"/>
                <Button x:Name="BtnLogClose" Content="Закрыть" Style="{StaticResource Z2DlgSecBtn}" IsCancel="True"/>
            </StackPanel>
        </Grid>
    </Grid>
</Window>
'@

    $dlgXamlStr = $dlgXamlStr.Replace('<!--Z2STYLES-->', (Get-Z2DialogStyles $accent))
    [xml]$dx = $dlgXamlStr
    $dr = New-Object System.Xml.XmlNodeReader $dx
    $dlg = $null
    try {
        $dlg = [Windows.Markup.XamlReader]::Load($dr)
    } finally {
        $dr.Close()
    }
    Set-Z2DialogChrome -Dialog $dlg -OwnerWin $OwnerWin

    $TxtLogMeta    = $dlg.FindName('TxtLogMeta')
    $BtnLogTabTg   = $dlg.FindName('BtnLogTabTg')
    $BtnLogTabTask = $dlg.FindName('BtnLogTabTask')
    $BtnLogTabUpd  = $dlg.FindName('BtnLogTabUpd')
    $BtnLogTabAg   = $dlg.FindName('BtnLogTabAg')
    $TxtLogBody    = $dlg.FindName('TxtLogBody')
    $TxtLogHint    = $dlg.FindName('TxtLogHint')
    $BtnLogCopy    = $dlg.FindName('BtnLogCopy')
    $BtnLogClose   = $dlg.FindName('BtnLogClose')

    $bc = New-Object System.Windows.Media.BrushConverter
    $initialTab = 'tg'
    :findLog foreach ($k in @('tg', 'task', 'upd', 'ag')) {
        $src = $sources[$k]
        foreach ($candidate in $src.Path,$src.Extra,$src.Fallback) {
            if ($candidate -and (Get-Item -LiteralPath $candidate -ErrorAction SilentlyContinue).Length -gt 0) {
                $initialTab = $k
                break findLog
            }
        }
    }

    $logState = [PSCustomObject]@{
        Tab         = $initialTab
        CurrentText = ''
    }

    $loadTab = {
        param([string]$TabKey)
        $logState.Tab = $TabKey
        $BtnLogTabTg.Style   = if ($TabKey -eq 'tg')   { $dlg.Resources['Z2DlgTabActive'] } else { $dlg.Resources['Z2DlgTabInactive'] }
        $BtnLogTabTask.Style = if ($TabKey -eq 'task') { $dlg.Resources['Z2DlgTabActive'] } else { $dlg.Resources['Z2DlgTabInactive'] }
        $BtnLogTabUpd.Style  = if ($TabKey -eq 'upd')  { $dlg.Resources['Z2DlgTabActive'] } else { $dlg.Resources['Z2DlgTabInactive'] }
        $BtnLogTabAg.Style   = if ($TabKey -eq 'ag')   { $dlg.Resources['Z2DlgTabActive'] } else { $dlg.Resources['Z2DlgTabInactive'] }

        $TxtLogHint.Text = 'Перед копированием секреты, токены и пути профиля автоматически маскируются.'
        $TxtLogHint.Foreground = $bc.ConvertFromString('#9CA3AF')
        $src = $sources[$TabKey]
        $result = Read-Z2LogSource $src $TailLines
        $BtnLogCopy.IsEnabled = -not [string]::IsNullOrWhiteSpace($result.Text)
        if ($result.Error) {
            $TxtLogHint.Text = Format-Z2SanitizedLogText $result.Error
            $TxtLogHint.Foreground = $bc.ConvertFromString('#F69A9A')
        }
        if ($BtnLogCopy.IsEnabled) {
            $sanitized = Format-Z2SanitizedLogText $result.Text
            $sanitized = (($sanitized -split "`r?`n" | Select-Object -Last $TailLines) -join "`r`n")
            $lineCount = ($sanitized -split "`r?`n").Count
            $logState.CurrentText = $sanitized
            $TxtLogBody.Text = $sanitized
            $TxtLogBody.ScrollToEnd()
            $TxtLogMeta.Text = "$($src.Title) · показано строк: $lineCount (хвост до $TailLines) · секреты скрыты"
        } else {
            $logState.CurrentText = ''
            if ($result.Error) {
                $TxtLogBody.Text = ''
                $TxtLogMeta.Text = 'Ошибка чтения журнала'
            } else {
                $TxtLogBody.Text = "Журнал «$($src.Title)» пока пуст."
                $TxtLogMeta.Text = "$($src.Title) · записей пока нет"
            }
        }
    }

    $BtnLogTabTg.Add_Click({ & $loadTab 'tg' })
    $BtnLogTabTask.Add_Click({ & $loadTab 'task' })
    $BtnLogTabUpd.Add_Click({ & $loadTab 'upd' })
    $BtnLogTabAg.Add_Click({ & $loadTab 'ag' })

    $BtnLogCopy.Add_Click({
        $toCopy = Format-Z2SanitizedLogText $logState.CurrentText
        if ([string]::IsNullOrWhiteSpace($toCopy)) {
            $TxtLogHint.Text = 'Нечего копировать — выбранный журнал пуст.'
            $TxtLogHint.Foreground = $bc.ConvertFromString('#D9B066')
            return
        }
        try {
            Set-Clipboard -Value $toCopy -ErrorAction Stop
            $TxtLogHint.Text = 'Обезличенный журнал скопирован в буфер обмена (Ctrl+V).'
            $TxtLogHint.Foreground = $bc.ConvertFromString($accentText)
        } catch {
            $TxtLogHint.Text = 'Не удалось скопировать в буфер обмена — выдели текст вручную (Ctrl+A, Ctrl+C).'
            $TxtLogHint.Foreground = $bc.ConvertFromString('#D9B066')
        }
    })

    $dlg.Add_ContentRendered({ $TxtLogBody.ScrollToEnd() })
    $BtnLogClose.Add_Click({ $dlg.Close() })

    & $loadTab $logState.Tab
    [void]$dlg.ShowDialog()
    return $true
}
