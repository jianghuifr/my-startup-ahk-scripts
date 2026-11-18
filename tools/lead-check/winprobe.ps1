# Lead-side window inventory for StageManager acceptance.
# Read-only: enumerates top-level windows, records rects and the
# "AHK_Stage_Parked" window property, so the Lead can assert that parking,
# swapping and restoring really happened instead of trusting the demo script.

Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public class WinProbe {
    public delegate bool EnumProc(IntPtr h, IntPtr p);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern IntPtr GetProp(IntPtr h, string name);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int idx);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
}
'@

$script:GW_OWNER = 4
$script:WS_EX_TOOLWINDOW = 0x00000080

function Get-VirtualScreen {
    # SM_XVIRTUALSCREEN 76, SM_YVIRTUALSCREEN 77, SM_CXVIRTUALSCREEN 78, SM_CYVIRTUALSCREEN 79
    $x = [WinProbe]::GetSystemMetrics(76)
    $y = [WinProbe]::GetSystemMetrics(77)
    $w = [WinProbe]::GetSystemMetrics(78)
    $h = [WinProbe]::GetSystemMetrics(79)
    [pscustomobject]@{ X = $x; Y = $y; W = $w; H = $h; Right = $x + $w; Bottom = $y + $h }
}

function Get-TopWindows {
    param([switch]$VisibleOnly)
    $list = New-Object System.Collections.ArrayList
    $vs = Get-VirtualScreen
    [WinProbe]::EnumWindows({ param($h, $p)
        $sb = New-Object System.Text.StringBuilder 512
        [void][WinProbe]::GetClassName($h, $sb, 512)
        $cls = $sb.ToString()
        $tb = New-Object System.Text.StringBuilder 512
        [void][WinProbe]::GetWindowText($h, $tb, 512)
        $title = $tb.ToString()
        $procId = 0
        [void][WinProbe]::GetWindowThreadProcessId($h, [ref]$procId)
        $r = New-Object WinProbe+RECT
        [void][WinProbe]::GetWindowRect($h, [ref]$r)
        $vis = [WinProbe]::IsWindowVisible($h)
        if ($VisibleOnly -and -not $vis) { return $true }
        $owner = [WinProbe]::GetWindow($h, 4)            # GW_OWNER
        $exstyle = [WinProbe]::GetWindowLong($h, -20)    # GWL_EXSTYLE
        $prop = [WinProbe]::GetProp($h, "AHK_Stage_Parked")
        $proc = (Get-Process -Id $procId -ErrorAction SilentlyContinue).ProcessName
        [void]$list.Add([pscustomobject]@{
            Hwnd    = [int64]$h
            Pid     = $procId
            Proc    = $proc
            Class   = $cls
            Title   = $title
            Visible = $vis
            Owned   = ($owner -ne [IntPtr]::Zero)
            Tool    = (($exstyle -band 0x80) -ne 0)
            Parked  = ([int64]$prop -ne 0)
            X = $r.Left; Y = $r.Top
            W = ($r.Right - $r.Left); H = ($r.Bottom - $r.Top)
            # A rect entirely to the right of the virtual screen is the parking
            # zone this project uses; any other off-screen side is also reported.
            OffScreen = ($r.Left -ge $vs.Right -or $r.Right -le $vs.X -or $r.Top -ge $vs.Bottom -or $r.Bottom -le $vs.Y)
        })
        return $true
    }, [IntPtr]::Zero) | Out-Null
    return $list
}

function Close-WindowGracefully {
    param([int64]$Hwnd)
    [void][WinProbe]::PostMessage([IntPtr]$Hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)  # WM_CLOSE
}
