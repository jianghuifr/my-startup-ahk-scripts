#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
#Warn All, Off
; P0 EXP5b: EVENT_SYSTEM_FOREGROUND with WINEVENT_OUTOFCONTEXT|WINEVENT_SKIPOWNPROCESS (flags=2).
; Helpers are launched BEFORE the hook is installed, so no polling happens with the hook active.
out := A_ScriptDir . "\hookprobe3.log"
fh := FileOpen(out, "w", "UTF-8")
G_EV := []
ACT := 0
Write(s) {
    global fh
    fh.Write("[" . A_TickCount . "] " . s . "`n")
}
H_ORIG := DllCall("user32\GetForegroundWindow", "Ptr")
Write("origFg=" . H_ORIG . " title=" . T(H_ORIG))
g := Gui("+AlwaysOnTop -DPIScale", "AHK_Probe3_Focus")
g.BackColor := 0x404060
g.SetFont("s16 cWhite", "Segoe UI")
g.AddText("x20 y80 w280 h40 +0x1", "focus probe")
g.Show("x1500 y720 w320 h200 NA")
Sleep(500)

hNormal := Launch("normalZ", "")
hAct := Launch("activateZ", A_ScriptDir . "\shots\probe3.go")
Write("helpers normal=" . hNormal . " activate=" . hAct)

cb := CallbackCreate(EvProc, "", 7)
hook := DllCall("user32\SetWinEventHook", "UInt", 3, "UInt", 3, "Ptr", 0, "Ptr", cb, "UInt", 0, "UInt", 0
    , "UInt", 2, "Ptr")
Write("flags=2 hook=" . hook)

DoAct("1 SetForegroundWindow(external helper normal)", hNormal)
DoAct("2 SetForegroundWindow(own focus Gui)", g.Hwnd)
Write("click own focus Gui")
G_ACT := A_TickCount
ClickGui(g.Hwnd)
Sleep(800)
Write("after click fg=" . DllCall("user32\GetForegroundWindow", "Ptr") . " title=" . T(DllCall("user32\GetForegroundWindow", "Ptr")))
Flush("3 click-own-Gui")
if (hAct) {
    Write("create go file for external helper self-activation")
    G_ACT := A_TickCount
    try {
        f := FileOpen(A_ScriptDir . "\shots\probe3.go", "w", "UTF-8")
        f.Write("go`n")
        f.Close()
    }
    Sleep(2500)
    Write("after external self-activation fg=" . DllCall("user32\GetForegroundWindow", "Ptr") . " title=" . T(DllCall("user32\GetForegroundWindow", "Ptr")))
    Flush("4 external-helper-self")
}
DoAct("5 SetForegroundWindow(external helper normal) again", hNormal)

Write("restore origFg")
ret := DllCall("user32\SetForegroundWindow", "Ptr", H_ORIG, "Int")
Sleep(700)
Write("restore ret=" . ret . " fg=" . DllCall("user32\GetForegroundWindow", "Ptr") . " restored=" . (DllCall("user32\GetForegroundWindow", "Ptr") = H_ORIG))
Flush("6 restore")
DllCall("user32\UnhookWinEvent", "Ptr", hook)
CallbackFree(cb)
for h in [hNormal, hAct] {
    if (h) {
        try WinClose("ahk_id " h)
    }
}
Sleep(500)
try g.Destroy()
try FileDelete(A_ScriptDir . "\shots\probe3.go")
Write("done")
fh.Close()
ExitApp(0)

DoAct(label, hwnd) {
    global G_ACT
    G_ACT := A_TickCount
    if (!hwnd) {
        Write("ACTION " . label . " SKIP no hwnd")
        return
    }
    ret := DllCall("user32\SetForegroundWindow", "Ptr", hwnd, "Int")
    Sleep(900)
    fg := DllCall("user32\GetForegroundWindow", "Ptr")
    Write("ACTION " . label . " hwnd=" . hwnd . " ret=" . ret . " fg=" . fg . " isTarget=" . (fg = hwnd) . " title=" . T(fg))
    Flush(label)
}

Flush(label) {
    global G_EV, ACT
    if (G_EV.Length = 0) {
        Write("HOOKEV " . label . " none (action->now=" . (A_TickCount - G_ACT) . "ms)")
        return
    }
    for e in G_EV
        Write("HOOKEV " . label . " hwnd=" . e.hwnd . " title=" . T(e.hwnd) . " ev=" . e.ev . " actionLatencyMs=" . (e.tick - G_ACT))
    G_EV := []
}

EvProc(hHook, ev, hwnd, idObject, idChild, dwThread, dwTime) {
    global G_EV
    G_EV.Push({ tick: A_TickCount, hwnd: hwnd, ev: ev })
}

Launch(mode, goFile) {
    cmd := Format('"{1}" /ErrorStdOut "{2}\helper.ahk" "{3}" "{4}" "{5}" "{6}"', A_AhkPath, A_ScriptDir
        , A_ScriptDir . "\shots\helper_" . mode . ".hwnd", mode, A_ScriptDir . "\shots\helper_" . mode . ".result", goFile)
    try
        Run(cmd)
    catch as e
        Write("launch " . mode . " threw " . e.Message)
    want := "AHK_Spike_Helper_" . mode
    h := 0
    endTick := A_TickCount + 10000
    Loop {
        Sleep(150)
        try {
            for w in WinGetList("ahk_exe AutoHotkey64.exe")
                if (T(w) = want) {
                    h := w
                    break
                }
        }
        if (h || A_TickCount > endTick)
            break
    }
    Write("launch " . mode . " -> hwnd=" . h)
    return h
}

ClickGui(hwnd) {
    if (!hwnd || !WinExist("ahk_id " hwnd))
        return 0
    pt := Buffer(8, 0)
    NumPut("Int", 0, pt, 0)
    NumPut("Int", 0, pt, 4)
    DllCall("user32\ClientToScreen", "Ptr", hwnd, "Ptr", pt)
    rc := Buffer(16, 0)
    DllCall("user32\GetClientRect", "Ptr", hwnd, "Ptr", rc)
    cx := NumGet(pt, 0, "Int") + NumGet(rc, 8, "Int") // 2
    cy := NumGet(pt, 4, "Int") + NumGet(rc, 12, "Int") // 2
    MouseGetPos(&mx, &my)
    MouseMove(cx, cy, 0)
    Sleep(120)
    MouseClick("Left")
    Sleep(300)
    MouseMove(mx, my, 0)
    return 1
}

T(h) {
    if (!h)
        return ""
    try
        return WinGetTitle("ahk_id " h)
    catch
        return ""
}


