#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
; AppHelper for EngineTest: owns two windows and stays alive while the engine
; under test parks them.  Args: 1=hwnd output file
;   2="" (default) => +AlwaysOnTop windows
;   "plain"        => ordinary windows (no AlwaysOnTop, no Resize)
;   "resize"       => ordinary resizable windows (maximise obeys the work area)
outFile := A_Args.Length >= 1 ? A_Args[1] : ""
mode := A_Args.Length >= 2 ? A_Args[2] : ""
opts := "-DPIScale"
if (mode = "resize")
    opts := "+Resize " . opts
else if (mode = "plain")
    opts := opts
else
    opts := "+AlwaysOnTop " . opts
g1 := Gui(opts, "AHK_StageCrashApp_1")
g1.OnEvent("Close", HelperClose)
g1.BackColor := 0x8A5020
g1.SetFont("s24 bold cWhite", "Segoe UI")
g1.AddText("x20 y110 w380 h80 +0x1", "CRASH APP 1")
g1.Show("x420 y200 w420 h320 NA")
g2 := Gui(opts, "AHK_StageCrashApp_2")
g2.OnEvent("Close", HelperClose)
g2.BackColor := 0x208A50
g2.SetFont("s24 bold cWhite", "Segoe UI")
g2.AddText("x20 y110 w380 h80 +0x1", "CRASH APP 2")
g2.Show("x900 y220 w420 h320 NA")
if (outFile != "") {
    try {
        fh := FileOpen(outFile, "w", "UTF-8")
        fh.Write(g1.Hwnd . "," . g2.Hwnd)
        fh.Close()
    }
}
SetTimer(Quit, -60000)
return

HelperClose(g) {
    ExitApp(0)
}

Quit() {
    ExitApp(0)
}
