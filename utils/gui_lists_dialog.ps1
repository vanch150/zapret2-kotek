# Zapret2 Kotek — Built-in Modal Domain Lists Editor (utils/gui_lists_dialog.ps1)

function Normalize-Z2Domain([string]$RawInput, [bool]$AllowNegation = $true) {
    if ([string]::IsNullOrWhiteSpace($RawInput)) { return '' }
    $s = $RawInput.Trim().ToLowerInvariant()
    $neg = ''
    if ($s.StartsWith('!')) {
        if (-not $AllowNegation) { return '' }
        $neg = '!'
        $s = $s.Substring(1).Trim()
        if ($s.StartsWith('!')) { return '' }
    }
    $s = $s -replace '^[a-z][a-z0-9+\-.]*://', ''
    $s = $s -replace '^//+', ''
    $s = ($s -split '[/?#]')[0]
    if ($s.Contains('@')) {
        $s = $s.Substring($s.LastIndexOf('@') + 1)
    }
    $s = ($s -split ':')[0]
    $s = $s.Trim().Trim('.')
    if ($s -match '^www\.[^.]+\..+') { $s = $s.Substring(4) }
    if ($s -match '[^\x00-\x7F]') {
        try {
            $s = (New-Object System.Globalization.IdnMapping).GetAscii($s)
        } catch {
            return ''
        }
    }
    if ($s.Length -eq 0 -or $s.Length -gt 253) { return '' }
    if ($s -notmatch '^[a-z0-9]([a-z0-9\-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9\-]*[a-z0-9])?)+$') {
        return ''
    }
    if ($s -match '^\d{1,3}(\.\d{1,3}){3}$') { return '' }
    $labels = $s -split '\.'
    foreach ($lbl in $labels) {
        if ($lbl.Length -gt 63) { return '' }
    }
    $tld = $labels[$labels.Length - 1]
    if ($tld -match '^\d+$') { return '' }
    return ($neg + $s)
}

# A missing file is a new document. Read/decoding failures must not look like an empty list.
function Read-Z2ListText([string]$Path) {
    try {
        return [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false, $true))
    } catch [IO.FileNotFoundException] {
        return $null
    } catch [IO.DirectoryNotFoundException] {
        return $null
    }
}

function Read-Z2ListDocument([string]$Path, [string]$DefaultHeader = '') {
    $text = Read-Z2ListText $Path
    $items = New-Object System.Collections.Generic.List[string]
    $seen = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    foreach ($line in ($text -split '\r\n|\n|\r')) {
        $domain = ($line -replace '#.*$', '').Trim()
        if ($domain -and $seen.Add($domain)) { $items.Add($domain) }
    }
    return [PSCustomObject]@{
        Path = $Path
        DefaultHeader = $DefaultHeader
        Text = $text
        Items = $items
        Changed = $false
        Draft = ''
    }
}

function ConvertTo-Z2ListText($Document) {
    # Preserve comments (including inline notes), blank lines and their position.
    $lines = New-Object System.Collections.Generic.List[string]
    $keep = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    $present = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $Document.Items) { [void]$keep.Add($item) }
    if ($Document.Text) {
        $reader = [IO.StringReader]::new($Document.Text)
        try {
            while ($null -ne ($line = $reader.ReadLine())) {
                $domain = ($line -replace '#.*$', '').Trim()
                if ($domain -and -not $keep.Contains($domain)) { continue }
                if ($domain) { [void]$present.Add($domain) }
                $lines.Add($line)
            }
        } finally { $reader.Dispose() }
    } elseif ($Document.DefaultHeader) {
        $lines.Add($Document.DefaultHeader)
    }
    foreach ($item in $Document.Items) {
        if ($present.Add($item)) { $lines.Add($item) }
    }
    if (-not $lines.Count) { return '' }
    return ($lines -join "`r`n") + "`r`n"
}

