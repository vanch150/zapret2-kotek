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
    return '1.3.8'
}

function Get-Z2BuildLabel([string]$Root) {
    $version = Get-Z2Version $Root
    $path = Join-Path $Root 'utils\preview.txt'
    try {
        if ([IO.File]::Exists($path)) {
            $label = [IO.File]::ReadAllText($path).Trim()
            if ($label -cmatch ('^' + [regex]::Escape($version) + '-preview\.[1-9]\d{0,2}$')) { return $label }
        }
    } catch {}
    return $version
}

# Compare numeric release versions and older prerelease labels.
function Compare-KotekVersion([string]$a, [string]$b) {
    $aClean = ([string]$a).Trim().TrimStart('v', 'V') -replace '\+.*$', ''
    $bClean = ([string]$b).Trim().TrimStart('v', 'V') -replace '\+.*$', ''

    $aCore = $aClean; $aPre = ''
    $bCore = $bClean; $bPre = ''
    $aDash = $aClean.IndexOf('-')
    if ($aDash -ge 0) { $aCore = $aClean.Substring(0, $aDash); $aPre = $aClean.Substring($aDash + 1) }
    $bDash = $bClean.IndexOf('-')
    if ($bDash -ge 0) { $bCore = $bClean.Substring(0, $bDash); $bPre = $bClean.Substring($bDash + 1) }

    $pa = @(([regex]::Matches($aCore, '\d+') | ForEach-Object { [int]$_.Value }))
    $pb = @(([regex]::Matches($bCore, '\d+') | ForEach-Object { [int]$_.Value }))
    $len = [Math]::Max($pa.Count, $pb.Count)
    for ($i = 0; $i -lt $len; $i++) {
        $va = if ($i -lt $pa.Count) { $pa[$i] } else { 0 }
        $vb = if ($i -lt $pb.Count) { $pb[$i] } else { 0 }
        if ($va -gt $vb) { return 1 }
        if ($va -lt $vb) { return -1 }
    }

    # Equal core versions: release (no prerelease) > prerelease
    if (-not $aPre -and -not $bPre) { return 0 }
    if (-not $aPre -and $bPre)      { return 1 }
    if ($aPre -and -not $bPre)      { return -1 }

    $ap = $aPre -split '\.'
    $bp = $bPre -split '\.'
    $plen = [Math]::Max($ap.Count, $bp.Count)
    for ($j = 0; $j -lt $plen; $j++) {
        if ($j -ge $ap.Count) { return -1 }
        if ($j -ge $bp.Count) { return 1 }
        $ia = 0; $ib = 0
        $isNumA = [int]::TryParse($ap[$j], [ref]$ia)
        $isNumB = [int]::TryParse($bp[$j], [ref]$ib)
        if ($isNumA -and $isNumB) {
            if ($ia -gt $ib) { return 1 }
            if ($ia -lt $ib) { return -1 }
        } else {
            $cmp = [string]::Compare($ap[$j], $bp[$j], [System.StringComparison]::OrdinalIgnoreCase)
            if ($cmp -gt 0) { return 1 }
            if ($cmp -lt 0) { return -1 }
        }
    }
    return 0
}

# The updater consumes only published stable releases. Compare their numeric version
# with the full installed label, even when version.txt is identical on both sides.
function Get-Z2StableUpdate($Release, [string]$CurrentBuild) {
    $tag = ([string]$Release.tag_name).Trim() -replace '^[vV]', ''
    if ($Release.draft -or $Release.prerelease -or $tag -notmatch '^\d+\.\d+\.\d+$' -or
        $CurrentBuild -notmatch '^v?\d+\.\d+\.\d+(?:-[0-9a-z.-]+)?$') { return $null }
    $number = $null
    if (-not [version]::TryParse($tag, [ref]$number) -or
        -not [version]::TryParse(($CurrentBuild.TrimStart('v','V') -split '-')[0], [ref]$number)) { return $null }
    return [pscustomobject]@{ Version=$tag; Direction=(Compare-KotekVersion $tag $CurrentBuild) }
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
        return (Get-ScheduledTask -TaskPath '\' -TaskName 'Zapret2KotekAutoUpdate' -ErrorAction SilentlyContinue)
    } catch { return $null }
}

