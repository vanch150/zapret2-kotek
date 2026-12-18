# Zapret2 Kotek — Shared Utility Library (utils/common.ps1)

function Resolve-Z2Root([string]$Root = '') {
    if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $env:Z2_ROOT }
    $clean = if ($null -ne $Root) { $Root.Trim().Trim('"').Trim() } else { '' }
    if ([string]::IsNullOrWhiteSpace($clean)) { $clean = ([string]$env:Z2_ROOT).Trim().Trim('"').Trim() }
    if ([string]::IsNullOrWhiteSpace($clean)) { $clean = Split-Path -Parent $PSScriptRoot }
    if ($clean -match '^[A-Za-z]:$') { $clean += '\' }
    try { return ([System.IO.Path]::GetFullPath($clean).TrimEnd('\', '/') + '\') } catch { return ($clean.TrimEnd('\', '/') + '\') }
}

function Format-Z2DirNoSlash([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    if ($Path -match '^[A-Za-z]:[/\\]?$') { return ($Path.Substring(0, 2) + '\') }
    return $Path.TrimEnd('\', '/')
}

function Format-Z2CliPathArg([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    if ($Path.EndsWith('\')) { return ($Path + '\') }
    return $Path
}

function Get-Z2Version([string]$Root) {
    $vf = Join-Path $Root 'utils\version.txt'
    if (Test-Path -LiteralPath $vf) {
        $v = (Get-Content -LiteralPath $vf -TotalCount 1 -ErrorAction SilentlyContinue)
        if ($v) { return $v.Trim() }
    }
    return '1.1.1'
}

function Get-Z2Repo([string]$Root) {
    $repo = 'vanch150/zapret2-kotek'
    $rc = Join-Path $Root 'utils\repo.conf'
    if (Test-Path -LiteralPath $rc) {
        foreach ($l in (Get-Content -LiteralPath $rc -ErrorAction SilentlyContinue)) {
            if ($l -match '^\s*repo\s*=\s*(.+)$') {
                $r = $matches[1].Trim()
                if ($r -and $r -notlike 'OWNER/*') { $repo = $r; break }
            }
        }
    }
    return $repo
}

function Get-Z2StrategyScores([string]$Root) {
    $map = @{}
    $sf = Join-Path $Root 'utils\strategy_scores.json'
    if (Test-Path -LiteralPath $sf) {
        try {
            $obj = Get-Content -LiteralPath $sf -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($obj) {
                foreach ($p in $obj.PSObject.Properties) { $map[$p.Name] = $p.Value }
            }
        } catch {}
    }
    return $map
}

function Get-Z2Strategies([string]$Root, [string]$Group = 'core') {
    $skip = @('1_AUTO_SETUP.bat','2_KOTEK.bat','!_START_KOTEK.bat','KOTEK.bat','AUTO_SETUP.bat','PAUSE_RESUME.bat','UNINSTALL.bat','DEEP_OPTIMIZE.bat','service.bat')
    if ($Group -eq 'arch') {
        $archDir = Join-Path $Root 'configs_archive'
        if (Test-Path -LiteralPath $archDir) {
            return @(Get-ChildItem -LiteralPath $archDir -Filter '*.bat' -File | Sort-Object Name)
        }
        return @()
    }
    $list = New-Object System.Collections.Generic.List[object]
    $seen = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    foreach ($d in @((Join-Path $Root 'strategies'), $Root)) {
        if (-not (Test-Path -LiteralPath $d)) { continue }
        Get-ChildItem -LiteralPath $d -Filter '*.bat' -File | Sort-Object Name | ForEach-Object {
            if ($skip -notcontains $_.Name -and $seen.Add($_.Name)) { $list.Add($_) }
        }
    }
    return @($list | Sort-Object Name)
}

function Get-Z2IpsetMode([string]$Root) {
    $ipFile = Join-Path $Root 'lists\ipset-all.txt'
    if (-not (Test-Path -LiteralPath $ipFile)) { return 'none' }
    $len = (Get-Item -LiteralPath $ipFile).Length
    if ($len -eq 0) { return 'any' }
    if ($len -lt 64) {
        $raw = (Get-Content -LiteralPath $ipFile -Raw -ErrorAction SilentlyContinue)
        if ($raw -and $raw.Trim() -eq '203.0.113.113/32') { return 'none' }
    }
    return 'loaded'
}

function Set-Z2IpsetMode([string]$Root, [string]$Mode) {
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    $isRunning = $false
    if ($null -ne $svc) {
        try {
            $isRunning = ($svc.Status -eq 'Running')
        } finally {
            try { $svc.Dispose() } catch {}
        }
    }
    if ($isRunning -and (-not (Test-Z2IsAdmin))) {
        return $false
    }
    $ipFile = Join-Path $Root 'lists\ipset-all.txt'
    $bakFile = Join-Path $Root 'lists\ipset-all.txt.backup'
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $curMode = Get-Z2IpsetMode $Root
    try {
        if ($curMode -eq 'loaded' -and $Mode -ne 'loaded') {
            Copy-Item -LiteralPath $ipFile -Destination $bakFile -Force -ErrorAction Stop
        }
        if ($Mode -eq 'none') {
            [System.IO.File]::WriteAllText($ipFile, "203.0.113.113/32`r`n", $utf8NoBom)
        } elseif ($Mode -eq 'any') {
            [System.IO.File]::WriteAllText($ipFile, '', $utf8NoBom)
        } elseif ($Mode -eq 'loaded') {
            if ($curMode -ne 'loaded') {
                if (Test-Path -LiteralPath $bakFile) {
                    Copy-Item -LiteralPath $bakFile -Destination $ipFile -Force -ErrorAction Stop
                } else {
                    return $false
                }
            }
        }
    } catch {
        return $false
    }
    $svcAfter = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if ($null -ne $svcAfter) {
        try {
            if ($svcAfter.Status -eq 'Running') {
                Restart-Service -Name 'zapret' -Force -ErrorAction Stop
            }
        } catch {
            return $false
        } finally {
            try { $svcAfter.Dispose() } catch {}
        }
    }
    return $true
}

function Get-Z2AutoUpdateTask {
    $comConnected = $false
    $folder = $null
    try {
        $sched = New-Object -ComObject 'Schedule.Service'
        $sched.Connect()
        $folder = $sched.GetFolder('\')
        $comConnected = $true
    } catch {}
    if ($comConnected -and $null -ne $folder) {
        try {
            $task = $folder.GetTask('Zapret2KotekAutoUpdate')
            if ($null -ne $task) { return $task }
            return $null
        } catch {
            $ex = $_.Exception
            while ($null -ne $ex) {
                $hr = $ex.HResult
                if ($hr -eq -2147024894 -or $hr -eq -2147024893 -or $hr -eq -2147024891 -or
                    ($ex -is [System.IO.FileNotFoundException]) -or
                    ($ex -is [System.UnauthorizedAccessException])) {
                    return $null
                }
                $ex = $ex.InnerException
            }
        }
    }
    try {
        return (Get-ScheduledTask -TaskName 'Zapret2KotekAutoUpdate' -ErrorAction SilentlyContinue)
    } catch { return $null }
}


function Build-Z2PerchFolderIcon {
    param(
        [string]$PerchPngPath,
        [string]$OutIcoPath,
        [string]$BadgePngPath = ''
    )
    try {
        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        if (-not ('Z2ShellFolderIcon' -as [type])) {
            $csCode = @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;

public static class Z2ShellFolderIcon {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct SHFILEINFO {
        public IntPtr hIcon;
        public int iIcon;
        public uint dwAttributes;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string szDisplayName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 80)]
        public string szTypeName;
    }

    [ComImport]
    [Guid("46EB5926-582E-4017-9FDF-E8998DAA0950")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IImageList {
        int Add(IntPtr hbmImage, IntPtr hbmMask, ref int pi);
        int ReplaceIcon(int i, IntPtr hicon, ref int pi);
        int SetOverlayImage(int iImage, int iOverlay);
        int Replace(int i, IntPtr hbmImage, IntPtr hbmMask);
        int AddMasked(IntPtr hbmImage, int crMask, ref int pi);
        int Draw(IntPtr pimldp);
        int Remove(int i);
        int GetIcon(int i, int flags, ref IntPtr picon);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SHGetFileInfo(string pszPath, uint dwFileAttributes, ref SHFILEINFO psfi, uint cbFileInfo, uint uFlags);

    [DllImport("shell32.dll", EntryPoint = "#727")]
    private static extern int SHGetImageList(int iImageList, ref Guid riid, out IImageList ppv);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool DestroyIcon(IntPtr hIcon);

    public static Bitmap GetSystemFolderBitmap(string sampleFolderPath) {
        SHFILEINFO shfi = new SHFILEINFO();
        const uint SHGFI_SYSICONINDEX = 0x000004000;
        const uint SHGFI_USEFILEATTRIBUTES = 0x000000010;
        const uint FILE_ATTRIBUTE_DIRECTORY = 0x00000010;
        IntPtr res = SHGetFileInfo(sampleFolderPath, FILE_ATTRIBUTE_DIRECTORY, ref shfi, (uint)Marshal.SizeOf(shfi), SHGFI_SYSICONINDEX | SHGFI_USEFILEATTRIBUTES);
        if (res == IntPtr.Zero) return null;
        Guid iid = new Guid("46EB5926-582E-4017-9FDF-E8998DAA0950");
        IImageList iml;
        // 4 = SHIL_JUMBO (256x256), fallback 2 = SHIL_EXTRALARGE (48x48)
        int hr = SHGetImageList(4, ref iid, out iml);
        if (hr != 0 || iml == null) {
            hr = SHGetImageList(2, ref iid, out iml);
            if (hr != 0 || iml == null) return null;
        }
        IntPtr hIcon = IntPtr.Zero;
        try {
            hr = iml.GetIcon(shfi.iIcon, 1, ref hIcon);
            if (hr != 0 || hIcon == IntPtr.Zero) return null;
            using (Icon ic = Icon.FromHandle(hIcon)) {
                return ic.ToBitmap();
            }
        } finally {
            if (hIcon != IntPtr.Zero) DestroyIcon(hIcon);
        }
    }
}
'@
            Add-Type -TypeDefinition $csCode -ReferencedAssemblies System.Drawing -ErrorAction Stop
        }

        $folderBmp = [Z2ShellFolderIcon]::GetSystemFolderBitmap($env:SystemRoot)
        if ($null -eq $folderBmp) { return $false }

        $perchBytes = [System.IO.File]::ReadAllBytes($PerchPngPath)
        $perchMs = New-Object System.IO.MemoryStream(,$perchBytes)
        $perchBmp = New-Object System.Drawing.Bitmap($perchMs)

        try {
            $fw = $folderBmp.Width; $fh = $folderBmp.Height
            # Scan folder bounding box & right-half top edge (past the top-left tab)
            $minX = $fw; $maxX = 0; $minY = $fh; $maxY = 0
            for ($y = 0; $y -lt $fh; $y++) {
                for ($x = 0; $x -lt $fw; $x++) {
                    if ($folderBmp.GetPixel($x, $y).A -gt 40) {
                        if ($x -lt $minX) { $minX = $x }
                        if ($x -gt $maxX) { $maxX = $x }
                        if ($y -lt $minY) { $minY = $y }
                        if ($y -gt $maxY) { $maxY = $y }
                    }
                }
            }
            if ($maxX -le $minX -or $maxY -le $minY) { return $false }

            $scanX0 = $minX + [int](($maxX - $minX) * 0.45)
            $scanX1 = $minX + [int](($maxX - $minX) * 0.85)
            $topEdgeY = $minY
            $foundEdge = $false
            for ($y = $minY; $y -le $maxY -and -not $foundEdge; $y++) {
                for ($x = $scanX0; $x -le $scanX1; $x++) {
                    if ($folderBmp.GetPixel($x, $y).A -gt 40) {
                        $topEdgeY = $y
                        $foundEdge = $true
                        break
                    }
                }
            }

            $canvasSize = 256
            $comp256 = New-Object System.Drawing.Bitmap($canvasSize, $canvasSize, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
            $g = [System.Drawing.Graphics]::FromImage($comp256)
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
            $g.Clear([System.Drawing.Color]::Transparent)

            # Scale native folder to fit lower 80% of 256x256 so Kotek has room on top
            $boxW = $maxX - $minX + 1
            $boxH = $maxY - $minY + 1
            $scale = [Math]::Min((232.0 / $boxW), (186.0 / $boxH))
            $drawFW = [int][Math]::Round($boxW * $scale)
            $drawFH = [int][Math]::Round($boxH * $scale)
            $drawFX = [int][Math]::Round(($canvasSize - $drawFW) / 2.0)
            $drawFY = $canvasSize - 8 - $drawFH

            $srcRect = New-Object System.Drawing.Rectangle($minX, $minY, $boxW, $boxH)
            $dstRect = New-Object System.Drawing.Rectangle($drawFX, $drawFY, $drawFW, $drawFH)
            $g.DrawImage($folderBmp, $dstRect, $srcRect, [System.Drawing.GraphicsUnit]::Pixel)

            # Compute exact mapped topEdgeY and place Kotek perched right on it (bellyRatio = 0.6154)
            $mappedEdgeY = $drawFY + (($topEdgeY - $minY) * $scale)
            $catW = [int][Math]::Round($drawFW * 0.72)
            $catH = [int][Math]::Round($catW * ($perchBmp.Height / [double]$perchBmp.Width))
            $catX = $drawFX + [int][Math]::Round($drawFW * 0.24)
            $catY = [int][Math]::Round($mappedEdgeY - (0.6154 * $catH))
            if ($catY -lt 2) { $catY = 2 }
            $g.DrawImage($perchBmp, (New-Object System.Drawing.Rectangle($catX, $catY, $catW, $catH)))
            $g.Dispose()

            # Build crisp small-icon composite (folder + Kotek badge in bottom-right) for 16/20/24px table/list views
            $smallComp = New-Object System.Drawing.Bitmap(64, 64, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
            $sg = [System.Drawing.Graphics]::FromImage($smallComp)
            $sg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $sg.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
            $sg.Clear([System.Drawing.Color]::Transparent)
            $sg.DrawImage($folderBmp, (New-Object System.Drawing.Rectangle(0, 0, 58, 58)), $srcRect, [System.Drawing.GraphicsUnit]::Pixel)

            $badgeMs = $null
            $badgeBmp = $null
            try {
                if ($BadgePngPath -and (Test-Path -LiteralPath $BadgePngPath -PathType Leaf)) {
                    $bBytes = [System.IO.File]::ReadAllBytes($BadgePngPath)
                    $badgeMs = New-Object System.IO.MemoryStream(,$bBytes)
                    $badgeBmp = New-Object System.Drawing.Bitmap($badgeMs)
                }
                $bSrc = if ($null -ne $badgeBmp) { $badgeBmp } else { $perchBmp }
                # Trim transparent margins around badge sprite so Kotek fills the corner crisply
                $bMinX = $bSrc.Width; $bMaxX = 0; $bMinY = $bSrc.Height; $bMaxY = 0
                for ($by = 0; $by -lt $bSrc.Height; $by++) {
                    for ($bx = 0; $bx -lt $bSrc.Width; $bx++) {
                        if ($bSrc.GetPixel($bx, $by).A -gt 35) {
                            if ($bx -lt $bMinX) { $bMinX = $bx }
                            if ($bx -gt $bMaxX) { $bMaxX = $bx }
                            if ($by -lt $bMinY) { $bMinY = $by }
                            if ($by -gt $bMaxY) { $bMaxY = $by }
                        }
                    }
                }
                if ($bMaxX -gt $bMinX -and $bMaxY -gt $bMinY) {
                    $bRect = New-Object System.Drawing.Rectangle($bMinX, $bMinY, ($bMaxX - $bMinX + 1), ($bMaxY - $bMinY + 1))
                    $bTarget = 42
                    $bScale = [Math]::Min(($bTarget / [double]$bRect.Width), ($bTarget / [double]$bRect.Height))
                    $bw = [int][Math]::Round($bRect.Width * $bScale)
                    $bh = [int][Math]::Round($bRect.Height * $bScale)
                    $bxDst = 64 - $bw
                    $byDst = 64 - $bh
                    $sg.DrawImage($bSrc, (New-Object System.Drawing.Rectangle($bxDst, $byDst, $bw, $bh)), $bRect, [System.Drawing.GraphicsUnit]::Pixel)
                }
            } finally {
                if ($null -ne $badgeBmp) { $badgeBmp.Dispose() }
                if ($null -ne $badgeMs) { $badgeMs.Dispose() }
                $sg.Dispose()
            }

            # Build multi-size PNG-compressed ICO (256/64/48/32 = perched Kotek, 24/20/16 = folder + Kotek badge)
            $sizes = @(256, 64, 48, 32, 24, 20, 16)
            $pngBlobs = New-Object System.Collections.Generic.List[byte[]]
            foreach ($sz in $sizes) {
                $layer = New-Object System.Drawing.Bitmap($sz, $sz, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
                $lg = [System.Drawing.Graphics]::FromImage($layer)
                $lg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $lg.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                $lg.Clear([System.Drawing.Color]::Transparent)
                if ($sz -le 24) {
                    $lg.DrawImage($smallComp, (New-Object System.Drawing.Rectangle(0, 0, $sz, $sz)))
                } else {
                    $lg.DrawImage($comp256, (New-Object System.Drawing.Rectangle(0, 0, $sz, $sz)))
                }
                $lg.Dispose()
                $ms = New-Object System.IO.MemoryStream
                $layer.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
                $pngBlobs.Add($ms.ToArray())
                $ms.Dispose()
                $layer.Dispose()
            }
            $smallComp.Dispose()
            $comp256.Dispose()

            # Write ICO binary
            $icoMs = New-Object System.IO.MemoryStream
            $bw = New-Object System.IO.BinaryWriter($icoMs)
            $bw.Write([UInt16]0) # Reserved
            $bw.Write([UInt16]1) # Type = ICO
            $bw.Write([UInt16]$sizes.Count)
            $offset = 6 + (16 * $sizes.Count)
            for ($i = 0; $i -lt $sizes.Count; $i++) {
                $dimByte = if ($sizes[$i] -ge 256) { [byte]0 } else { [byte]$sizes[$i] }
                $bw.Write($dimByte)
                $bw.Write($dimByte)
                $bw.Write([byte]0)
                $bw.Write([byte]0)
                $bw.Write([UInt16]1)
                $bw.Write([UInt16]32)
                $bw.Write([UInt32]$pngBlobs[$i].Length)
                $bw.Write([UInt32]$offset)
                $offset += $pngBlobs[$i].Length
            }
            foreach ($blob in $pngBlobs) { $bw.Write($blob) }
            $bw.Flush()
            [System.IO.File]::WriteAllBytes($OutIcoPath, $icoMs.ToArray())
            $bw.Dispose()
            $icoMs.Dispose()
            return $true
        } finally {
            $perchBmp.Dispose()
            $perchMs.Dispose()
            $folderBmp.Dispose()
        }
    } catch {
        return $false
    }
}

function Set-Z2DesktopAndFolderIcons([string]$Root, [switch]$FolderOnly) {
    $Root = Resolve-Z2Root $Root
    $icoPath = Join-Path $Root 'utils\kotek.ico'
    if (-not $FolderOnly -and (Test-Path -LiteralPath $icoPath)) {
    # 1. Create Desktop & Start Menu shortcuts "Zapret2 Kotek.lnk" pointing to launch_gui.vbs via wscript.exe (zero cmd.exe flash)
    try {
        $vbsPath = Join-Path $Root 'utils\launch_gui.vbs'
        $wscriptExe = "$env:SystemRoot\System32\wscript.exe"
        $useVbs = (Test-Path -LiteralPath $vbsPath) -and (Test-Path -LiteralPath $wscriptExe)
        $targetBat = Join-Path $Root '!_START_KOTEK.bat'
        if (-not (Test-Path -LiteralPath $targetBat)) { $targetBat = Join-Path $Root 'utils\service.bat' }
        $wsh = New-Object -ComObject WScript.Shell
        foreach ($lnkDir in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'))) {
            if ($lnkDir -and (Test-Path -LiteralPath $lnkDir)) {
                $lnkPath = Join-Path $lnkDir 'Zapret2 Kotek.lnk'
                $sc = $wsh.CreateShortcut($lnkPath)
                if ($useVbs) {
                    $sc.TargetPath = $wscriptExe
                    $sc.Arguments = "`"$vbsPath`""
                    $sc.WindowStyle = 1
                } else {
                    $sc.TargetPath = $targetBat
                    $sc.Arguments = ''
                    $sc.WindowStyle = 7
                }
                $sc.WorkingDirectory = Format-Z2DirNoSlash $Root
                $sc.IconLocation = "$icoPath,0"
                $sc.Description = 'Zapret2 Kotek — обход DPI и Telegram Proxy'
                $sc.Save()
            }
        }
    } catch {}
    }
    # 2. Build adaptive folder icon (native Windows folder + Kotek perched on top) and apply via desktop.ini
    if ($Root -match '^[A-Za-z]:\\$') { return }
    try {
        $perchPng = Join-Path $Root 'utils\kotek_perch.png'
        $folderIco = Join-Path $Root 'utils\kotek_folder.ico'
        $builtIco = $false
        if (Test-Path -LiteralPath $perchPng) {
            $happyPng = Join-Path $Root 'utils\kotek_happy.png'
            $builtIco = Build-Z2PerchFolderIcon -PerchPngPath $perchPng -OutIcoPath $folderIco -BadgePngPath $happyPng
        }
        $iconRel = $null
        if ($builtIco -and (Test-Path -LiteralPath $folderIco)) {
            $iconRel = 'utils\kotek_folder.ico'
        } elseif (Test-Path -LiteralPath $icoPath) {
            $iconRel = 'utils\kotek.ico'
        }
        if ($iconRel) {
            $rootClean = Format-Z2DirNoSlash $Root
            $iniPath = Join-Path $Root 'desktop.ini'
            $iniText = "[.ShellClassInfo]`r`nIconResource=$iconRel,0`r`nInfoTip=Zapret2 Kotek`r`n"
            if (Test-Path -LiteralPath $iniPath) {
                $iniItem = Get-Item -LiteralPath $iniPath -Force
                $iniItem.Attributes = $iniItem.Attributes -band (-bnot ([System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System -bor [System.IO.FileAttributes]::ReadOnly))
            }
            [System.IO.File]::WriteAllText($iniPath, $iniText, (New-Object System.Text.UTF8Encoding($false)))
            $iniItem = Get-Item -LiteralPath $iniPath -Force
            $iniItem.Attributes = $iniItem.Attributes -bor [System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System
            $dirItem = Get-Item -LiteralPath $rootClean -Force
            $dirItem.Attributes = $dirItem.Attributes -bor [System.IO.FileAttributes]::ReadOnly
        }
    } catch {}
}

function Register-Z2UninstallEntry([string]$Root) {
    try {
        $Root = Resolve-Z2Root $Root
        $rootClean = Format-Z2DirNoSlash $Root
        $uninstBat = Join-Path $Root 'UNINSTALL.bat'
        if (-not (Test-Path -LiteralPath $uninstBat)) { $uninstBat = Join-Path $Root 'utils\UNINSTALL.bat' }
        if (-not (Test-Path -LiteralPath $uninstBat)) { return }
        $ver = Get-Z2Version $Root
        $ico = Join-Path $Root 'utils\kotek.ico'
        $regKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Zapret2Kotek'
        if (-not (Test-Path -LiteralPath $regKey)) { New-Item -Path $regKey -Force | Out-Null }
        $uninstBatEsc = $uninstBat -replace '%', '"^%"'
        $uninstCmd = "`"$env:SystemRoot\System32\cmd.exe`" /d /s /c `"`"$uninstBatEsc`"`""
        New-ItemProperty -Path $regKey -Name 'DisplayName'     -Value 'Zapret2 Kotek' -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $regKey -Name 'DisplayVersion'  -Value $ver -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $regKey -Name 'Publisher'       -Value 'vanch150' -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $regKey -Name 'InstallLocation' -Value $rootClean -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $regKey -Name 'UninstallString' -Value $uninstCmd -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $regKey -Name 'URLInfoAbout'    -Value ('https://github.com/' + (Get-Z2Repo $Root)) -PropertyType String -Force | Out-Null
        if (Test-Path -LiteralPath $ico) {
            New-ItemProperty -Path $regKey -Name 'DisplayIcon' -Value "$ico,0" -PropertyType String -Force | Out-Null
        }
        New-ItemProperty -Path $regKey -Name 'NoModify'      -Value 1 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $regKey -Name 'NoRepair'      -Value 1 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $regKey -Name 'EstimatedSize' -Value 12288 -PropertyType DWord -Force | Out-Null
    } catch {}
}

function Register-Z2TrayStartupTask([string]$Root) {
    try {
        $rootClean = Resolve-Z2Root $Root
        $guiScript = Join-Path $rootClean 'utils\gui_app.ps1'
        if (-not (Test-Path -LiteralPath $guiScript)) { return $false }
        $psExe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        $rootNoSlash = Format-Z2DirNoSlash $rootClean
        $rootCliArg = Format-Z2CliPathArg $rootNoSlash
        $taskArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$guiScript`" -Root `"$rootCliArg`" -StartInTray"

        $sched = New-Object -ComObject 'Schedule.Service'
        $sched.Connect()
        $folder = $sched.GetFolder('\')
        try {
            $existing = $folder.GetTask('Zapret2KotekTray')
            if ($null -ne $existing -and $existing.Enabled) {
                $exActs = $existing.Definition.Actions
                if ($null -ne $exActs -and $exActs.Count -gt 0) {
                    $exAct = $exActs.Item(1)
                    if ($exAct.Path -ieq $psExe -and $exAct.Arguments -ieq $taskArgs -and $exAct.WorkingDirectory -ieq $rootNoSlash) {
                        return $true
                    }
                }
            }
        } catch {}
        $td = $sched.NewTask(0)
        $td.RegistrationInfo.Description = 'Zapret2 Kotek — тихий запуск иконки в трее при входе в Windows (без UAC)'
        $td.RegistrationInfo.Author = 'Zapret2 Kotek'
        $td.Principal.LogonType = 3
        $td.Principal.RunLevel  = 1
        $td.Settings.Enabled = $true
        $td.Settings.Hidden  = $false
        $td.Settings.DisallowStartIfOnBatteries = $false
        $td.Settings.StopIfGoingOnBatteries     = $false
        $td.Settings.ExecutionTimeLimit         = 'PT0S'
        $td.Settings.MultipleInstances          = 2
        $td.Settings.AllowDemandStart           = $true

        $trig = $td.Triggers.Create(9)
        $trig.Enabled = $true
        $trig.Delay   = 'PT5S'

        $act = $td.Actions.Create(0)
        $act.Path             = $psExe
        $act.Arguments        = $taskArgs
        $act.WorkingDirectory = $rootNoSlash

        $folder.RegisterTaskDefinition('Zapret2KotekTray', $td, 6, $null, $null, 3, $null) | Out-Null
        return $true
    } catch { return $false }
}

function Unregister-Z2TrayStartupTask {
    $ok = $false
    try {
        $sched = New-Object -ComObject 'Schedule.Service'
        $sched.Connect()
        $folder = $sched.GetFolder('\')
        try {
            $folder.DeleteTask('Zapret2KotekTray', 0)
            $ok = $true
        } catch {
            if ($_.Exception.HResult -eq -2147024894) {
                $ok = $true
            }
        }
    } catch {}
    if (-not $ok) {
        try {
            $global:LASTEXITCODE = 0
            & "$env:SystemRoot\System32\schtasks.exe" /Delete /TN 'Zapret2KotekTray' /F >$null 2>&1
            if ($LASTEXITCODE -eq 0) { $ok = $true }
        } catch {}
    }
    return $ok
}
function Test-Z2IsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $pr = New-Object Security.Principal.WindowsPrincipal($id)
        return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Stop-Z2ServiceAndProcess {
    param(
        [string]$ServiceName = 'zapret',
        [int]$ServiceTimeoutSec = 5,
        [int]$ProcessTimeoutMs = 3000
    )
    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($null -ne $svc) {
        try {
            if ($svc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                try {
                    if ($svc.Status -ne [System.ServiceProcess.ServiceControllerStatus]::StopPending) {
                        $svc.Stop()
                    }
                } catch {}
                try {
                    $svc.WaitForStatus(
                        [System.ServiceProcess.ServiceControllerStatus]::Stopped,
                        [TimeSpan]::FromSeconds($ServiceTimeoutSec)
                    )
                } catch {}
            }
        } finally {
            try { $svc.Dispose() } catch {}
        }
    }
    foreach ($pn in @('winws2', 'winws')) {
        $procs = @(Get-Process -Name $pn -ErrorAction SilentlyContinue)
        foreach ($p in $procs) {
            try {
                if (-not $p.HasExited) {
                    $p.Kill()
                    [void]$p.WaitForExit($ProcessTimeoutMs)
                }
            } catch {}
        }
    }
}

function Unblock-Z2ProjectFiles {
    param([string]$Root = '')
    if (-not $Root) { $Root = Resolve-Z2Root $Root }
    if (-not $Root -or -not (Test-Path -LiteralPath $Root)) { return }
    $probeFiles = @(
        (Join-Path $Root 'bin\winws2.exe'),
        (Join-Path $Root 'bin\tg-ws-proxy.exe'),
        (Join-Path $Root '!_START_KOTEK.bat'),
        (Join-Path $Root 'utils\gui_app.ps1'),
        (Join-Path $Root 'utils\launch_gui.vbs')
    )
    $hasMotw = $false
    foreach ($pf in $probeFiles) {
        try {
            if ((Test-Path -LiteralPath $pf) -and $null -ne (Get-Item -LiteralPath $pf -Stream Zone.Identifier -ErrorAction SilentlyContinue)) {
                $hasMotw = $true
                break
            }
        } catch {}
    }
    if (-not $hasMotw) { return }
    $dirSpecs = @(
        @{ Dir = $Root;                               Filter = '*.bat' },
        @{ Dir = (Join-Path $Root 'bin');             Filter = '*' },
        @{ Dir = (Join-Path $Root 'utils');           Filter = '*' },
        @{ Dir = (Join-Path $Root 'strategies');      Filter = '*.bat' },
        @{ Dir = (Join-Path $Root 'configs_archive'); Filter = '*.bat' }
    )
    foreach ($spec in $dirSpecs) {
        if (-not (Test-Path -LiteralPath $spec.Dir)) { continue }
        try {
            Get-ChildItem -LiteralPath $spec.Dir -Filter $spec.Filter -File -ErrorAction SilentlyContinue | ForEach-Object {
                try {
                    if ($null -ne (Get-Item -LiteralPath $_.FullName -Stream Zone.Identifier -ErrorAction SilentlyContinue)) {
                        Unblock-File -LiteralPath $_.FullName -ErrorAction SilentlyContinue
                    }
                } catch {}
            }
        } catch {}
    }
}

function Start-Z2WinwsProcess {
    param(
        [Parameter(Mandatory = $true)][string]$WinwsExe,
        [Parameter(Mandatory = $true)][string]$ConfPath,
        [string]$WorkingDirectory = ''
    )
    # Remove Zone.Identifier (Mark of the Web) if present so manual/Explorer runs also stay clean
    try {
        if ($null -ne (Get-Item -LiteralPath $WinwsExe -Stream Zone.Identifier -ErrorAction SilentlyContinue)) {
            Unblock-File -LiteralPath $WinwsExe -ErrorAction SilentlyContinue
        }
    } catch {}
    # UseShellExecute = $false calls CreateProcess directly, bypassing ShellExecuteEx
    # Attachment Execution Services ("Open File - Security Warning" popups on MotW files)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName               = $WinwsExe
    $psi.Arguments              = "@`"$ConfPath`""
    $psi.UseShellExecute        = $false
    $psi.CreateNoWindow         = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    if ($WorkingDirectory) {
        $psi.WorkingDirectory = $WorkingDirectory
    }
    $proc = [System.Diagnostics.Process]::Start($psi)
    if ($null -ne $proc) {
        try { $proc.BeginOutputReadLine() } catch {}
        try { $proc.BeginErrorReadLine() } catch {}
    }
    return $proc
}

function Get-Z2Targets {
    param(
        [string]$Root = '',
        [ValidateSet('CORE', 'ALL')]
        [string]$Mode = 'CORE'
    )
    $list = New-Object System.Collections.Generic.List[object]
    $tFile = Join-Path (Resolve-Z2Root $Root) 'utils\targets.txt'
    if (Test-Path -LiteralPath $tFile) {
        foreach ($tl in (Get-Content -LiteralPath $tFile -Encoding UTF8 -ErrorAction SilentlyContinue)) {
            $tt = $tl.Trim()
            if (-not $tt -or $tt.StartsWith('#')) { continue }
            $tp = $tt -split '\|'
            if ($tp.Count -ge 3) {
                $cat  = $tp[0].Trim().ToUpperInvariant()
                $tmod = $tp[1].Trim().ToUpperInvariant()
                $url  = $tp[2].Trim()
                if ($url -and ($Mode -eq 'ALL' -or $tmod -eq 'CORE')) {
                    $list.Add([PSCustomObject]@{ Cat = $cat; Mode = $tmod; Url = $url })
                }
            }
        }
    }
    if ($list.Count -eq 0) {
        $fallback = @(
            @{ Cat='YT';  Mode='CORE'; Url='https://www.youtube.com' },
            @{ Cat='YT';  Mode='CORE'; Url='https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg' },
            @{ Cat='YT';  Mode='CORE'; Url='https://yt3.ggpht.com' },
            @{ Cat='YT';  Mode='CORE'; Url='https://jnn-pa.googleapis.com' },
            @{ Cat='YT';  Mode='CORE'; Url='https://redirector.googlevideo.com' },
            @{ Cat='YT';  Mode='EXT';  Url='https://m.youtube.com' },
            @{ Cat='YT';  Mode='EXT';  Url='https://play.google.com' },
            @{ Cat='DC';  Mode='CORE'; Url='https://discord.com' },
            @{ Cat='DC';  Mode='CORE'; Url='https://discord.com/api/v10/gateway' },
            @{ Cat='DC';  Mode='CORE'; Url='https://cdn.discordapp.com' },
            @{ Cat='DC';  Mode='CORE'; Url='https://discord.gg' },
            @{ Cat='DC';  Mode='EXT';  Url='https://media.discordapp.net' },
            @{ Cat='DC';  Mode='EXT';  Url='https://status.discord.com' },
            @{ Cat='TG';  Mode='EXT';  Url='https://web.telegram.org' },
            @{ Cat='TG';  Mode='EXT';  Url='https://t.me' },
            @{ Cat='WEB'; Mode='CORE'; Url='https://cloudflare-dns.com' },
            @{ Cat='WEB'; Mode='CORE'; Url='https://one.one.one.one' },
            @{ Cat='WEB'; Mode='CORE'; Url='https://speed.cloudflare.com/__down?bytes=262144' },
            @{ Cat='WEB'; Mode='CORE'; Url='https://7tv.io' },
            @{ Cat='WEB'; Mode='CORE'; Url='https://cdn.7tv.app' },
            @{ Cat='WEB'; Mode='CORE'; Url='https://betterttv.net' },
            @{ Cat='WEB'; Mode='CORE'; Url='https://frankerfacez.com' },
            @{ Cat='WEB'; Mode='CORE'; Url='https://raw.githubusercontent.com' },
            @{ Cat='WEB'; Mode='EXT';  Url='https://github.com' },
            @{ Cat='WEB'; Mode='EXT';  Url='https://soundcloud.com' },
            @{ Cat='WEB'; Mode='EXT';  Url='https://rutracker.org' },
            @{ Cat='WEB'; Mode='EXT';  Url='https://ntc.party' }
        )
        foreach ($fb in $fallback) {
            if ($Mode -eq 'ALL' -or $fb.Mode -eq 'CORE') {
                $list.Add([PSCustomObject]$fb)
            }
        }
    }
    return $list.ToArray()
}

function Get-Z2ZapretDepend {
    try {
        $regPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\NlaSvc'
        if (Test-Path -LiteralPath $regPath) {
            $st = (Get-ItemProperty -LiteralPath $regPath -Name 'Start' -ErrorAction SilentlyContinue).Start
            if ($null -ne $st -and [int]$st -ne 4) { return 'BFE/nlasvc' }
        }
    } catch {}
    return 'BFE'
}

function Ensure-Z2TcpTimestamps {
    if ($global:Z2TcpTimestampsEnsured) { return }
    if (-not (Test-Z2IsAdmin)) { return }
    try {
        $netshExe = "$env:SystemRoot\System32\netsh.exe"
        if (-not (Test-Path -LiteralPath $netshExe)) { $netshExe = 'netsh.exe' }
        $global:LASTEXITCODE = 0
        & $netshExe interface tcp set global timestamps=enabled >$null 2>&1
        if ($LASTEXITCODE -eq 0) { $global:Z2TcpTimestampsEnsured = $true }
    } catch {}
}

function Ensure-Z2DwmHelper {
    if ('WinDwmHelper' -as [type]) { return }
    try {
        $dwmAsmName = New-Object System.Reflection.AssemblyName('Z2WinDwmDyn')
        $dwmAsm = [AppDomain]::CurrentDomain.DefineDynamicAssembly($dwmAsmName, [System.Reflection.Emit.AssemblyBuilderAccess]::Run)
        $dwmMod = $dwmAsm.DefineDynamicModule('Z2WinDwmMod')
        $dwmType = $dwmMod.DefineType('WinDwmHelper', [System.Reflection.TypeAttributes]::Public -bor [System.Reflection.TypeAttributes]::Abstract -bor [System.Reflection.TypeAttributes]::Sealed)
        $pinvFlags = [System.Reflection.MethodAttributes]::Public -bor [System.Reflection.MethodAttributes]::Static -bor [System.Reflection.MethodAttributes]::PinvokeImpl
        $stdConv = [System.Reflection.CallingConventions]::Standard
        $winapi = [System.Runtime.InteropServices.CallingConvention]::Winapi
        $autoCs = [System.Runtime.InteropServices.CharSet]::Auto

        $dwmMb = $dwmType.DefinePInvokeMethod(
            'DwmSetWindowAttribute', 'dwmapi.dll', $pinvFlags, $stdConv,
            [int], [Type[]]@([IntPtr], [int], [int].MakeByRefType(), [int]), $winapi, $autoCs
        )
        $dwmMb.SetImplementationFlags($dwmMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        $flushMb = $dwmType.DefinePInvokeMethod(
            'DwmFlush', 'dwmapi.dll', $pinvFlags, $stdConv,
            [int], [Type[]]@(), $winapi, $autoCs
        )
        $flushMb.SetImplementationFlags($flushMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        $csbMb = $dwmType.DefinePInvokeMethod(
            'CreateSolidBrush', 'gdi32.dll', $pinvFlags, $stdConv,
            [IntPtr], [Type[]]@([int]), $winapi, $autoCs
        )
        $csbMb.SetImplementationFlags($csbMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        $delMb = $dwmType.DefinePInvokeMethod(
            'DeleteObject', 'gdi32.dll', $pinvFlags, $stdConv,
            [bool], [Type[]]@([IntPtr]), $winapi, $autoCs
        )
        $delMb.SetImplementationFlags($delMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        $sclPtrMb = $dwmType.DefinePInvokeMethod(
            'SetClassLongPtrW', 'user32.dll', $pinvFlags, $stdConv,
            [IntPtr], [Type[]]@([IntPtr], [int], [IntPtr]), $winapi, [System.Runtime.InteropServices.CharSet]::Unicode
        )
        $sclPtrMb.SetImplementationFlags($sclPtrMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        $sclMb = $dwmType.DefinePInvokeMethod(
            'SetClassLongW', 'user32.dll', $pinvFlags, $stdConv,
            [IntPtr], [Type[]]@([IntPtr], [int], [IntPtr]), $winapi, [System.Runtime.InteropServices.CharSet]::Unicode
        )
        $sclMb.SetImplementationFlags($sclMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        $gclPtrMb = $dwmType.DefinePInvokeMethod(
            'GetClassLongPtrW', 'user32.dll', $pinvFlags, $stdConv,
            [IntPtr], [Type[]]@([IntPtr], [int]), $winapi, [System.Runtime.InteropServices.CharSet]::Unicode
        )
        $gclPtrMb.SetImplementationFlags($gclPtrMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        $gclMb = $dwmType.DefinePInvokeMethod(
            'GetClassLongW', 'user32.dll', $pinvFlags, $stdConv,
            [IntPtr], [Type[]]@([IntPtr], [int]), $winapi, [System.Runtime.InteropServices.CharSet]::Unicode
        )
        $gclMb.SetImplementationFlags($gclMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        $sfwMb = $dwmType.DefinePInvokeMethod(
            'SetForegroundWindow', 'user32.dll', $pinvFlags, $stdConv,
            [bool], [Type[]]@([IntPtr]), $winapi, $autoCs
        )
        $sfwMb.SetImplementationFlags($sfwMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        $dpiCtxMb = $dwmType.DefinePInvokeMethod(
            'SetProcessDpiAwarenessContext', 'user32.dll', $pinvFlags, $stdConv,
            [bool], [Type[]]@([IntPtr]), $winapi, $autoCs
        )
        $dpiCtxMb.SetImplementationFlags($dpiCtxMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        $dpiAwareMb = $dwmType.DefinePInvokeMethod(
            'SetProcessDPIAware', 'user32.dll', $pinvFlags, $stdConv,
            [bool], [Type[]]@(), $winapi, $autoCs
        )
        $dpiAwareMb.SetImplementationFlags($dpiAwareMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        [void]$dwmType.CreateType()
    } catch {}
}

function Enable-Z2PerMonitorDpi {
    Ensure-Z2DwmHelper
    if (-not ('WinDwmHelper' -as [type])) { return }
    try {
        # DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4, fallback PER_MONITOR_AWARE = -3, then legacy SetProcessDPIAware
        if (-not [WinDwmHelper]::SetProcessDpiAwarenessContext([IntPtr](-4))) {
            if (-not [WinDwmHelper]::SetProcessDpiAwarenessContext([IntPtr](-3))) {
                [void][WinDwmHelper]::SetProcessDPIAware()
            }
        }
    } catch {
        try { [void][WinDwmHelper]::SetProcessDPIAware() } catch {}
    }
}

function Set-Z2WindowDarkBackground([IntPtr]$Hwnd, $Color = 0x00171413) {
    if ($Hwnd -eq [IntPtr]::Zero) { return }
    Ensure-Z2DwmHelper
    if (-not ('WinDwmHelper' -as [type])) { return }
    try {
        [int]$bgr = 0x00171413
        if ($Color -is [string]) {
            $hex = $Color.Trim()
            if ($hex -match '^#?([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})$') {
                $r = [Convert]::ToInt32($Matches[1], 16)
                $g = [Convert]::ToInt32($Matches[2], 16)
                $b = [Convert]::ToInt32($Matches[3], 16)
                $bgr = ($b -shl 16) -bor ($g -shl 8) -bor $r
            } elseif ($hex -match '^#[0-9A-Fa-f]{2}([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})$') {
                $r = [Convert]::ToInt32($Matches[1], 16)
                $g = [Convert]::ToInt32($Matches[2], 16)
                $b = [Convert]::ToInt32($Matches[3], 16)
                $bgr = ($b -shl 16) -bor ($g -shl 8) -bor $r
            }
        } elseif ($null -ne $Color) {
            $bgr = ([int]$Color) -band 0x00FFFFFF
        }

        if ($null -eq $global:Z2WindowBgMap) {
            $global:Z2WindowBgMap = New-Object 'System.Collections.Generic.Dictionary[Int64,object]'
        }
        if ($null -eq $global:Z2OwnedBgBrushes) {
            $global:Z2OwnedBgBrushes = New-Object 'System.Collections.Generic.HashSet[Int64]'
        }

        $is64 = ([IntPtr]::Size -eq 8)
        $hKey = $Hwnd.ToInt64()
        $curBrush = if ($is64) {
            [WinDwmHelper]::GetClassLongPtrW($Hwnd, -10)
        } else {
            [WinDwmHelper]::GetClassLongW($Hwnd, -10)
        }
        if ($global:Z2WindowBgMap.ContainsKey($hKey)) {
            $rec = $global:Z2WindowBgMap[$hKey]
            if ($null -ne $rec -and $rec.Color -eq $bgr -and $curBrush -eq $rec.Brush -and $curBrush -ne [IntPtr]::Zero) {
                return
            }
        }

        # Each WPF Window registers its own HwndWrapper class; Windows frees class hbrBackground on UnregisterClass,
        # so every window class MUST own its dedicated HBRUSH (never share one brush across windows).
        $newBrush = [WinDwmHelper]::CreateSolidBrush($bgr)
        if ($newBrush -eq [IntPtr]::Zero) { return }

        $prevBrush = if ($is64) {
            [WinDwmHelper]::SetClassLongPtrW($Hwnd, -10, $newBrush)
        } else {
            [WinDwmHelper]::SetClassLongW($Hwnd, -10, $newBrush)
        }
        $appliedBrush = if ($is64) {
            [WinDwmHelper]::GetClassLongPtrW($Hwnd, -10)
        } else {
            [WinDwmHelper]::GetClassLongW($Hwnd, -10)
        }
        if ($appliedBrush -ne $newBrush) {
            try { [void][WinDwmHelper]::DeleteObject($newBrush) } catch {}
            return
        }

        [void]$global:Z2OwnedBgBrushes.Add($newBrush.ToInt64())
        $global:Z2WindowBgMap[$hKey] = @{ Brush = $newBrush; Color = $bgr }
        if ($prevBrush -ne [IntPtr]::Zero -and $prevBrush -ne $newBrush -and $global:Z2OwnedBgBrushes.Remove($prevBrush.ToInt64())) {
            try { [void][WinDwmHelper]::DeleteObject($prevBrush) } catch {}
        }
    } catch {}
}

function Unregister-Z2WindowDarkBackground([IntPtr]$Hwnd) {
    if ($Hwnd -eq [IntPtr]::Zero) { return }
    try {
        $hKey = $Hwnd.ToInt64()
        if ($null -ne $global:Z2WindowBgMap -and $global:Z2WindowBgMap.ContainsKey($hKey)) {
            $rec = $global:Z2WindowBgMap[$hKey]
            if ($null -ne $rec -and $null -ne $rec.Brush -and $rec.Brush -ne [IntPtr]::Zero -and $null -ne $global:Z2OwnedBgBrushes) {
                [void]$global:Z2OwnedBgBrushes.Remove($rec.Brush.ToInt64())
            }
            [void]$global:Z2WindowBgMap.Remove($hKey)
        }
    } catch {}
}

function Clear-Z2WindowDarkBackground {
    # Class background brushes assigned via GCLP_HBRBACKGROUND are owned by Win32 and freed on UnregisterClass / exit.
    try {
        if ($null -ne $global:Z2WindowBgMap) { $global:Z2WindowBgMap.Clear() }
        if ($null -ne $global:Z2OwnedBgBrushes) { $global:Z2OwnedBgBrushes.Clear() }
    } catch {}
    $global:Z2DarkBgBrush = [IntPtr]::Zero
    $global:Z2DarkBgBrushColor = $null
}

function Get-Z2AccentPalette([string]$AccentHex = '#9FC7B8') {
    $acc = if ($AccentHex -match '^#[0-9A-Fa-f]{6}$') { $AccentHex.ToUpperInvariant() } else { '#9FC7B8' }
    $r = [Convert]::ToInt32($acc.Substring(1, 2), 16)
    $g = [Convert]::ToInt32($acc.Substring(3, 2), 16)
    $b = [Convert]::ToInt32($acc.Substring(5, 2), 16)

    $toLin = {
        param([int]$ch)
        $s = $ch / 255.0
        if ($s -le 0.03928) { return ($s / 12.92) }
        return [Math]::Pow((($s + 0.055) / 1.055), 2.4)
    }
    $getLum = {
        param([int]$cr, [int]$cg, [int]$cb)
        return (0.2126 * (& $toLin $cr)) + (0.7152 * (& $toLin $cg)) + (0.0722 * (& $toLin $cb))
    }
    $getContrast = {
        param([double]$l1, [double]$l2)
        $hi = if ($l1 -ge $l2) { $l1 } else { $l2 }
        $lo = if ($l1 -ge $l2) { $l2 } else { $l1 }
        return (($hi + 0.05) / ($lo + 0.05))
    }
    $rgbToHsl = {
        param([int]$cr, [int]$cg, [int]$cb)
        $rf = $cr / 255.0; $gf = $cg / 255.0; $bf = $cb / 255.0
        $mx = [Math]::Max($rf, [Math]::Max($gf, $bf))
        $mn = [Math]::Min($rf, [Math]::Min($gf, $bf))
        $l  = ($mx + $mn) / 2.0
        $d  = $mx - $mn
        if ($d -le 0.00001) {
            return @(0.0, 0.0, $l)
        }
        $s = if ($l -gt 0.5) { $d / (2.0 - $mx - $mn) } else { $d / ($mx + $mn) }
        $h = 0.0
        if ($mx -eq $rf) {
            $h = (($gf - $bf) / $d) + $(if ($gf -lt $bf) { 6.0 } else { 0.0 })
        } elseif ($mx -eq $gf) {
            $h = (($bf - $rf) / $d) + 2.0
        } else {
            $h = (($rf - $gf) / $d) + 4.0
        }
        $h = ($h * 60.0) % 360.0
        if ($h -lt 0.0) { $h += 360.0 }
        return @($h, $s, $l)
    }
    $hslToRgb = {
        param([double]$h, [double]$s, [double]$l)
        if ($s -le 0.00001) {
            $v = [Math]::Max(0, [Math]::Min(255, [int][Math]::Round($l * 255.0)))
            return @($v, $v, $v)
        }
        $q = if ($l -lt 0.5) { $l * (1.0 + $s) } else { $l + $s - ($l * $s) }
        $p = (2.0 * $l) - $q
        $hk = ($h % 360.0) / 360.0
        if ($hk -lt 0.0) { $hk += 1.0 }
        $hue2rgb = {
            param([double]$pv, [double]$qv, [double]$t)
            if ($t -lt 0.0) { $t += 1.0 }
            if ($t -gt 1.0) { $t -= 1.0 }
            if ($t -lt (1.0 / 6.0)) { return ($pv + ($qv - $pv) * 6.0 * $t) }
            if ($t -lt 0.5)         { return $qv }
            if ($t -lt (2.0 / 3.0)) { return ($pv + ($qv - $pv) * ((2.0 / 3.0) - $t) * 6.0) }
            return $pv
        }
        $rr = [Math]::Max(0, [Math]::Min(255, [int][Math]::Round((& $hue2rgb $p $q ($hk + 1.0 / 3.0)) * 255.0)))
        $gg = [Math]::Max(0, [Math]::Min(255, [int][Math]::Round((& $hue2rgb $p $q $hk) * 255.0)))
        $bb = [Math]::Max(0, [Math]::Min(255, [int][Math]::Round((& $hue2rgb $p $q ($hk - 1.0 / 3.0)) * 255.0)))
        return @($rr, $gg, $bb)
    }
    $mixHex = {
        param([int]$cr, [int]$cg, [int]$cb, [int]$tr, [int]$tg, [int]$tb, [double]$t)
        $nr = [Math]::Max(0, [Math]::Min(255, [int][Math]::Round($cr + ($tr - $cr) * $t)))
        $ng = [Math]::Max(0, [Math]::Min(255, [int][Math]::Round($cg + ($tg - $cg) * $t)))
        $nb = [Math]::Max(0, [Math]::Min(255, [int][Math]::Round($cb + ($tb - $cb) * $t)))
        return ('#{0:X2}{1:X2}{2:X2}' -f $nr, $ng, $nb)
    }

    $bgLum   = & $getLum 18 19 22    # #121316 base dark
    $cardLum = & $getLum 32 35 42    # #20232A elevated dark card

    $hsl = & $rgbToHsl $r $g $b
    $h0 = [double]$hsl[0]
    $s0 = [double]$hsl[1]
    $l0 = [double]$hsl[2]
    $isMono = ($s0 -lt 0.12)

    if ($isMono) {
        $ar = 230; $ag = 234; $ab = 240
        $acc    = '#E6EAF0'
        $hover  = '#F2F5F9'
        $press  = '#CBD2DD'
        $light  = '#E6EAF0'
        $text   = '#E6EAF0'
        $soft   = '#1FE6EAF0'
        $border = '#3CE6EAF0'
        $fg     = '#121316'

        $surfRail   = '#0F1013'
        $surfBg     = '#131417'
        $surfSubtle = '#17191E'
        $surfCard   = '#1B1D23'
        $surfHero   = '#21242B'
        $surfHigh   = '#262A33'
        $surfHover  = '#2E333E'
    } else {
        # Chromatic Windows accent: strictly preserve native Hue, lift L only as needed for dark-mode contrast
        $ar = $r; $ag = $g; $ab = $b
        $lAcc = $l0
        $accLum = & $getLum $ar $ag $ab
        if ((& $getContrast $accLum $cardLum) -lt 3.05) {
            $lo = $l0; $hi = 0.86
            for ($it = 0; $it -lt 22; $it++) {
                $mid = ($lo + $hi) / 2.0
                $rgbM = & $hslToRgb $h0 $s0 $mid
                $lumM = & $getLum $rgbM[0] $rgbM[1] $rgbM[2]
                if ((& $getContrast $lumM $cardLum) -ge 3.15) { $hi = $mid } else { $lo = $mid }
            }
            $lAcc = $hi
            $rgbA = & $hslToRgb $h0 $s0 $lAcc
            $ar = $rgbA[0]; $ag = $rgbA[1]; $ab = $rgbA[2]
            $accLum = & $getLum $ar $ag $ab
        }
        $acc = ('#{0:X2}{1:X2}{2:X2}' -f $ar, $ag, $ab)

        $cDark  = & $getContrast $accLum $bgLum
        $cWhite = & $getContrast 1.0 $accLum
        $fg = if ($cDark -ge $cWhite) { '#121316' } else { '#FFFFFF' }

        # Text / Light accent: >= 4.5:1 even on elevated dark cards, same native Hue
        if ((& $getContrast $accLum $cardLum) -ge 4.65) {
            $tr = $ar; $tg = $ag; $tb = $ab
        } else {
            $lo = $lAcc; $hi = 0.90
            for ($it = 0; $it -lt 22; $it++) {
                $mid = ($lo + $hi) / 2.0
                $rgbM = & $hslToRgb $h0 $s0 $mid
                $lumM = & $getLum $rgbM[0] $rgbM[1] $rgbM[2]
                if ((& $getContrast $lumM $cardLum) -ge 4.85) { $hi = $mid } else { $lo = $mid }
            }
            $rgbT = & $hslToRgb $h0 $s0 $hi
            $tr = $rgbT[0]; $tg = $rgbT[1]; $tb = $rgbT[2]
        }
        $text  = ('#{0:X2}{1:X2}{2:X2}' -f $tr, $tg, $tb)
        $light = $text

        $hover  = if ($accLum -gt 0.72) { & $mixHex $ar $ag $ab 255 255 255 0.22 } else { & $mixHex $ar $ag $ab 255 255 255 0.13 }
        $press  = & $mixHex $ar $ag $ab 0   0   0   0.16
        $soft   = ('#24{0:X2}{1:X2}{2:X2}' -f $ar, $ag, $ab)
        $border = ('#4A{0:X2}{1:X2}{2:X2}' -f $ar, $ag, $ab)

        # Material You / Windows 11 Mica surface tint (2% - 4.5% of active accent)
        $surfRail   = & $mixHex 15 16 19 $ar $ag $ab 0.020
        $surfBg     = & $mixHex 19 20 23 $ar $ag $ab 0.025
        $surfSubtle = & $mixHex 23 25 30 $ar $ag $ab 0.030
        $surfCard   = & $mixHex 27 29 34 $ar $ag $ab 0.035
        $surfHero   = & $mixHex 33 36 43 $ar $ag $ab 0.045
        $surfHigh   = & $mixHex 38 41 50 $ar $ag $ab 0.040
        $surfHover  = & $mixHex 46 50 61 $ar $ag $ab 0.050
    }

    $bgR = [Convert]::ToInt32($surfBg.Substring(1, 2), 16)
    $bgG = [Convert]::ToInt32($surfBg.Substring(3, 2), 16)
    $bgB = [Convert]::ToInt32($surfBg.Substring(5, 2), 16)
    $capBgr = ([int]$bgB -shl 16) -bor ([int]$bgG -shl 8) -bor [int]$bgR

    return [PSCustomObject]@{
        Accent        = $acc
        Hover         = $hover
        Press         = $press
        Light         = $light
        Soft          = $soft
        AccentSoft    = $soft
        Border        = $border
        BorderSubtle  = '#14FFFFFF'
        Fg            = $fg
        Text          = $text
        AccentText    = $text
        IsMonochrome  = $isMono
        Hue           = [Math]::Round($h0, 1)
        SurfaceRail   = $surfRail
        SurfaceBg     = $surfBg
        SurfaceSubtle = $surfSubtle
        SurfaceCard   = $surfCard
        SurfaceHero   = $surfHero
        SurfaceHigh   = $surfHigh
        SurfaceHover  = $surfHover
        CaptionBgr    = $capBgr
    }
}

function Get-Z2DialogStyles([string]$AccentHex = '#9FC7B8') {
    $p = Get-Z2AccentPalette $AccentHex
    $tpl = @'
        <SolidColorBrush x:Key="AccentBrush" Color="__ACCENT__"/>
        <SolidColorBrush x:Key="AccentHoverBrush" Color="__ACCENT_HOVER__"/>
        <SolidColorBrush x:Key="AccentPressBrush" Color="__ACCENT_PRESS__"/>
        <SolidColorBrush x:Key="AccentLightBrush" Color="__ACCENT_LIGHT__"/>
        <SolidColorBrush x:Key="AccentSoftBrush" Color="__ACCENT_SOFT__"/>
        <SolidColorBrush x:Key="AccentBorderBrush" Color="__ACCENT_BORDER__"/>
        <SolidColorBrush x:Key="AccentFgBrush" Color="__ACCENT_FG__"/>
        <SolidColorBrush x:Key="AccentTextBrush" Color="__ACCENT_TEXT__"/>
        <SolidColorBrush x:Key="SurfaceBgBrush" Color="__SURF_BG__"/>
        <SolidColorBrush x:Key="SurfaceSubtleBrush" Color="__SURF_SUBTLE__"/>
        <SolidColorBrush x:Key="SurfaceCardBrush" Color="__SURF_CARD__"/>
        <SolidColorBrush x:Key="SurfaceHeroBrush" Color="__SURF_HERO__"/>
        <SolidColorBrush x:Key="SurfaceHighBrush" Color="__SURF_HIGH__"/>
        <SolidColorBrush x:Key="SurfaceHoverBrush" Color="__SURF_HOVER__"/>
        <LinearGradientBrush x:Key="BorderSubtleBrush" StartPoint="0,0" EndPoint="0,1">
            <GradientStop Color="#32FFFFFF" Offset="0"/>
            <GradientStop Color="#15FFFFFF" Offset="0.34"/>
            <GradientStop Color="#0AFFFFFF" Offset="1"/>
        </LinearGradientBrush>
        <SolidColorBrush x:Key="DividerBrush" Color="#0FFFFFFF"/>
        <Style x:Key="Z2DlgFocusRing6">
            <Setter Property="Control.Template">
                <Setter.Value>
                    <ControlTemplate>
                        <Border Margin="-3,-2" CornerRadius="6" BorderBrush="{StaticResource AccentLightBrush}" BorderThickness="1.8" SnapsToDevicePixels="True" IsHitTestVisible="False"/>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="Z2DlgFocusRing8">
            <Setter Property="Control.Template">
                <Setter.Value>
                    <ControlTemplate>
                        <Border Margin="-2" CornerRadius="10" BorderBrush="{StaticResource AccentLightBrush}" BorderThickness="1.8" SnapsToDevicePixels="True" IsHitTestVisible="False"/>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="Z2DlgFocusRingPrimary">
            <Setter Property="Control.Template">
                <Setter.Value>
                    <ControlTemplate>
                        <Border Margin="-3" CornerRadius="11" BorderBrush="{StaticResource AccentLightBrush}" BorderThickness="1.8" SnapsToDevicePixels="True" IsHitTestVisible="False"/>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="Z2DlgFocusRingList">
            <Setter Property="Control.Template">
                <Setter.Value>
                    <ControlTemplate>
                        <Border Margin="0" CornerRadius="8" BorderBrush="{StaticResource AccentLightBrush}" BorderThickness="1.8" SnapsToDevicePixels="True" IsHitTestVisible="False"/>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="ToolTip">
            <Setter Property="Background" Value="{StaticResource SurfaceHeroBrush}"/>
            <Setter Property="Foreground" Value="#E2E6EE"/>
            <Setter Property="BorderBrush" Value="{StaticResource BorderSubtleBrush}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="10,7"/>
            <Setter Property="HasDropShadow" Value="True"/>
            <Setter Property="ContentTemplate">
                <Setter.Value>
                    <DataTemplate>
                        <TextBlock Text="{Binding}" TextWrapping="Wrap" MaxWidth="290" FontSize="13" LineHeight="18" Foreground="#F1F3F5"/>
                    </DataTemplate>
                </Setter.Value>
            </Setter>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ToolTip">
                        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter/>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="ScrollBar">
            <Setter Property="Width" Value="6"/>
            <Setter Property="MinWidth" Value="6"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ScrollBar">
                        <Grid Background="Transparent" Margin="1,2,1,2">
                            <Track x:Name="PART_Track" IsDirectionReversed="True">
                                <Track.DecreaseRepeatButton>
                                    <RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False"/>
                                </Track.DecreaseRepeatButton>
                                <Track.IncreaseRepeatButton>
                                    <RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False"/>
                                </Track.IncreaseRepeatButton>
                                <Track.Thumb>
                                    <Thumb>
                                        <Thumb.Template>
                                            <ControlTemplate TargetType="Thumb">
                                                <Border x:Name="thumbBd" Background="#36FFFFFF" CornerRadius="3"/>
                                                <ControlTemplate.Triggers>
                                                    <Trigger Property="IsMouseOver" Value="True">
                                                        <Setter TargetName="thumbBd" Property="Background" Value="#5CFFFFFF"/>
                                                    </Trigger>
                                                    <Trigger Property="IsDragging" Value="True">
                                                        <Setter TargetName="thumbBd" Property="Background" Value="{StaticResource AccentBrush}"/>
                                                    </Trigger>
                                                </ControlTemplate.Triggers>
                                            </ControlTemplate>
                                        </Thumb.Template>
                                    </Thumb>
                                </Track.Thumb>
                            </Track>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
            <Style.Triggers>
                <Trigger Property="Orientation" Value="Horizontal">
                    <Setter Property="Width" Value="Auto"/>
                    <Setter Property="MinWidth" Value="0"/>
                    <Setter Property="Height" Value="6"/>
                    <Setter Property="MinHeight" Value="6"/>
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="ScrollBar">
                                <Grid Background="Transparent" Margin="2,1,2,1">
                                    <Track x:Name="PART_Track" IsDirectionReversed="False">
                                        <Track.DecreaseRepeatButton>
                                            <RepeatButton Command="ScrollBar.PageLeftCommand" Opacity="0" Focusable="False"/>
                                        </Track.DecreaseRepeatButton>
                                        <Track.IncreaseRepeatButton>
                                            <RepeatButton Command="ScrollBar.PageRightCommand" Opacity="0" Focusable="False"/>
                                        </Track.IncreaseRepeatButton>
                                        <Track.Thumb>
                                            <Thumb>
                                                <Thumb.Template>
                                                    <ControlTemplate TargetType="Thumb">
                                                        <Border x:Name="thumbBdH" Background="#36FFFFFF" CornerRadius="3"/>
                                                        <ControlTemplate.Triggers>
                                                            <Trigger Property="IsMouseOver" Value="True">
                                                                <Setter TargetName="thumbBdH" Property="Background" Value="#5CFFFFFF"/>
                                                            </Trigger>
                                                            <Trigger Property="IsDragging" Value="True">
                                                                <Setter TargetName="thumbBdH" Property="Background" Value="{StaticResource AccentBrush}"/>
                                                            </Trigger>
                                                        </ControlTemplate.Triggers>
                                                    </ControlTemplate>
                                                </Thumb.Template>
                                            </Thumb>
                                        </Track.Thumb>
                                    </Track>
                                </Grid>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Trigger>
            </Style.Triggers>
        </Style>
        <Style x:Key="Z2DlgPrimaryBtn" TargetType="Button">
            <Setter Property="FocusVisualStyle" Value="{StaticResource Z2DlgFocusRingPrimary}"/>
            <Setter Property="Background" Value="{StaticResource AccentBrush}"/>
            <Setter Property="Foreground" Value="{StaticResource AccentFgBrush}"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Padding" Value="18,8"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="{StaticResource AccentHoverBrush}"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="{StaticResource AccentPressBrush}"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="bd" Property="Opacity" Value="0.42"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="Z2DlgSecBtn" TargetType="Button">
            <Setter Property="FocusVisualStyle" Value="{StaticResource Z2DlgFocusRing8}"/>
            <Setter Property="Background" Value="{StaticResource SurfaceHighBrush}"/>
            <Setter Property="Foreground" Value="#E2E6EE"/>
            <Setter Property="BorderBrush" Value="Transparent"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Padding" Value="14,8"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="{StaticResource SurfaceHoverBrush}"/>
                                <Setter Property="Foreground" Value="#FFFFFF"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="{StaticResource SurfaceSubtleBrush}"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="bd" Property="Opacity" Value="0.42"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="Z2DlgTabActive" TargetType="Button">
            <Setter Property="FocusVisualStyle" Value="{StaticResource Z2DlgFocusRing8}"/>
            <Setter Property="Background" Value="{StaticResource AccentSoftBrush}"/>
            <Setter Property="Foreground" Value="{StaticResource AccentTextBrush}"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Padding" Value="14,7"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Background="{TemplateBinding Background}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="Z2DlgTabInactive" TargetType="Button">
            <Setter Property="FocusVisualStyle" Value="{StaticResource Z2DlgFocusRing8}"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="#9CA3AF"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Padding" Value="14,7"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="{StaticResource SurfaceHighBrush}"/>
                                <Setter Property="Foreground" Value="#F1F3F5"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="Z2DlgCheckBox" TargetType="CheckBox">
            <Setter Property="FocusVisualStyle" Value="{StaticResource Z2DlgFocusRing6}"/>
            <Setter Property="Foreground" Value="#E5E7EB"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="CheckBox">
                        <Grid Background="Transparent">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Border x:Name="box" Grid.Column="0" Width="18" Height="18" CornerRadius="5"
                                    Background="{StaticResource SurfaceSubtleBrush}" BorderBrush="#38FFFFFF" BorderThickness="1.4"
                                    VerticalAlignment="Center" Margin="0,0,8,0">
                                <Path x:Name="checkMark" Data="M 0,4.2 L 3.2,7.4 L 9.4,0.8" Width="10" Height="8.5" Stretch="Uniform"
                                      Stroke="{StaticResource AccentFgBrush}" StrokeThickness="2.1"
                                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                      Visibility="Collapsed" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                            </Border>
                            <ContentPresenter Grid.Column="1" VerticalAlignment="Center" RecognizesAccessKey="True"/>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="box" Property="BorderBrush" Value="{StaticResource AccentBrush}"/>
                                <Setter TargetName="box" Property="Background" Value="{StaticResource SurfaceHighBrush}"/>
                            </Trigger>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter TargetName="box" Property="Background" Value="{StaticResource AccentBrush}"/>
                                <Setter TargetName="box" Property="BorderBrush" Value="{StaticResource AccentBrush}"/>
                                <Setter TargetName="checkMark" Property="Visibility" Value="Visible"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.45"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
'@
    return $tpl.Replace('__ACCENT__', $p.Accent).Replace('__ACCENT_HOVER__', $p.Hover).Replace('__ACCENT_PRESS__', $p.Press).Replace('__ACCENT_LIGHT__', $p.Light).Replace('__ACCENT_SOFT__', $p.Soft).Replace('__ACCENT_BORDER__', $p.Border).Replace('__ACCENT_FG__', $p.Fg).Replace('__ACCENT_TEXT__', $p.Text).Replace('__SURF_BG__', $p.SurfaceBg).Replace('__SURF_SUBTLE__', $p.SurfaceSubtle).Replace('__SURF_CARD__', $p.SurfaceCard).Replace('__SURF_HERO__', $p.SurfaceHero).Replace('__SURF_HIGH__', $p.SurfaceHigh).Replace('__SURF_HOVER__', $p.SurfaceHover)
}

function Set-Z2DialogChrome($Dialog, $OwnerWin = $null) {
    if ($null -eq $Dialog) { return }
    Ensure-Z2DwmHelper
    try {
        $Dialog.UseLayoutRounding = $true
        $Dialog.SnapsToDevicePixels = $true
        [System.Windows.Media.TextOptions]::SetTextRenderingMode($Dialog, [System.Windows.Media.TextRenderingMode]::ClearType)
        [System.Windows.Media.TextOptions]::SetTextFormattingMode($Dialog, [System.Windows.Media.TextFormattingMode]::Ideal)
        [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($Dialog, [System.Windows.Media.BitmapScalingMode]::HighQuality)
    } catch {}
    $capColorVal = 0x00171413
    try {
        $bgRes = $Dialog.Resources['SurfaceBgBrush']
        if ($bgRes -is [System.Windows.Media.SolidColorBrush]) {
            $Dialog.Background = $bgRes
            $c = $bgRes.Color
            $capColorVal = ([int]$c.B -shl 16) -bor ([int]$c.G -shl 8) -bor [int]$c.R
        }
    } catch {}
    $Dialog.Tag = @{ CapColor = $capColorVal; Hwnd = [IntPtr]::Zero }
    if ($null -ne $OwnerWin) {
        try {
            $Dialog.Owner = $OwnerWin
            $Dialog.WindowStartupLocation = [System.Windows.WindowStartupLocation]::CenterOwner
            if ($null -ne $OwnerWin.Icon) { $Dialog.Icon = $OwnerWin.Icon }
        } catch {
            $Dialog.WindowStartupLocation = [System.Windows.WindowStartupLocation]::CenterScreen
        }
    }
    try {
        $wa = [System.Windows.SystemParameters]::WorkArea
        if ($wa.Width -gt 200 -and $wa.Height -gt 200) {
            $maxDlgW = [Math]::Floor($wa.Width * 0.95)
            $maxDlgH = [Math]::Floor($wa.Height * 0.95)
            if ($Dialog.MinWidth -gt $maxDlgW)  { $Dialog.MinWidth  = [Math]::Max(360.0, $maxDlgW) }
            if ($Dialog.MinHeight -gt $maxDlgH) { $Dialog.MinHeight = [Math]::Max(320.0, $maxDlgH) }
            if ($Dialog.SizeToContent -eq [System.Windows.SizeToContent]::Manual) {
                if ($Dialog.Width -gt 0 -and -not [double]::IsNaN($Dialog.Width) -and $Dialog.Width -gt $maxDlgW) {
                    $Dialog.Width = [Math]::Max($Dialog.MinWidth, $maxDlgW)
                }
                if ($Dialog.Height -gt 0 -and -not [double]::IsNaN($Dialog.Height) -and $Dialog.Height -gt $maxDlgH) {
                    $Dialog.Height = [Math]::Max($Dialog.MinHeight, $maxDlgH)
                }
            } else {
                $Dialog.MaxHeight = $maxDlgH
            }
        }
    } catch {}
    $Dialog.Add_Loaded({
        param($s, $e)
        try {
            $wa = [System.Windows.SystemParameters]::WorkArea
            if ($wa.Width -le 200 -or $wa.Height -le 200) { return }
            $aw = if ($s.ActualWidth -gt 0) { $s.ActualWidth } else { $s.Width }
            $ah = if ($s.ActualHeight -gt 0) { $s.ActualHeight } else { $s.Height }
            if ($aw -gt 0 -and ($s.Left + $aw) -gt ($wa.Left + $wa.Width)) {
                $s.Left = [Math]::Max($wa.Left, $wa.Left + $wa.Width - $aw)
            }
            if ($s.Left -lt $wa.Left) { $s.Left = $wa.Left }
            if ($ah -gt 0 -and ($s.Top + $ah) -gt ($wa.Top + $wa.Height)) {
                $s.Top = [Math]::Max($wa.Top, $wa.Top + $wa.Height - $ah)
            }
            if ($s.Top -lt $wa.Top) { $s.Top = $wa.Top }
        } catch {}
    })
    $Dialog.Add_SourceInitialized({
        param($s, $e)
        try {
            $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($s)).Handle
            if ($hwnd -ne [IntPtr]::Zero -and ('WinDwmHelper' -as [type])) {
                $dark = 1
                [WinDwmHelper]::DwmSetWindowAttribute($hwnd, 20, [ref]$dark, 4) | Out-Null
                $capColor = 0x00171413
                if ($s.Tag -is [hashtable] -and $s.Tag.ContainsKey('CapColor')) {
                    $capColor = [int]$s.Tag.CapColor
                    $s.Tag.Hwnd = $hwnd
                } elseif ($s.Tag -is [int]) {
                    $capColor = [int]$s.Tag
                }
                [WinDwmHelper]::DwmSetWindowAttribute($hwnd, 35, [ref]$capColor, 4) | Out-Null
                Set-Z2WindowDarkBackground $hwnd $capColor
            }
        } catch {}
    })
    $Dialog.Add_Closed({
        param($s, $e)
        try {
            if ($s.Tag -is [hashtable] -and $s.Tag.ContainsKey('Hwnd') -and $s.Tag.Hwnd -ne [IntPtr]::Zero) {
                Unregister-Z2WindowDarkBackground $s.Tag.Hwnd
                $s.Tag.Hwnd = [IntPtr]::Zero
            }
        } catch {}
    })
}

function Protect-Z2SensitiveText([string]$Text, [int]$MaxLen = 0) {
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $r = $Text
    if (-not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
        $upEsc = [regex]::Escape($env:USERPROFILE)
        $r = [regex]::Replace($r, "(?i)$upEsc", '<USER_DIR>')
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
    if ($MaxLen -gt 0 -and $r.Length -gt $MaxLen) {
        $r = $r.Substring(0, $MaxLen) + "`n...[truncated]"
    }
    return $r
}
