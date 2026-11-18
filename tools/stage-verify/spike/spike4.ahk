#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
#Warn All, Off
; ============================================================================
;  P0 EXP1c: mitigation candidates for the "off-screen thumbnail freeze".
;  Question 1: can an on-demand refresh make the card show the *current*
;              frame?  (RedrawWindow + DwmUpdateThumbnailProperties / visible
;              toggle / unregister+re-register)
;  Question 2: is the freeze caused by the full-screen video foreground
;              (DWM throttling) rather than by "off-screen" itself?
;  Question 3: does partial visibility (half the window on-screen) help?
; ============================================================================

S := {}
S.scriptDir := A_ScriptDir
S.shotDir := A_ScriptDir . "\shots4"
S.logPath := A_ScriptDir . "\spike4.log"
S.guis := []
S.thumbId := 0
S.cleaned := false
S.counter := 0
S.src := 0
S.srcText := 0
S.dst := 0
S.focus := 0
S.origFg := 0

OnError(Spike4OnError)
try
    DirCreate(S.shotDir)
try {
    fh := FileOpen(S.logPath, "w", "UTF-8")
    fh.Close()
}
Log4("=== P0 EXP1c start AHK={1} ===", A_AhkVersion)

try {
    Main4()
} catch as e {
    Log4("FATAL: {1} (line {2})", e.Message, e.Line)
    Cleanup4()
    ExitApp(1)
}
Cleanup4()
ExitApp(0)

Main4() {
    global S
    S.vx := SysGet(76)
    S.vy := SysGet(77)
    S.vw := SysGet(78)
    S.vh := SysGet(79)
    S.parkX := S.vx + S.vw + 300
    S.parkY := S.vy + 200
    S.origFg := FgHwnd()
    Log4("env screen={1}x{2} dpi={3} parkX={4} origFg={5} ({6})", A_ScreenWidth, A_ScreenHeight
        , A_ScreenDPI, S.parkX, S.origFg, SafeTitle(S.origFg))

    S.src := Gui("+AlwaysOnTop -DPIScale", "AHK_Spike4_Source")
    S.src.BackColor := 0x000000
    S.src.SetFont("s48 bold cWhite", "Segoe UI")
    S.srcText := S.src.AddText("x0 y100 w400 h100 +0x1 +BackgroundTrans", "0000")
    S.src.Show("x900 y100 w400 h300 NA")
    S.guis.Push(S.src)

    S.dst := Gui("+AlwaysOnTop -DPIScale -MinimizeBox -MaximizeBox", "AHK_Spike4_Target")
    S.dst.BackColor := 0x202020
    S.dst.SetFont("s11 cWhite", "Segoe UI")
    S.dst.AddText("x10 y330 w420 h40", "DWM target: thumbnail rect (10,10)-(410,310)")
    S.dst.Show("x100 y100 w460 h400 NA")
    S.guis.Push(S.dst)

    S.focus := Gui("+AlwaysOnTop -DPIScale", "AHK_Spike4_Focus")
    S.focus.BackColor := 0x404060
    S.focus.SetFont("s16 cWhite", "Segoe UI")
    S.focus.AddText("x20 y80 w280 h40 +0x1", "focus probe")
    S.focus.Show("x1500 y720 w320 h200 NA")
    S.guis.Push(S.focus)

    ox := 0, oy := 0
    GetClientScreenOrigin(S.dst.Hwnd, &ox, &oy)
    S.shotX := ox + 10
    S.shotY := oy + 10
    RegisterThumb(S.src.Hwnd)
    SetTimer(TickSource, 1000)
    Sleep(1200)

    Log4("--- Q0 onscreen control ---")
    Sample4("Q0_on1")
    Sleep(1300)
    Sample4("Q0_on2")

    WinGetPos(&x, &y, &w, &h, "ahk_id " S.src.Hwnd)
    WinMove(S.parkX, S.parkY, w, h, "ahk_id " S.src.Hwnd)
    Sleep(1300)
    Log4("--- Q1a parked, no mitigation (baseline) ---")
    Sample4("Q1_off1")
    Sleep(1300)
    Sample4("Q1_off2")

    Log4("--- Q1b parked + RedrawWindow + DwmUpdateThumbnailProperties each try ---")
    idx := 1
    Loop 3 {
        DllCall("user32\RedrawWindow", "Ptr", S.src.Hwnd, "Ptr", 0, "Ptr", 0, "UInt", 0x1 | 0x100 | 0x80)
        DwmUpdateThumbnail(S.thumbId, 10, 10, 410, 310, 255, 1)
        Sleep(400)
        Sample4("Q1b_" . idx)
        idx += 1
    }

    Log4("--- Q1c parked + thumbnail visible toggle ---")
    DwmUpdateThumbnail(S.thumbId, 10, 10, 410, 310, 255, 0)
    Sleep(300)
    DwmUpdateThumbnail(S.thumbId, 10, 10, 410, 310, 255, 1)
    Sleep(600)
    Sample4("Q1c_1")
    DwmUpdateThumbnail(S.thumbId, 10, 10, 410, 310, 255, 0)
    Sleep(300)
    DwmUpdateThumbnail(S.thumbId, 10, 10, 410, 310, 255, 1)
    Sleep(600)
    Sample4("Q1c_2")

    Log4("--- Q1d parked + unregister/re-register thumbnail ---")
    try DwmUnregisterThumbnail(S.thumbId)
    S.thumbId := 0
    Sleep(400)
    RegisterThumb(S.src.Hwnd)
    Sleep(700)
    Sample4("Q1d_1")
    Sleep(1300)
    Sample4("Q1d_2")

    Log4("--- Q2 half visible (x = vw - 212) ---")
    WinGetPos(&x2, &y2, &w2, &h2, "ahk_id " S.src.Hwnd)
    WinMove(S.vx + S.vw - 212, S.parkY, w2, h2, "ahk_id " S.src.Hwnd)
    Sleep(1400)
    Sample4("Q2_half1")
    Sleep(1300)
    Sample4("Q2_half2")

    Log4("--- Q3 back to fully off-screen, then make our focus Gui foreground ---")
    WinMove(S.parkX, S.parkY, w2, h2, "ahk_id " S.src.Hwnd)
    Sleep(1300)
    Sample4("Q3_off1")
    ClickGui(S.focus.Hwnd)
    Sleep(1500)
    Log4("Q3 fg after click={1} ({2})", FgHwnd(), SafeTitle(FgHwnd()))
    Sample4("Q3_off2")
    Sleep(1300)
    Sample4("Q3_off3")
    Sleep(1300)
    Sample4("Q3_off4")

    Log4("=== EXP1c done ===")
}

