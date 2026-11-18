# Lead-side end-to-end acceptance for the StageManager entry script.
# Runs the real StageManager.ahk --demo, drives it from the outside (no includes
# of the implementation), and asserts on windows, geometry, screenshots, hotkey
# toggling and cleanup.  Nothing here reads the implementation's internal state.
#
#   pwsh -File tools\lead-check\LeadAccept.ps1 [-DemoSeconds 25]

param([int]$DemoSeconds = 25)

$ErrorActionPreference = 'Stop'
$root    = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$repo    = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$ahk     = 'C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe'
$entry   = Join-Path $repo 'startup\StageManager\StageManager.ahk'
$outDir  = Join-Path $PSScriptRoot 'accept-runs'
$logFile = Join-Path $repo 'error.log'
$stamp   = Get-Date -Format 'yyyyMMdd-HHmmss'
$runDir  = Join-Path $outDir $stamp
New-Item -ItemType Directory -Force -Path $runDir | Out-Null

# Window inventory helpers; loaded once (Add-Type cannot define the same type twice).
. (Join-Path $PSScriptRoot 'winprobe.ps1')

$script:results = @()
function Check([string]$name, [bool]$ok, [string]$detail = '') {
    $script:results += [pscustomobject]@{ Name = $name; OK = $ok; Detail = $detail }
    $tag = if ($ok) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0}: {1} {2}" -f $tag, $name, $detail)
}

# ---------------------------------------------------------------- DPI + screen
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public class LeadDpi {
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    public const byte VK_CONTROL = 0x11, VK_MENU = 0x12, VK_S = 0x53;
    public static void PressCtrlAltS() {
        keybd_event(VK_CONTROL, 0, 0, UIntPtr.Zero);
        keybd_event(VK_MENU, 0, 0, UIntPtr.Zero);
        keybd_event(VK_S, 0, 0, UIntPtr.Zero);
        keybd_event(VK_S, 0, 2, UIntPtr.Zero);
        keybd_event(VK_MENU, 0, 2, UIntPtr.Zero);
        keybd_event(VK_CONTROL, 0, 2, UIntPtr.Zero);
    }
}
'@
[void][LeadDpi]::SetProcessDpiAwarenessContext([IntPtr](-4))   # PER_MONITOR_AWARE_V2
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

function Get-ScreenSize {
    [pscustomobject]@{
        W = [LeadDpi]::GetSystemMetrics(0)
        H = [LeadDpi]::GetSystemMetrics(1)
    }
}
$screen = Get-ScreenSize
$virtualRight = [LeadDpi]::GetSystemMetrics(76) + [LeadDpi]::GetSystemMetrics(78)

function Capture-Screen([string]$path) {
    $bmp = New-Object System.Drawing.Bitmap $screen.W, $screen.H
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.CopyFromScreen(0, 0, 0, 0, (New-Object System.Drawing.Size $screen.W, $screen.H))
        $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $g.Dispose(); $bmp.Dispose()
    }
}

function Capture-Crop([string]$path, [int]$x, [int]$y, [int]$w, [int]$h) {
    if ($x -lt 0) { $w += $x; $x = 0 }
    if ($y -lt 0) { $h += $y; $y = 0 }
    $w = [Math]::Min($w, $screen.W - $x)
    $h = [Math]::Min($h, $screen.H - $y)
    if ($w -le 0 -or $h -le 0) { return $false }
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.CopyFromScreen($x, $y, 0, 0, (New-Object System.Drawing.Size $w, $h))
        $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
        return $true
    } finally {
        $g.Dispose(); $bmp.Dispose()
    }
}

