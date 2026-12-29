# Zapret2 Kotek — Dark WPF Message Dialog (utils/gui_msg_dialog.ps1)

function Show-Z2MessageDialog {
    param(
        $Owner = $null,
        [string]$Title = 'Zapret2 Kotek',
        [string]$Message = '',
        [ValidateSet('Info','Warning','Error','Question')][string]$Kind = 'Info',
        [ValidateSet('OK','YesNo')][string]$Buttons = 'OK',
        [string]$AccentHex = '#9FC7B8',
        [string]$CloseResult = '',
        [ValidateSet('Yes','No','None')][string]$DefaultResult = 'Yes'
    )

    try { Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue } catch {}
    try { Add-Type -AssemblyName PresentationCore -ErrorAction SilentlyContinue } catch {}
    try { Add-Type -AssemblyName WindowsBase -ErrorAction SilentlyContinue } catch {}

    if (-not (Get-Command Get-Z2DialogStyles -ErrorAction SilentlyContinue)) {
        $commonPath = Join-Path $PSScriptRoot 'common.ps1'
        if (Test-Path -LiteralPath $commonPath) { . $commonPath }
    }

    $pal        = Get-Z2AccentPalette $AccentHex
    $accent     = $pal.Accent
    $badgeColor = $pal.Text
    $badgeBg    = $pal.Soft
    $badgeText  = 'i'
    if ($Kind -eq 'Error') {
        $badgeColor = '#E06C75'
        $badgeBg    = '#3A2024'
        $badgeText  = '!'
    } elseif ($Kind -eq 'Warning') {
        $badgeColor = '#D9B066'
        $badgeBg    = '#382F1E'
        $badgeText  = '!'
    } elseif ($Kind -eq 'Question') {
        $badgeColor = $pal.Text
        $badgeBg    = $pal.Soft
        $badgeText  = '?'
    }

    $dlgXamlStr = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Zapret2 Kotek"
        Width="480" SizeToContent="Height" MinWidth="380" MaxWidth="560"
        WindowStartupLocation="CenterScreen" ResizeMode="NoResize"
        Background="#121316" Foreground="#D4D7DD" FontFamily="Segoe UI Variable, Segoe UI, Arial">
    <Window.Resources>
        <!--Z2STYLES-->
    </Window.Resources>

    <Border Margin="14" Background="{StaticResource SurfaceCardBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="12" Padding="18,16">
        <Grid>
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>

            <Grid Grid.Row="0" Margin="0,0,0,16">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>

                <Border x:Name="BdMsgBadge" Grid.Column="0" Width="34" Height="34" CornerRadius="10"
                        Background="__BADGE_BG__" BorderThickness="0"
                        VerticalAlignment="Top" Margin="0,2,14,0">
                    <TextBlock x:Name="TxtMsgBadge" Text="__BADGE_TXT__" Foreground="__BADGE_FG__"
                               FontSize="16" FontWeight="Bold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>

                <ScrollViewer Grid.Column="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" MaxHeight="340">
                    <TextBlock x:Name="TxtMsgBody" Text="" Foreground="#D4D7DD" FontSize="13" LineHeight="19"
                               TextWrapping="Wrap" VerticalAlignment="Center"/>
                </ScrollViewer>
            </Grid>

            <StackPanel Grid.Row="1" Orientation="Horizontal" HorizontalAlignment="Right">
                <Button x:Name="BtnMsgNo" Content="Нет" Style="{StaticResource Z2DlgSecBtn}" MinWidth="88" Margin="0,0,8,0" Visibility="Collapsed"/>
                <Button x:Name="BtnMsgYesOk" Content="OK" Style="{StaticResource Z2DlgPrimaryBtn}" MinWidth="88"/>
            </StackPanel>
        </Grid>
    </Border>
</Window>
'@

    $dlgXamlStr = $dlgXamlStr.Replace('<!--Z2STYLES-->', (Get-Z2DialogStyles $accent)).Replace('__BADGE_BG__', $badgeBg).Replace('__BADGE_FG__', $badgeColor).Replace('__BADGE_TXT__', $badgeText)

    [xml]$xmlDoc = $dlgXamlStr
    $reader = New-Object System.Xml.XmlNodeReader $xmlDoc
    $dlg = $null
    try {
        $dlg = [Windows.Markup.XamlReader]::Load($reader)
    } finally {
        $reader.Close()
    }

    $dlg.Title = if ([string]::IsNullOrWhiteSpace($Title)) { 'Zapret2 Kotek' } else { $Title }
    Set-Z2DialogChrome -Dialog $dlg -OwnerWin $Owner

    $TxtMsgBody  = $dlg.FindName('TxtMsgBody')
    $BtnMsgNo    = $dlg.FindName('BtnMsgNo')
    $BtnMsgYesOk = $dlg.FindName('BtnMsgYesOk')

    $TxtMsgBody.Text = $Message

    $resState = [PSCustomObject]@{
        Result = if ($CloseResult) { $CloseResult } elseif ($Buttons -eq 'YesNo') { 'No' } else { 'OK' }
    }

    if ($Buttons -eq 'YesNo') {
        $BtnMsgYesOk.Content   = 'Да'
        $BtnMsgYesOk.IsDefault = $DefaultResult -eq 'Yes'
        $BtnMsgNo.IsDefault    = $DefaultResult -eq 'No'
        $BtnMsgNo.Visibility   = 'Visible'
        if ($CloseResult -eq 'Cancel') {
            $BtnMsgNo.IsCancel = $false
            $dlg.Add_PreviewKeyDown({
                param($s, $e)
                if ($e.Key -eq [System.Windows.Input.Key]::Escape) {
                    $e.Handled = $true
                    $s.Close()
                }
            })
        } else {
            $BtnMsgNo.IsCancel = $true
        }
        $BtnMsgYesOk.Add_Click({
            $resState.Result = 'Yes'
            $dlg.Close()
        })
        $BtnMsgNo.Add_Click({
            $resState.Result = 'No'
            $dlg.Close()
        })
    } else {
        $BtnMsgYesOk.Content   = 'OK'
        $BtnMsgYesOk.IsDefault = $true
        $BtnMsgYesOk.IsCancel  = $true
        $BtnMsgNo.Visibility   = 'Collapsed'
        $BtnMsgYesOk.Add_Click({
            $resState.Result = 'OK'
            $dlg.Close()
        })
    }

    [void]$dlg.ShowDialog()
    return $resState.Result
}
