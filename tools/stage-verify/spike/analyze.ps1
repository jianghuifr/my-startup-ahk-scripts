param(
    [Parameter(Mandatory = $true)][string]$ShotsDir
)
# Compares the spike screenshots and prints numeric evidence. Thumbnail crops are physical-pixel
# 400x300 PNGs of the DWM-thumbnail destination rectangle; *_srcwindow images are PrintWindow
# renders of the off-screen source window (control for "is the source itself repainting?").
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

function Load-Rgba([string]$path) {
    if (-not (Test-Path $path)) { return $null }
    $bmp = [System.Drawing.Bitmap]::new($path)
    $w = $bmp.Width
    $h = $bmp.Height
    $rect = [System.Drawing.Rectangle]::new(0, 0, $w, $h)
    $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $stride = $data.Stride
    $len = $stride * $h
    $bytes = New-Object byte[] $len
    [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $len)
    $bmp.UnlockBits($data)
    $bmp.Dispose()
    return [pscustomobject]@{ W = $w; H = $h; Stride = $stride; Bytes = $bytes }
}

function Get-Stats($img) {
    $b = $img.Bytes
    $stride = $img.Stride
    $w = $img.W; $h = $img.H
    [long]$sumR = 0; [long]$sumG = 0; [long]$sumB = 0; [long]$n = 0
    $minL = 255.0; $maxL = 0.0
    $set = New-Object 'System.Collections.Generic.HashSet[int]'
    for ($y = 0; $y -lt $h; $y += 4) {
        $row = $y * $stride
        for ($x = 0; $x -lt $w; $x += 4) {
            $i = $row + $x * 4
            $bl = [int]$b[$i]; $gr = [int]$b[$i + 1]; $rd = [int]$b[$i + 2]
            $sumB += $bl; $sumG += $gr; $sumR += $rd; $n++
            $lum = 0.299 * $rd + 0.587 * $gr + 0.114 * $bl
            if ($lum -lt $minL) { $minL = $lum }
            if ($lum -gt $maxL) { $maxL = $lum }
            [void]$set.Add(([int]($rd -shr 3)) * 1024 + ([int]($gr -shr 3)) * 32 + ([int]($bl -shr 3)))
        }
    }
    $cx = [int]($w / 2); $cy = [int]($h / 2)
    $ci = $cy * $stride + $cx * 4
    $center = '{0:X2}{1:X2}{2:X2}' -f [int]$b[$ci + 2], [int]$b[$ci + 1], [int]$b[$ci]
    return [pscustomobject]@{
        W = $w; H = $h
        MeanR = [math]::Round($sumR / $n, 1); MeanG = [math]::Round($sumG / $n, 1); MeanB = [math]::Round($sumB / $n, 1)
        MeanLum = [math]::Round((0.299 * $sumR + 0.587 * $sumG + 0.114 * $sumB) / $n, 1)
        MinLum = [math]::Round($minL, 1); MaxLum = [math]::Round($maxL, 1)
        Colors = $set.Count; Center = $center
    }
}

function Compare-Images($img1, $img2) {
    $w = [math]::Min($img1.W, $img2.W)
    $h = [math]::Min($img1.H, $img2.H)
    [long]$changed = 0; [long]$n = 0; [long]$sumAbs = 0; $maxAbs = 0
    for ($y = 0; $y -lt $h; $y += 2) {
        $r1 = $y * $img1.Stride; $r2 = $y * $img2.Stride
        for ($x = 0; $x -lt $w; $x += 2) {
            $i1 = $r1 + $x * 4; $i2 = $r2 + $x * 4
            $dr = [math]::Abs([int]$img1.Bytes[$i1 + 2] - [int]$img2.Bytes[$i2 + 2])
            $dg = [math]::Abs([int]$img1.Bytes[$i1 + 1] - [int]$img2.Bytes[$i2 + 1])
            $db = [math]::Abs([int]$img1.Bytes[$i1] - [int]$img2.Bytes[$i2])
            $d = $dr + $dg + $db
            if ($d -gt 30) { $changed++ }
            if ($d -gt $maxAbs) { $maxAbs = $d }
            $sumAbs += $d; $n++
        }
    }
    return [pscustomobject]@{
        ChangedPct = [math]::Round(100.0 * $changed / $n, 2)
        MeanAbs = [math]::Round($sumAbs / $n, 2)
        MaxAbs = $maxAbs
    }
}

$out = New-Object System.Collections.Generic.List[string]
function Emit([string]$s) { $script:out.Add($s) }
function Get-Img([string]$name) {
    $p = Join-Path $ShotsDir "$name.png"
    if (-not (Test-Path $p)) { Emit "MISSING $name ($p)"; return $null }
    return Load-Rgba $p
}

$names = @(
    'A_onscreen', 'O1_thumb', 'O2_thumb', 'O3_thumb',
    'H1_thumb', 'R0_thumb', 'M1_thumb', 'R1_thumb', 'R2_thumb',
    'A_srcwindow', 'O1_srcwindow', 'O2_srcwindow', 'O3_srcwindow',
    'H1_srcwindow', 'M1_srcwindow'
)
$imgs = @{}
foreach ($nm in $names) {
    $im = Get-Img $nm
    if ($im) {
        $imgs[$nm] = $im
        $st = Get-Stats $im
        Emit ("STATS {0} {1}x{2} meanRGB={3},{4},{5} meanLum={6} minLum={7} maxLum={8} colors={9} center={10}" -f `
            $nm, $st.W, $st.H, $st.MeanR, $st.MeanG, $st.MeanB, $st.MeanLum, $st.MinLum, $st.MaxLum, $st.Colors, $st.Center)
    }
}
$pairs = @(
    @('A_onscreen', 'O1_thumb', 'thumbnail onscreen -> parked t1'),
    @('O1_thumb', 'O2_thumb', 'thumbnail parked t1 -> t2'),
    @('O2_thumb', 'O3_thumb', 'thumbnail parked t2 -> t3'),
    @('O1_srcwindow', 'O2_srcwindow', 'PrintWindow source parked t1 -> t2'),
    @('O2_srcwindow', 'O3_srcwindow', 'PrintWindow source parked t2 -> t3'),
    @('O3_thumb', 'H1_thumb', 'thumbnail parked -> hidden'),
    @('H1_thumb', 'R0_thumb', 'thumbnail hidden -> shown'),
    @('R0_thumb', 'M1_thumb', 'thumbnail shown -> minimized'),
    @('M1_thumb', 'R1_thumb', 'thumbnail minimized -> restored'),
    @('R1_thumb', 'R2_thumb', 'thumbnail restored -> after re-update')
)
foreach ($p in $pairs) {
    $a = $imgs[$p[0]]; $b = $imgs[$p[1]]
    if ($a -and $b) {
        $d = Compare-Images $a $b
        Emit ("DIFF {0} vs {1} ({2}): changedPct={3}% meanAbsDiff={4} maxAbsDiff={5}" -f $p[0], $p[1], $p[2], $d.ChangedPct, $d.MeanAbs, $d.MaxAbs)
    }
}
$out | ForEach-Object { Write-Output $_ }
$out | Set-Content (Join-Path $ShotsDir 'analysis.txt') -Encoding UTF8