# Pixel comparison that ignores the strip background: count differing pixels.
function Compare-Images([string]$a, [string]$b) {
    $ba = New-Object System.Drawing.Bitmap $a
    $bb = New-Object System.Drawing.Bitmap $b
    try {
        if ($ba.Width -ne $bb.Width -or $ba.Height -ne $bb.Height) { return $null }
        $changed = 0; $total = 0; $diffSum = 0
        # Sample every 3rd pixel on both axes: enough to tell frozen from live,
        # and much faster than a full 3.5 MP comparison in PowerShell.
        for ($y = 0; $y -lt $ba.Height; $y += 3) {
            for ($x = 0; $x -lt $ba.Width; $x += 3) {
                $pa = $ba.GetPixel($x, $y); $pb = $bb.GetPixel($x, $y)
                $d = [Math]::Abs($pa.R - $pb.R) + [Math]::Abs($pa.G - $pb.G) + [Math]::Abs($pa.B - $pb.B)
                $diffSum += $d
                if ($d -gt 24) { $changed++ }
                $total++
            }
        }
        return [pscustomobject]@{
            ChangedPct = if ($total) { [Math]::Round(100.0 * $changed / $total, 2) } else { 0 }
            MeanDiff   = if ($total) { [Math]::Round($diffSum / $total, 1) } else { 0 }
        }
    } finally {
        $ba.Dispose(); $bb.Dispose()
    }
}

function Get-Windows {
    return @(Get-TopWindows)
}

function Get-AppWindowsForPid([int]$procId) {
    return @(Get-Windows | Where-Object { $_.Pid -eq $procId -and $_.Visible -and $_.Class -eq 'AutoHotkeyGUI' })
}

function Get-MainWindowForPid([int]$procId) {
    return @(Get-Windows | Where-Object { $_.Pid -eq $procId -and $_.Class -eq 'AutoHotkey' })
}

function Is-OnScreen($w) {
    # A window counts as on screen when at least part of its title bar area is
    # inside the virtual screen; parked windows are entirely to the right.
    return ($w.X -lt $virtualRight -and $w.X + $w.W -gt 0 -and $w.Visible)
}

