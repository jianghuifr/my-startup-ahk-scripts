param(
    [string]$Workspace = "",
    [switch]$Quiet,
    [string]$ExpectedWorkArea = ""
)
# Residual check for StageManager verification:
#  - visible windows that are fully or mostly off the virtual screen (0-size helper
#    windows of Explorer/DWM are ignored),
#  - windows whose title/class looks like a leftover StageManager/test window or a
#    modal #32770 dialog,
#  - AutoHotkey processes that are not part of the normal startup.ahk tree,
#  - stray Notepad instances.
# Exit code 0 = clean, 1 = something to report.
$ErrorActionPreference = 'Continue'
if (-not $Workspace) { $Workspace = Split-Path -Parent (Split-Path -Parent $PSScriptRoot) }
$vx = 0; $vy = 0; $vw = 3840; $vh = 2160

Add-Type -TypeDefinition @'
using System; using System.Text; using System.Runtime.InteropServices;
public class StageResidual {
 [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
 public delegate bool EnumProc(IntPtr h, IntPtr l);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassNameW(IntPtr h, StringBuilder s, int n);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
 [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
 [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
 [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
 [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
 [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr GetPropW(IntPtr h, string name);
 [DllImport("user32.dll")] public static extern bool SystemParametersInfoW(uint action, uint param, IntPtr value, uint winIni);
 [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
}
'@
[StageResidual]::SetProcessDPIAware() | Out-Null

$clean = $true
$offscreen = @()
$suspect = @()
$marked = @()
$cb = [StageResidual+EnumProc]{
    param($h, $l)
    if ([StageResidual]::IsWindowVisible($h)) {
        $cls = New-Object System.Text.StringBuilder 256
        [StageResidual]::GetClassNameW($h, $cls, 256) | Out-Null
        $t = New-Object System.Text.StringBuilder 512
        [StageResidual]::GetWindowTextW($h, $t, 512) | Out-Null
        $r = New-Object StageResidual+RECT
        [StageResidual]::GetWindowRect($h, [ref]$r) | Out-Null
        $procId = [uint32]0
        [StageResidual]::GetWindowThreadProcessId($h, [ref]$procId) | Out-Null
        $title = $t.ToString()
        $clsName = $cls.ToString()
        $w = $r.R - $r.L
        $hgt = $r.B - $r.T
        $isSystemDummy = ($w -le 0 -or $hgt -le 0)
        if (-not $isSystemDummy) {
            if ($r.L -ge ($vx + $vw) -or $r.R -le $vx -or $r.T -ge ($vy + $vh) -or $r.B -le $vy) {
                $script:offscreen += [pscustomobject]@{
                    Hwnd = ('0x{0:X}' -f [int64]$h); Class = $clsName; Title = $title
                    Rect = "$($r.L),$($r.T) $($w)x$($hgt)"; Pid = $procId
                }
            }
        }
        $mark = [StageResidual]::GetPropW($h, "AHK_Stage_Parked")
        if ($mark -ne [IntPtr]::Zero) {
            $script:marked += [pscustomobject]@{
                Hwnd = ('0x{0:X}' -f [int64]$h); Class = $clsName; Title = $title
                Rect = "$($r.L),$($r.T) $($w)x$($hgt)"; Pid = $procId; Mark = ([int64]$mark)
            }
        }
        if ($title -match 'AHK_Stage|AHK_Spike|AHK_Probe|AHK_Hook|StageVerify|StageCrash|StageDemo|StageManager_Strip' -or $clsName -eq '#32770') {
            $script:suspect += [pscustomobject]@{
                Hwnd = ('0x{0:X}' -f [int64]$h); Class = $clsName; Title = $title
                Rect = "$($r.L),$($r.T) $($w)x$($hgt)"; Pid = $procId
            }
        }
    }
    return $true
}
[StageResidual]::EnumWindows($cb, [IntPtr]::Zero) | Out-Null

$ahkExtra = @()
Get-CimInstance Win32_Process -Filter "Name='AutoHotkey64.exe'" | Where-Object {
    $_.CommandLine -notmatch 'my-startup-ahk-scripts\\startup'
} | ForEach-Object { $ahkExtra += [pscustomobject]@{ Pid = $_.ProcessId; CommandLine = $_.CommandLine } }

$wa = @{L=0;T=0;R=0;B=0}
$waBuf = [System.Runtime.InteropServices.Marshal]::AllocHGlobal(16)
[StageResidual]::SystemParametersInfoW(0x30, 0, $waBuf, 0) | Out-Null
$wa.L = [System.Runtime.InteropServices.Marshal]::ReadInt32($waBuf, 0)
$wa.T = [System.Runtime.InteropServices.Marshal]::ReadInt32($waBuf, 4)
$wa.R = [System.Runtime.InteropServices.Marshal]::ReadInt32($waBuf, 8)
$wa.B = [System.Runtime.InteropServices.Marshal]::ReadInt32($waBuf, 12)
[System.Runtime.InteropServices.Marshal]::FreeHGlobal($waBuf)
$waStr = "$($wa.L),$($wa.T),$($wa.R),$($wa.B)"
Write-Output "WORKAREA $waStr"
if ($ExpectedWorkArea -ne "") {
    $parts = $ExpectedWorkArea.Split(',')
    $want = @([int]$parts[0], [int]$parts[1], [int]$parts[2], [int]$parts[3])
    $ok = ([math]::Abs($wa.L - $want[0]) -le 2) -and ([math]::Abs($wa.T - $want[1]) -le 2) -and
          ([math]::Abs($wa.R - $want[2]) -le 2) -and ([math]::Abs($wa.B - $want[3]) -le 2)
    if (-not $ok) {
        $clean = $false
        Write-Output "WORKAREA MISMATCH: expected $ExpectedWorkArea (shell reservation may not have been released)"
    } else {
        Write-Output "WORKAREA matches expected $ExpectedWorkArea"
    }
}
$reserveWin = @()
$notepads = @()
Get-Process notepad -ErrorAction SilentlyContinue | ForEach-Object {
    $notepads += [pscustomobject]@{ Pid = $_.Id; Title = $_.MainWindowTitle }
}

if ($offscreen.Count -gt 0) { $clean = $false; Write-Output "OFFSCREEN windows (unexpected residues):"; $offscreen | Format-Table -AutoSize | Out-String | Write-Output }
foreach ($s in $suspect) { if ($s.Title -match 'AHK_StageManager_Reserve') { $reserveWin += $s } }
if ($reserveWin.Count -gt 0) { $clean = $false; Write-Output "RESERVE OWNER WINDOW STILL PRESENT (must be 0):"; $reserveWin | Format-Table -AutoSize | Out-String | Write-Output }
if ($suspect.Count -gt 0) { $clean = $false; Write-Output "SUSPECT stage/test windows or dialogs:"; $suspect | Format-Table -AutoSize | Out-String | Write-Output }
if ($marked.Count -gt 0) { $clean = $false; Write-Output "WINDOWS STILL CARRYING AHK_Stage_Parked PROPERTY (must be 0):"; $marked | Format-Table -AutoSize | Out-String | Write-Output }
if ($ahkExtra.Count -gt 0) { $clean = $false; Write-Output "AUTO HOTKEY processes outside startup.ahk:"; $ahkExtra | Format-List | Out-String | Write-Output }
if ($notepads.Count -gt 0) { Write-Output "NOTEPAD windows present (may be the user's):"; $notepads | Format-Table -AutoSize | Out-String | Write-Output }
if ($clean) { Write-Output "RESIDUAL CHECK: CLEAN (no off-screen windows, no stage/spike/test windows, no #32770 dialogs, no AHK_Stage_Parked marks, no reserve-owner window, no stray AHK processes)" }
else { Write-Output "RESIDUAL CHECK: NOT CLEAN" }
exit ($clean ? 0 : 1)


