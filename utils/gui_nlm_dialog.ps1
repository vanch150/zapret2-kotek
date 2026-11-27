# Zapret2 Kotek — WinDivert Interface Selector (utils/gui_nlm_dialog.ps1)

function Show-Z2NlmDialog([string]$Root, $OwnerWin, [string]$AccentHex = '#9FC7B8') {
    if (-not (Get-Command Get-Z2DialogStyles -ErrorAction SilentlyContinue)) {
        $commonPath = Join-Path $Root 'utils\common.ps1'
        if (Test-Path -LiteralPath $commonPath) { . $commonPath }
    }
    $nlmHelperPath = Join-Path $Root 'utils\nlm_helper.ps1'
    if (Test-Path -LiteralPath $nlmHelperPath) {
        try { . $nlmHelperPath -Root $Root } catch {}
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
        Title="Сетевые интерфейсы (WinDivert) — Zapret2 Kotek"
        Width="580" Height="480" MinWidth="480" MinHeight="380"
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
        </Grid.RowDefinitions>
        <StackPanel Grid.Row="0" Margin="0,0,0,10">
            <TextBlock Text="На каких интерфейсах работает обход Zapret2?" FontSize="16" FontWeight="SemiBold" Foreground="#F1F3F5"/>
            <TextBlock Text="Отмеченные галочкой адаптеры (Ethernet, Wi-Fi, PPPoE, ExitLag) идут через обход. Снятые (WARP, Happ, WireGuard, Radmin и т.д.) полностью исключаются на уровне пакетов — основной интернет работает 24/7 без пауз." FontSize="12" Foreground="#9CA3AF" Margin="0,4,0,0" TextWrapping="Wrap"/>
        </StackPanel>
        <Border Grid.Row="1" Background="#16181D" BorderBrush="#262A33" BorderThickness="1" CornerRadius="10" Padding="8">
            <ScrollViewer VerticalScrollBarVisibility="Auto">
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
                <Button x:Name="BtnNlmCancel" Content="Отмена" Style="{StaticResource Z2DlgSecBtn}" Margin="0,0,8,0"/>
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

    foreach ($ad in $allAds) {
        $isChecked = if ($hasCustom) {
            ($ad.Guid -and $customSet.Contains($ad.Guid)) -or ($ad.Name -and $customSet.Contains($ad.Name))
        } else {
            [bool]$ad.DefaultAllow
        }
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Style = $dlg.Resources['Z2DlgCheckBox']
        $stTxt = if ($ad.Status -eq 'Up') { 'Активен' } else { 'Отключён' }
        $cb.Content = "$($ad.Name)  [$($ad.KindLabel) · $stTxt · ifIdx=$($ad.IfIndex)]`n$($ad.Desc)"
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
        if ($picked.Count -eq 0) {
            if (Get-Command Clear-Z2VpnIfIdxFilter -ErrorAction SilentlyContinue) { Clear-Z2VpnIfIdxFilter $Root }
        } else {
            foreach ($lf in @('utils\nlm_auto.enabled', 'utils\nlm_filter.enabled', 'utils\nlm_filter.names')) {
                $lfp = Join-Path $Root $lf
                if (Test-Path -LiteralPath $lfp) { Remove-Item -LiteralPath $lfp -Force -ErrorAction SilentlyContinue }
            }
            [System.IO.File]::WriteAllText($flagFile, "1`r`n", $utf8NoBom)
            if ($matchesDefault) {
                if (Test-Path -LiteralPath $custFile) { Remove-Item -LiteralPath $custFile -Force -ErrorAction SilentlyContinue }
            } else {
                [System.IO.File]::WriteAllLines($custFile, $picked.ToArray(), $utf8NoBom)
            }
            if (Get-Command Update-Z2VpnIfIdxFilter -ErrorAction SilentlyContinue) {
                [void](Update-Z2VpnIfIdxFilter $Root)
            }
        }
        $state.Saved = $true
        $dlg.Close()
    })

    [void]$dlg.ShowDialog()
    return [bool]$state.Saved
}
