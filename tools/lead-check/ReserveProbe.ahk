#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
; Lead probe: a NORMAL (non-managed) window, maximized while the stage manager
; holds its AppBar reservation.  Reports the work area and the window rects so
; the Lead can assert the maximized window stops at the strip's right edge.
;   ReserveProbe.ahk <outFile>
outFile := A_Args[1]
lines := []
Log(line) {
    global lines, outFile
    lines.Push(line)
    try FileAppend(line "`n", outFile, "UTF-8")
}
Dwm_UsePhysicalPixelCoords := 0
Dwm_Ext(hwnd) {
    r := Buffer(16, 0)
    hr := DllCall("dwmapi\DwmGetWindowAttribute", "Ptr", hwnd, "UInt", 9, "Ptr", r, "UInt", 16, "Int")
    if (hr != 0)
        return ""
    return NumGet(r, 0, "Int") "," NumGet(r, 4, "Int") " " (NumGet(r, 8, "Int") - NumGet(r, 0, "Int")) "x" (NumGet(r, 12, "Int") - NumGet(r, 4, "Int"))
}
w := Gui("+Resize", "LeadReserveProbe")
w.BackColor := 0x305020
w.Show("w600 h400 x700 y400")
Sleep(250)
WinMaximize("ahk_id " w.Hwnd)
Sleep(500)
WinGetPos(&x, &y, &ww, &hh, "ahk_id " w.Hwnd)
MonitorGetWorkArea(MonitorGetPrimary(), &l, &t, &r, &b)
Log("workarea=" l "," t " - " r "," b)
Log("windowRect=" x "," y " " ww "x" hh)
Log("dwmFrame=" Dwm_Ext(w.Hwnd))
WinRestore("ahk_id " w.Hwnd)
Sleep(150)
try w.Destroy()
ExitApp(0)
