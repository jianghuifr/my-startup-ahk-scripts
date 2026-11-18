#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
; Lead feasibility spike: reservation-only AppBar => work area inset => maximized
; windows stop at the strip's right edge, and everything is restored on remove.
;
;   AppBarSpike.ahk <outFile>

outFile := A_Args.Length ? A_Args[1] : (A_ScriptDir "\appbar-spike.out")
lines := []
Log(line) {
    global lines, outFile
    lines.Push(line)
    try FileAppend(FormatTime(, "HH:mm:ss") " " line "`n", outFile, "UTF-8")
}

APPBAR_WIDTH := 350
ABM_NEW := 0
ABM_REMOVE := 1
ABM_QUERYPOS := 2
ABM_SETPOS := 3
ABE_LEFT := 0

GetWorkAreaSpI() {
    r := Buffer(16, 0)
    DllCall("SystemParametersInfoW", "UInt", 0x0030, "UInt", 0, "Ptr", r, "UInt", 0)
    return {l: NumGet(r, 0, "Int"), t: NumGet(r, 4, "Int")
          , r: NumGet(r, 8, "Int"), b: NumGet(r, 12, "Int")}
}
GetMonitorWork() {
    MonitorGetWorkArea(MonitorGetPrimary(), &l, &t, &r, &b)
    return {l: l, t: t, r: r, b: b}
}
WAStr(wa) {
    return wa.l "," wa.t " - " wa.r "," wa.b
}
AppBar_MakeData(hwnd) {
    d := Buffer(48, 0)
    NumPut("UInt", 48, d, 0)
    NumPut("Ptr", hwnd, d, 8)
    NumPut("UInt", 0, d, 16)
    NumPut("UInt", ABE_LEFT, d, 20)
    return d
}
AppBarSend(msg, d) {
    return DllCall("shell32\SHAppBarMessage", "UInt", msg, "Ptr", d, "UPtr")
}
AppBarSetPos(d, l, t, r, b) {
    NumPut("Int", l, d, 24)
    NumPut("Int", t, d, 28)
    NumPut("Int", r, d, 32)
    NumPut("Int", b, d, 36)
    AppBarSend(ABM_QUERYPOS, d)
    AppBarSend(ABM_SETPOS, d)
    return {l: NumGet(d, 24, "Int"), t: NumGet(d, 28, "Int")
          , r: NumGet(d, 32, "Int"), b: NumGet(d, 36, "Int")}
}
AppBarRemove(d) {
    return AppBarSend(ABM_REMOVE, d)
}
RectStr(hwnd) {
    WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
    return "pos=" x "," y " " w "x" h
}
ReserveOrRemove(win) {
    global appbarData, APPBAR_WIDTH, ABM_NEW, ABM_REMOVE
    if (appbarData) {
        AppBarRemove(appbarData)
        appbarData := 0
        return "removed"
    }
    wa := GetMonitorWork()
    appbarData := AppBar_MakeData(win.Hwnd)
    AppBarSend(ABM_NEW, appbarData)
    reserved := AppBarSetPos(appbarData, wa.l, wa.t, wa.l + APPBAR_WIDTH, wa.b)
    return "reserved=" WAStr(reserved)
}

ReservationWin := 0
TestWin := 0
appbarData := 0
try {
    ReservationWin := Gui("+AlwaysOnTop -Caption +ToolWindow -DPIScale +E0x08000000", "AppBarSpikeReserve")
    ReservationWin.Show("x0 y0 w1 h1 NA")
    ; Ordinary window: the work-area inset is what a real maximized app uses.
    TestWin := Gui("+Resize", "AppBarSpikeTest")
    TestWin.BackColor := 0x203040
    TestWin.Show("w600 h400 x500 y350")
    Sleep(300)

    wa0 := GetMonitorWork()
    Log("workarea baseline:        " WAStr(wa0))
    WinMaximize("ahk_id " TestWin.Hwnd)
    Sleep(400)
    Log("A maximized (no appbar):  " RectStr(TestWin.Hwnd))
    WinRestore("ahk_id " TestWin.Hwnd)
    Sleep(200)

    Log("B " ReserveOrRemove(ReservationWin))
    Sleep(900)
    wa1 := GetMonitorWork()
    Log("B workarea:               " WAStr(wa1))
    WinMaximize("ahk_id " TestWin.Hwnd)
    Sleep(500)
    Log("B maximized after reserve:" RectStr(TestWin.Hwnd))
    WinRestore("ahk_id " TestWin.Hwnd)
    Sleep(200)

    ; C: a window that is ALREADY maximized when the appbar appears - does the
    ; shell (or the app) re-fit it into the smaller work area automatically?
    Log("C " ReserveOrRemove(ReservationWin))
    Sleep(700)
    WinMaximize("ahk_id " TestWin.Hwnd)
    Sleep(400)
    Log("C maximized before reserve:" RectStr(TestWin.Hwnd))
    Log("C " ReserveOrRemove(ReservationWin))
    Sleep(900)
    Log("C workarea after reserve:  " WAStr(GetMonitorWork()))
    Log("C already-maximized now:   " RectStr(TestWin.Hwnd))
    Log("C " ReserveOrRemove(ReservationWin))
    Sleep(900)
    Log("C removed, workarea:       " WAStr(GetMonitorWork()))
    Log("C already-maximized after: " RectStr(TestWin.Hwnd))
    WinRestore("ahk_id " TestWin.Hwnd)
    Sleep(200)

    wa2 := GetMonitorWork()
    restored := (Abs(wa2.l - wa0.l) <= 2 && Abs(wa2.t - wa0.t) <= 2
              && Abs(wa2.r - wa0.r) <= 2 && Abs(wa2.b - wa0.b) <= 2)
    Log("VERDICT workarea restored=" (restored ? "YES" : "NO"))
} catch as e {
    Log("EXCEPTION: " e.Message " (" e.File ":" e.Line ")")
} finally {
    if (appbarData) {
        try AppBarRemove(appbarData)
        appbarData := 0
    }
    Sleep(700)
    Log("workarea at exit: " WAStr(GetMonitorWork()))
    if (TestWin) {
        try TestWin.Destroy()
    }
    if (ReservationWin) {
        try ReservationWin.Destroy()
    }
}

text := ""
for line in lines
    text .= line "`n"
try FileDelete(outFile)
FileAppend("=== full log ===`n", outFile, "UTF-8")
FileAppend(text, outFile, "UTF-8")
ExitApp(0)
