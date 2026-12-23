# Zapret2 Kotek — WinDivert Interface Selector (utils/gui_nlm_dialog.ps1)

function Show-Z2NlmDialog([string]$Root, $OwnerWin, [string]$AccentHex = '#9FC7B8') {
    if (-not (Get-Command Get-Z2DialogStyles -ErrorAction SilentlyContinue)) {
        $commonPath = Join-Path $Root 'utils\common.ps1'
        if (Test-Path -LiteralPath $commonPath) { . $commonPath }
    }
    $nlmHelperPath = Join-Path $Root 'utils\nlm_helper.ps1'
    if (Test-Path -LiteralPath $nlmHelperPath) {
        try { . $nlmHelperPath -Root $Root } catch {
            [void](Show-Z2MessageDialog $OwnerWin 'Ошибка модуля VPN' $_.Exception.Message 'Error')
            return $false
        }
    }

    $pal       = Get-Z2AccentPalette $AccentHex
    $accent    = $pal.Accent
    $flagFile  = Join-Path $Root 'utils\vpn_ifidx.enabled'
    $custFile  = Join-Path $Root 'utils\vpn_ifidx.custom'
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)

    $allAds = if (Get-Command Get-Z2NetAdaptersInfo -ErrorAction SilentlyContinue) { @(Get-Z2NetAdaptersInfo) } else { @() }

    $customSet = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    $hasCustom = (Test-Path -LiteralPath $custFile)
    if ($hasCustom) {
        foreach ($l in (Get-Content -LiteralPath $custFile -Encoding UTF8 -ErrorAction SilentlyContinue)) {
            $t = $l.Trim()
            if ($t -and -not $t.StartsWith('#')) { [void]$customSet.Add($t) }
        }
    }

    $dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Совместимость с VPN — адаптеры"
        Width="580" Height="480" MinWidth="480" MinHeight="380"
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
        </Grid.RowDefinitions>
        <StackPanel Grid.Row="0" Margin="0,0,0,10">
            <TextBlock Text="На каких адаптерах работает обход?" FontSize="16" FontWeight="SemiBold" Foreground="#F1F3F5"/>
            <TextBlock Text="Отмеченные адаптеры (Ethernet, Wi-Fi, PPPoE, ExitLag) идут через обход. Снятые (WARP, Happ, WireGuard, Radmin и др.) исключаются — основной интернет и VPN не мешают друг другу." FontSize="12" Foreground="#9CA3AF" Margin="0,4,0,0" TextWrapping="Wrap"/>
        </StackPanel>
        <Border Grid.Row="1" Background="{StaticResource SurfaceCardBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="12" Padding="8">
            <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                <StackPanel x:Name="PnlNlmItems"/>
            </ScrollViewer>
        </Border>
        <Grid Grid.Row="2" Margin="0,12,0,0">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Button x:Name="BtnNlmAutoSelect" Grid.Column="0" Content="Авто (физ. карты + PPPoE)" Style="{StaticResource Z2DlgSecBtn}" FontSize="12"/>
            <StackPanel Grid.Column="2" Orientation="Horizontal">
                <Button x:Name="BtnNlmCancel" Content="Отмена" Style="{StaticResource Z2DlgSecBtn}" IsCancel="True" Margin="0,0,8,0"/>
                <Button x:Name="BtnNlmSave" Content="Применить" Style="{StaticResource Z2DlgPrimaryBtn}"/>
            </StackPanel>
        </Grid>
    </Grid>