# Get-Z2AutoUpdateTask uses the fast COM path first and falls back to a CIM task.
# Presence alone does not mean this copy is being updated.
function Test-Z2AutoUpdateTaskEnabled($Task, [string]$Root) {
    if ($null -eq $Task) { return $false }
    try {
        $name = 'Zapret2KotekAutoUpdate'
        if ($null -ne $Task.Definition) {
            if (-not $Task.Enabled -or $Task.Path -ine "\$name") { return $false }
            $actions = $Task.Definition.Actions
            if ($actions.Count -ne 1) { return $false }
            $act = $actions.Item(1)
            $Task = @{ TaskName=$name; TaskPath='\'; Actions=@(@{ Execute=$act.Path; Arguments=$act.Arguments }) }
        } elseif (-not $Task.Settings.Enabled -or $Task.State -eq 'Disabled') { return $false }
        return (Test-Z2OwnedTask $Task $Root $name)
    } catch { return $false }
}

# autoupdate.mode stores the last interval even when the user has switched scheduling off.
# Never reset that decision, overwrite a disabled task, or replace another installation's task.
function Test-Z2InitialAutoUpdate([string]$Root, [bool]$SetupSucceeded) {
    if (-not $SetupSucceeded) { return $false }
    if (Test-Path -LiteralPath (Join-Path $Root 'utils\autoupdate.mode') -ErrorAction Stop) { return $false }
    return ($null -eq (Get-Z2AutoUpdateTask))
}


function Build-Z2PerchFolderIcon {
    param(
        [string]$PerchPngPath,
        [string]$OutIcoPath,
        [string]$BadgePngPath = ''
    )
    try {
        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        if (-not ('Z2ShellFolderIconV2' -as [type])) {
            $csCode = @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public static class Z2ShellFolderIconV2 {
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
        IImageList iml = null;
        IntPtr hIcon = IntPtr.Zero;
        try {
            // 4 = SHIL_JUMBO (256x256), fallback 2 = SHIL_EXTRALARGE (48x48)
            int hr = SHGetImageList(4, ref iid, out iml);
            if (hr != 0 || iml == null) {
                hr = SHGetImageList(2, ref iid, out iml);
                if (hr != 0 || iml == null) return null;
            }
            hr = iml.GetIcon(shfi.iIcon, 1, ref hIcon);
            if (hr != 0 || hIcon == IntPtr.Zero) return null;
            using (Icon ic = Icon.FromHandle(hIcon)) {
                return ic.ToBitmap();
            }
        } finally {
            if (hIcon != IntPtr.Zero) DestroyIcon(hIcon);
            if (iml != null) { try { Marshal.FinalReleaseComObject(iml); } catch { } }
        }
    }

    public static int[] FindAlphaBounds(Bitmap bmp, int minAlpha) {
        if (bmp == null || bmp.Width <= 0 || bmp.Height <= 0) return null;
        int w = bmp.Width;
        int h = bmp.Height;
        int minX = w, maxX = -1, minY = h, maxY = -1;
        Rectangle rect = new Rectangle(0, 0, w, h);
        BitmapData data = bmp.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try {
            byte[] row = new byte[w * 4];
            long scan0 = data.Scan0.ToInt64();
            for (int y = 0; y < h; y++) {
                Marshal.Copy(new IntPtr(scan0 + (long)y * data.Stride), row, 0, row.Length);
                for (int x = 0; x < w; x++) {
                    if (row[(x << 2) + 3] > minAlpha) {
                        if (x < minX) minX = x;
                        if (x > maxX) maxX = x;
                        if (y < minY) minY = y;
                        if (y > maxY) maxY = y;
                    }
                }
            }
        } finally {
            bmp.UnlockBits(data);
        }
        if (maxX <= minX || maxY <= minY) return null;
        return new int[] { minX, minY, maxX, maxY };
    }

    public static int FindTopEdgeY(Bitmap bmp, int scanX0, int scanX1, int minY, int maxY, int minAlpha) {
        if (bmp == null || bmp.Width <= 0 || bmp.Height <= 0) return minY;
        int w = bmp.Width;
        int h = bmp.Height;
        if (scanX0 < 0) scanX0 = 0;
        if (scanX1 >= w) scanX1 = w - 1;
        if (minY < 0) minY = 0;
        if (maxY >= h) maxY = h - 1;
        if (scanX0 > scanX1 || minY > maxY) return minY;
        Rectangle rect = new Rectangle(0, 0, w, h);
        BitmapData data = bmp.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try {
            byte[] row = new byte[w * 4];
            long scan0 = data.Scan0.ToInt64();
            for (int y = minY; y <= maxY; y++) {
                Marshal.Copy(new IntPtr(scan0 + (long)y * data.Stride), row, 0, row.Length);
                for (int x = scanX0; x <= scanX1; x++) {
                    if (row[(x << 2) + 3] > minAlpha) return y;
                }
            }
        } finally {
            bmp.UnlockBits(data);
        }
        return minY;
    }
}
'@
            Add-Type -TypeDefinition $csCode -ReferencedAssemblies System.Drawing -ErrorAction Stop
        }

        $folderBmp = [Z2ShellFolderIconV2]::GetSystemFolderBitmap($env:SystemRoot)
        if ($null -eq $folderBmp) { return $false }

        $perchMs = $null
        $perchBmp = $null
        $comp256 = $null
        $g = $null
        $smallComp = $null
        $sg = $null
        $icoMs = $null
        $bw = $null

        try {
            $perchBytes = [System.IO.File]::ReadAllBytes($PerchPngPath)
            $perchMs = New-Object System.IO.MemoryStream(,$perchBytes)
            $perchBmp = New-Object System.Drawing.Bitmap($perchMs)

            # Fast native LockBits scan for folder bounding box & right-half top edge (past the top-left tab)
            $bounds = [Z2ShellFolderIconV2]::FindAlphaBounds($folderBmp, 40)
            if ($null -eq $bounds) { return $false }
            $minX = $bounds[0]; $minY = $bounds[1]; $maxX = $bounds[2]; $maxY = $bounds[3]

            $scanX0 = $minX + [int](($maxX - $minX) * 0.45)
            $scanX1 = $minX + [int](($maxX - $minX) * 0.85)
            $topEdgeY = [Z2ShellFolderIconV2]::FindTopEdgeY($folderBmp, $scanX0, $scanX1, $minY, $maxY, 40)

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
            $g.Dispose(); $g = $null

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
                $bBounds = [Z2ShellFolderIconV2]::FindAlphaBounds($bSrc, 35)
                if ($null -ne $bBounds) {
                    $bMinX = $bBounds[0]; $bMinY = $bBounds[1]; $bMaxX = $bBounds[2]; $bMaxY = $bBounds[3]
                    $bRect = New-Object System.Drawing.Rectangle($bMinX, $bMinY, ($bMaxX - $bMinX + 1), ($bMaxY - $bMinY + 1))
                    $bTarget = 42
                    $bScale = [Math]::Min(($bTarget / [double]$bRect.Width), ($bTarget / [double]$bRect.Height))
                    $bwPx = [int][Math]::Round($bRect.Width * $bScale)
                    $bhPx = [int][Math]::Round($bRect.Height * $bScale)
                    $bxDst = 64 - $bwPx
                    $byDst = 64 - $bhPx
                    $sg.DrawImage($bSrc, (New-Object System.Drawing.Rectangle($bxDst, $byDst, $bwPx, $bhPx)), $bRect, [System.Drawing.GraphicsUnit]::Pixel)
                }
            } finally {
                if ($null -ne $badgeBmp) { $badgeBmp.Dispose() }
                if ($null -ne $badgeMs) { $badgeMs.Dispose() }
                if ($null -ne $sg) { $sg.Dispose(); $sg = $null }
            }

            # Build multi-size PNG-compressed ICO (256/64/48/32 = perched Kotek, 24/20/16 = folder + Kotek badge)
            $sizes = @(256, 64, 48, 32, 24, 20, 16)
            $pngBlobs = New-Object System.Collections.Generic.List[byte[]]
            foreach ($sz in $sizes) {
                $layer = $null
                $lg = $null
                $ms = $null
                try {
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
                    $lg.Dispose(); $lg = $null
                    $ms = New-Object System.IO.MemoryStream
                    $layer.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
                    $pngBlobs.Add($ms.ToArray())
                } finally {
                    if ($null -ne $lg) { $lg.Dispose() }
                    if ($null -ne $ms) { $ms.Dispose() }
                    if ($null -ne $layer) { $layer.Dispose() }
                }
            }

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
            return $true
        } finally {
            if ($null -ne $bw) { $bw.Dispose() }
            if ($null -ne $icoMs) { $icoMs.Dispose() }
            if ($null -ne $sg) { $sg.Dispose() }
            if ($null -ne $smallComp) { $smallComp.Dispose() }
            if ($null -ne $g) { $g.Dispose() }
            if ($null -ne $comp256) { $comp256.Dispose() }
            if ($null -ne $perchBmp) { $perchBmp.Dispose() }
            if ($null -ne $perchMs) { $perchMs.Dispose() }
            if ($null -ne $folderBmp) { $folderBmp.Dispose() }
        }
    } catch {
        return $false
    }
}