function Save-Z2ListDocuments($Documents, [scriptblock]$ResolveConflict) {
    $dirty = @($Documents.Values | Where-Object { $_.Changed })
    $conflicts = @()
    $snapshots = @{}
    foreach ($doc in $dirty) {
        $disk = Read-Z2ListText $doc.Path
        $snapshots[$doc.Path] = $disk
        if (-not [object]::Equals($doc.Text, $disk)) { $conflicts += $doc }
    }
    if ($conflicts.Count) {
        $names = @($conflicts | ForEach-Object { [IO.Path]::GetFileName($_.Path) })
        $choice = & $ResolveConflict ($names -join ', ')
        if ($choice -eq 'Yes') {
            # Read all conflicting files before dropping any in-memory edits.
            $fresh = @{}
            foreach ($doc in $conflicts) {
                $fresh[$doc.Path] = Read-Z2ListDocument $doc.Path $doc.DefaultHeader
            }
            foreach ($doc in $conflicts) {
                $doc.Text = $fresh[$doc.Path].Text
                $doc.Items = $fresh[$doc.Path].Items
                $doc.Changed = $false
            }
            return 'Reloaded'
        }
        if ($choice -ne 'No') { return 'Cancelled' }
    }

    $writes = [ordered]@{}
    $texts = @{}
    $utf8 = [Text.UTF8Encoding]::new($false)
    foreach ($doc in $dirty) {
        $texts[$doc.Path] = ConvertTo-Z2ListText $doc
        $writes[$doc.Path] = $utf8.GetBytes($texts[$doc.Path])
    }
    foreach ($doc in $dirty) {
        if (-not [object]::Equals($snapshots[$doc.Path], (Read-Z2ListText $doc.Path))) {
            throw "Файл $([IO.Path]::GetFileName($doc.Path)) снова изменился. Повтори сохранение."
        }
    }
    if ($writes.Count) { Set-Z2FileGroup $writes }
    foreach ($doc in $dirty) {
        $doc.Text = $texts[$doc.Path]
        $doc.Changed = $false
    }
    return 'Saved'
}

