# Lead independent acceptance for the AppBar stage-area reservation.
#   pwsh -File tools\lead-check\LeadAppBarAccept.ps1 [-DemoSeconds 40]
# Starts the real entry script with --demo, then from the outside:
#   * asserts the work area moved right by exactly the strip width;
#   * maximizes an unmanaged probe window and checks it stops at the strip edge;
#   * toggles Ctrl+Alt+S off/on and checks the work area is released/re-taken;
#   * waits for the demo to exit and checks the work area is exactly restored
#     and nothing is left behind.

param([int]$DemoSeconds = 40)

$ErrorActionPreference = 'Stop'
$repo  = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$ahk   = 'C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe'
$entry = Join-Path $repo 'startup\StageManager\StageManager.ahk'
$probe = Join-Path $PSScriptRoot 'ReserveProbe.ahk'
$outDir = Join-Path $PSScriptRoot 'accept-runs'
$runDir = Join-Path $outDir ('appbar-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
New-Item -ItemType Directory -Force -Path $runDir | Out-Null
. (Join-Path $PSScriptRoot 'winprobe.ps1')

$script:results = @()
function Check([string]$name, [bool]$ok, [string]$detail = '') {
    $script:results += [pscustomobject]@{ Name = $name; OK = $ok; Detail = $detail }
    Write-Host ("{0}: {1} {2}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $name, $detail)
}

Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public class LeadWA {
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);
    [DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint a, uint b, out RECT r, uint c);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    public static void ToggleSM() {
        keybd_event(0x11,0,0,UIntPtr.Zero); keybd_event(0x12,0,0,UIntPtr.Zero); keybd_event(0x53,0,0,UIntPtr.Zero);
        keybd_event(0x53,0,2,UIntPtr.Zero); keybd_event(0x12,0,2,UIntPtr.Zero); keybd_event(0x11,0,2,UIntPtr.Zero);
    }
}
'@
[void][LeadWA]::SetProcessDpiAwarenessContext([IntPtr](-4))

function Get-WorkArea {
    $r = New-Object LeadWA+RECT
    [void][LeadWA]::SystemParametersInfo(0x0030, 0, [ref]$r, 0)
    [pscustomobject]@{ L = $r.L; T = $r.T; R = $r.R; B = $r.B }
}
function WAStr($wa) { return "$($wa.L),$($wa.T) - $($wa.R),$($wa.B)" }
function Get-Strip {
    return @(Get-TopWindows | Where-Object { $_.Title -eq 'AHK_StageManager_Strip' -and $_.Visible }) | Select-Object -First 1
}
function Get-ReserveWindows {
    return @(Get-TopWindows | Where-Object { $_.Title -eq 'AHK_StageManager_Reserve' })
}
function Is-SameWA($a, $b) {
    return ($a.L -eq $b.L -and $a.T -eq $b.T -and $a.R -eq $b.R -and $a.B -eq $b.B)
}

$baseline = Get-WorkArea
Write-Host "=== baseline work area: $(WAStr $baseline) ==="
$proc = $null
try {
    $stdout = Join-Path $runDir 'demo.stdout.txt'
    $stderr = Join-Path $runDir 'demo.stderr.txt'
    $proc = Start-Process -FilePath $ahk -ArgumentList @('/ErrorStdOut', "`"$entry`"", '--demo', "$DemoSeconds") `
        -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    Write-Host "demo pid=$($proc.Id)"

    $strip = $null
    $demo = @()
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline) {
        $strip = Get-Strip
        $demo = @(Get-TopWindows | Where-Object { $_.Pid -eq $proc.Id -and $_.Class -eq 'AutoHotkeyGUI' -and $_.Title -like 'Stage Demo *' })
        if ($strip -and $demo.Count -ge 3) { break }
        Start-Sleep -Milliseconds 300
    }
    Start-Sleep -Milliseconds 900   # shell needs a moment to apply the appbar
    Check 'demo windows and strip are up' ($demo.Count -ge 3 -and $null -ne $strip) "demo=$($demo.Count) strip=$($null -ne $strip)"
    if (-not $strip) { throw 'no strip, cannot continue' }

    # ---- reservation is in effect ----------------------------------------
    $waReserved = Get-WorkArea
    Check 'work area is inset by exactly the strip width' `
        ([Math]::Abs(($waReserved.L - $baseline.L) - $strip.W) -le 2) `
        "baseline=$(WAStr $baseline) reserved=$(WAStr $waReserved) stripW=$($strip.W)"
    Check 'work area top/right/bottom unchanged' `
        ($waReserved.T -eq $baseline.T -and $waReserved.R -eq $baseline.R -and $waReserved.B -eq $baseline.B) `
        "reserved=$(WAStr $waReserved)"
    Check 'the strip itself stays at the left screen edge' ($strip.X -le 2) "stripX=$($strip.X)"
    Check 'reservation owner window exists while cards are shown' ((Get-ReserveWindows).Count -eq 1)

    # ---- a maximized unmanaged window stops at the strip edge ------------
    $probeOut = Join-Path $runDir 'probe.txt'
    $pp = Start-Process -FilePath $ahk -ArgumentList @('/ErrorStdOut', "`"$probe`"", "`"$probeOut`"") -PassThru `
        -RedirectStandardError (Join-Path $runDir 'probe.err.txt')
    $probeDone = $pp.WaitForExit(10000)
    Check 'maximized probe window ran' $probeDone
    $probeText = @(Get-Content $probeOut -ErrorAction SilentlyContinue)
    $probeWa = ((@($probeText | Where-Object { $_ -like 'workarea=*' }) | Select-Object -First 1) -replace '^workarea=', '')
    $probeFrame = ((@($probeText | Where-Object { $_ -like 'dwmFrame=*' }) | Select-Object -First 1) -replace '^dwmFrame=', '')
    $probeRect = ((@($probeText | Where-Object { $_ -like 'windowRect=*' }) | Select-Object -First 1) -replace '^windowRect=', '')
    $frameLeft = if ($probeFrame) { [int](($probeFrame -split ',')[0]) } else { -9999 }
    Check 'probe sees the same inset work area' ($probeWa -eq "$($waReserved.L),$($waReserved.T) - $($waReserved.R),$($waReserved.B)") "probe=$probeWa"
    Check 'maximized window starts at the strip edge (DWM frame)' ($frameLeft -ge ($waReserved.L - 2)) `
        "dwmFrame=$probeFrame windowRect=$probeRect expectedLeftAtLeast=$($waReserved.L)"

    # ---- toggle off: work area must be released --------------------------
    [LeadWA]::ToggleSM()
    Start-Sleep -Milliseconds 1400
    $waOff = Get-WorkArea
    Check 'Ctrl+Alt+S releases the reservation' (Is-SameWA $waOff $baseline) "workarea=$(WAStr $waOff)"
    Check 'strip and owner are gone while disabled' ($null -eq (Get-Strip) -and (Get-ReserveWindows).Count -eq 0)
    $demoOff = @(Get-TopWindows | Where-Object { $_.Pid -eq $proc.Id -and $_.Class -eq 'AutoHotkeyGUI' -and $_.Title -like 'Stage Demo *' })
    Check 'all demo windows are back on screen while disabled' (@($demoOff | Where-Object { -not $_.OffScreen }).Count -eq 3) `
        "onScreen=$(@($demoOff | Where-Object { -not $_.OffScreen }).Count)/$($demoOff.Count)"

    # ---- toggle on again: reservation is re-taken ------------------------
    [LeadWA]::ToggleSM()
    Start-Sleep -Milliseconds 1600
    $strip2 = Get-Strip
    $waOn = Get-WorkArea
    Check 'Ctrl+Alt+S re-takes the reservation' ($null -ne $strip2 -and [Math]::Abs(($waOn.L - $baseline.L) - $strip2.W) -le 2) `
        "workarea=$(WAStr $waOn) stripW=$(if ($strip2) { $strip2.W } else { 0 })"

    # ---- demo ends by itself: exact restore ------------------------------
    $exited = $proc.WaitForExit(($DemoSeconds + 20) * 1000)
    Check 'demo exited on its own' $exited
    if ($exited) { Check 'demo exit code is 0' ($proc.ExitCode -eq 0) "exit=$($proc.ExitCode)" }
    Start-Sleep -Milliseconds 1000
    $waAfter = Get-WorkArea
    Check 'work area is exactly restored after exit' (Is-SameWA $waAfter $baseline) "workarea=$(WAStr $waAfter)"
    Check 'no strip / owner window left' ($null -eq (Get-Strip) -and (Get-ReserveWindows).Count -eq 0)
    $vs = Get-VirtualScreen
    $stranded = @(Get-TopWindows -VisibleOnly | Where-Object { $_.W -gt 10 -and $_.H -gt 10 -and $_.X -ge $vs.Right })
    Check 'no window is stranded off screen' ($stranded.Count -eq 0)
    Check 'no parking marks left' (@(Get-TopWindows | Where-Object { $_.Parked }).Count -eq 0)
    $errLines = @(Get-Content $stderr -ErrorAction SilentlyContinue | Where-Object { $_ -ne '' })
    Check 'no AHK error output' ($errLines.Count -eq 0) $(if ($errLines.Count) { $errLines[0] } else { '' })
} catch {
    Check 'acceptance script completed without throwing' $false $_.Exception.Message
} finally {
    if ($proc -and -not $proc.HasExited) { try { Stop-Process -Id $proc.Id -Force } catch { } }
    Start-Sleep -Milliseconds 1200
    $waEnd = Get-WorkArea
    Check 'work area left at baseline after cleanup' (Is-SameWA $waEnd $baseline) "workarea=$(WAStr $waEnd)"
    $report = Join-Path $runDir 'report.txt'
    $script:results | ForEach-Object { "{0} {1} {2}" -f $(if ($_.OK) { 'PASS' } else { 'FAIL' }), $_.Name, $_.Detail } | Set-Content $report
    $failed = @($script:results | Where-Object { -not $_.OK })
    Write-Host ''
    Write-Host ("=== {0} passed, {1} failed; report: {2} ===" -f ($script:results.Count - $failed.Count), $failed.Count, $report)
    if ($failed.Count) { exit 1 } else { exit 0 }
}