function Set-Z2DesktopAndFolderIcons([string]$Root, [switch]$FolderOnly, [switch]$RequireShortcuts) {
    $savedLinks = 0
    $wsh = $null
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
                try {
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
                    if (Test-Path -LiteralPath $lnkPath -PathType Leaf) { $savedLinks++ }
                } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($sc) }
            }
        }
    } catch { if ($RequireShortcuts) { throw } }
    finally { if ($wsh) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($wsh) } }
    }
    if ($RequireShortcuts -and $savedLinks -ne 2) { throw 'Проверь доступ к рабочему столу и меню Пуск.' }
    # 2. Build adaptive folder icon (native Windows folder + Kotek perched on top) and apply via desktop.ini
    if ($Root -match '^[A-Za-z]:\\$') { return }
    try {
        $perchPng = Join-Path $Root 'utils\kotek_perch.png'
        $folderIco = Join-Path $Root 'utils\kotek_folder.ico'
        $builtIco = $false
        if (Test-Path -LiteralPath $perchPng) {
            $happyPng = Join-Path $Root 'utils\kotek_happy.png'
            $stamp = [IO.File]::GetLastWriteTimeUtc($folderIco)
            $builtIco = [IO.File]::Exists($folderIco) -and $stamp -ge [IO.File]::GetLastWriteTimeUtc($perchPng) -and $stamp -ge [IO.File]::GetLastWriteTimeUtc($happyPng)
            if (-not $builtIco) { $builtIco = Build-Z2PerchFolderIcon -PerchPngPath $perchPng -OutIcoPath $folderIco -BadgePngPath $happyPng }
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
            $isOwnIni = $false
            if (Test-Path -LiteralPath $iniPath -ErrorAction Stop) {
                $existingIni = [IO.File]::ReadAllText($iniPath, [System.Text.Encoding]::UTF8)
                $isOwnIni = ($existingIni -match '(?im)^\s*InfoTip\s*=\s*Zapret2\s+Kotek\s*$' -and $existingIni -match '(?im)^\s*IconResource\s*=\s*utils\\kotek')
                if (-not $isOwnIni -or $existingIni -ceq $iniText) { return }
                $iniItem = Get-Item -LiteralPath $iniPath -Force
                $iniItem.Attributes = $iniItem.Attributes -band (-bnot ([System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System -bor [System.IO.FileAttributes]::ReadOnly))
                [IO.File]::WriteAllText($iniPath, $iniText, (New-Object System.Text.UTF8Encoding($false)))
            } else {
                $stream = [IO.File]::Open($iniPath, 'CreateNew', 'Write', 'None')
                try {
                    $bytes = [Text.Encoding]::UTF8.GetBytes($iniText)
                    $stream.Write($bytes, 0, $bytes.Length)
                } finally { $stream.Dispose() }
            }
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

function Register-Z2TrayStartupTask([string]$Root, [string]$PreviousRoot = '') {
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
        $existing = $null
        try {
            $existing = $folder.GetTask('Zapret2KotekTray')
        } catch {
            $hRes = if ($null -ne $_.Exception.HResult) { $_.Exception.HResult } else { 0 }
            if ($hRes -ne -2147024894 -and $hRes -ne -2147024893) { return $false }
        }
        if ($null -ne $existing) {
            $exActs = $existing.Definition.Actions
            if ($null -eq $exActs -or $exActs.Count -ne 1) { return $false }
            $exAct = $exActs.Item(1)
            $exPath = ([string]$exAct.Path).Trim().Trim('"')
            if ($exPath -ine $psExe) { return $false }
            $exArgs = [string]$exAct.Arguments
            $matchesCur = ($exArgs -ieq $taskArgs) -or ($exArgs -ieq "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$guiScript`" -Root `"$rootNoSlash`" -StartInTray")
            $matchesPrev = $false
            if (-not [string]::IsNullOrWhiteSpace($PreviousRoot)) {
                $prevClean = Resolve-Z2Root $PreviousRoot
                $prevGui = [IO.Path]::Combine($prevClean, 'utils\gui_app.ps1')
                $prevNoSlash = Format-Z2DirNoSlash $prevClean
                $prevCliArg = Format-Z2CliPathArg $prevNoSlash
                $matchesPrev = ($exArgs -ieq "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$prevGui`" -Root `"$prevCliArg`" -StartInTray") -or
                               ($exArgs -ieq "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$prevGui`" -Root `"$prevNoSlash`" -StartInTray")
            }
            if (-not $matchesCur -and -not $matchesPrev) { return $false }
            if ($matchesCur -and $existing.Enabled -and $exAct.WorkingDirectory -ieq $rootNoSlash) {
                return $true
            }
        }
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
            } catch {} finally { $p.Dispose() }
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
    # Windows occasionally fails to initialize a fresh process (0xC0000142). One such
    # failure says nothing about the strategy, so start again before reporting it.
    for ($attempt = 1; ; $attempt++) {
        $proc = [System.Diagnostics.Process]::Start($psi)
        if ($null -eq $proc) { return $null }
        # Keep draining both streams, a full pipe would block the engine.
        $outText = $proc.StandardOutput.ReadToEndAsync()
        $errText = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(250)) { return $proc }
        if ($attempt -ge 3) { break }
        $proc.Dispose()
        Start-Sleep -Milliseconds 300
    }
    $reason = ''
    try {
        if ([Threading.Tasks.Task]::WaitAll(@($outText, $errText), 1000)) {
            $reason = [string](@(($outText.Result + "`n" + $errText.Result) -split '\r?\n' | Where-Object { $_.Trim() }) | Select-Object -Last 1)
        }
    } catch {}
    Write-Host ("  [!] winws2.exe завершился при запуске, код 0x{0:X8}. {1}" -f $proc.ExitCode, $reason.Trim()) -ForegroundColor Yellow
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

        $positionMb = $dwmType.DefinePInvokeMethod(
            'SetWindowPos', 'user32.dll', $pinvFlags, $stdConv,
            [bool], [Type[]]@([IntPtr], [IntPtr], [int], [int], [int], [int], [uint32]), $winapi, $autoCs
        )
        $positionMb.SetImplementationFlags($positionMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        $rectMb = $dwmType.DefinePInvokeMethod(
            'GetWindowRect', 'user32.dll', $pinvFlags, $stdConv,
            [bool], [Type[]]@([IntPtr], [IntPtr]), $winapi, $autoCs
        )
        $rectMb.SetImplementationFlags($rectMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

        $frameMb = $dwmType.DefinePInvokeMethod(
            'DwmGetWindowAttribute', 'dwmapi.dll', $pinvFlags, $stdConv,
            [int], [Type[]]@([IntPtr], [uint32], [IntPtr], [uint32]), $winapi, $autoCs
        )
        $frameMb.SetImplementationFlags($frameMb.GetMethodImplementationFlags() -bor [System.Reflection.MethodImplAttributes]::PreserveSig)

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
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.42"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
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
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.42"/>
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

function Get-Z2WindowPixels([IntPtr]$Hwnd, [switch]$VisibleFrame) {
    $rect = [Runtime.InteropServices.Marshal]::AllocHGlobal(16)
    try {
        if ($VisibleFrame) {
            # DWMWA_EXTENDED_FRAME_BOUNDS excludes the invisible resize borders.
            try { if ([WinDwmHelper]::DwmGetWindowAttribute($Hwnd, 9, $rect, 16) -ne 0) { return } }
            catch { return }
        } elseif (-not [WinDwmHelper]::GetWindowRect($Hwnd, $rect)) { return }
        $x = [Runtime.InteropServices.Marshal]::ReadInt32($rect, 0)
        $y = [Runtime.InteropServices.Marshal]::ReadInt32($rect, 4)
        return [pscustomobject]@{
            Left=$x; Top=$y
            Width=([Runtime.InteropServices.Marshal]::ReadInt32($rect, 8) - $x)
            Height=([Runtime.InteropServices.Marshal]::ReadInt32($rect, 12) - $y)
        }
    } finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($rect) }
}

# A same-monitor move belongs to Windows. Only rescue an unreachable caption.
# On tray restore the entire visible frame must fit, including snapped windows.
function Test-Z2WindowPlacement($Area, $Bounds, [double]$Scale, [switch]$Restore, $Frame = $null) {
    if ($Scale -le 0 -or $Bounds.Width -le 0 -or $Bounds.Height -le 0) { return $false }
    if ($Restore) {
        # A cloaked window can report a stale or empty DWM rectangle.
        $margin = [Math]::Ceiling(8 * $Scale)
        if ($Frame -and $Frame.Width -gt 0 -and $Frame.Height -gt 0 -and
            $Frame.Left -ge $Bounds.Left -and $Frame.Top -ge $Bounds.Top -and
            $Frame.Left + $Frame.Width -le $Bounds.Left + $Bounds.Width -and
            $Frame.Top + $Frame.Height -le $Bounds.Top + $Bounds.Height) {
            $Bounds = $Frame
            $margin = 0
        }
        return $Bounds.Left -ge $Area.Left - $margin -and $Bounds.Top -ge $Area.Top -and
            $Bounds.Left + $Bounds.Width -le $Area.Right + $margin -and
            $Bounds.Top + $Bounds.Height -le $Area.Bottom + $margin
    }

    # Leave a draggable patch between the system icon and the caption buttons.
    $left = [Math]::Max([double]$Area.Left, $Bounds.Left + 32 * $Scale)
    $right = [Math]::Min([double]$Area.Right, $Bounds.Left + $Bounds.Width - 138 * $Scale)
    $top = [Math]::Max([double]$Area.Top, [double]$Bounds.Top)
    $bottom = [Math]::Min([double]$Area.Bottom, $Bounds.Top + 30 * $Scale)
    return ($right - $left) -ge 32 * $Scale -and ($bottom - $top) -ge 14 * $Scale
}

# WPF sizes are logical units. Monitor origins, work areas and SetWindowPos are physical pixels.
function Get-Z2WindowFit($Area, $Bounds, [double]$Scale, $Size, $CenterOn = $null) {
    if ($Scale -le 0 -or $Area.Width -lt 1 -or $Area.Height -lt 1) { return }
    $maxW = [Math]::Floor($Area.Width / $Scale)
    $maxH = [Math]::Floor($Area.Height / $Scale)
    $minW = [Math]::Min([double]$Size.MinWidth, $maxW)
    $minH = [Math]::Min([double]$Size.MinHeight, $maxH)
    $width = [Math]::Max($minW, [Math]::Min([double]$Size.Width, [Math]::Floor($maxW * $Size.Fraction)))
    $height = [Math]::Max($minH, [Math]::Min([double]$Size.Height, [Math]::Floor($maxH * $Size.Fraction)))
    $wPx = [Math]::Ceiling($width * $Scale)
    $hPx = [Math]::Ceiling($height * $Scale)
    $left = [double]$Bounds.Left
    $top = [double]$Bounds.Top
    if ($null -ne $CenterOn) {
        $left = [Math]::Floor($CenterOn.Left + ($CenterOn.Width - $wPx) / 2)
        $top = [Math]::Floor($CenterOn.Top + ($CenterOn.Height - $hPx) / 2)
    }
    return [pscustomobject]@{
        Width=$width; Height=$height; MinWidth=$minW; MinHeight=$minH
        # The position is calculated for this limit, content must not grow past it.
        MaxWidth=[Math]::Max($minW, [Math]::Floor($maxW * $Size.Fraction))
        MaxHeight=[Math]::Max($minH, [Math]::Floor($maxH * $Size.Fraction))
        Left=[int][Math]::Max([double]$Area.Left, [Math]::Min($left, $Area.Left + $Area.Width - $wPx))
        Top=[int][Math]::Max([double]$Area.Top, [Math]::Min($top, $Area.Top + $Area.Height - $hPx))
    }
}

function Update-Z2WindowFit($Window, [switch]$Initial, [switch]$Restore) {
    if ($null -eq $Window -or $Window.WindowState -ne 'Normal') { return }
    $state = $Window.Resources['Kotek.WindowFit']
    if ($null -eq $state -or $state.Busy) { return }
    $state.Busy = $true
    try {
        $hwnd = [Windows.Interop.WindowInteropHelper]::new($Window).Handle
        if ($hwnd -eq [IntPtr]::Zero) { return }
        $bounds = Get-Z2WindowPixels $hwnd
        if ($null -eq $bounds) { return }
        $reference = $hwnd
        $center = $null
        if ($Initial -and $Window.Owner -and $Window.Owner.IsVisible -and $Window.Owner.WindowState -ne 'Minimized') {
            $ownerHwnd = [Windows.Interop.WindowInteropHelper]::new($Window.Owner).Handle
            if ($ownerHwnd -ne [IntPtr]::Zero) {
                $reference = $ownerHwnd
                $center = Get-Z2WindowPixels $ownerHwnd
            }
        }
        $screen = [Windows.Forms.Screen]::FromHandle($reference)
        $area = $screen.WorkingArea
        $scale = [Windows.Interop.HwndSource]::FromHwnd($reference).CompositionTarget.TransformToDevice.M11
        if ($scale -le 0) { return }
        if ($Initial -and $null -eq $center) { $center = $area }
        $key = "$($screen.DeviceName)|$area|$scale"
        $manualX = $Window.SizeToContent -in 'Manual','Height'
        $manualY = $Window.SizeToContent -in 'Manual','Width'
        # Preserve a deliberate resize. A shrink imposed by a smaller screen is temporary.
        if ($manualX -and $state.LastW -and [Math]::Abs($Window.Width - $state.LastW) -gt 1) { $state.DesiredW = $Window.Width }
        if ($manualY -and $state.LastH -and [Math]::Abs($Window.Height - $state.LastH) -gt 1) { $state.DesiredH = $Window.Height }
        $fitting = $Initial -or $key -ne $state.Screen
        if (-not $fitting) {
            $frame = if ($Restore) { Get-Z2WindowPixels $hwnd -VisibleFrame }
            if (Test-Z2WindowPlacement $area $bounds $scale -Restore:$Restore -Frame $frame) {
                $state.LastW = $Window.Width
                $state.LastH = $Window.Height
                return
            }
        }
        $size = @{
            Width=if ($manualX -and $state.DesiredW -gt 0) { if ($fitting) { $state.DesiredW } else { $Window.Width } } else { $Window.ActualWidth }
            Height=if ($manualY -and $state.DesiredH -gt 0) { if ($fitting) { $state.DesiredH } else { $Window.Height } } else { $Window.ActualHeight }
            MinWidth=$state.MinW; MinHeight=$state.MinH
            Fraction=if ($fitting) { $state.Fraction } else { 1.0 }
        }
        $fit = Get-Z2WindowFit $area $bounds $scale $size $center
        if ($null -eq $fit) { return }
        $state.Screen = $key
        $Window.MinWidth = $fit.MinWidth
        $Window.MinHeight = $fit.MinHeight
        if ($manualX) { $Window.Width = $fit.Width }
        else { $Window.MaxWidth = [Math]::Min([double]$state.MaxW, [double]$fit.MaxWidth) }
        if ($manualY) { $Window.Height = $fit.Height }
        else { $Window.MaxHeight = [Math]::Min([double]$state.MaxH, [double]$fit.MaxHeight) }
        $state.LastW = $Window.Width
        $state.LastH = $Window.Height
        if ($bounds.Left -ne $fit.Left -or $bounds.Top -ne $fit.Top) {
            [void][WinDwmHelper]::SetWindowPos($hwnd,[IntPtr]::Zero,$fit.Left,$fit.Top,0,0,0x15)
        }
    } finally { $state.Busy = $false }
}

function Register-Z2WindowFit($Window, [switch]$Dialog) {
    if ($null -eq $Window -or $Window.Resources.Contains('Kotek.WindowFit')) { return }
    Add-Type -AssemblyName System.Windows.Forms
    Ensure-Z2DwmHelper
    if (-not ('WinDwmHelper' -as [type])) { return }
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [TimeSpan]::FromMilliseconds(150)
    $timer.Tag = $Window
    $Window.Resources['Kotek.WindowFit'] = @{
        Timer=$timer; Busy=$false; Screen=''; Fraction=if ($Dialog) { 0.95 } else { 0.94 }
        DesiredW=$Window.Width; DesiredH=$Window.Height; LastW=$null; LastH=$null
        MinW=$Window.MinWidth; MinH=$Window.MinHeight; MaxW=$Window.MaxWidth; MaxH=$Window.MaxHeight
    }
    # Delay until WPF has processed the monitor's DPI and any drag operation is over.
    $timer.Add_Tick({
        param($sender, $evt)
        $target = $sender.Tag
        if ($target -and $target.IsVisible -and [Windows.Input.Mouse]::LeftButton -eq 'Pressed') { return }
        $sender.Stop()
        if ($target -and $target.IsVisible) { Update-Z2WindowFit $target }
    })
    $queueFit = {
        param($sender, $evt)
        $state = $sender.Resources['Kotek.WindowFit']
        if ($null -eq $state -or $state.Busy) { return }
        $state.Timer.Stop()
        if ($sender.IsLoaded -and $sender.IsVisible) { $state.Timer.Start() }
    }
    $Window.Add_Loaded({ param($sender, $evt) Update-Z2WindowFit $sender -Initial })
    $Window.Add_LocationChanged($queueFit)
    $Window.Add_IsVisibleChanged($queueFit)
    $Window.Add_StateChanged($queueFit)
    if ($Window.PSObject.Methods['Add_DpiChanged']) { $Window.Add_DpiChanged($queueFit) }
    $Window.Add_Closed({
        param($sender, $evt)
        $state = $sender.Resources['Kotek.WindowFit']
        if ($null -ne $state) {
            $state.Timer.Stop()
            $state.Timer.Tag = $null
            $sender.Resources.Remove('Kotek.WindowFit')
        }
    })
}

function Get-Z2TrayPlacement($Area, [double]$CursorX, [double]$Width, [double]$Height) {
    $left = [Math]::Max($Area.Left + 4.0, [Math]::Min($CursorX - $Width / 2.0, $Area.Right - $Width - 4.0))
    $top = [Math]::Max($Area.Top + 4.0, $Area.Bottom - $Height)
    return [pscustomobject]@{ Left=$left; Top=$top }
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
    Register-Z2WindowFit $Dialog -Dialog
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

$script:Z2VpnAdapterRx = 'WARP|Cloudflare|WireGuard|Amnezia|OpenVPN|(?:^|[\s_-])(TAP|TUN\d*)(?:$|[\s_-])|Wintun|Sing-box|Hiddify|Nekoray|v2ray|Outline|Happ|Proton|Nord|Mullvad|Cisco|Fortinet|Throne|Clash|Mihomo|Meta|Xray|Psiphon|VPN'
$script:Z2VpnAdapterExcludeRx = 'ExitLag|Hyper-V|vEthernet|VMware|VirtualBox|Bluetooth|Loopback|Pseudo|Radmin|Hamachi|ZeroTier|Tailscale'

function Get-Z2VpnRegexPatterns {
    return @{
        VpnRx     = $script:Z2VpnAdapterRx
        ExcludeRx = $script:Z2VpnAdapterExcludeRx
    }
}

function Get-Z2TaskLogPath([string]$Root) {
    # Two installations (for example a preview and a stable release) must never share task output.
    $path = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/').ToUpperInvariant()
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $id = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($path)), 0, 12).Replace('-', '')
    } finally { $hash.Dispose() }
    return Join-Path $env:TEMP "z2_gui_task_$id.log"
}

function Get-Z2ProxyLogPath([string]$Root) {
    $dir = [IO.Path]::GetFullPath((Join-Path $Root 'bin\logs')).TrimEnd('\') + '\'
    $conf = Join-Path $Root 'utils\tgws_proxy.conf'
    $path = Join-Path $dir 'tg-ws-proxy.log'
    $custom = $false
    if (Test-Path -LiteralPath $conf -PathType Leaf) {
        foreach ($line in [IO.File]::ReadLines($conf)) {
            if ($line -match '^\s*log_file\s*=\s*(.+?)\s*$') {
                $candidate = $Matches[1].Trim().Trim('"')
                if (-not $candidate) { continue }
                try { $path = [IO.Path]::GetFullPath([IO.Path]::Combine($dir, $candidate)) } catch { return $null }
                if (-not $path.StartsWith($dir, [StringComparison]::OrdinalIgnoreCase) -or $path.Substring($dir.Length).Contains(':')) { return $null }
                $custom = $true
            }
        }
    }
    if (-not $custom -and -not [IO.File]::Exists($path)) { $path = Join-Path $Root 'bin\tg-ws-proxy.log' }
    $item = $path
    while ($item -and $item.Length -gt $Root.TrimEnd('\').Length) {
        if (Test-Path -LiteralPath $item) {
            if ((Get-Item -LiteralPath $item -Force -ErrorAction Stop).Attributes -band [IO.FileAttributes]::ReparsePoint) { return $null }
        }
        $item = [IO.Path]::GetDirectoryName($item)
    }
    return $path
}

function Protect-Z2SensitiveText([string]$Text, [int]$MaxLen = 0) {
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $r = $Text
    # Install folder first (exact match, any slash style), then the profile, then every other non-system path.
    if ($PSScriptRoot) {
        $rootParts = @((Split-Path -Parent $PSScriptRoot) -split '[\\/]+' | Where-Object { $_ })
        if ($rootParts.Count -gt 1) {
            $driveRx = [regex]::Escape($rootParts[0])
            if ($rootParts[0] -match '^([A-Za-z]):$') { $driveRx = '(?:' + $Matches[1] + ':|/cygdrive/' + $Matches[1] + ')' }
            $tailRx = @($rootParts | Select-Object -Skip 1 | ForEach-Object { [regex]::Escape($_) }) -join '[\\/]+'
            $rootRx = $driveRx + '[\\/]+' + $tailRx + '(?=[\\/"''<>|:;,)\s]|$)'
            $r = [regex]::Replace($r, "(?i)$rootRx", '<ROOT>')
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
        $upEsc = [regex]::Escape($env:USERPROFILE)
        $r = [regex]::Replace($r, "(?i)$upEsc", '<USER_DIR>')
    }
    $r = [regex]::Replace($r, '(?i)[A-Z]:[/\\]+Users[/\\]+(?:[^/\\:*?"<>|\r\n]+(?=[/\\])|[^/\\\r\n"''\s]+)', '<USER_DIR>')
    $r = [regex]::Replace($r, '(?i)(?:(?<![A-Z0-9])[A-Z]:[\\/]+(?!(?:Windows|ProgramData|Program Files(?: \(x86\))?)(?:[\\/]|\b))|/cygdrive/[a-z]/)(?=[^\s\\/])(?:[^\\/:*?"<>|\r\n]+[\\/]+)*(?:(?=[^\\/:*?"<>|\s]+\.(?:ps1|bat|cmd|vbs|exe|dll|sys|txt|conf|json|log|lua|bin|xml|xaml|cs|zip|ico|png|tmp)\b)|[^\\/:*?"<>|\r\n]*)', '<PATH>\')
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

# Read hosts so that it can be written back without damaging comments in a legacy code page.
# Latin-1 maps every byte to one character and back; the Zapret2 block itself is pure ASCII.
function Read-Z2HostsText([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $hasBom = ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))) -or
              ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    if ($hasBom) { return @{ Text = [IO.File]::ReadAllText($Path); Encoding = $utf8 } }
    try {
        return @{ Text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes); Encoding = $utf8 }
    } catch {
        $latin1 = [Text.Encoding]::GetEncoding(28591)
        return @{ Text = $latin1.GetString($bytes); Encoding = $latin1 }
    }
}

# Prepare all writes before replacing files. Keep originals through activation.
function Set-Z2FileGroup([System.Collections.IDictionary]$Files, [scriptblock]$Activate = {}) {
    $ErrorActionPreference = 'Stop'
    $id = [guid]::NewGuid().ToString('N')
    $done = New-Object System.Collections.Stack
    try {
        foreach ($dest in $Files.Keys) {
            if (Test-Path -LiteralPath $dest) {
                if ((Get-Item -LiteralPath $dest -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Ссылка: $dest" }
            }
            if ($null -ne $Files[$dest]) {
                $parentDir = [IO.Path]::GetDirectoryName($dest)
                if ($parentDir) {
                    if (Test-Path -LiteralPath $parentDir) {
                        if ((Get-Item -LiteralPath $parentDir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Ссылка: $parentDir" }
                    } else {
                        [void][IO.Directory]::CreateDirectory($parentDir)
                    }
                }
                [IO.File]::WriteAllBytes("$dest.$id.tmp", $Files[$dest])
            }
        }
        foreach ($dest in $Files.Keys) {
            $tmp = "$dest.$id.tmp"
            $bak = "$dest.$id.bak"
            if ([IO.File]::Exists($dest)) {
                if ($null -eq $Files[$dest]) { [IO.File]::Move($dest,$bak) }
                else { [IO.File]::Replace($tmp,$dest,$bak) }
            } elseif ($null -ne $Files[$dest]) { [IO.File]::Move($tmp,$dest) }
            else { continue }
            $done.Push($dest)
        }
        & $Activate
    } catch {
        $cause = $_.Exception.Message
        foreach ($dest in $done) {
            try {
                $bak = "$dest.$id.bak"
                if ([IO.File]::Exists($bak)) {
                    [IO.File]::Copy($bak,$dest,$true)
                    [IO.File]::Delete($bak)
                } else { [IO.File]::Delete($dest) }
            } catch { $cause += " Ошибка отката $dest ($id): $_" }
        }
        throw $cause
    } finally {
        foreach ($dest in $Files.Keys) { try { [IO.File]::Delete("$dest.$id.tmp") } catch {} }
    }
    foreach ($dest in $done) { try { [IO.File]::Delete("$dest.$id.bak") } catch {} }
}

function Test-Z2OwnedTask($Task, [string]$Folder, [string]$Name) {
    if ($null -eq $Task -or -not $Folder -or $Task.TaskPath -ne '\' -or $Task.TaskName -ne $Name -or @($Task.Actions).Count -ne 1) { return $false }
    $a = $Task.Actions[0]
    $rootFull = Resolve-Z2Root $Folder
    $rootNoSlash = Format-Z2DirNoSlash $rootFull
    $rootCliArg = Format-Z2CliPathArg $rootNoSlash
    $execClean = ([string]$a.Execute).Trim().Trim('"')
    if ($execClean -ine "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe") { return $false }
    if ($Name -eq 'Zapret2KotekTray') {
        $guiScript = [IO.Path]::Combine($rootFull, 'utils\gui_app.ps1')
        return ($a.Arguments -ieq "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$guiScript`" -Root `"$rootNoSlash`" -StartInTray") -or
               ($a.Arguments -ieq "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$guiScript`" -Root `"$rootCliArg`" -StartInTray")
    }
    $updScript = [IO.Path]::Combine($rootFull, 'utils\self_update.ps1')
    return $Name -eq 'Zapret2KotekAutoUpdate' -and $a.Arguments -ieq "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$updScript`" -Silent"
}

# Tasks registered by older versions stop when the user returns to the PC, possibly in the middle of file replacement.
function Repair-Z2AutoUpdateIdleStop([string]$Root) {
    try {
        $task = Get-ScheduledTask -TaskPath '\' -TaskName 'Zapret2KotekAutoUpdate' -ErrorAction Stop
        if (-not (Test-Z2OwnedTask $task $Root 'Zapret2KotekAutoUpdate') -or -not $task.Settings.IdleSettings.StopOnIdleEnd) { return $false }
        $task.Settings.IdleSettings.StopOnIdleEnd = $false
        Set-ScheduledTask -InputObject $task -ErrorAction Stop | Out-Null
        return $true
    } catch { return $false }
}

function Resolve-Z2PreviousStrategy([string]$Folder,[string]$Name) {
    if ([string]::IsNullOrWhiteSpace($Name) -or $Name.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) { throw '[E104] Не удалось определить прежнюю стратегию.' }
    foreach ($dir in 'strategies','configs_archive') {
        $candidate = Join-Path $Folder "$dir\$Name.bat"
        if (Test-Path -LiteralPath $candidate -PathType Leaf -ErrorAction Stop) { return $candidate }
    }
    throw "[E104] В новой папке нет стратегии «$Name». Скопируй её или выбери другую вручную."
}

function Test-Z2IsSystemPrincipal([string]$UserId) {
    if ([string]::IsNullOrWhiteSpace($UserId)) { return $false }
    $u = $UserId.Trim()
    if ($u -in @('SYSTEM', 'S-1-5-18', 'NT AUTHORITY\SYSTEM')) { return $true }
    try {
        $sid = (New-Object System.Security.Principal.NTAccount($u)).Translate([System.Security.Principal.SecurityIdentifier]).Value
        if ($sid -eq 'S-1-5-18') { return $true }
    } catch {}
    try {
        $sysName = (New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')).Translate([System.Security.Principal.NTAccount]).Value
        if ($u -ieq $sysName -or ($sysName -like '*\*' -and $u -ieq ($sysName -split '\\')[-1])) { return $true }
    } catch {}
    return $false
}

function Get-Z2ErrorCatalog {
    return [ordered]@{
        'E101' = 'Требуются права администратора'
        'E102' = 'Обнаружена символическая ссылка (ReparsePoint) в пути'
        'E103' = 'Запрещённая папка (Temp или OneDrive) для задачи SYSTEM'
        'E104' = 'Не найден файл стратегии или обязательный скрипт'
        'E201' = 'Ошибка сборки конфигурации bin\service.conf'
        'E202' = 'Ошибка sc.exe при настройке или запуске службы zapret'
        'E203' = 'Служба zapret не запустилась или работает из другой папки'
        'E204' = 'Не удалось остановить zapret или выгрузить драйвер WinDivert'
        'E205' = 'Не удалось полностью восстановить прежнюю стратегию или состояние службы'
        'E206' = 'Работает другой обход DPI, запущенный отдельно от службы zapret'
        'E301' = 'Ошибка компиляции Telegram WS Proxy (TgWsProxyService.cs)'
        'E302' = 'Ошибка регистрации или прав доступа службы zapret-tgws'
        'E303' = 'Служба zapret-tgws не запустилась или работает из другой папки'
        'E401' = 'Служба zapret или zapret-tgws принадлежит другой установке'
        'E402' = 'Конфликт резервной копии политик браузера или чужая задача планировщика'
        'E403' = 'Ошибка переноса стратегии при смене папки'
        'E404' = 'Ошибка переноса службы Telegram WS Proxy'
        'E405' = 'Не подтверждён запуск служб из новой папки после переноса'
        'E406' = 'Ошибка переноса задачи автозапуска в трей (Zapret2KotekTray)'
        'E407' = 'Ошибка переноса задачи автообновления (Zapret2KotekAutoUpdate)'
        'E408' = 'Не удалось обновить запись удаления Windows (Uninstall)'
        'E409' = 'Ошибка настройки прав доступа или проверки задачи планировщика'
        'E501' = 'Ошибка проверки SHA-256 или состава архива обновления'
        'E502' = 'Ошибка установки обновления'
        'E503' = 'Повреждён снимок политик браузера (откат остановлен)'
        'E504' = 'Ошибка настройки правил NRPT / SmartDNS для нейросетей'
        'E505' = 'Не удалось проверить или скачать обновление'
        'E506' = 'Восстановление после обновления не завершено'
    }
}

function Format-Z2Error([string]$Code, [string]$Detail = '') {
    $cat = Get-Z2ErrorCatalog
    $title = if ($cat.Contains($Code)) { $cat[$Code] } else { 'Неизвестная ошибка' }
    $cleanDet = if ($null -ne $Detail) { ($Detail.Trim() -replace '^\s*\[X\]\s*', '') } else { '' }
    if ($cleanDet -and $cleanDet -match ('^\[' + [regex]::Escape($Code) + '\]')) {
        return $cleanDet
    }
    if ($cleanDet) {
        return "[$Code] ${title}: $cleanDet"
    }
    return "[$Code] $title"
}

function Write-Z2ErrorLog([string]$Root, [string]$Code, [string]$Detail = '') {
    try {
        if ([string]::IsNullOrWhiteSpace($Root)) { return }
        $logDir = Join-Path (Resolve-Z2Root $Root) 'bin\logs'
        if (-not (Test-Path -LiteralPath $logDir)) {
            [void][IO.Directory]::CreateDirectory($logDir)
        }
        $logFile = Join-Path $logDir 'kotek_errors.log'
        if ((Test-Path -LiteralPath $logFile -PathType Leaf) -and ((Get-Item -LiteralPath $logFile -Force).Length -gt 262144)) {
            $tail = @(Get-Content -LiteralPath $logFile -Tail 150 -Encoding UTF8 -ErrorAction SilentlyContinue)
            [IO.File]::WriteAllText($logFile, (($tail -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
        }
        $msg = Format-Z2Error $Code $Detail
        if (Get-Command Protect-Z2SensitiveText -ErrorAction SilentlyContinue) {
            $msg = Protect-Z2SensitiveText $msg
        }
        $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        [IO.File]::AppendAllText($logFile, "[$stamp] $msg`r`n", (New-Object System.Text.UTF8Encoding($false)))
    } catch {}
}

# The UI uses a single result from the running task, not a second ranking of the on-disk history.
function New-Z2StrategySummary([string]$Name, [int]$Ok, [int]$Total, [int]$Ms) {
    if ($Total -le 0 -or $Ok -lt 0 -or $Ok -gt $Total) { throw 'Некорректный счётчик целей.' }
    return [ordered]@{
        winner = [IO.Path]::GetFileName($Name)
        ok = $Ok
        total = $Total
        pct = [int][Math]::Round(100.0 * $Ok / $Total)
        ms = $Ms
    }
}

# A stopped service can still reference this file on the next launch.
function Get-Z2SelectedStrategyName {
    param([switch]$RequireKnown)
    $key = 'HKLM:\System\CurrentControlSet\Services\zapret'
    if (Test-Path -LiteralPath $key -ErrorAction Stop) {
        $selected = (Get-ItemProperty -LiteralPath $key -ErrorAction Stop).'zapret-discord-youtube'
        if ($RequireKnown -and ($selected -isnot [string] -or [string]::IsNullOrWhiteSpace($selected))) {
            throw 'В настройках службы нет имени выбранной стратегии.'
        }
        return [string]$selected
    }
    return ''
}

function Test-Z2RemovableVariantName([string]$Name) {
    return $Name.ToLowerInvariant() -cmatch '\A(?:hybrid|built)_[0-9]{6}_[0-9]{6}_[a-f0-9]{4}\.bat\z'
}

# Older results remain ordinary selectable BATs in the archive. Keep the two legacy names
# for a first build and choose a new immutable filename on every subsequent build.
function Get-Z2GeneratedVariants([string]$Root) {
    $dir = Join-Path $Root 'configs_archive'
    if (Test-Path -LiteralPath $dir -PathType Container -ErrorAction Stop) {
        Get-ChildItem -LiteralPath $dir -Filter '*.bat' -File -ErrorAction Stop |
            Where-Object { Test-Z2RemovableVariantName $_.Name } |
            Sort-Object LastWriteTimeUtc, Name -Descending
    }
}

function Get-Z2GeneratedReference([string]$Root, [string]$Name, [string]$SelectedName, $Scores = $null) {
    $prefix = if ($Name -eq 'custom_auto_synthesized.bat') { 'hybrid' } else { 'built' }
    $selected = $SelectedName -replace '\.bat$', ''
    $original = Join-Path $Root "strategies\$Name"
    $selectedPath = ''
    if ($selected -ieq [IO.Path]::GetFileNameWithoutExtension($Name)) {
        $selectedPath = $original
    } elseif ($selected -match "^${prefix}_\d{6}_\d{6}_[a-f0-9]{4}$") {
        $selectedPath = Join-Path $Root "configs_archive\$selected.bat"
    }
    if ($selectedPath -and (Test-Path -LiteralPath $selectedPath -PathType Leaf -ErrorAction Stop)) { return $selectedPath }

    $files = @(Get-Z2GeneratedVariants $Root | Where-Object { $_.Name -like "$($prefix)_*" })
    if (Test-Path -LiteralPath $original -PathType Leaf -ErrorAction Stop) {
        $files += Get-Item -LiteralPath $original -ErrorAction Stop
    }
    # Reserve the active name even if its file is missing. A replacement needs its own name.
    if (-not $files.Count) { return $selectedPath }
    if ($files.Count -eq 1) { return $files[0].FullName }
    if ($null -eq $Scores) { $Scores = (Read-Z2StrategyHistory (Join-Path $Root 'utils\strategy_scores.json')).Map }

    # Use the last valid score to decide which file to retest. Never rank by .generated.
    $ranked = foreach ($file in $files) {
        $score = $Scores[$file.Name]
        $ok = 0; $total = 0; $ms = 0
        $valid = [int]::TryParse([string]$score.ok, [ref]$ok) -and [int]::TryParse([string]$score.total, [ref]$total) -and
            $total -gt 0 -and $ok -ge 0 -and $ok -le $total
        [pscustomobject]@{
            Path=$file.FullName
            Ratio=if ($valid) { [double]$ok / $total } else { -1 }
            Hd=($valid -and $score.freeze -eq $true)
            Speed=if ($valid -and [int]::TryParse([string]$score.ms, [ref]$ms) -and $ms -ge 0) { -$ms } else { [int]::MinValue }
            Date=$file.LastWriteTimeUtc
        }
    }
    return ($ranked | Sort-Object Ratio,Hd,Speed,Date,Path -Descending | Select-Object -First 1).Path
}

# Run the caller's existing check on the same targets, outside the score write lock.
# No historical score (including .generated) can stand in for this reading.
function Measure-Z2StrategyReference([string]$Path, [int]$Total, [scriptblock]$Probe) {
    if (-not $Path -or -not $Probe) { return $null }
    try {
        $file = Get-Item -LiteralPath $Path -ErrorAction Stop
        if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $null }
        $stamp = $file.LastWriteTimeUtc.Ticks
        Write-Host "  [*] Проверяю прежний вариант $($file.Name) на тех же целях..." -ForegroundColor Gray
        $result = & $Probe $file.FullName
        if ($null -eq $result -or [string]$result.OkCount -notmatch '^\d+$' -or
            [int]$result.OkCount -gt $Total -or ($null -ne $result.Total -and $result.Total -ne $Total) -or
            $result.FreezeOk -isnot [bool]) { return $null }
        $metric = [pscustomobject]@{
            ok=[int]$result.OkCount; total=$Total; ms=$result.AvgMs
            yt=($result.YtHits -ge 2 -and $result.YtFreezeOk); dc=($result.DcHits -ge 2)
            ytHits=$result.YtHits; ytTotal=$result.YtTotal; dcHits=$result.DcHits; dcTotal=$result.DcTotal
            freeze=$result.FreezeOk; ytF=$result.YtFreezeOk; cfF=$result.CfFreezeOk
            ts=(Get-Date -Format 'yyyy-MM-dd HH:mm')
        }
        return [pscustomobject]@{ Stamp=$stamp; Metric=$metric }
    } catch { return $null }
}

function Set-Z2StrategyChoice($Summary, $Decision) {
    $Summary.winner = $Decision.Name
    if (-not $Decision.PreviousName) { return }
    $Summary.previousName = $Decision.PreviousName
    $Summary.previousPct = $Decision.PreviousPct
    $Summary.lostHd = $Decision.LostHd
    $Summary.reason = $Decision.Reason
    $how = switch ($Decision.Reason) {
        'better' { 'Новый вариант лучше.' }
        'weaker' { if ($Decision.LostHd) { 'Новый вариант потерял HD.' } else { 'Прежний вариант лучше.' } }
        'equal'  { 'Результаты совпали.' }
        default  { 'Не удалось проверить прежний вариант.' }
    }
    $old = if ($null -ne $Decision.PreviousPct) { " ($($Decision.PreviousPct)%)" } else { '' }
    Write-Host "  [*] $($Decision.PreviousName)$old → $($Decision.Name) ($($Summary.pct)%). $how Оба варианта доступны в списке «Все»." -ForegroundColor Yellow
}

function Confirm-Z2StrategyChoice($Summary, [switch]$NoInstall, [switch]$NonInteractive) {
    if ($NoInstall) { return $false }
    # Replacements always require explicit consent, including a failed comparison.
    $choice = [bool]$Summary.previousName -or [bool]$Summary.alternative
    if ($NonInteractive) { return (-not $choice) }
    try {
        if ([Console]::IsInputRedirected) { return (-not $choice) }
        $hint = if ($choice) { '[д/Н]' } else { '[Д/н]' }
        $answer = Read-Host "  Применить $($Summary.winner) прямо сейчас? $hint"
        if ($choice) { return ($answer.Trim() -match '^(y|yes|д|да)$') }
        return ([string]::IsNullOrWhiteSpace($answer) -or $answer.Trim() -match '^(y|yes|д|да)$')
    } catch { return $false }
}

# Read just once under the writer mutex. A failed read is never evidence of bad JSON.
function Read-Z2StrategyHistory([string]$Path) {
    $result = [pscustomobject]@{ Map=@{}; InvalidBytes=$null }
    try { $bytes = [IO.File]::ReadAllBytes($Path) }
    catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { return $result }
    catch { throw 'Не удалось прочитать utils\strategy_scores.json. История проверок оставлена без изменений.' }

    # Keep BOM support from ReadAllText, but never silently substitute broken characters.
    $encoding = switch -Wildcard ([BitConverter]::ToString($bytes, 0, [Math]::Min(4, $bytes.Length))) {
        'FF-FE-00-00' { [Text.UTF32Encoding]::new($false, $true, $true); break }
        '00-00-FE-FF' { [Text.UTF32Encoding]::new($true, $true, $true); break }
        'FF-FE*'      { [Text.UnicodeEncoding]::new($false, $true, $true); break }
        'FE-FF*'      { [Text.UnicodeEncoding]::new($true, $true, $true); break }
        default       { [Text.UTF8Encoding]::new($false, $true) }
    }
    try { $raw = $encoding.GetString($bytes).TrimStart([char]0xFEFF) }
    catch [Text.DecoderFallbackException] { $raw = '' }
    $old = $null
    if ($raw -match '^\s*\{') {
        try { $old = ConvertFrom-Json -InputObject $raw -ErrorAction Stop }
        catch [ArgumentException], [InvalidOperationException], [FormatException], [OverflowException] { $old = $null }
    }
    if ($null -eq $old) { $result.InvalidBytes = $bytes }
    else { foreach ($entry in $old.PSObject.Properties) { $result.Map[$entry.Name] = $entry.Value } }
    return $result
}

function Assert-Z2VariantNotSelected([string]$Name) {
    try {
        $selected = Get-Z2SelectedStrategyName -RequireKnown
        if ($null -eq $selected) { throw 'Unknown selection' }
        if ($selected -ceq '') { return } # No installed service.
        $leaf = [IO.Path]::GetFileName($selected.Trim().Trim('"').Trim()).TrimEnd(' ', '.') -replace '\.bat\z', ''
        if (-not $leaf) { throw 'Empty selection' }
    } catch { throw 'Не удалось определить выбранную стратегию. Удаление отменено.' }
    if ($leaf -ieq [IO.Path]::GetFileNameWithoutExtension($Name)) {
        throw 'Этот вариант выбран для запуска. Сначала выбери другую стратегию.'
    }
}

function Remove-Z2GeneratedVariant {
    param([Parameter(Mandatory=$true)][string]$Root, [Parameter(Mandatory=$true)][string]$Name)
    $ErrorActionPreference = 'Stop'
    if (-not (Test-Z2RemovableVariantName $Name)) { throw 'Можно удалить только созданный Котеком вариант из архива.' }
    $lock = [Threading.Mutex]::new($false, 'Local\Zapret2Kotek_StrategyScoreWrite')
    $locked = $false
    try {
        try { $locked = $lock.WaitOne(5000) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (-not $locked) { throw 'Файл результатов занят. Повтори удаление позже.' }
        Assert-Z2VariantNotSelected $Name
        $rootPath = Format-Z2DirNoSlash ([IO.Path]::GetFullPath($Root))
        $archive = [IO.Path]::Combine($rootPath, 'configs_archive')
        $utils = [IO.Path]::Combine($rootPath, 'utils')
        $batPath = [IO.Path]::Combine($archive, $Name)
        $recipePath = [IO.Path]::Combine($utils, [IO.Path]::ChangeExtension($Name, 'json'))
        $scorePath = [IO.Path]::Combine($utils, 'strategy_scores.json')

        # Set-Z2FileGroup also accepts deletions. Check their parents before reading any data.
        $folders = @($archive, $utils)
        for ($dir = [IO.DirectoryInfo]::new($rootPath); $null -ne $dir; $dir = $dir.Parent) {
            $folders = @($dir.FullName) + $folders
        }
        foreach ($folder in $folders) {
            $attrs = [IO.File]::GetAttributes($folder)
            if (($attrs -band [IO.FileAttributes]::ReparsePoint) -or -not ($attrs -band [IO.FileAttributes]::Directory)) {
                throw 'Папка варианта заменена ссылкой или файлом. Удаление отменено.'
            }
        }
        $files = [ordered]@{}
        $targets = @($batPath, $scorePath)
        if ($Name -like 'hybrid_*') { $targets += $recipePath }
        foreach ($file in $targets) {
            try { $attrs = [IO.File]::GetAttributes($file) }
            catch [IO.FileNotFoundException] {
                if ($file -eq $batPath) { throw 'Вариант уже отсутствует в архиве. Обнови список стратегий.' }
                continue
            }
            if ($attrs -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReadOnly)) {
                throw 'Вместо файла варианта, рецепта или истории обнаружена ссылка, папка или файл только для чтения.'
            }
            if ($file -ne $scorePath) { $files[$file] = $null }
        }
        $history = Read-Z2StrategyHistory $scorePath
        if ($null -ne $history.InvalidBytes) { throw 'История проверок повреждена. Сначала сохрани результат новой проверки.' }
        if ($history.Map.ContainsKey($Name)) {
            $history.Map.Remove($Name)
            $files[$scorePath] = [Text.Encoding]::UTF8.GetBytes(($history.Map | ConvertTo-Json -Depth 100))
        }
        # Recheck while the original files are still available for rollback.
        Set-Z2FileGroup -Files $files -Activate { Assert-Z2VariantNotSelected $Name }
        return $true
    } catch {
        throw "Не удалось удалить вариант. $($_.Exception.Message)"
    } finally {
        if ($locked) { $lock.ReleaseMutex() }
        $lock.Dispose()
    }
}

function Get-Z2GenerationScore($Previous) {
    if ($null -ne $Previous.generated) { return $Previous.generated }
    if ($null -ne $Previous.ok -and $Previous.total -gt 0) {
        return [pscustomobject]@{ ok=$Previous.ok; total=$Previous.total; freeze=$Previous.freeze; ts=$Previous.ts }
    }
    return $null
}

# Serialize the read/modify/write across CLI and GUI. Ordinary retests update the visible score
# but retain the score at generation time, so one bad connection cannot erase that reference.
function Save-Z2StrategyResult {
    param(
        [Parameter(Mandatory=$true)][string]$Root,
        [Parameter(Mandatory=$true)][string]$Name,
        [Parameter(Mandatory=$true)]$Score,
        [string]$GeneratedText,
        [string]$SelectedName = '',
        $Recipe = $null,
        [scriptblock]$ProbePrevious
    )
    $ErrorActionPreference = 'Stop'
    $generated = $PSBoundParameters.ContainsKey('GeneratedText')
    if ($generated -and ($Name -notin @('custom_auto_synthesized.bat','custom_built_for_me.bat') -or
        [string]::IsNullOrWhiteSpace($GeneratedText))) { throw 'Не удалось сохранить файл стратегии.' }
    if ($Score.total -le 0 -or $Score.ok -lt 0 -or $Score.ok -gt $Score.total) { throw 'Некорректный результат проверки.' }
    $scoreFile = Join-Path $Root 'utils\strategy_scores.json'
    if ($generated) {
        $reference = Get-Z2GeneratedReference $Root $Name $SelectedName
        $reading = Measure-Z2StrategyReference $reference $Score.total $ProbePrevious
    }
    $lock = [Threading.Mutex]::new($false, 'Local\Zapret2Kotek_StrategyScoreWrite')
    $locked = $false
    try {
        try { $locked = $lock.WaitOne(5000) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (-not $locked) { throw 'Файл результатов занят. Повтори проверку позже.' }
        $history = Read-Z2StrategyHistory $scoreFile
        $map = $history.Map
        $files = [ordered]@{}
        $historyBackup = ''
        if ($null -ne $history.InvalidBytes) {
            do {
                $backupPath = '{0}.bad-{1}-{2}' -f $scoreFile, (Get-Date -Format 'yyyyMMdd-HHmmss-fff'), [guid]::NewGuid().ToString('N').Substring(0,8)
            } while (Test-Path -LiteralPath $backupPath)
            $historyBackup = [IO.Path]::GetFileName($backupPath)
            $files[$backupPath] = $history.InvalidBytes
        }
        $previous = $map[$Name]
        $reason = ''
        $previousPct = $null
        $lostHd = $false
        $previousName = ''
        $destination = ''
        if ($generated) {
            $destination = Join-Path $Root "strategies\$Name"
            $recipePath = Join-Path $Root 'utils\last_hybrid.json'
            $current = Get-Z2GeneratedReference $Root $Name $SelectedName $map
            if ($current) {
                $previousName = [IO.Path]::GetFileName($current)
                $reason = 'unknown'
                if ($reading -and $current -eq $reference -and
                    [IO.File]::GetLastWriteTimeUtc($current).Ticks -eq $reading.Stamp) {
                    # Keep both measurements in the same file transaction, only when this
                    # is still the exact reference that was probed before taking the lock.
                    $fresh = $reading.Metric
                    $initial = Get-Z2GenerationScore $map[$previousName]
                    if ($null -ne $initial) { Add-Member -InputObject $fresh -NotePropertyName generated -NotePropertyValue $initial }
                    $map[$previousName] = $fresh
                    $previousPct = [int][Math]::Round(100.0 * $fresh.ok / $fresh.total)
                    $lostHd = ($fresh.freeze -and -not $Score.freeze) -or
                        ($fresh.ytF -eq $true -and $Score.ytF -eq $false)
                    $reason = if ($lostHd -or $Score.ok -lt $fresh.ok) { 'weaker' }
                        elseif ($Score.ok -gt $fresh.ok -or ($Score.freeze -and -not $fresh.freeze)) { 'better' }
                        else { 'equal' }
                }
                $prefix = if ($Name -eq 'custom_auto_synthesized.bat') { 'hybrid' } else { 'built' }
                do {
                    $id = '{0}_{1}_{2}' -f $prefix, (Get-Date -Format 'yyMMdd_HHmmss'), [Guid]::NewGuid().ToString('N').Substring(0,4)
                    $Name = "$id.bat"
                    $destination = Join-Path $Root "configs_archive\$Name"
                    $recipePath = Join-Path $Root "utils\$id.json"
                } while ($map.ContainsKey($Name) -or $Name -ieq $previousName -or
                    (Test-Path -LiteralPath $destination) -or (Test-Path -LiteralPath $recipePath) -or
                    (Test-Path -LiteralPath (Join-Path $Root "strategies\$Name")) -or (Test-Path -LiteralPath (Join-Path $Root $Name)))
            }
            $baseline = [pscustomobject]@{ ok=$Score.ok; total=$Score.total; freeze=$Score.freeze; ts=$Score.ts }
            $files[$destination] = [Text.Encoding]::UTF8.GetBytes($GeneratedText)
            if ($null -ne $Recipe) {
                $Recipe.winner = $Name
                $files[$recipePath] = [Text.Encoding]::UTF8.GetBytes(($Recipe | ConvertTo-Json -Compress))
            }
        } else {
            $baseline = $previous.generated
            if ($Name -in @('custom_auto_synthesized.bat','custom_built_for_me.bat')) {
                $baseline = Get-Z2GenerationScore $previous
            }
        }
        if ($null -ne $baseline) { Add-Member -InputObject $Score -MemberType NoteProperty -Name generated -Value $baseline -Force }
        $map[$Name] = $Score
        $files[$scoreFile] = [Text.Encoding]::UTF8.GetBytes(($map | ConvertTo-Json -Depth 8))
        Set-Z2FileGroup $files
        if ($historyBackup) {
            Write-Host "[!] История проверок повреждена. Начата новая история. Исходный файл сохранён в utils\$historyBackup" -ForegroundColor Yellow
        }
        return [pscustomobject]@{
            Saved=$true; Name=$Name; Path=$destination; Reason=$reason; PreviousName=$previousName
            PreviousPct=$previousPct; LostHd=$lostHd; HistoryBackup=$historyBackup
        }
    } finally {
        if ($locked) { $lock.ReleaseMutex() }
        $lock.Dispose()
    }
}
