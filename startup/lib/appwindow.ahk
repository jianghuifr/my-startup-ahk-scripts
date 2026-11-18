; =============================================================================
; appwindow.ahk -- which windows are real application windows
; -----------------------------------------------------------------------------
; The stage manager parks every application window that is not on stage, so a
; wrong answer here is immediately visible.  APP_IsManageable(hwnd) accepts only
; ordinary top-level application windows; APP_ExclusionReason(hwnd) returns the
; reason a window was rejected ("" when it is manageable), which is handy in the
; log while tuning the rules.
;
; Rejected: our own windows, hidden windows, untitled windows, the shell's own
; windows (taskbar, desktop/WorkerW, overflow), menus (#32768), dialogs
; (#32770), windows without a title bar, child/owned/tool windows, DWM-cloaked
; windows (another virtual desktop or a suspended UWP app), minimized windows
; (they are not on screen - leave them alone), windows of an elevated process
; this script cannot move, Rainmeter skins, windows on a monitor other than the
; primary one, and borderless fullscreen windows covering a whole monitor.
;
; Shared helpers: APP_IsProcessElevated(pid), APP_IsCloaked(hwnd),
; APP_RectOnScreen(x, y, w, h), APP_MonitorIndexAt(x, y).
; =============================================================================

#Include %A_LineFile%\..\stage\dwm.ahk

APP_IsManageable(hwnd) {
    return APP_ExclusionReason(hwnd) = ""
}

APP_ExclusionReason(hwnd) {
    if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
        return "no window"
    ; The strip and every other window this script created are never managed.
    if (APP_WindowPid(hwnd) = DllCall("GetCurrentProcessId", "UInt"))
        return "own window"
    if (!DllCall("IsWindowVisible", "Ptr", hwnd))
        return "hidden"

    cls := ""
    title := ""
    try {
        cls := WinGetClass("ahk_id " hwnd)
        title := WinGetTitle("ahk_id " hwnd)
    } catch {
        return "closed"
    }

    ; Shell furniture: the taskbar, the desktop and its worker windows.
    if (cls = "Shell_TrayWnd" || cls = "Shell_SecondaryTrayWnd"
     || cls = "Progman" || cls = "WorkerW"
     || cls = "NotifyIconOverflowWindow" || cls = "TopLevelWindowForOverflowXamlIsland")
        return "shell window"
    ; Menus and dialogs are top-level windows of the owning app, but moving them
    ; wrecks the menu / the dialog's own placement logic.
    if (cls = "#32768")
        return "menu"
    if (cls = "#32770")
        return "dialog"
    if (title = "")
        return "no title"
    ; A real application window has a title bar (WS_BORDER *and* WS_DLGFRAME);
    ; borderless popups do not, and borderless fullscreen windows are caught by
    ; the fullscreen test further down.
    if ((WinGetStyle("ahk_id " hwnd) & 0x00C00000) != 0x00C00000)
        return "no title bar"
    ; Only top-level windows, and only unowned ones: an owned window belongs to
    ; a dialog or palette whose owner has to move it.
    if (DllCall("GetAncestor", "Ptr", hwnd, "UInt", 2, "Ptr") != hwnd)   ; GA_ROOT
        return "not top-level"
    if (DllCall("GetWindow", "Ptr", hwnd, "UInt", 4, "Ptr"))            ; GW_OWNER
        return "owned window"
    if (WinGetExStyle("ahk_id " hwnd) & 0x00000080)                     ; WS_EX_TOOLWINDOW
        return "tool window"
    if (APP_IsCloaked(hwnd))
        return "cloaked"
    ; A minimized window is not on screen; leave it where it is.  If the user
    ; restores it, the foreground hook picks it up.
    if (WinGetMinMax("ahk_id " hwnd) = -1)
        return "minimized"
    ; Moving an elevated process's window fails silently (UIPI), so do not try.
    if (!APP_SelfIsElevated() && APP_IsProcessElevated(APP_WindowPid(hwnd)))
        return "elevated process"
    ; Rainmeter skins look like ordinary windows but belong to the desktop.
    if (APP_WindowProcessName(hwnd) = "Rainmeter.exe")
        return "rainmeter"

    WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
    if (w <= 0 || h <= 0)
        return "no size"
    ; The strip is anchored to the primary screen's left edge, so windows living
    ; on another monitor are left alone.
    if (APP_MonitorIndexAt(x + w // 2, y + h // 2) != MonitorGetPrimary())
        return "other monitor"
    if (APP_IsBorderlessFullscreen(hwnd, x, y, w, h))
        return "fullscreen"
    return ""
}

; A window that covers its monitor's full bounds (not just the work area) and is
; not maximized is borderless/exclusive fullscreen: moving it would break it.
; Maximized windows are reported by DWM as covering the monitor too, but they are
; ordinary windows the stage manager may park and maximize again.
APP_IsBorderlessFullscreen(hwnd, x, y, w, h) {
    try {
        if (WinGetMinMax("ahk_id " hwnd) = 1)
            return false
    } catch {
        return false
    }
    mon := APP_MonitorIndexAt(x + w // 2, y + h // 2)
    if (!mon)
        return false
    MonitorGet(mon, &mL, &mT, &mR, &mB)
    return (x <= mL + 2 && y <= mT + 2 && x + w >= mR - 2 && y + h >= mB - 2)
}

; Same test as WP_IsProcessElevated in winplace.ahk; kept local so this file is
; usable on its own.
APP_IsProcessElevated(pid) {
    if (!pid)
        return false
    hProc := DllCall("OpenProcess", "UInt", 0x1000, "Int", false, "UInt", pid, "Ptr")
    if (!hProc)
        return false
    token := 0
    if (!DllCall("advapi32\OpenProcessToken", "Ptr", hProc, "UInt", 0x0008, "Ptr*", &token)) {
        DllCall("CloseHandle", "Ptr", hProc)
        return false
    }
    size := 0
    DllCall("advapi32\GetTokenInformation", "Ptr", token, "Int", 20, "Ptr", 0, "UInt", 0, "UInt*", &size)
    elevated := false
    if (size) {
        buf := Buffer(size, 0)
        if (DllCall("advapi32\GetTokenInformation", "Ptr", token, "Int", 20, "Ptr", buf, "UInt", size, "UInt*", &size))
            elevated := NumGet(buf, 0, "Int") ? true : false
    }
    DllCall("CloseHandle", "Ptr", token)
    DllCall("CloseHandle", "Ptr", hProc)
    return elevated
}

; Whether THIS script runs elevated; cached, it cannot change.
APP_SelfIsElevated() {
    static elevated := -1
    if (elevated = -1)
        elevated := APP_IsProcessElevated(DllCall("GetCurrentProcessId", "UInt")) ? 1 : 0
    return elevated ? true : false
}

APP_IsCloaked(hwnd) {
    return Dwm_IsCloaked(hwnd)
}

APP_WindowPid(hwnd) {
    try
        return WinGetPID("ahk_id " hwnd)
    return 0
}

APP_WindowProcessName(hwnd) {
    try
        return WinGetProcessName("ahk_id " hwnd)
    return ""
}

; True when the rectangle intersects at least one monitor.
APP_RectOnScreen(x, y, w, h) {
    loop MonitorGetCount() {
        MonitorGet(A_Index, &l, &t, &r, &b)
        if (x < r && y < b && x + w > l && y + h > t)
            return true
    }
    return false
}

; Index of the monitor containing the point, 0 when it is outside all of them.
APP_MonitorIndexAt(x, y) {
    loop MonitorGetCount() {
        MonitorGet(A_Index, &l, &t, &r, &b)
        if (x >= l && x < r && y >= t && y < b)
            return A_Index
    }
    return 0
}
