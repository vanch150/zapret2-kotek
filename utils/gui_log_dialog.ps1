# Zapret2 Kotek — Compact Log Viewer Dialog (utils/gui_log_dialog.ps1)

function Read-Z2LogTail {
    param(
        [string]$Path,
        [int]$MaxLines = 300
    )
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return ''
    }
    if ($MaxLines -lt 1) { $MaxLines = 300 }
    $queue = New-Object 'System.Collections.Generic.Queue[string]'
    $fs = $null
    $sr = $null
    try {
        $fs = New-Object System.IO.FileStream(
            $Path,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::ReadWrite
        )
        $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8, $true)
        while ($null -ne ($line = $sr.ReadLine())) {
            if ($queue.Count -ge $MaxLines) { [void]$queue.Dequeue() }
            $queue.Enqueue($line)
        }
    } catch {
        throw "Не удалось прочитать файл журнала: $($_.Exception.Message)"
    } finally {
        if ($null -ne $sr) { try { $sr.Dispose() } catch {} }
        if ($null -ne $fs) { try { $fs.Dispose() } catch {} }
    }
    return ($queue.ToArray() -join "`r`n")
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

    $tgLog    = Get-Z2ProxyLogPath $Root
    $taskLog  = Join-Path $env:TEMP 'z2_gui_task.log'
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

        <StackPanel Grid.Row="1" Orientation="Horizontal" Margin="0,0,0,10">
            <Button x:Name="BtnLogTabTg" Content="Telegram Proxy" Style="{StaticResource Z2DlgTabActive}" Margin="0,0,8,0"/>
            <Button x:Name="BtnLogTabTask" Content="Последняя задача" Style="{StaticResource Z2DlgTabInactive}" Margin="0,0,8,0"/>
            <Button x:Name="BtnLogTabUpd" Content="Обновления / сбои" Style="{StaticResource Z2DlgTabInactive}" Margin="0,0,8,0"/>
            <Button x:Name="BtnLogTabAg" Content="Antigravity" Style="{StaticResource Z2DlgTabInactive}"/>
        </StackPanel>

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
    foreach ($k in @('tg', 'task', 'upd', 'ag')) {
        $sp = $sources[$k].Path
        $fb = $sources[$k].Fallback
        $ex = $sources[$k].Extra
        if (($sp -and (Test-Path -LiteralPath $sp -PathType Leaf)) -or ($fb -and (Test-Path -LiteralPath $fb -PathType Leaf)) -or ($ex -and (Test-Path -LiteralPath $ex -PathType Leaf))) {
            $initialTab = $k
            break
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
        $parts = New-Object System.Collections.Generic.List[string]
        try {
            if ($src.Path -and (Test-Path -LiteralPath $src.Path -PathType Leaf)) {
                $t1 = Read-Z2LogTail -Path $src.Path -MaxLines $TailLines
                if (-not [string]::IsNullOrWhiteSpace($t1)) { $parts.Add($t1) }
            }
            if ($src.Extra -and (Test-Path -LiteralPath $src.Extra -PathType Leaf)) {
                $tErr = Read-Z2LogTail -Path $src.Extra -MaxLines 120
                if (-not [string]::IsNullOrWhiteSpace($tErr)) {
                    $parts.Add("--- kotek_errors.log ---`r`n" + $tErr)
                }
            }
            if ($src.Fallback -and (Test-Path -LiteralPath $src.Fallback -PathType Leaf)) {
                $t2 = Read-Z2LogTail -Path $src.Fallback -MaxLines 80
                if (-not [string]::IsNullOrWhiteSpace($t2)) {
                    $parts.Add("--- z2_gui_crash.log ---`r`n" + $t2)
                }
            }
        } catch {
            $logState.CurrentText = ''
            $TxtLogBody.Text = ''
            $TxtLogMeta.Text = 'Ошибка чтения журнала'
            $TxtLogHint.Text = Format-Z2SanitizedLogText $_.Exception.Message
            $TxtLogHint.Foreground = $bc.ConvertFromString('#F69A9A')
            return
        }
        if ($parts.Count -gt 0) {
            $sanitized = Format-Z2SanitizedLogText ($parts -join "`r`n`r`n")
            $sanitized = (($sanitized -split "`r?`n" | Select-Object -Last $TailLines) -join "`r`n")
            $lineCount = ($sanitized -split "`r?`n").Count
            $logState.CurrentText = $sanitized
            $TxtLogBody.Text = $sanitized
            $TxtLogBody.ScrollToEnd()
            $TxtLogMeta.Text = "$($src.Title) · показано строк: $lineCount (хвост до $TailLines) · секреты скрыты"
        } else {
            $logState.CurrentText = ''
            $TxtLogBody.Text = "Журнал «$($src.Title)» пока пуст — файл ещё не создавался."
            $TxtLogMeta.Text = "$($src.Title) · записей пока нет"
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
            Set-Clipboard -Value $toCopy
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
