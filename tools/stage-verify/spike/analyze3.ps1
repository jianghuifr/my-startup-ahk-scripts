param(
    [Parameter(Mandatory = $true)][string]$ShotsDir
)
# Compares spike3 (EXP1b) screenshots: 400x300 physical crops of the DWM thumbnail area.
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

function Get-Stats($img) {
    $b = $img.Bytes; $stride = $img.Stride; $w = $img.W; $h = $img.H
    [long]$sumR = 0; [long]$sumG = 0; [long]$sumB = 0; [long]$n = 0
    for ($y = 0; $y -lt $h; $y += 4) {
        $row = $y * $stride
        for ($x = 0; $x -lt $w; $x += 4) {
            $i = $row + $x * 4
            $sumB += [int]$b[$i]; $sumG += [int]$b[$i + 1]; $sumR += [int]$b[$i + 2]; $n++
        }
    }
    return [pscustomobject]@{
        MeanR = [math]::Round($sumR / $n, 1); MeanG = [math]::Round($sumG / $n, 1); MeanB = [math]::Round($sumB / $n, 1)
    }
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
    return [pscustomobject]@{
        ChangedPct = [math]::Round(100.0 * $changed / $n, 2)
        MeanAbs = [math]::Round($sumAbs / $n, 2); MaxAbs = $maxAbs
    }
}

$out = New-Object System.Collections.Generic.List[string]
function Emit([string]$s) { $script:out.Add($s) }
$imgs = @{}
function Get-Img([string]$name) {
    $p = Join-Path $ShotsDir "$name.png"
    if (-not (Test-Path $p)) { Emit "MISSING $name"; return $null }
    $im = Load-Rgba $p
    $imgs[$name] = $im
    $st = Get-Stats $im
    Emit ("STATS {0} meanRGB={1},{2},{3}" -f $name, $st.MeanR, $st.MeanG, $st.MeanB)
    return $im
}

$names = @(
    'T_on1', 'T_on2', 'T_off1', 'T_off2', 'T_off3', 'T_off4',
    'T_force1', 'T_force2', 'T_force3', 'T_force4',
    'T_p8_1', 'T_p8_2', 'T_p8_3', 'T_p1_1', 'T_p1_2',
    'X_on1', 'X_on2', 'X_off1', 'X_off2', 'X_off3',
    'X_force1', 'X_force2', 'X_force3', 'X_part1', 'X_part2',
    'N_on1', 'N_on2', 'N_off1', 'N_off2', 'N_off3', 'N_force1', 'N_force2', 'N_part1', 'N_part2'
)
foreach ($nm in $names) { Get-Img $nm | Out-Null }

$pairs = @(
    @('T_on1', 'T_on2', 'SELF onscreen control'),
    @('T_off1', 'T_off2', 'SELF parked t1->t2'),
    @('T_off2', 'T_off3', 'SELF parked t2->t3'),
    @('T_off3', 'T_off4', 'SELF parked t3->t4'),
    @('T_off4', 'T_force1', 'SELF parked -> forceRedraw t1'),
    @('T_force1', 'T_force2', 'SELF forceRedraw t1->t2'),
    @('T_force2', 'T_force3', 'SELF forceRedraw t2->t3'),
    @('T_force3', 'T_force4', 'SELF forceRedraw t3->t4'),
    @('T_p8_1', 'T_p8_2', 'SELF 8px sliver t1->t2'),
    @('T_p8_2', 'T_p8_3', 'SELF 8px sliver t2->t3'),
    @('T_p8_3', 'T_p1_1', 'SELF 8px -> 1px sliver'),
    @('T_p1_1', 'T_p1_2', 'SELF 1px sliver t1->t2'),
    @('X_on1', 'X_on2', 'ANIM external onscreen control'),
    @('X_off1', 'X_off2', 'ANIM external parked t1->t2'),
    @('X_off2', 'X_off3', 'ANIM external parked t2->t3'),
    @('X_off3', 'X_force1', 'ANIM parked -> cross-proc force'),
    @('X_force1', 'X_force2', 'ANIM cross-proc force t1->t2'),
    @('X_force2', 'X_force3', 'ANIM cross-proc force t2->t3'),
    @('X_part1', 'X_part2', 'ANIM external 8px sliver t1->t2'),
    @('N_on1', 'N_on2', 'NOTEPAD onscreen control'),
    @('N_off1', 'N_off2', 'NOTEPAD parked t1->t2'),
    @('N_off2', 'N_off3', 'NOTEPAD parked t2->t3'),
    @('N_off3', 'N_force1', 'NOTEPAD parked -> cross-proc force'),
    @('N_force1', 'N_force2', 'NOTEPAD cross-proc force t1->t2'),
    @('N_part1', 'N_part2', 'NOTEPAD 8px sliver t1->t2')
)
foreach ($p in $pairs) {
    $a = $imgs[$p[0]]; $b = $imgs[$p[1]]
    if ($a -and $b) {
        $d = Compare-Images $a $b
        $verdict = if ($d.ChangedPct -ge 0.5) { 'CHANGED' } elseif ($d.ChangedPct -le 0.01) { 'IDENTICAL' } else { 'NEAR-IDENTICAL' }
        Emit ("DIFF {0} -> {1} [{2}]: changedPct={3}% meanAbsDiff={4} maxAbsDiff={5} => {6}" -f `
            $p[0], $p[1], $p[2], $d.ChangedPct, $d.MeanAbs, $d.MaxAbs, $verdict)
    }
}
$out | ForEach-Object { Write-Output $_ }
$out | Set-Content (Join-Path $ShotsDir 'analysis3.txt') -Encoding UTF8
