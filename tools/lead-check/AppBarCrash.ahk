#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
outFile := A_Args[1]
lines := []
Log(line) {
    global lines, outFile
    lines.Push(line)
    try FileAppend(FormatTime(, "HH:mm:ss") " " line "`n", outFile, "UTF-8")
}
owner := Gui("+AlwaysOnTop -Caption +ToolWindow -DPIScale +E0x08000000", "AppBarCrashOwner")
owner.Show("x0 y0 w1 h1 NA")
; leave it fully transparent so the 1x1 owner is invisible
WinSetTransparent(0, owner.Hwnd)
Sleep(200)
Log("owner hwnd=" owner.Hwnd " visible=" DllCall("IsWindowVisible", "Ptr", owner.Hwnd))

ABM_NEW := 0, ABM_REMOVE := 1, ABM_QUERYPOS := 2, ABM_SETPOS := 3, ABE_LEFT := 0
d := Buffer(48, 0)
NumPut("UInt", 48, d, 0)
NumPut("Ptr", owner.Hwnd, d, 8)
NumPut("UInt", 0, d, 16)
NumPut("UInt", ABE_LEFT, d, 20)
newRet := DllCall("shell32\SHAppBarMessage", "UInt", ABM_NEW, "Ptr", d, "UPtr")
Log("ABM_NEW ret=" newRet)
MonitorGetWorkArea(MonitorGetPrimary(), &l, &t, &r, &b)
NumPut("Int", l, d, 24)
NumPut("Int", t, d, 28)
NumPut("Int", l + 350, d, 32)
NumPut("Int", b, d, 36)
qRet := DllCall("shell32\SHAppBarMessage", "UInt", ABM_QUERYPOS, "Ptr", d, "UPtr")
Log("ABM_QUERYPOS ret=" qRet " rc=" NumGet(d,24,"Int") "," NumGet(d,28,"Int") "-" NumGet(d,32,"Int") "," NumGet(d,36,"Int"))
sRet := DllCall("shell32\SHAppBarMessage", "UInt", ABM_SETPOS, "Ptr", d, "UPtr")
Log("ABM_SETPOS ret=" sRet " rc=" NumGet(d,24,"Int") "," NumGet(d,28,"Int") "-" NumGet(d,32,"Int") "," NumGet(d,36,"Int"))
Sleep(900)
MonitorGetWorkArea(MonitorGetPrimary(), &al, &at, &ar, &ab)
Log("workarea now=" al "," at " - " ar "," ab)
Sleep(60000)
