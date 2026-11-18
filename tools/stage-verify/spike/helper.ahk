#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
; Helper process for the P0 foreground test: owns a small window in *another* process, so that
; SetWinEventHook(WINEVENT_SKIPOWNPROCESS) treats its activation as an "external" event.
; Args: 1=hwnd output file  2=mode (normalXXX|activateXXX)  3=activate result file
;       4=go file (activate modes wait until this file exists, then call SetForegroundWindow)
G_HWND := 0
G_RESULTFILE := ""
G_GOFILE := ""
outFile := A_Args.Length >= 1 ? A_Args[1] : ""
mode := A_Args.Length >= 2 ? A_Args[2] : "normal"
G_RESULTFILE := A_Args.Length >= 3 ? A_Args[3] : ""
G_GOFILE := A_Args.Length >= 4 ? A_Args[4] : ""
g := Gui("+AlwaysOnTop -DPIScale", "AHK_Spike_Helper_" . mode)
g.OnEvent("Close", HelperClose)
g.BackColor := 0x3366CC
g.SetFont("s20 bold cWhite", "Segoe UI")
g.AddText("x10 y60 w280 h60 +0x1", "HELPER " . mode)
g.Show("x2200 y700 w300 h180 NA")
G_HWND := g.Hwnd
if (outFile != "") {
    try {
        fh := FileOpen(outFile, "w", "UTF-8")
        fh.Write(G_HWND . "`n")
        fh.Close()
    }
}
if (InStr(mode, "activate"))
    SetTimer(CheckGo, 100)
SetTimer(DoExit, -60000)
return

HelperClose(g) {
    ExitApp(0)
}

CheckGo() {
    global G_HWND, G_RESULTFILE, G_GOFILE
    if (G_GOFILE = "")
        return
    if (!FileExist(G_GOFILE))
        return
    SetTimer(CheckGo, 0)
    ok := DllCall("user32\SetForegroundWindow", "Ptr", G_HWND, "Int")
    if (G_RESULTFILE != "") {
        try {
            fh := FileOpen(G_RESULTFILE, "w", "UTF-8")
            fh.Write("setfg=" . ok . " fg=" . DllCall("user32\GetForegroundWindow", "Ptr") . "`n")
            fh.Close()
        }
    }
}

DoExit() {
    ExitApp(0)
}