TickSource() {
    global S
    if (!S.src)
        return
    S.counter += 1
    S.srcText.Value := Format("{1:04}", S.counter)
    S.src.BackColor := (Mod(S.counter, 2) = 0) ? 0x000000 : 0x101060
}

RegisterThumb(srcHwnd) {
    global S
    if (S.thumbId) {
        try DwmUnregisterThumbnail(S.thumbId)
        S.thumbId := 0
    }
    reg := DwmRegisterThumbnail(S.dst.Hwnd, srcHwnd)
    S.thumbId := reg.id
    Log4("DwmRegisterThumbnail dst={1} src={2} hr={3} id={4}", S.dst.Hwnd, srcHwnd, reg.hr, reg.id)
    if (S.thumbId)
        Log4("DwmUpdateThumbnailProperties hr={1}", DwmUpdateThumbnail(S.thumbId, 10, 10, 410, 310, 255, 1))
}

Sample4(name) {
    global S
    pre := S.counter
    preTick := A_TickCount
    Shot(name, S.shotX, S.shotY, 400, 300)
    Log4("SAMPLE {1}: counterBefore={2} counterAfter={3} tickBefore={4} tickAfter={5} fg={6}", name
        , pre, S.counter, preTick, A_TickCount, SafeTitle(FgHwnd()))
}