# ------------------------------------------------------------------ run setup
$errorLogBefore = if (Test-Path $logFile) { (Get-Content $logFile).Count } else { 0 }
$proc = $null
try {
    Write-Host "=== starting StageManager --demo $DemoSeconds ==="
    $stdout = Join-Path $runDir 'demo.stdout.txt'
    $stderr = Join-Path $runDir 'demo.stderr.txt'
    $proc = Start-Process -FilePath $ahk -ArgumentList @('/ErrorStdOut', "`"$entry`"", '--demo', "$DemoSeconds") `
        -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    Write-Host "demo pid=$($proc.Id)"

    # Wait for three demo windows and the strip.
    $demoWindows = @()
    $strip = $null
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline) {
        $demoWindows = @(Get-AppWindowsForPid $proc.Id | Where-Object { $_.Title -like 'Stage Demo *' })
        $strip = @(Get-Windows | Where-Object { $_.Title -eq 'AHK_StageManager_Strip' -and $_.Visible }) | Select-Object -First 1
        if ($demoWindows.Count -ge 3 -and $strip) { break }
        Start-Sleep -Milliseconds 300
    }
    Start-Sleep -Milliseconds 1200   # let the engine finish its first reconcile

    Check 'three demo windows exist' ($demoWindows.Count -eq 3) "count=$($demoWindows.Count)"
    Check 'strip window exists and is visible' ($null -ne $strip) $(if ($strip) { "rect=$($strip.X),$($strip.Y) $($strip.W)x$($strip.H)" } else { 'missing' })
    if ($strip) {
        Check 'strip sits on the left edge, below the top taskbar' ($strip.X -eq 0 -and $strip.W -ge 200 -and $strip.W -le 700 -and $strip.Y -ge 0) "x=$($strip.X) w=$($strip.W) y=$($strip.Y)"
        Check 'strip is a tool window (not in Alt+Tab/taskbar)' ($strip.Tool -eq $true)
    }

    $onScreen = @($demoWindows | Where-Object { Is-OnScreen $_ })
    $parked = @($demoWindows | Where-Object { -not (Is-OnScreen $_) })
    Check 'exactly one demo window is on stage' ($onScreen.Count -eq 1) "onScreen=$($onScreen.Count) parked=$($parked.Count)"
    Check 'the other demo windows are parked off screen' ($parked.Count -eq 2) "parked=$($parked.Count)"
    Check 'parked windows carry the parking mark' (@($parked | Where-Object { $_.Parked }).Count -eq $parked.Count)
    Check 'all parked windows really sit past the virtual screen right edge' (@($parked | Where-Object { $_.X -ge $virtualRight }).Count -eq $parked.Count) "virtualRight=$virtualRight"

    # ------------------------------------------------ visual snapshot + hover
    $fullPath = Join-Path $runDir 'desktop-demo.png'
    Capture-Screen $fullPath
    if ($strip) {
        $cardCrop = Join-Path $runDir 'strip-cards.png'
        $okCrop = Capture-Crop $cardCrop $strip.X $strip.Y $strip.W ([Math]::Min($strip.H, 900))
        Check 'card strip screenshot captured' $okCrop $cardCrop

        # Frozen-by-design: two captures with no interaction must be identical.
        # Parked windows never repaint on their own, so a frozen card is expected.
        [void][LeadDpi]::SetCursorPos(1800, 900)   # keep the pointer off the strip
        Start-Sleep -Milliseconds 300
        $c1 = Join-Path $runDir 'cards-t1.png'
        $c2 = Join-Path $runDir 'cards-t2.png'
        Capture-Crop $c1 $strip.X $strip.Y $strip.W ([Math]::Min($strip.H, 900)) | Out-Null
        Start-Sleep -Milliseconds 1500
        Capture-Crop $c2 $strip.X $strip.Y $strip.W ([Math]::Min($strip.H, 900)) | Out-Null
        $frozen = Compare-Images $c1 $c2
        Check 'cards are documented snapshots (identical while untouched)' ($frozen -and $frozen.ChangedPct -le 1) "changed=$($frozen.ChangedPct)%"

        # Hover refresh: the card under the pointer is re-snapshotted, so the
        # card area must visibly change (demo text counts up every second).
        if ($demoWindows.Count -ge 3 -and $parked.Count -ge 1) {
            $firstCardH = $parked | Sort-Object Y | Select-Object -First 1
            $cx = $strip.X + [int]($strip.W / 2)
            $cy = $strip.Y + 60
            [void][LeadDpi]::SetCursorPos($cx, $cy)
            Start-Sleep -Milliseconds 400
            $h1 = Join-Path $runDir 'cards-hover1.png'
            Capture-Crop $h1 $strip.X $strip.Y $strip.W ([Math]::Min($strip.H, 900)) | Out-Null
            Start-Sleep -Milliseconds 2200   # at least two hover refreshes
            $h2 = Join-Path $runDir 'cards-hover2.png'
            Capture-Crop $h2 $strip.X $strip.Y $strip.W ([Math]::Min($strip.H, 900)) | Out-Null
            $hoverDiff = Compare-Images $h1 $h2
            Check 'hovered card is refreshed while the pointer rests on it' ($hoverDiff -and $hoverDiff.ChangedPct -gt 0.2) "changed=$($hoverDiff.ChangedPct)%"
            [void][LeadDpi]::SetCursorPos(1800, 900)   # pointer back to the middle of the screen
            Start-Sleep -Milliseconds 300
        }
    }

    # ------------------------------------------------------------ hotkey toggle
    [LeadDpi]::PressCtrlAltS()
    Start-Sleep -Milliseconds 1200
    $demoNow = @(Get-AppWindowsForPid $proc.Id | Where-Object { $_.Title -like 'Stage Demo *' })
    $stripNow = @(Get-Windows | Where-Object { $_.Title -eq 'AHK_StageManager_Strip' -and $_.Visible })
    Check 'Ctrl+Alt+S disables: every demo window is back on screen' (@($demoNow | Where-Object { Is-OnScreen $_ }).Count -eq 3) "onScreen=$(@($demoNow | Where-Object { Is-OnScreen $_ }).Count)"
    Check 'Ctrl+Alt+S disables: the strip is gone' ($stripNow.Count -eq 0) "found=$($stripNow.Count)"
    Check 'Ctrl+Alt+S disables: no parking marks left' (@($demoNow | Where-Object { $_.Parked }).Count -eq 0)

    [LeadDpi]::PressCtrlAltS()
    Start-Sleep -Milliseconds 1200
    $demoNow2 = @(Get-AppWindowsForPid $proc.Id | Where-Object { $_.Title -like 'Stage Demo *' })
    $stripNow2 = @(Get-Windows | Where-Object { $_.Title -eq 'AHK_StageManager_Strip' -and $_.Visible })
    Check 'Ctrl+Alt+S enables again: strip returns' ($stripNow2.Count -eq 1) "found=$($stripNow2.Count)"
    Check 'Ctrl+Alt+S enables again: two windows parked' (@($demoNow2 | Where-Object { -not (Is-OnScreen $_) }).Count -eq 2)

    # ---------------------------------------------------- graceful auto cleanup
    Write-Host '=== waiting for the demo to end by itself ==='
    $exited = $proc.WaitForExit(($DemoSeconds + 15) * 1000)
    Check 'demo process exited on its own' $exited
    if ($exited) { Check 'demo exit code is 0' ($proc.ExitCode -eq 0) "exit=$($proc.ExitCode)" }
    Start-Sleep -Milliseconds 800
    $left = @(Get-Windows | Where-Object { $_.Title -like 'Stage Demo *' })
    Check 'no demo window is left behind' ($left.Count -eq 0) "left=$($left.Count)"
    $stranded = @(Get-Windows | Where-Object { $_.Visible -and $_.X -ge $virtualRight -and $_.W -gt 10 -and $_.H -gt 10 })
    Check 'no window is stranded off screen' ($stranded.Count -eq 0) $(if ($stranded.Count) { ($stranded | ForEach-Object { "$($_.Title)@$($_.X)" }) -join '; ' } else { '' })

    # ------------------------------------------------------------- error.log
    $newLines = @()
    if (Test-Path $logFile) {
        $all = Get-Content $logFile
        if ($all.Count -gt $errorLogBefore) { $newLines = @($all[$errorLogBefore..($all.Count - 1)]) }
    }
    $bad = @($newLines | Where-Object { $_ -match 'StageManager: (Uncaught|parking failed|window would not stay parked|could not)' })
    Check 'error.log has no StageManager errors' ($bad.Count -eq 0) $(if ($bad.Count) { $bad -join ' | ' } else { "new lines=$($newLines.Count) (informational only)" })
    $newLines | Set-Content (Join-Path $runDir 'errorlog-new.txt')

    # ------------------------------------------------------------- note + stdout
    $errText = @()
    if (Test-Path $stderr) { $errText = @(Get-Content $stderr | Where-Object { $_ -ne '' }) }
    Check 'no AHK syntax/runtime error output' ($errText.Count -eq 0) $(if ($errText.Count) { $errText[0] } else { '' })
} catch {
    Check 'acceptance script completed without throwing' $false $_.Exception.Message
} finally {
    if ($proc -and -not $proc.HasExited) {
        Write-Host '=== killing the demo process and cleaning up ==='
        try { Stop-Process -Id $proc.Id -Force } catch { }
        Start-Sleep -Milliseconds 800
        # The demo windows die with the process; any real window it parked stays
        # parked, so run the engine's recovery path once through the entry point.
        $recoverLog = Join-Path $runDir 'recover.out.txt'
        try {
            $rp = Start-Process -FilePath $ahk -ArgumentList @('/ErrorStdOut', "`"$entry`"") -PassThru `
                -RedirectStandardOutput $recoverLog -RedirectStandardError (Join-Path $runDir 'recover.err.txt')
            Start-Sleep -Seconds 3
            if (-not $rp.HasExited) { Stop-Process -Id $rp.Id -Force }
        } catch { }
    }
    $report = Join-Path $runDir 'report.txt'
    $script:results | ForEach-Object { "{0} {1} {2}" -f $(if ($_.OK) { 'PASS' } else { 'FAIL' }), $_.Name, $_.Detail } |
        Set-Content $report
    $failed = @($script:results | Where-Object { -not $_.OK })
    Write-Host ''
    Write-Host ("=== {0} passed, {1} failed; report: {2} ===" -f ($script:results.Count - $failed.Count), $failed.Count, $report)
    if ($failed.Count) { exit 1 } else { exit 0 }
}


