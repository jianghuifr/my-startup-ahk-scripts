#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
#Warn All, Off
; VisualDemo for StageManager: four big animated demo windows, managed by the
; engine through testTargets only.  Content changes once per second (counter +
; background swap) so screenshots can tell a snapshot from live content.
; Usage: VisualDemo.ahk [--seconds N]  (default 60, minimum 5)
#Include ..\..\startup\lib\stage\stage.ahk
global D := {}
D.secs := 60
if (A_Args.Length >= 1) {
    if (A_Args[1] = "--seconds" && A_Args.Length >= 2)
        D.secs := IntFromString(A_Args[2])
    else
        D.secs := IntFromString(A_Args[1])
}
if (D.secs < 5)
    D.secs := 5
D.logPath := A_ScriptDir . "\visual-demo.log"
D.guis := []
D.hwnds := []
D.texts := []
D.counter := 0
D.colors := [0x8A2020, 0x208A20, 0x20208A, 0x8A8A20]

OnError(DemoOnError)
try FileDelete(D.logPath)
Dl("=== VisualDemo start secs=" . D.secs . " AHK=" . A_AhkVersion . " ===")

Loop 4 {
    idx := A_Index
    g := Gui("+AlwaysOnTop -DPIScale", "AHK_StageDemo_" . idx)
    g.OnEvent("Close", DemoClose)
    g.BackColor := D.colors[idx]
    g.SetFont("s40 bold cWhite", "Segoe UI")
    txt := g.AddText("x0 y100 w480 h100 +0x1", "0000")
    g.Show("x" . (200 + (idx - 1) * 500) . " y" . (180 + (idx - 1) * 40) . " w480 h320 NA")
    D.guis.Push(g)
    D.hwnds.Push(g.Hwnd)
    D.texts.Push(txt)
}
Sleep(300)
Dl(Format("windows: {1},{2},{3},{4}", D.hwnds[1], D.hwnds[2], D.hwnds[3], D.hwnds[4]))
Stage_Start({testTargets: D.hwnds, pollMs: 200, hoverRedrawMs: 400, redrawOnPark: true})
Stage_Enable()
Dl("engine enabled; parked cards visible in tools\\stage-verify\\visual-demo.log")
SetTimer(Tick, 1000)
SetTimer(DemoQuit, -D.secs * 1000)
return

Tick() {
    global D
    D.counter += 1
    for i, txt in D.texts
        txt.Value := Format("{1:04}", D.counter + i)
    ; swap the on-stage window's colour too, so pixel diffs are unmistakable
    try {
        for i, g in D.guis
            g.BackColor := D.colors[Mod(D.counter + i - 1, D.colors.Length) + 1]
    }
}

DemoClose(g) {
    DemoQuit()
}

DemoQuit() {
    global D
    Dl("=== VisualDemo exit (counter=" . D.counter . ") ===")
    try SetTimer(Tick, 0)
    try Stage_Shutdown()
    for g in D.guis {
        try g.Destroy()
    }
    D.guis := []
    ExitApp(0)
}

DemoOnError(err, mode) {
    global D
    try Dl("ONERROR mode=" . mode . " line=" . err.Line . " msg=" . err.Message)
    try Stage_Shutdown()
    for g in D.guis {
        try g.Destroy()
    }
    try ExitApp(1)
}

Dl(text) {
    global D
    try FileAppend(text . "`n", D.logPath, "UTF-8")
    try FileAppend(text . "`n", "*")
}

IntFromString(str) {
    v := 0
    for ch in StrSplit(Trim(str), "") {
        code := Ord(ch)
        if (code < 48 || code > 57)
            return v
        v := v * 10 + (code - 48)
    }
    return v
}