ClickGui(hwnd) {
    if (!hwnd || !WinExist("ahk_id " hwnd))
        return 0
    ox := 0, oy := 0
    GetClientScreenOrigin(hwnd, &ox, &oy)
    cw := 0, ch := 0
    GetClientSize(hwnd, &cw, &ch)
    MouseGetPos(&mx, &my)
    MouseMove(ox + cw // 2, oy + ch // 2, 0)
    Sleep(120)
    MouseClick("Left")
    Sleep(300)
    MouseMove(mx, my, 0)
    return 1
}

FgHwnd() {
    return DllCall("user32\GetForegroundWindow", "Ptr")
}

SafeTitle(h) {
    if (!h)
        return ""
    try
        return WinGetTitle("ahk_id " h)
    catch
        return ""
}

GetClientSize(hwnd, &w, &h) {
    rc := Buffer(16, 0)
    DllCall("user32\GetClientRect", "Ptr", hwnd, "Ptr", rc)
    w := NumGet(rc, 8, "Int")
    h := NumGet(rc, 12, "Int")
}

GetClientScreenOrigin(hwnd, &ox, &oy) {
    pt := Buffer(8, 0)
    NumPut("Int", 0, pt, 0)
    NumPut("Int", 0, pt, 4)
    DllCall("user32\ClientToScreen", "Ptr", hwnd, "Ptr", pt)
    ox := NumGet(pt, 0, "Int")
    oy := NumGet(pt, 4, "Int")
}

Shot(name, x, y, w, h) {
    global S
    out := S.shotDir . "\" . name . ".png"
    cmd := Format('powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{1}\capture.ps1" -X {2} -Y {3} -W {4} -H {5} -Out "{6}"'
        , S.scriptDir, x, y, w, h, out)
    code := -1
    try
        code := RunWait(cmd, S.scriptDir, "Hide")
    catch as e
        Log4("Shot FAIL {1}: {2}", name, e.Message)
    Log4("Shot {1} exit={2} counter={3}", name, code, S.counter)
}

DwmRegisterThumbnail(dstHwnd, srcHwnd) {
    idBuf := Buffer(8, 0)
    hr := DllCall("dwmapi\DwmRegisterThumbnail", "Ptr", dstHwnd, "Ptr", srcHwnd, "Ptr", idBuf, "Int")
    id := 0
    if (hr = 0)
        id := NumGet(idBuf, 0, "Ptr")
    return { hr: hr, id: id }
}

DwmUpdateThumbnail(id, l, t, r, b, opacity, visible) {
    props := Buffer(48, 0)
    NumPut("UInt", 0x1D, props, 0)
    NumPut("Int", l, props, 4)
    NumPut("Int", t, props, 8)
    NumPut("Int", r, props, 12)
    NumPut("Int", b, props, 16)
    NumPut("UChar", opacity, props, 36)
    NumPut("Int", visible, props, 40)
    NumPut("Int", 1, props, 44)
    return DllCall("dwmapi\DwmUpdateThumbnailProperties", "Ptr", id, "Ptr", props, "Int")
}

DwmUnregisterThumbnail(id) {
    return DllCall("dwmapi\DwmUnregisterThumbnail", "Ptr", id, "Int")
}

Log4(fmt, args*) {
    global S
    try {
        fh := FileOpen(S.logPath, "a", "UTF-8")
        fh.Write("[" . A_TickCount . "] " . Format(fmt, args*) . "`n")
        fh.Close()
    }
}

Spike4OnError(err, mode) {
    Log4("ONERROR mode={1} what={2} line={3} msg={4}", mode, err.What, err.Line, err.Message)
    Cleanup4()
    try ExitApp(1)
}

Cleanup4() {
    global S
    if (S.cleaned)
        return
    S.cleaned := true
    try SetTimer(TickSource, 0)
    if (S.thumbId) {
        try DwmUnregisterThumbnail(S.thumbId)
        S.thumbId := 0
    }
    for g in S.guis {
        try g.Destroy()
    }
    S.guis := []
    if (S.origFg && WinExist("ahk_id " S.origFg)) {
        try {
            DllCall("user32\SetForegroundWindow", "Ptr", S.origFg)
            Sleep(250)
        }
        Log4("cleanup fg={1} origFg={2} restored={3}", FgHwnd(), S.origFg, (FgHwnd() = S.origFg))
    }
    Log4("cleanup4 done")
}
