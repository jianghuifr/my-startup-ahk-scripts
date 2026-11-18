param([Parameter(Mandatory = $true)][string]$ShotsDir)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
function Load-Rgba([string]$path) {
    if (-not (Test-Path $path)) { return $null }
    $bmp = [System.Drawing.Bitmap]::new($path)
    $w = $bmp.Width; $h = $bmp.Height
    $rect = [System.Drawing.Rectangle]::new(0, 0, $w, $h)
    $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $stride = $data.Stride
    $bytes = New-Object byte[] ($stride * $h)
    [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
    $bmp.UnlockBits($data); $bmp.Dispose()
    return [pscustomobject]@{ W = $w; H = $h; Stride = $stride; Bytes = $bytes }
}
function Compare-Images($img1, $img2) {
    $w = [math]::Min($img1.W, $img2.W); $h = [math]::Min($img1.H, $img2.H)
    [long]$changed = 0; [long]$n = 0; [long]$sumAbs = 0; $maxAbs = 0
    for ($y = 0; $y -lt $h; $y += 2) {
        $r1 = $y * $img1.Stride; $r2 = $y * $img2.Stride
        for ($x = 0; $x -lt $w; $x += 2) {
            $i1 = $r1 + $x * 4; $i2 = $r2 + $x * 4
            $d = [math]::Abs([int]$img1.Bytes[$i1] - [int]$img2.Bytes[$i2]) +
                 [math]::Abs([int]$img1.Bytes[$i1 + 1] - [int]$img2.Bytes[$i2 + 1]) +
                 [math]::Abs([int]$img1.Bytes[$i1 + 2] - [int]$img2.Bytes[$i2 + 2])
            if ($d -gt 30) { $changed++ }
            if ($d -gt $maxAbs) { $maxAbs = $d }
            $sumAbs += $d; $n++
        }
    }
    return [pscustomobject]@{ ChangedPct = [math]::Round(100.0 * $changed / $n, 2); MeanAbs = [math]::Round($sumAbs / $n, 2); MaxAbs = $maxAbs }
}
$imgs = @{}
function Get-Img([string]$name) {
    $p = Join-Path $ShotsDir "$name.png"
    if (-not (Test-Path $p)) { Write-Output "MISSING $name"; return $null }
    $im = Load-Rgba $p
    $script:imgs[$name] = $im
    return $im
}
$names = @('Q0_on1','Q0_on2','Q1_off1','Q1_off2','Q1b_1','Q1b_2','Q1b_3','Q1c_1','Q1c_2','Q1d_1','Q1d_2','Q2_half1','Q2_half2','Q3_off1','Q3_off2','Q3_off3','Q3_off4')
foreach ($nm in $names) { Get-Img $nm | Out-Null }
$pairs = @(
    @('Q0_on1','Q0_on2','Q0 onscreen control'),
    @('Q1_off1','Q1_off2','Q1 parked baseline'),
    @('Q1_off2','Q1b_1','Q1b RedrawWindow+UpdateThumb t1'),
    @('Q1b_1','Q1b_2','Q1b RedrawWindow+UpdateThumb t2'),
    @('Q1b_2','Q1b_3','Q1b RedrawWindow+UpdateThumb t3'),
    @('Q1b_3','Q1c_1','Q1c visible toggle t1'),
    @('Q1c_1','Q1c_2','Q1c visible toggle t2'),
    @('Q1c_2','Q1d_1','Q1d unregister+re-register'),
    @('Q1d_1','Q1d_2','Q1d after re-register t1->t2'),
    @('Q1d_2','Q2_half1','Q2 half visible t1'),
    @('Q2_half1','Q2_half2','Q2 half visible t1->t2'),
    @('Q2_half2','Q3_off1','Q3 back offscreen'),
    @('Q3_off1','Q3_off2','Q3 offscreen + own focus foreground t1'),
    @('Q3_off2','Q3_off3','Q3 own focus foreground t2'),
    @('Q3_off3','Q3_off4','Q3 own focus foreground t3')
)
foreach ($p in $pairs) {
    $a = $imgs[$p[0]]; $b = $imgs[$p[1]]
    if ($a -and $b) {
        $d = Compare-Images $a $b
        $verdict = if ($d.ChangedPct -ge 0.5) { 'CHANGED' } elseif ($d.ChangedPct -le 0.01) { 'IDENTICAL' } else { 'NEAR-IDENTICAL' }
        Write-Output ("DIFF {0} -> {1} [{2}]: changedPct={3}% meanAbsDiff={4} maxAbsDiff={5} => {6}" -f $p[0], $p[1], $p[2], $d.ChangedPct, $d.MeanAbs, $d.MaxAbs, $verdict)
    }
}
