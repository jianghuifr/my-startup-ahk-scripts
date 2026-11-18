param(
    [Parameter(Mandatory = $true)][string]$Script,
    [Parameter(Mandatory = $true)][string]$WorkDir,
    [int]$TimeoutMs = 120000,
    [string]$StdOutFile = "",
    [string]$StdErrFile = "",
    [string[]]$ExtraArgs = @()
)
# Runs an AHK v2 script without ever blocking on a modal dialog (#32770).
# - Waits up to $TimeoutMs for natural exit.
# - If still running, enumerates the process's top-level windows; for #32770 dialogs it reads
#   the child control texts (the AHK error message), logs them, posts WM_CLOSE, then kills.
# - Always prints RESULT lines to stdout.

$ErrorActionPreference = 'Continue'
Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public class WRun {
 [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
 public delegate bool EnumProc(IntPtr h, IntPtr l);
 [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr h, EnumChildProc cb, IntPtr l);
 public delegate bool EnumChildProc(IntPtr h, IntPtr l);
 [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(IntPtr h, StringBuilder s, int n);
 [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
 [DllImport("user32.dll")] public static extern int GetWindowTextLengthW(IntPtr h);
 [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
 [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
 [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr h, uint msg, IntPtr w, IntPtr l);
}
'@
function Get-WinText([IntPtr]$h, [int]$len) {
    $sb = New-Object System.Text.StringBuilder ($len + 1)
    [WRun]::GetWindowTextW($h, $sb, $len + 1) | Out-Null
    return $sb.ToString()
}
function Get-WinClass([IntPtr]$h) {
    $sb = New-Object System.Text.StringBuilder 256
    [WRun]::GetClassNameW($h, $sb, 256) | Out-Null
    return $sb.ToString()
}
$ahk = 'C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe'
if (-not (Test-Path $Script)) { Write-Output "RESULT: MISSING_SCRIPT $Script"; exit 90 }
if (-not (Test-Path $WorkDir)) { New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null }
if (-not $StdOutFile) { $StdOutFile = Join-Path $WorkDir 'run.stdout.txt' }
if (-not $StdErrFile) { $StdErrFile = Join-Path $WorkDir 'run.stderr.txt' }
Remove-Item $StdOutFile, $StdErrFile -ErrorAction SilentlyContinue

$argList = @('/ErrorStdOut', $Script) + $ExtraArgs
$p = Start-Process -FilePath $ahk -ArgumentList $argList -PassThru `
    -RedirectStandardOutput $StdOutFile -RedirectStandardError $StdErrFile
$exited = $p.WaitForExit($TimeoutMs)
$note = @()
if (-not $exited) {
    $script:procWins = @()
    $procId = $p.Id
    $cb = [WRun+EnumProc]{ param($h, $l)
        $pidOut = [uint32]0
        [WRun]::GetWindowThreadProcessId($h, [ref]$pidOut) | Out-Null
        if ($pidOut -eq $procId) { $script:procWins += $h }
        return $true
    }
    [WRun]::EnumWindows($cb, [IntPtr]::Zero) | Out-Null
    foreach ($h in $script:procWins) {
        $cls = Get-WinClass $h
        $title = if ([WRun]::GetWindowTextLengthW($h) -gt 0) { Get-WinText $h ([WRun]::GetWindowTextLengthW($h)) } else { '' }
        if ($cls -eq '#32770') {
            $script:childs = @()
            $hLocal = $h
            $cb2 = [WRun+EnumChildProc]{ param($ch, $l2)
                $script:childs += $ch
                return $true
            }
            [WRun]::EnumChildWindows($hLocal, $cb2, [IntPtr]::Zero) | Out-Null
            $texts = @()
            foreach ($ch in $script:childs) {
                $cc = Get-WinClass $ch
                $tl = [WRun]::GetWindowTextLengthW($ch)
                $ct = if ($tl -gt 0) { Get-WinText $ch $tl } else { '' }
                $texts += ("[$cc]=" + $ct)
            }
            $note += ("DIALOG title='$title' children=" + ($texts -join ' || '))
            [WRun]::PostMessageW($h, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
        } else {
            $note += "WINDOW class='$cls' title='$title'"
        }
    }
    Start-Sleep -Milliseconds 400
    if (-not $p.HasExited) { try { $p.Kill() } catch {} }
    $p.WaitForExit(3000) | Out-Null
}
$out = if (Test-Path $StdOutFile) { Get-Content $StdOutFile -Raw -Encoding UTF8 } else { '' }
$err = if (Test-Path $StdErrFile) { Get-Content $StdErrFile -Raw -Encoding UTF8 } else { '' }
Write-Output "RESULT: EXITCODE=$($p.ExitCode) TIMED_OUT=$([bool](-not $exited)) PID=$($p.Id)"
if ($note.Count -gt 0) { Write-Output "RESULT: NONEXIT_WINDOWS"; $note | ForEach-Object { Write-Output "  $_" } }
if ($out) { Write-Output "---- STDOUT ----"; Write-Output $out.TrimEnd() }
if ($err) { Write-Output "---- STDERR ----"; Write-Output $err.TrimEnd() }



