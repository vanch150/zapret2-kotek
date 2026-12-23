# Zapret2 Kotek — Built-in Modal Browser QUIC/DoH Selector (utils/gui_browser_dialog.ps1)

function Show-Z2BrowserDialog([string]$Root, $OwnerWin, [string]$AccentHex = '#9FC7B8') {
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
    $bhPath = Join-Path $Root 'utils\browser_helper.ps1'
    if (-not (Test-Path -LiteralPath $bhPath)) { return $false }
    . $bhPath -Root $Root

    $dlgXamlStr = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Режим совместимости (без QUIC) — Zapret2 Kotek"
        Width="580" Height="460" MinWidth="540" MinHeight="380"
        WindowStartupLocation="CenterOwner" ResizeMode="CanResize"
        Background="#131417" Foreground="#D4D7DD" FontFamily="Segoe UI Variable, Segoe UI, Arial">
    <Window.Resources>
        <!--Z2STYLES-->
    </Window.Resources>

    <Grid Margin="18,16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Grid.Row="0" Margin="0,0,0,12">
            <TextBlock Text="Выбери браузеры для отключения QUIC (HTTP/3)" FontSize="16" FontWeight="SemiBold" Foreground="#F1F3F5"/>
            <TextBlock Text="Отключает QUIC (HTTP/3) и переводит браузер на стабильный TCP 443. После изменения перезапусти браузер." FontSize="12" Foreground="#9CA3AF" Margin="0,4,0,0" TextWrapping="Wrap"/>
        </StackPanel>

        <Border Grid.Row="1" Background="{StaticResource SurfaceCardBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="12" Padding="8">
            <Grid>
                <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                    <StackPanel x:Name="PnlBrowserItems"/>
                </ScrollViewer>
                <TextBlock x:Name="TxtBrowserEmpty" Margin="16,0" Text="Установленные браузеры (Chrome, Edge, Firefox, Яндекс, Brave, Vivaldi, Opera) не найдены." Foreground="#8A91A0" FontSize="13" HorizontalAlignment="Center" VerticalAlignment="Center" TextWrapping="Wrap" Visibility="Collapsed"/>
            </Grid>
        </Border>

        <TextBlock x:Name="TxtBrowserHint" Grid.Row="2" Text="" FontSize="12" Foreground="#9CA3AF" Margin="2,8,2,8" TextWrapping="Wrap"/>

        <Grid Grid.Row="3">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0" Orientation="Horizontal">
                <Button x:Name="BtnBrApply" Content="Применить выбранные" Style="{StaticResource Z2DlgPrimaryBtn}" Margin="0,0,8,0"/>
                <Button x:Name="BtnBrRevert" Content="Сбросить выбранные" Style="{StaticResource Z2DlgSecBtn}"/>
            </StackPanel>
            <Button x:Name="BtnBrClose" Grid.Column="2" Content="Закрыть" Style="{StaticResource Z2DlgSecBtn}" IsCancel="True"/>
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

    $PnlBrowserItems = $dlg.FindName('PnlBrowserItems')
    $TxtBrowserEmpty = $dlg.FindName('TxtBrowserEmpty')
    $TxtBrowserHint  = $dlg.FindName('TxtBrowserHint')
    $BtnBrApply      = $dlg.FindName('BtnBrApply')
    $BtnBrRevert     = $dlg.FindName('BtnBrRevert')
    $BtnBrClose      = $dlg.FindName('BtnBrClose')

    $bc = New-Object System.Windows.Media.BrushConverter
    $checkMap = @{}
    $brState = [PSCustomObject]@{ Changed = $false }

    $renderBrowsers = {
        $PnlBrowserItems.Children.Clear()
        $list = Get-Z2BrowserStates
        $TxtBrowserEmpty.Visibility = if ($list.Count -eq 0) { 'Visible' } else { 'Collapsed' }
        foreach ($b in $list) {
            if (-not $checkMap.ContainsKey($b.Id)) {
                $checkMap[$b.Id] = ($b.Kind -ne 'manual')
            }
            $row = New-Object System.Windows.Controls.Border
            $row.Background = $dlg.Resources['SurfaceSubtleBrush']
            $row.BorderThickness = New-Object System.Windows.Thickness(0)
            $row.CornerRadius = New-Object System.Windows.CornerRadius(8)
            $row.Padding = New-Object System.Windows.Thickness(12, 9, 12, 9)
            $row.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)

            if ($b.Kind -eq 'manual') {
                $sp = New-Object System.Windows.Controls.StackPanel
                $tb1 = New-Object System.Windows.Controls.TextBlock
                $tb1.Text = "$($b.Name)  (ручная настройка)"
                $tb1.FontSize = 13
                $tb1.Foreground = $bc.ConvertFromString('#D4D7DD')
                $tb2 = New-Object System.Windows.Controls.TextBlock
                $tb2.Text = "Opera не читает политики реестра Windows. Открой $($b.ManualTip) и выбери Disabled."
                $tb2.FontSize = 12
                $tb2.Foreground = $bc.ConvertFromString('#9CA3AF')
                $tb2.Margin = New-Object System.Windows.Thickness(0, 2, 0, 0)
                $tb2.TextWrapping = [System.Windows.TextWrapping]::Wrap
                [void]$sp.Children.Add($tb1)
                [void]$sp.Children.Add($tb2)
                $row.Child = $sp
            } else {
                $cb = New-Object System.Windows.Controls.CheckBox
                $cb.Style = $dlg.Resources['Z2DlgCheckBox']
                $cb.IsChecked = [bool]$checkMap[$b.Id]
                $cb.Tag = $b.Id
                $cb.Cursor = [System.Windows.Input.Cursors]::Hand
                $sp = New-Object System.Windows.Controls.StackPanel
                $tb1 = New-Object System.Windows.Controls.TextBlock
                $tb1.Text = $b.Name
                $tb1.FontSize = 13
                $tb1.FontWeight = [System.Windows.FontWeights]::SemiBold
                $tb1.Foreground = $bc.ConvertFromString('#F1F3F5')
                $tb2 = New-Object System.Windows.Controls.TextBlock
                $tb2.TextWrapping = [System.Windows.TextWrapping]::Wrap
                $tb2.Text = "Текущий статус: $($b.StatusText)"
                $tb2.FontSize = 12
                $tb2.Foreground = if ($b.Applied) { $bc.ConvertFromString($accentText) } else { $bc.ConvertFromString('#9CA3AF') }
                $tb2.Margin = New-Object System.Windows.Thickness(0, 2, 0, 0)
                [void]$sp.Children.Add($tb1)
                [void]$sp.Children.Add($tb2)
                $cb.Content = $sp
                $cb.Add_Click({
                    param($s, $e)
                    $checkMap[[string]$s.Tag] = [bool]$s.IsChecked
                })
                $row.Child = $cb
            }
            [void]$PnlBrowserItems.Children.Add($row)
        }
    }

    $BtnBrApply.Add_Click({
        $sel = New-Object System.Collections.Generic.List[string]
        foreach ($k in $checkMap.Keys) { if ($checkMap[$k]) { $sel.Add([string]$k) } }
        if ($sel.Count -eq 0) {
            $TxtBrowserHint.Text = 'Отметь хотя бы один браузер галочкой.'
            $TxtBrowserHint.Foreground = $bc.ConvertFromString('#D9B066')
            return
        }

        $setQuic = $true
        $setDoh  = $false
        try {
            $applied = @(Enable-BrowserFix $sel.ToArray() $Root $setQuic $setDoh | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
            if ($applied.Count -gt 0) { $brState.Changed = $true }
            if ($applied.Count -gt 0) {
                $TxtBrowserHint.Text = "QUIC отключён для: $($applied -join ', '). Перезапусти браузер."
                $TxtBrowserHint.Foreground = $bc.ConvertFromString($accentText)
            } else {
                $TxtBrowserHint.Text = 'Не удалось применить политики (проверь права администратора).'
                $TxtBrowserHint.Foreground = $bc.ConvertFromString('#D97777')
            }
        } catch {
            $TxtBrowserHint.Text = "Ошибка применения политик: $($_.Exception.Message)"
            $TxtBrowserHint.Foreground = $bc.ConvertFromString('#D97777')
        }
        & $renderBrowsers
    })

    $BtnBrRevert.Add_Click({
        $sel = New-Object System.Collections.Generic.List[string]
        foreach ($k in $checkMap.Keys) { if ($checkMap[$k]) { $sel.Add([string]$k) } }
        if ($sel.Count -eq 0) {
            $TxtBrowserHint.Text = 'Отметь хотя бы один браузер галочкой.'
            $TxtBrowserHint.Foreground = $bc.ConvertFromString('#D9B066')
            return
        }
        try {
            $cnt = Disable-BrowserFix $true $sel.ToArray() $Root $true $false
            if (-not $script:Z2LastBrowserOpOk) {
                $TxtBrowserHint.Text = 'Не удалось сбросить политики браузеров (проверь снимок или права администратора).'
                $TxtBrowserHint.Foreground = $bc.ConvertFromString('#D97777')
            } else {
                if ($cnt -gt 0) { $brState.Changed = $true }
                $TxtBrowserHint.Text = if ($cnt -gt 0) { 'Политики сброшены к стандартным. Перезапусти браузер.' } else { 'В выбранных браузерах политик Zapret2 не было.' }
                $TxtBrowserHint.Foreground = $bc.ConvertFromString('#9CA3AF')
            }
        } catch {
            $TxtBrowserHint.Text = "Ошибка сброса политик: $($_.Exception.Message)"
            $TxtBrowserHint.Foreground = $bc.ConvertFromString('#D97777')
        }
        & $renderBrowsers
    })

    $BtnBrClose.Add_Click({ $dlg.Close() })

    & $renderBrowsers
    [void]$dlg.ShowDialog()
    return $brState.Changed
}
