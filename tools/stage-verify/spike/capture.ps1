param(
    [Parameter(Mandatory = $true)][int]$X,
    [Parameter(Mandatory = $true)][int]$Y,
    [Parameter(Mandatory = $true)][int]$W,
    [Parameter(Mandatory = $true)][int]$H,
    [Parameter(Mandatory = $true)][string]$Out
)
# Captures a physical-pixel screen rectangle. The script opts into DPI awareness first so that
# CopyFromScreen uses the same physical coordinate space as the DPI-aware AHK process.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public class DshDpi { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }
'@
[DshDpi]::SetProcessDPIAware() | Out-Null
if ($W -le 0 -or $H -le 0) { Write-Output "CAPFAIL bad-size $W x $H"; exit 1 }
$bmp = New-Object System.Drawing.Bitmap($W, $H)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($X, $Y, 0, 0, (New-Object System.Drawing.Size($W, $H)))
$bmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
$g.Dispose()
$bmp.Dispose()
Write-Output "CAPTURED $Out ${W}x${H}@${X},${Y}"
