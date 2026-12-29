# Zapret2 Kotek — Built-in Modal Diagnostics Viewer (utils/gui_diag_dialog.ps1)

function Read-Z2DiagData([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction Stop)) {
        throw 'Файл результатов диагностики не найден.'
    }
    try {
        $raw = [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false, $true))
        $data = ConvertFrom-Json -InputObject $raw -ErrorAction Stop
    } catch { throw 'Не удалось прочитать результаты диагностики.' }
    if ($raw -notmatch '^\s*\{' -or $null -eq $data -or $data.checks -isnot [array]) {
        throw 'В отчёте нет списка проверок.'
    }
    foreach ($check in $data.checks) {
        if ($null -eq $check -or $check.status -isnot [string] -or $check.status -cnotin 'OK','WARN','FAIL','INFO' -or
            $check.title -isnot [string] -or [string]::IsNullOrWhiteSpace($check.title)) {
            throw 'В отчёте есть проверка без названия или с неизвестным результатом.'
        }
    }
    return $data
}

function Read-Z2MatchingDiagText([string]$Path, [string]$RunId) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf -ErrorAction Stop)) {
        throw 'Файл отчёта отсутствует. Запусти диагностику повторно.'
    }
    try {
        $text = [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false, $true))
    } catch { throw 'Не удалось прочитать файл отчёта. Закрой его в других программах и попробуй снова.' }
    if ([string]::IsNullOrWhiteSpace($text)) { throw 'Файл отчёта пуст. Запусти диагностику повторно.' }
    if ($RunId -or $text -match '^RunID:') {
        if (-not $RunId -or $text -cnotmatch ('^RunID: *' + [regex]::Escape($RunId) + '\r?\n(?=\s*\S)')) {
            throw 'Отчёт .txt не совпадает с результатами в окне. Запусти диагностику повторно.'
        }
    }
    return $text
}

function Get-Z2DiagSendSummary($Checks) {
    $allowed = 'ai_bypass','bfe','browsers','conflicts','dpi_16kb','files','filters','path','probes','proxy','svc_path','tcp_ts','tg_proxy','vpn_nlm','zapret'
    $summary = [ordered]@{}
    foreach ($check in $Checks) {
        if ($null -ne $check -and $check.id -is [string] -and $check.id -cin $allowed -and
            $check.status -is [string] -and $check.status -cin 'OK','WARN','FAIL','INFO') {
            $summary[$check.id] = $check.status
        }
    }
    return $summary
}