function Show-Z2ListsDialog([string]$Root, $OwnerWin, [string]$InitialTab = 'general', [string]$AccentHex = '#9FC7B8') {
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
    try {
        $docs = [ordered]@{
            general = Read-Z2ListDocument (Join-Path $Root 'lists\list-general-user.txt') '# Свои домены для обхода (по одному в строке)'
            exclude = Read-Z2ListDocument (Join-Path $Root 'lists\list-exclude-user.txt') '# Исключения (по одному домену в строке)'
            auto = Read-Z2ListDocument (Join-Path $Root 'lists\list-auto.txt')
        }
    } catch {
        if (Get-Command Show-Z2MessageDialog -ErrorAction SilentlyContinue) {
            [void](Show-Z2MessageDialog -Owner $OwnerWin -Title 'Ошибка доступа к файлам' -Message "Не удалось прочитать списки сайтов. Файлы не изменены.`n$($_.Exception.Message)" -Kind Error -Buttons OK -AccentHex $accent)
        }
        return $false
    }

    $dlgXamlStr = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Списки сайтов и исключений — Zapret2 Kotek"
        Width="660" Height="520" MinWidth="520" MinHeight="420"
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

        <!-- Tabs -->
        <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="0,0,0,12">
            <Button x:Name="BtnDlgTabGen" Content="Обходить (0)" Style="{StaticResource Z2DlgTabActive}" Margin="0,0,8,0"/>
            <Button x:Name="BtnDlgTabEx"  Content="Исключения (0)" Style="{StaticResource Z2DlgTabInactive}" Margin="0,0,8,0"/>
            <Button x:Name="BtnDlgTabAuto" Content="Авто-найденные (0)" Style="{StaticResource Z2DlgTabInactive}"/>
        </StackPanel>

        <!-- Input Bar -->
        <Grid x:Name="PnlDlgInput" Grid.Row="1" Margin="0,0,0,10">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Border Grid.Column="0" Background="{StaticResource SurfaceSubtleBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="8" Padding="10,0" Margin="0,0,8,0">
                <Grid>
                    <TextBox x:Name="TxtDlgDomain" Background="Transparent" Foreground="#F1F3F5" CaretBrush="{StaticResource AccentBrush}" BorderThickness="0" FontSize="13" VerticalContentAlignment="Center" Height="34"/>
                    <TextBlock x:Name="TxtDlgPlaceholder" Text="Вставь ссылку или домен (например: https://www.site.com/page)" Foreground="#8A91A0" FontSize="12" VerticalAlignment="Center" IsHitTestVisible="False"/>
                </Grid>
            </Border>
            <Button x:Name="BtnDlgAdd" Grid.Column="1" Content="+ Добавить" Style="{StaticResource Z2DlgPrimaryBtn}" Height="36"/>
        </Grid>

        <!-- Domain List -->
        <Border Grid.Row="2" Background="{StaticResource SurfaceCardBrush}" BorderBrush="{StaticResource BorderSubtleBrush}" BorderThickness="1" CornerRadius="12" Padding="6">
            <Grid>
                <ListBox x:Name="LstDlgDomains" FocusVisualStyle="{x:Null}" Background="Transparent" BorderThickness="0" Foreground="#D4D7DD" ScrollViewer.HorizontalScrollBarVisibility="Disabled" HorizontalContentAlignment="Stretch">
                    <ListBox.ItemContainerStyle>
                        <Style TargetType="ListBoxItem">
                            <Setter Property="FocusVisualStyle" Value="{StaticResource Z2DlgFocusRingList}"/>
                            <Setter Property="Padding" Value="0"/>
                            <Setter Property="Margin" Value="0,1"/>
                            <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
                            <Setter Property="Template">
                                <Setter.Value>
                                    <ControlTemplate TargetType="ListBoxItem">
                                        <Border x:Name="rowBd" Background="Transparent" CornerRadius="8" Padding="10,6">
                                            <ContentPresenter/>
                                        </Border>
                                        <ControlTemplate.Triggers>
                                            <Trigger Property="IsSelected" Value="True"><Setter TargetName="rowBd" Property="Background" Value="{StaticResource AccentSoftBrush}"/></Trigger>
                                            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="rowBd" Property="Background" Value="{StaticResource SurfaceHighBrush}"/></Trigger>
                                        </ControlTemplate.Triggers>
                                    </ControlTemplate>
                                </Setter.Value>
                            </Setter>
                        </Style>
                    </ListBox.ItemContainerStyle>
                    <ListBox.ItemTemplate>
                        <DataTemplate>
                            <Grid>
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="Auto"/>
                                </Grid.ColumnDefinitions>
                                <TextBlock Grid.Column="0" Text="{Binding}" FontSize="13" Foreground="#D4D7DD" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                                <Button Grid.Column="1" Content="×" Tag="{Binding}" FocusVisualStyle="{StaticResource Z2DlgFocusRing6}" Width="24" Height="24" Background="Transparent" BorderThickness="0" Foreground="#9CA3AF" FontSize="14" FontWeight="Bold" Cursor="Hand" ToolTip="Удалить из списка" AutomationProperties.Name="Удалить из списка">
                                <Button.Template>
                                    <ControlTemplate TargetType="Button">
                                        <Border x:Name="bdDel" Background="{TemplateBinding Background}" CornerRadius="6">
                                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                        </Border>
                                        <ControlTemplate.Triggers>
                                            <Trigger Property="IsMouseOver" Value="True">
                                                <Setter TargetName="bdDel" Property="Background" Value="#3D2224"/>
                                                <Setter Property="Foreground" Value="#F1F3F5"/>
                                            </Trigger>
                                        </ControlTemplate.Triggers>
                                    </ControlTemplate>
                                </Button.Template>
                            </Button>
                            </Grid>
                        </DataTemplate>
                    </ListBox.ItemTemplate>
                </ListBox>
                <TextBlock x:Name="TxtDlgEmpty" Text="Список пока пуст — добавь первый сайт выше" Foreground="#8A91A0" FontSize="13" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed" IsHitTestVisible="False"/>
            </Grid>
        </Border>

        <!-- Feedback line -->
        <TextBlock x:Name="TxtDlgHint" Grid.Row="3" Text="" FontSize="12" Foreground="#9CA3AF" Margin="2,8,2,8" TextWrapping="Wrap"/>

        <!-- Footer -->
        <Grid Grid.Row="4">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0" Orientation="Horizontal">
                <Button x:Name="BtnDlgOpenTxt" Content="Открыть .txt" Style="{StaticResource Z2DlgSecBtn}" Foreground="#9CA3AF" Padding="10,6" FontSize="12" ToolTip="Открыть файл напрямую в Блокноте"/>
                <Button x:Name="BtnDlgClearAuto" Content="Очистить авто" Style="{StaticResource Z2DlgSecBtn}" Foreground="#F69A9A" Padding="10,6" FontSize="12" Margin="8,0,0,0" Visibility="Collapsed" ToolTip="Очистить все автоматически найденные домены в list-auto.txt"/>
            </StackPanel>
            <StackPanel Grid.Column="2" Orientation="Horizontal">
                <Button x:Name="BtnDlgClose" Content="Закрыть" Style="{StaticResource Z2DlgSecBtn}" Margin="0,0,8,0"/>
                <Button x:Name="BtnDlgApply" Content="Применить" Style="{StaticResource Z2DlgPrimaryBtn}"/>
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

    $BtnDlgTabGen      = $dlg.FindName('BtnDlgTabGen')
    $BtnDlgTabEx       = $dlg.FindName('BtnDlgTabEx')
    $BtnDlgTabAuto     = $dlg.FindName('BtnDlgTabAuto')
    $PnlDlgInput       = $dlg.FindName('PnlDlgInput')
    $BtnDlgClearAuto   = $dlg.FindName('BtnDlgClearAuto')
    $TxtDlgDomain      = $dlg.FindName('TxtDlgDomain')
    $TxtDlgPlaceholder = $dlg.FindName('TxtDlgPlaceholder')
    $BtnDlgAdd         = $dlg.FindName('BtnDlgAdd')
    $LstDlgDomains     = $dlg.FindName('LstDlgDomains')
    $TxtDlgEmpty       = $dlg.FindName('TxtDlgEmpty')
    $TxtDlgHint        = $dlg.FindName('TxtDlgHint')
    $BtnDlgOpenTxt     = $dlg.FindName('BtnDlgOpenTxt')
    $BtnDlgClose       = $dlg.FindName('BtnDlgClose')
    $BtnDlgApply       = $dlg.FindName('BtnDlgApply')

    $state = [PSCustomObject]@{
        Tab = if ($InitialTab -eq 'exclude') { 'exclude' } elseif ($InitialTab -eq 'auto') { 'auto' } else { 'general' }
        Applied = $false
    }

    $bc = New-Object System.Windows.Media.BrushConverter
    $renderTab = {
        $BtnDlgTabGen.Content  = "Обходить ($($docs.general.Items.Count))"
        $BtnDlgTabEx.Content   = "Исключения ($($docs.exclude.Items.Count))"
        $BtnDlgTabAuto.Content = "Авто-найденные ($($docs.auto.Items.Count))"
        $BtnDlgTabGen.Style  = if ($state.Tab -eq 'general') { $dlg.Resources['Z2DlgTabActive'] } else { $dlg.Resources['Z2DlgTabInactive'] }
        $BtnDlgTabEx.Style   = if ($state.Tab -eq 'exclude') { $dlg.Resources['Z2DlgTabActive'] } else { $dlg.Resources['Z2DlgTabInactive'] }
        $BtnDlgTabAuto.Style = if ($state.Tab -eq 'auto')    { $dlg.Resources['Z2DlgTabActive'] } else { $dlg.Resources['Z2DlgTabInactive'] }
        if ($state.Tab -eq 'general') {
            $cur = $docs.general.Items
            $PnlDlgInput.Visibility = 'Visible'
            $BtnDlgClearAuto.Visibility = 'Collapsed'
            $TxtDlgEmpty.Text = 'Список пока пуст — добавь первый сайт выше'
        } elseif ($state.Tab -eq 'exclude') {
            $cur = $docs.exclude.Items
            $PnlDlgInput.Visibility = 'Visible'
            $BtnDlgClearAuto.Visibility = 'Collapsed'
            $TxtDlgEmpty.Text = 'Исключений пока нет — добавь сайт, который обход не должен трогать'
        } else {
            $cur = $docs.auto.Items
            $PnlDlgInput.Visibility = 'Collapsed'
            $BtnDlgClearAuto.Visibility = if ($cur.Count -gt 0) { 'Visible' } else { 'Collapsed' }
            $TxtDlgEmpty.Text = 'Авто-список пока пуст — winws2 пополняет его сам при сбоях доступа'
        }
        $LstDlgDomains.Items.Clear()
        foreach ($d in $cur) { [void]$LstDlgDomains.Items.Add($d) }
        $TxtDlgEmpty.Visibility = if ($cur.Count -eq 0) { 'Visible' } else { 'Collapsed' }
    }

    $switchTab = {
        param([string]$Tab)
        $state.Tab = $Tab
        $TxtDlgDomain.Text = $docs[$Tab].Draft
        $TxtDlgHint.Text = ''
        & $renderTab
    }

    $addDomainAction = {
        $rawText = $TxtDlgDomain.Text
        if ($state.Tab -eq 'exclude' -and -not [string]::IsNullOrWhiteSpace($rawText) -and $rawText.Trim().StartsWith('!')) {
            $TxtDlgHint.Text = "Во вкладке исключений символ '!' не используется — введи просто домен (например: site.com)."
            $TxtDlgHint.Foreground = $bc.ConvertFromString('#D9B066')
            return
        }
        $norm = Normalize-Z2Domain $rawText ($state.Tab -ne 'exclude')
        if (-not $norm) {
            $TxtDlgHint.Text = 'Введи корректный домен или ссылку (без IP и числового TLD), например: site.com или https://www.site.com/path'
            $TxtDlgHint.Foreground = $bc.ConvertFromString('#D9B066')
            return
        }
        $cur = $docs[$state.Tab].Items
        $exists = $false
        foreach ($item in $cur) { if ($item -ieq $norm) { $exists = $true; break } }
        if ($exists) {
            $TxtDlgHint.Text = "Домен $norm уже есть в этом списке."
            $TxtDlgHint.Foreground = $bc.ConvertFromString('#D9B066')
            return
        }
        $cur.Add($norm)
        $docs[$state.Tab].Changed = $true
        $TxtDlgDomain.Text = ''
        $TxtDlgHint.Text = "Добавлен: $norm"
        $TxtDlgHint.Foreground = $bc.ConvertFromString($accentText)
        & $renderTab
    }

    $TxtDlgDomain.Add_TextChanged({
        $docs[$state.Tab].Draft = $TxtDlgDomain.Text
        $TxtDlgPlaceholder.Visibility = if ([string]::IsNullOrEmpty($TxtDlgDomain.Text)) { 'Visible' } else { 'Collapsed' }
    })
    $TxtDlgDomain.Add_KeyDown({
        param($s, $e)
        if ($e.Key -eq [System.Windows.Input.Key]::Return) {
            $e.Handled = $true
            & $addDomainAction
        }
    })
    $BtnDlgAdd.Add_Click({ & $addDomainAction })
    $BtnDlgTabGen.Add_Click({ & $switchTab 'general' })
    $BtnDlgTabEx.Add_Click({ & $switchTab 'exclude' })
    $BtnDlgTabAuto.Add_Click({
        & $switchTab 'auto'
        $TxtDlgHint.Text = 'Домены, автоматически найденные winws2 (list-auto.txt). Лишнее можно удалить крестиком.'
        $TxtDlgHint.Foreground = $bc.ConvertFromString('#9CA3AF')
    })
    $BtnDlgClearAuto.Add_Click({
        $docs.auto.Items.Clear()
        $docs.auto.Changed = $true
        $TxtDlgHint.Text = 'Авто-список очищен (нажми «Применить» для перезапуска).'
        $TxtDlgHint.Foreground = $bc.ConvertFromString('#D9B066')
        & $renderTab
    })

    # Delete row via routed Button.Click event inside ListBox
    $LstDlgDomains.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler]{
        param($sender, $e)
        $btn = $e.OriginalSource -as [System.Windows.Controls.Button]
        if ($null -ne $btn -and $null -ne $btn.Tag) {
            $dom = [string]$btn.Tag
            $cur = $docs[$state.Tab].Items
            if ($cur.Remove($dom)) {
                $docs[$state.Tab].Changed = $true
                $TxtDlgHint.Text = "Удалён: $dom"
                $TxtDlgHint.Foreground = $bc.ConvertFromString('#9CA3AF')
                & $renderTab
            }
        }
    })

    $BtnDlgOpenTxt.Add_Click({
        $doc = $docs[$state.Tab]
        if ($doc.Changed -or -not [string]::IsNullOrWhiteSpace($doc.Draft)) {
            $answer = Show-Z2MessageDialog -Owner $dlg -Title 'Открыть файл с диска?' -Message 'В Блокноте откроется последняя сохранённая версия списка. Правки в окне останутся до нажатия «Применить». Продолжить?' -Kind Question -Buttons YesNo -CloseResult No -AccentHex $accent
            if ($answer -ne 'Yes') { return }
        }
        try {
            $fp = $doc.Path
            if (-not (Test-Path -LiteralPath $fp -PathType Leaf -ErrorAction Stop)) {
                if ($null -ne $doc.Text) { throw 'Файл удалён вне окна программы.' }
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($fp))
                $file = [IO.File]::Open($fp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
                $file.Dispose()
                $doc.Text = ''
            }
            Start-Process notepad.exe -ArgumentList "`"$fp`"" -ErrorAction Stop
            $TxtDlgHint.Text = 'После сохранения файла в Блокноте нажми «Применить».'
            $TxtDlgHint.Foreground = $bc.ConvertFromString('#9CA3AF')
        } catch {
            [void](Show-Z2MessageDialog -Owner $dlg -Title 'Ошибка' -Message "Не удалось открыть файл в Блокноте:`n$($_.Exception.Message)" -Kind Error -Buttons OK -AccentHex $accent)
        }
    })

    $BtnDlgApply.Add_Click({
        foreach ($tab in 'general','exclude') {
            if (-not [string]::IsNullOrWhiteSpace($docs[$tab].Draft)) {
                & $switchTab $tab
                $TxtDlgHint.Text = 'Заверши ввод кнопкой «+ Добавить» или очисти поле перед применением.'
                $TxtDlgHint.Foreground = $bc.ConvertFromString('#D9B066')
                [void]$TxtDlgDomain.Focus()
                return
            }
        }
        try {
            $result = Save-Z2ListDocuments $docs {
                param($names)
                if (-not (Get-Command Show-Z2MessageDialog -ErrorAction SilentlyContinue)) { return 'Cancel' }
                Show-Z2MessageDialog -Owner $dlg -Title 'Файл изменён на диске' -Message "Вне программы изменены файлы: $names.`n`nДа — взять эти списки с диска, потеряв правки в них из окна.`nНет — заменить эти файлы списками из окна.`n× или Esc — отменить сохранение. Правки других списков останутся в окне." -Kind Warning -Buttons YesNo -CloseResult Cancel -DefaultResult None -AccentHex $accent
            }
        } catch {
            [void](Show-Z2MessageDialog -Owner $dlg -Title 'Ошибка сохранения' -Message "Не удалось сохранить файлы списков:`n$($_.Exception.Message)" -Kind Error -Buttons OK -AccentHex $accent)
            return
        }
        if ($result -eq 'Reloaded') {
            $TxtDlgHint.Text = 'Изменённые файлы перечитаны. Проверь списки и нажми «Применить» ещё раз.'
            $TxtDlgHint.Foreground = $bc.ConvertFromString($accentText)
            & $renderTab
        } elseif ($result -eq 'Saved') {
            $state.Applied = $true
            $dlg.Close()
        } else {
            $TxtDlgHint.Text = 'Сохранение отменено. Правки в окне и файлы на диске не изменены.'
            $TxtDlgHint.Foreground = $bc.ConvertFromString('#D9B066')
        }
    })
    $dlg.Add_Closing({
        param($sender, $e)
        if ($state.Applied) { return }
        foreach ($doc in $docs.Values) {
            if ($doc.Changed -or -not [string]::IsNullOrWhiteSpace($doc.Draft)) {
                $e.Cancel = $true
                $discard = Show-Z2MessageDialog -Owner $sender -Title 'Несохранённые изменения' -Message 'Закрыть без сохранения правок в окне списков?' -Kind Warning -Buttons YesNo -CloseResult No -DefaultResult No -AccentHex $accent
                if ($discard -eq 'Yes') { $e.Cancel = $false }
                return
            }
        }
    })
    $dlg.Add_PreviewKeyDown({
        param($sender, $e)
        if ($e.Key -eq [System.Windows.Input.Key]::Escape) {
            $e.Handled = $true
            $sender.Close()
        }
    })
    $BtnDlgClose.Add_Click({ $dlg.Close() })

    & $renderTab
    [void]$dlg.ShowDialog()
    return $state.Applied
}