</Window>
'@

    $dlgXaml = $dlgXaml.Replace('<!--Z2STYLES-->', (Get-Z2DialogStyles $accent))
    [xml]$dx = $dlgXaml
    $dr = New-Object System.Xml.XmlNodeReader $dx
    $dlg = $null
    try { $dlg = [Windows.Markup.XamlReader]::Load($dr) } finally { $dr.Close() }
    Set-Z2DialogChrome -Dialog $dlg -OwnerWin $OwnerWin

    $PnlItems   = $dlg.FindName('PnlNlmItems')
    $BtnAuto    = $dlg.FindName('BtnNlmAutoSelect')
    $BtnCancel  = $dlg.FindName('BtnNlmCancel')
    $BtnSave    = $dlg.FindName('BtnNlmSave')
    $bc         = New-Object System.Windows.Media.BrushConverter
    $state      = @{ Saved = $false }
    $rowChecks  = New-Object System.Collections.Generic.List[object]

    if (-not $allAds) {
        $notice = New-Object Windows.Controls.TextBlock
        $notice.Text = 'Сетевые адаптеры не найдены. Проверь подключение и открой окно снова.'
        $notice.TextWrapping = 'Wrap'
        $notice.Foreground = $bc.ConvertFromString('#D9B066')
        [void]$PnlItems.Children.Add($notice)
        $BtnSave.IsEnabled = $false
        $BtnAuto.IsEnabled = $false
    }
    foreach ($ad in $allAds) {
        $isChecked = if ($hasCustom) {
            ($ad.Guid -and $customSet.Contains($ad.Guid)) -or ($ad.Name -and $customSet.Contains($ad.Name))
        } else {
            [bool]$ad.DefaultAllow
        }
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Style = $dlg.Resources['Z2DlgCheckBox']
        $stTxt = if ($ad.Status -eq 'Up') { 'Активен' } else { 'Отключён' }
        $cbText = New-Object System.Windows.Controls.TextBlock
        $cbText.Text = "$($ad.Name)  [$($ad.KindLabel) · $stTxt · ifIdx=$($ad.IfIndex)]`n$($ad.Desc)"
        $cbText.TextWrapping = [System.Windows.TextWrapping]::Wrap
        $cb.Content = $cbText
        $cb.IsChecked = $isChecked
        $cb.Foreground = if ($ad.DefaultAllow) { $bc.ConvertFromString('#E5E7EB') } else { $bc.ConvertFromString('#9CA3AF') }
        $cb.FontSize = 13
        $cb.Margin = New-Object System.Windows.Thickness(6, 5, 6, 5)
        $cb.Tag = $ad
        [void]$PnlItems.Children.Add($cb)
        $rowChecks.Add($cb)
    }

    $BtnAuto.Add_Click({
        foreach ($cb in $rowChecks) {
            $cb.IsChecked = [bool]$cb.Tag.DefaultAllow
        }
    })

    $BtnCancel.Add_Click({ $dlg.Close() })

    $BtnSave.Add_Click({
        $picked = New-Object System.Collections.Generic.List[string]
        $matchesDefault = $true
        foreach ($cb in $rowChecks) {
            $a = $cb.Tag
            $chk = [bool]$cb.IsChecked
            if ($chk -ne [bool]$a.DefaultAllow) { $matchesDefault = $false }
            if ($chk) {
                $key = if ($a.Guid) { $a.Guid } else { $a.Name }
                if ($key) { $picked.Add($key) }
            }
        }
        try {
            if ($picked.Count -eq 0) {
                if (Get-Command Show-Z2MessageDialog -ErrorAction SilentlyContinue) {
                    $ansEmpty = Show-Z2MessageDialog -Owner $dlg -Title 'Отключение фильтра VPN' -Message "Не выбран ни один адаптер.`r`nЭто полностью выключит исключение VPN из WinDivert.`r`n`r`nПродолжить?" -Kind 'Warning' -Buttons 'YesNo' -CloseResult 'No' -AccentHex $accent
                    if ($ansEmpty -ne 'Yes') { return }
                }
                if (Get-Command Clear-Z2VpnIfIdxFilter -ErrorAction SilentlyContinue) { Clear-Z2VpnIfIdxFilter $Root }
            } else {
                foreach ($lf in @('utils\nlm_auto.enabled', 'utils\nlm_filter.enabled', 'utils\nlm_filter.names')) {
                    $lfp = Join-Path $Root $lf
                    if (Test-Path -LiteralPath $lfp) { Remove-Item -LiteralPath $lfp -Force -ErrorAction Stop }
                }
                [System.IO.File]::WriteAllText($flagFile, "1`r`n", $utf8NoBom)
                if ($matchesDefault) {
                    if (Test-Path -LiteralPath $custFile) { Remove-Item -LiteralPath $custFile -Force -ErrorAction Stop }
                } else {
                    [System.IO.File]::WriteAllLines($custFile, $picked.ToArray(), $utf8NoBom)
                }
                if (Get-Command Update-Z2VpnIfIdxFilter -ErrorAction SilentlyContinue) {
                    $updRes = Update-Z2VpnIfIdxFilter $Root
                    if ($null -eq $updRes -or -not $updRes.Ok) {
                        if (Get-Command Show-Z2MessageDialog -ErrorAction SilentlyContinue) {
                            [void](Show-Z2MessageDialog -Owner $dlg -Title 'Ошибка применения фильтра' -Message 'Не удалось обновить фильтр исключения VPN. Проверь права доступа и выбранные адаптеры.' -Kind 'Error' -Buttons 'OK' -AccentHex $accent)
                        }
                        return
                    }
                }
            }
        } catch {
            [void](Show-Z2MessageDialog $dlg 'Ошибка сохранения фильтра' $_.Exception.Message 'Error')
            return
        }
        $state.Saved = $true
        $dlg.Close()
    })

    [void]$dlg.ShowDialog()
    return [bool]$state.Saved
}