function Show-Z2DiagDialog([string]$Root, $OwnerWin, [string]$AccentHex = '#9FC7B8') {
    if (-not (Get-Command Get-Z2DialogStyles -ErrorAction SilentlyContinue)) {
        $commonPath = Join-Path $Root 'utils\common.ps1'
        if (Test-Path -LiteralPath $commonPath) { . $commonPath }
    }
    if (-not (Get-Command Show-Z2MessageDialog -ErrorAction SilentlyContinue)) {
        $msgDlgPath = Join-Path $Root 'utils\gui_msg_dialog.ps1'
        if (Test-Path -LiteralPath $msgDlgPath) { . $msgDlgPath }
    }

    $pal        = Get-Z2AccentPalette $AccentHex
    $accent     = $pal.Accent
    $accentText = $pal.Text
    $jsonPath = Join-Path $Root 'utils\diag_report.json'
    $txtPath  = Join-Path $Root 'utils\diag_report.txt'
    try {
        $data = Read-Z2DiagData $jsonPath
    } catch {
        $message = "$($_.Exception.Message) Запусти диагностику повторно."
        if (Get-Command Show-Z2MessageDialog -ErrorAction SilentlyContinue) {
            [void](Show-Z2MessageDialog -Owner $OwnerWin -Title 'Не удалось открыть отчёт' -Message $message -Kind Error -Buttons OK -AccentHex $accent)
            return $false
        }
        throw $message
    }

    $dlgXamlStr = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Диагностика — Zapret2 Kotek"
        Width="660" Height="560" MinWidth="640" MinHeight="440"
        WindowStartupLocation="CenterOwner" ResizeMode="CanResize"
        Background="#121316" Foreground="#D4D7DD" FontFamily="Segoe UI Variable, Segoe UI, Arial">
    <Window.Resources>
        <!--Z2STYLES-->
    </Window.Resources>

    <Grid Margin="18,16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- Summary banner -->
        <Border x:Name="BdDiagBanner" Grid.Row="0" Background="{StaticResource SurfaceHeroBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="12" Padding="16,12" Margin="0,0,0,12">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0">
                    <TextBlock x:Name="TxtDiagSummary" Text="Диагностика завершена" FontSize="16" FontWeight="SemiBold" Foreground="#F1F3F5" TextWrapping="Wrap"/>
                    <TextBlock x:Name="TxtDiagSub" Text="" FontSize="12" Foreground="#9CA3AF" Margin="0,3,0,0" TextWrapping="Wrap"/>
                </StackPanel>
                <TextBlock x:Name="TxtDiagCounts" Grid.Column="1" Text="" FontSize="12" Foreground="#9CA3AF" VerticalAlignment="Center" Margin="12,0,0,0"/>
            </Grid>
        </Border>

        <!-- Checks list -->
        <Border Grid.Row="1" Background="{StaticResource SurfaceCardBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="12" Padding="6">
            <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                <StackPanel x:Name="PnlDiagItems" Margin="4"/>
            </ScrollViewer>
        </Border>

        <!-- Quick symptom tags -->
        <Border Grid.Row="2" Background="{StaticResource SurfaceSubtleBrush}" CornerRadius="10" Padding="12,9" Margin="0,10,0,0">
            <StackPanel>
                <TextBlock Text="Что именно не работает? (отметь перед отправкой, по желанию)" FontSize="12" Foreground="#9CA3AF" Margin="0,0,0,5"/>
                <WrapPanel Orientation="Horizontal">
                    <CheckBox x:Name="ChkSymYtDown" Content="YouTube не грузит" Style="{StaticResource Z2DlgCheckBox}" FontSize="12" Margin="0,0,14,5"/>
                    <CheckBox x:Name="ChkSymYtSlow" Content="YouTube тормозит / качество" Style="{StaticResource Z2DlgCheckBox}" FontSize="12" Margin="0,0,14,5"/>
                    <CheckBox x:Name="ChkSymDcVoice" Content="Discord голос / стрим" Style="{StaticResource Z2DlgCheckBox}" FontSize="12" Margin="0,0,14,5"/>
                    <CheckBox x:Name="ChkSymTg" Content="Telegram" Style="{StaticResource Z2DlgCheckBox}" FontSize="12" Margin="0,0,14,5"/>
                    <CheckBox x:Name="ChkSymFlaky" Content="То работает, то нет" Style="{StaticResource Z2DlgCheckBox}" FontSize="12" Margin="0,0,14,5"/>
                    <CheckBox x:Name="ChkSymOther" Content="Другое" Style="{StaticResource Z2DlgCheckBox}" FontSize="12" Margin="0,0,0,5"/>
                </WrapPanel>
            </StackPanel>
        </Border>

        <!-- Hint -->
        <TextBlock x:Name="TxtDiagHint" Grid.Row="3" Text="Отметь симптомы выше и нажми «Отправить разработчику» — обезличенный пакет можно проверить перед отправкой." FontSize="12" Foreground="#9CA3AF" Margin="2,6,2,8" TextWrapping="Wrap"/>

        <!-- Footer -->
        <Grid Grid.Row="4">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0" Orientation="Horizontal">
                <Button x:Name="BtnDiagSend" Content="Отправить разработчику" Style="{StaticResource Z2DlgPrimaryBtn}" Margin="0,0,8,0" ToolTip="Проверить обезличенный отчёт перед отправкой разработчику"/>
                <Button x:Name="BtnDiagCopy" Content="Скопировать отчёт" ToolTip="Скопировать полный локальный текст отчёта. Перед передачей проверь его содержимое." Style="{StaticResource Z2DlgSecBtn}" Margin="0,0,8,0"/>
                <Button x:Name="BtnDiagOpenTxt" Content="Открыть .txt" Style="{StaticResource Z2DlgSecBtn}"/>
            </StackPanel>
            <Button x:Name="BtnDiagClose" Grid.Column="2" Content="Закрыть" Style="{StaticResource Z2DlgSecBtn}" IsCancel="True"/>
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

    $BdDiagBanner   = $dlg.FindName('BdDiagBanner')
    $TxtDiagSummary = $dlg.FindName('TxtDiagSummary')
    $TxtDiagSub     = $dlg.FindName('TxtDiagSub')
    $TxtDiagCounts  = $dlg.FindName('TxtDiagCounts')
    $PnlDiagItems   = $dlg.FindName('PnlDiagItems')
    $TxtDiagHint    = $dlg.FindName('TxtDiagHint')
    $BtnDiagCopy    = $dlg.FindName('BtnDiagCopy')
    $BtnDiagSend    = $dlg.FindName('BtnDiagSend')
    $symChecks = @(
        @{ Ctrl = $dlg.FindName('ChkSymYtDown');  Tag = 'yt_down' },
        @{ Ctrl = $dlg.FindName('ChkSymYtSlow');  Tag = 'yt_slow' },
        @{ Ctrl = $dlg.FindName('ChkSymDcVoice'); Tag = 'dc_voice' },
        @{ Ctrl = $dlg.FindName('ChkSymTg');      Tag = 'telegram' },
        @{ Ctrl = $dlg.FindName('ChkSymFlaky');   Tag = 'flaky' },
        @{ Ctrl = $dlg.FindName('ChkSymOther');   Tag = 'other' }
    )
    $BtnDiagOpenTxt = $dlg.FindName('BtnDiagOpenTxt')
    $BtnDiagClose   = $dlg.FindName('BtnDiagClose')

    $bc = New-Object System.Windows.Media.BrushConverter
    $rows = $data.checks
    $okN   = @($rows | Where-Object { $_.status -eq 'OK' }).Count
    $warnN = @($rows | Where-Object { $_.status -eq 'WARN' }).Count
    $failN = @($rows | Where-Object { $_.status -eq 'FAIL' }).Count
    $infoN = @($rows | Where-Object { $_.status -eq 'INFO' }).Count
    if ($rows.Count -eq 0) {
        $TxtDiagSummary.Text = 'Нет результатов проверок'
        $TxtDiagSub.Text = 'Запусти диагностику повторно.'
        $BdDiagBanner.BorderBrush = $bc.ConvertFromString('#5A4A28')
    } elseif ($failN -gt 0) {
        $TxtDiagSummary.Text = "Найдены проблемы ($failN)"
        $TxtDiagSummary.Foreground = $bc.ConvertFromString('#F69A9A')
        $BdDiagBanner.BorderBrush  = $bc.ConvertFromString('#5A2E2E')
        $TxtDiagSub.Text = 'Ниже указано, что именно сломано и как это исправить.'
    } elseif ($warnN -gt 0) {
        $TxtDiagSummary.Text = "Есть предупреждения ($warnN)"
        $TxtDiagSummary.Foreground = $bc.ConvertFromString('#D9B066')
        $BdDiagBanner.BorderBrush  = $bc.ConvertFromString('#5A4A28')
        $TxtDiagSub.Text = 'Критичных ошибок нет — обрати внимание на жёлтые пункты, если что-то работает нестабильно.'
    } elseif ($okN -eq 0) {
        $TxtDiagSummary.Text = 'Только справочные сведения'
        $TxtDiagSub.Text = 'В отчёте нет завершённых проверок с оценкой результата.'
        $BdDiagBanner.BorderBrush = $bc.ConvertFromString('#1D2C3A')
    } else {
        $TxtDiagSummary.Text = 'Проблем не найдено'
        $TxtDiagSummary.Foreground = $bc.ConvertFromString($accentText)
        $BdDiagBanner.BorderBrush  = $bc.ConvertFromString('#2B4E40')
        $TxtDiagSub.Text = if ($infoN) { 'Завершённые проверки прошли без замечаний. Подробности — в строках INFO.' } else { 'Все проверки пройдены без замечаний.' }
    }
    $TxtDiagCounts.Text = "OK: $okN  ·  WARN: $warnN  ·  FAIL: $failN"

    if ($infoN) { $TxtDiagCounts.Text += "  ·  INFO: $infoN" }

    foreach ($chk in $rows) {
        $st = [string]$chk.status
        $badgeBg = '#20382E'; $badgeFg = $accentText; $badgeTxt = 'OK'
        if ($st -eq 'WARN') { $badgeBg = '#3B311D'; $badgeFg = '#D9B066'; $badgeTxt = 'WARN' }
        elseif ($st -eq 'FAIL') { $badgeBg = '#3D2224'; $badgeFg = '#F69A9A'; $badgeTxt = 'FAIL' }
        elseif ($st -eq 'INFO') { $badgeBg = '#1D2C3A'; $badgeFg = '#7FB3D5'; $badgeTxt = 'INFO' }

        $card = New-Object System.Windows.Controls.Border
        $card.Background = $bc.ConvertFromString('#14161B')
        $card.BorderBrush = $bc.ConvertFromString('#262A33')
        $card.BorderThickness = New-Object System.Windows.Thickness(1)
        $card.CornerRadius = New-Object System.Windows.CornerRadius(6)
        $card.Padding = New-Object System.Windows.Thickness(10, 8, 10, 8)
        $card.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)

        $sp = New-Object System.Windows.Controls.StackPanel

        $hdrGrid = New-Object System.Windows.Controls.Grid
        $col0 = New-Object System.Windows.Controls.ColumnDefinition; $col0.Width = [System.Windows.GridLength]::Auto
        $col1 = New-Object System.Windows.Controls.ColumnDefinition; $col1.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
        [void]$hdrGrid.ColumnDefinitions.Add($col0)
        [void]$hdrGrid.ColumnDefinitions.Add($col1)

        $badge = New-Object System.Windows.Controls.Border
        $badge.Background = $bc.ConvertFromString($badgeBg)
        $badge.CornerRadius = New-Object System.Windows.CornerRadius(4)
        $badge.Padding = New-Object System.Windows.Thickness(7, 2, 7, 2)
        $badge.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
        $badge.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $tbBadge = New-Object System.Windows.Controls.TextBlock
        $tbBadge.Text = $badgeTxt
        $tbBadge.FontSize = 12
        $tbBadge.FontWeight = [System.Windows.FontWeights]::Bold
        $tbBadge.Foreground = $bc.ConvertFromString($badgeFg)
        $badge.Child = $tbBadge
        [System.Windows.Controls.Grid]::SetColumn($badge, 0)
        [void]$hdrGrid.Children.Add($badge)

        $tbTitle = New-Object System.Windows.Controls.TextBlock
        $tbTitle.Text = [string]$chk.title
        $tbTitle.FontSize = 13
        $tbTitle.FontWeight = [System.Windows.FontWeights]::SemiBold
        $tbTitle.Foreground = $bc.ConvertFromString('#F1F3F5')
        $tbTitle.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $tbTitle.TextWrapping = [System.Windows.TextWrapping]::Wrap
        [System.Windows.Controls.Grid]::SetColumn($tbTitle, 1)
        [void]$hdrGrid.Children.Add($tbTitle)

        [void]$sp.Children.Add($hdrGrid)

        if (-not [string]::IsNullOrWhiteSpace([string]$chk.detail)) {
            $tbDet = New-Object System.Windows.Controls.TextBlock
            $tbDet.Text = [string]$chk.detail
            $tbDet.FontSize = 12
            $tbDet.Foreground = $bc.ConvertFromString('#B5BAC4')
            $tbDet.Margin = New-Object System.Windows.Thickness(0, 4, 0, 0)
            $tbDet.TextWrapping = [System.Windows.TextWrapping]::Wrap
            [void]$sp.Children.Add($tbDet)
        }

        if (-not [string]::IsNullOrWhiteSpace([string]$chk.fix)) {
            $fixBd = New-Object System.Windows.Controls.Border
            $fixBd.Background = $bc.ConvertFromString('#1C2028')
            $fixBd.CornerRadius = New-Object System.Windows.CornerRadius(4)
            $fixBd.Padding = New-Object System.Windows.Thickness(8, 5, 8, 5)
            $fixBd.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0)
            $tbFix = New-Object System.Windows.Controls.TextBlock
            $tbFix.Text = "Что сделать: $([string]$chk.fix)"
            $tbFix.FontSize = 12
            $tbFix.Foreground = $bc.ConvertFromString($badgeFg)
            $tbFix.TextWrapping = [System.Windows.TextWrapping]::Wrap
            $fixBd.Child = $tbFix
            [void]$sp.Children.Add($fixBd)
        }

        $card.Child = $sp
        [void]$PnlDiagItems.Children.Add($card)
    }

    $script:DiagSendState = @{ Ps = $null; Ar = $null; Timer = $null }
    $dlg.Add_Closed({
        if ($null -ne $script:DiagSendState.Timer) {
            try { $script:DiagSendState.Timer.Stop() } catch {}
            $script:DiagSendState.Timer = $null
        }
        if ($null -ne $script:DiagSendState.Ps) {
            try { $script:DiagSendState.Ps.Dispose() } catch {}
            $script:DiagSendState.Ps = $null
            $script:DiagSendState.Ar = $null
        }
    })

    $readReport = {
        try {
            return Read-Z2MatchingDiagText $txtPath $data.run_id
        } catch {
            $TxtDiagHint.Text = $_.Exception.Message
            $TxtDiagHint.Foreground = $bc.ConvertFromString('#D9B066')
            return $null
        }
    }
    $BtnDiagCopy.Add_Click({
        $rawRep = & $readReport
        if (-not $rawRep) { return }
        try {
            Set-Clipboard -Value $rawRep -ErrorAction Stop
            $TxtDiagHint.Text = 'Отчёт скопирован в буфер обмена (Ctrl+V).'
            $TxtDiagHint.Foreground = $bc.ConvertFromString($accentText)
        } catch {
            $TxtDiagHint.Text = 'Не удалось скопировать в буфер — открой .txt вручную.'
            $TxtDiagHint.Foreground = $bc.ConvertFromString('#D9B066')
        }
    })
    if ($null -ne $BtnDiagSend) {
        if (-not (Get-Z2DiagSendSummary $rows).Count) {
            $BtnDiagSend.IsEnabled = $false
            $TxtDiagHint.Text = 'В этом отчёте нет результатов для отправки. Запусти диагностику повторно.'
        }
        $BtnDiagSend.Add_Click({
            if ($null -ne $script:DiagSendState.Ps) { return }
            $summary = Get-Z2DiagSendSummary $rows
            if (-not $summary.Count) { return }
            $summary['symptoms'] = @($symChecks | Where-Object { $_.Ctrl.IsChecked } | ForEach-Object { $_.Tag })
            $verStr = if ($data.version) { [string]$data.version } else { '' }
            if (-not $verStr) {
                $vf = Join-Path $Root 'utils\version.txt'
                if (Test-Path -LiteralPath $vf) { $verStr = ([string](Get-Content -LiteralPath $vf -TotalCount 1 -Encoding UTF8 -ErrorAction SilentlyContinue)).Trim() }
            }
            if (-not $verStr) { $verStr = '?' }
            $osBuild = ''
            try { $osBuild = [string][System.Environment]::OSVersion.Version.Build } catch {}
            $payloadObj = [ordered]@{ app = 'zapret2-kotek'; ver = $verStr; os = "Win-$osBuild"; event = 'diag'; detail = $summary }
            $rawRep = $payloadObj | ConvertTo-Json -Compress -Depth 4
            $previewRep = $payloadObj | ConvertTo-Json -Depth 4
            if (Get-Command Show-Z2MessageDialog -ErrorAction SilentlyContinue) {
                $confirmSend = Show-Z2MessageDialog -Owner $dlg -Title 'Отправить эти данные разработчику?' -Message $previewRep -Kind 'Question' -Buttons 'YesNo' -AccentHex $accent -CloseResult 'No'
                if ($confirmSend -ne 'Yes') { return }
            } elseif ([Windows.MessageBox]::Show($dlg, $previewRep, 'Отправить эти данные разработчику?', 'YesNo', 'Question', 'No') -ne 'Yes') { return }
            $telPath = Join-Path $Root 'utils\telemetry_helper.ps1'
            if (-not (Test-Path -LiteralPath $telPath -PathType Leaf)) {
                $TxtDiagHint.Text = 'Модуль отправки отчётов не найден.'
                $TxtDiagHint.Foreground = $bc.ConvertFromString('#D9B066')
                return
            }
            $BtnDiagSend.IsEnabled = $false
            $TxtDiagHint.Text = 'Отправляю отчёт...'
            $TxtDiagHint.Foreground = $bc.ConvertFromString('#9CA3AF')
            try {
                $psSend = [powershell]::Create()
                [void]$psSend.AddScript({
                    param($TelFile, $RootDir, $Payload)
                    . $TelFile
                    $epLocal = Get-Z2TelemetryEndpoint $RootDir
                    if (-not $epLocal) { return @{ Sent = $false; Reason = 'no_endpoint' } }
                    $ok = [bool](Send-Z2TelemetryEvent -RootPath $RootDir -Event 'diag' -Detail $Payload -ManualDiag)
                    $reason = if ($script:Z2LastTelemetryReason) { [string]$script:Z2LastTelemetryReason } else { '' }
                    return @{ Sent = $ok; Reason = $reason }
                }).AddArgument($telPath).AddArgument($Root).AddArgument($rawRep)
                $arSend = $psSend.BeginInvoke()
                $tSend = New-Object System.Windows.Threading.DispatcherTimer
                $tSend.Interval = [TimeSpan]::FromMilliseconds(120)
                $tSend.Tag = @{ Btn = $BtnDiagSend; Hint = $TxtDiagHint; Bc = $bc; AccentText = $accentText }
                $script:DiagSendState.Ps = $psSend
                $script:DiagSendState.Ar = $arSend
                $script:DiagSendState.Timer = $tSend
                $tSend.Add_Tick({
                    param($s, $e)
                    $st = $script:DiagSendState
                    if ($null -eq $st.Ps -or $null -eq $st.Ar) { try { $s.Stop() } catch {}; return }
                    if (-not $st.Ar.IsCompleted) { return }
                    try { $s.Stop() } catch {}
                    $ctx = $s.Tag
                    $res = $null
                    try { $res = $st.Ps.EndInvoke($st.Ar) | Select-Object -Last 1 } catch {}
                    try { $st.Ps.Dispose() } catch {}
                    $st.Ps = $null; $st.Ar = $null; $st.Timer = $null
                    $ctx.Btn.IsEnabled = $true
                    if ($null -ne $res -and $res.Sent) {
                        $ctx.Hint.Text = 'Обезличенный отчёт отправлен разработчику — спасибо!'
                        $ctx.Hint.Foreground = $ctx.Bc.ConvertFromString($ctx.AccentText)
                    } elseif ($null -ne $res -and $res.Reason -eq 'rate_limit') {
                        $ctx.Hint.Text = 'Отчёт уже отправлялся недавно — подожди 30 секунд.'
                        $ctx.Hint.Foreground = $ctx.Bc.ConvertFromString('#D9B066')
                    } else {
                        $ctx.Hint.Text = 'Не удалось подтвердить отправку. Повтори попытку позже.'
                        $ctx.Hint.Foreground = $ctx.Bc.ConvertFromString('#D9B066')
                    }
                })
                $tSend.Start()
            } catch {
                $BtnDiagSend.IsEnabled = $true
                $TxtDiagHint.Text = 'Не удалось подтвердить отправку. Повтори попытку позже.'
                $TxtDiagHint.Foreground = $bc.ConvertFromString('#D9B066')
            }
        })
    }
    $BtnDiagOpenTxt.Add_Click({
        if (-not (& $readReport)) { return }
        try {
            Start-Process notepad.exe -ArgumentList "`"$txtPath`"" -ErrorAction Stop
        } catch {
            [void](Show-Z2MessageDialog -Owner $dlg -Title 'Ошибка' -Message "Не удалось открыть файл отчёта:`n$($_.Exception.Message)" -Kind Error -Buttons OK -AccentHex $accent)
        }
    })
    $BtnDiagClose.Add_Click({ $dlg.Close() })

    [void]$dlg.ShowDialog()
    return $true
}
