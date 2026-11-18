#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
#Warn All, Off
; ============================================================================
;  P0 spike for StageManager (round 2). Proves/disproves the risky OS
;  behaviours using only self-created Gui windows. The only non-owned window
;  touched is a freshly launched Notepad instance (identified by diffing the
;  notepad window list against a baseline taken right before launch).
;  All Guis use -DPIScale so coordinates are real physical pixels.
; ============================================================================

S := {}
S.scriptDir := A_ScriptDir
S.shotDir := A_ScriptDir . "\shots"
S.logPath := A_ScriptDir . "\spike.log"
S.notepadHwnd := 0
S.guis := []
S.helpers := []
S.events := []
S.thumbId := 0
S.hook := 0
S.hookCb := 0
S.cleaned := false
S.counter := 0
S.colors := [0xFF0000, 0x00FF00, 0x0000FF, 0xFFFF00, 0xFF00FF, 0x00FFFF]
S.msgCounts := { move: 0, down: 0, up: 0 }
S.noActHwnd := 0
S.origFg := 0
S.src := 0
S.dst := 0
S.gFg := 0

OnError(SpikeOnError)

try
    DirCreate(S.shotDir)
try {
    fh := FileOpen(S.logPath, "w", "UTF-8")
    fh.Close()
}

LogF("=== P0 spike round2 start AHK={1} ===", A_AhkVersion)

try {
    Main()
} catch as e {
    LogF("FATAL: {1} (line {2}) what={3}", e.Message, e.Line, e.What)
    Cleanup()
    ExitApp(1)
}
Cleanup()
ExitApp(0)

; ---------------------------------------------------------------------------
Main() {
    global S
    S.vx := SysGet(76)
    S.vy := SysGet(77)
    S.vw := SysGet(78)
    S.vh := SysGet(79)
    S.parkX := S.vx + S.vw + 300
    S.parkY := S.vy + 200
    LogF("env screen={1}x{2} dpi={3} virtual={4},{5} {6}x{7}", A_ScreenWidth, A_ScreenHeight
        , A_ScreenDPI, S.vx, S.vy, S.vw, S.vh)
    LogF("env park request={1},{2}", S.parkX, S.parkY)
    LogF("env foreground at start={1} ({2})", FgHwnd(), SafeTitle(FgHwnd()))
    CreateSourceAndTarget()
    Exp1_Thumbnail()
    Exp3_HideMinimize()
    Exp2_Notepad()
    Exp4_NoActivate()
    Exp5_ForegroundHook()
    LogF("=== all experiments done ===")
}

CreateSourceAndTarget() {
    global S
    S.src := Gui("+AlwaysOnTop -DPIScale", "AHK_Spike_Source")
    S.src.BackColor := 0xFF0000
    S.src.SetFont("s40 bold cWhite", "Segoe UI")
    S.srcText := S.src.AddText("x0 y110 w400 h80 +0x1 +BackgroundTrans", "00000")
    S.src.Show("x900 y100 w400 h300 NA")
    S.guis.Push(S.src)

    S.dst := Gui("+AlwaysOnTop -DPIScale -MinimizeBox -MaximizeBox", "AHK_Spike_Target")
    S.dst.BackColor := 0x202020
    S.dst.SetFont("s11 cWhite", "Segoe UI")
    S.dst.AddText("x10 y330 w420 h40", "DWM target: thumbnail rect (10,10)-(410,310)")
    S.dst.Show("x100 y100 w460 h400 NA")
    S.guis.Push(S.dst)

    cw := 0, ch := 0
    GetClientSize(S.dst.Hwnd, &cw, &ch)
    LogF("target client size={1}x{2} (expected 460x400)", cw, ch)
    if (cw < 420 || ch < 320)
        throw Error("target client area too small")

    reg := DwmRegisterThumbnail(S.dst.Hwnd, S.src.Hwnd)
    S.thumbId := reg.id
    LogF("DwmRegisterThumbnail dst={1} src={2} hr={3} id={4}", S.dst.Hwnd, S.src.Hwnd, reg.hr, reg.id)
    if (!S.thumbId)
        throw Error("DwmRegisterThumbnail failed")
    hr := DwmUpdateThumbnail(S.thumbId, 10, 10, 410, 310, 255, 1)
    LogF("DwmUpdateThumbnailProperties hr={1}", hr)
    SetTimer(TickSource, 700)
}

TickSource() {
    global S
    if (!S.src)
        return
    S.counter += 1
    S.srcText.Value := Format("{1:D5}", S.counter)
    S.src.BackColor := S.colors[Mod(S.counter - 1, S.colors.Length) + 1]
}

Exp1_Thumbnail() {
    global S
    LogF("--- EXP1: off-screen DWM thumbnail live refresh ---")
    ox := 0, oy := 0
    GetClientScreenOrigin(S.dst.Hwnd, &ox, &oy)
    S.shotX := ox + 10
    S.shotY := oy + 10
    LogF("thumbnail screen rect={1},{2} 400x300", S.shotX, S.shotY)
    Sleep(1500)

    WinGetPos(&sx, &sy, &sw, &sh, "ahk_id " S.src.Hwnd)
    LogF("src pre-park pos={1},{2} {3}x{4}", sx, sy, sw, sh)
    SampleA()
    Shot("A_onscreen", S.shotX, S.shotY, 400, 300)
    WinShot("A_srcwindow", S.src.Hwnd)
    ShotTargetWindow("A_targetwindow")

    WinMove(S.parkX, S.parkY, sw, sh, "ahk_id " S.src.Hwnd)
    Sleep(700)
    WinGetPos(&px, &py, &pw, &ph, "ahk_id " S.src.Hwnd)
    LogF("EXP2a AHK-Gui WinMove requestedX={1} requestedY={2} sameSize={3}x{4} -> actual={5},{6} {7}x{8} movedAsRequested={9} visible={10} iconic={11}"
        , S.parkX, S.parkY, sw, sh, px, py, pw, ph, (px = S.parkX && py = S.parkY)
        , IsWinVisible(S.src.Hwnd), IsWinIconic(S.src.Hwnd))

    idx := 1
    Loop 3 {
        pre := S.counter
        preTick := A_TickCount
        Shot("O" . idx . "_thumb", S.shotX, S.shotY, 400, 300)
        WinShot("O" . idx . "_srcwindow", S.src.Hwnd)
        if (idx = 1)
            ShotTargetWindow("O1_targetwindow")
        LogF("EXP1 sample {1}: counterBefore={2} counterAfter={3} tickBefore={4} tickAfter={5}"
            , idx, pre, S.counter, preTick, A_TickCount)
        Sleep(1600)
        idx += 1
    }
}

SampleA() {
    global S
    LogF("EXP1 sample A: counterBefore={1} visible={2} iconic={3}", S.counter
        , IsWinVisible(S.src.Hwnd), IsWinIconic(S.src.Hwnd))
}

Exp3_HideMinimize() {
    global S
    LogF("--- EXP3: hidden / minimized source thumbnail ---")
    WinHide("ahk_id " S.src.Hwnd)
    Sleep(900)
    LogF("EXP3 hidden visible={1} iconic={2} counter={3}", IsWinVisible(S.src.Hwnd)
        , IsWinIconic(S.src.Hwnd), S.counter)
    Shot("H1_thumb", S.shotX, S.shotY, 400, 300)
    ShotTargetWindow("H1_targetwindow")
    WinShot("H1_srcwindow", S.src.Hwnd)

    WinShow("ahk_id " S.src.Hwnd)
    Sleep(1500)
    Shot("R0_thumb", S.shotX, S.shotY, 400, 300)
    LogF("EXP3 after WinShow visible={1} iconic={2} counter={3}", IsWinVisible(S.src.Hwnd)
        , IsWinIconic(S.src.Hwnd), S.counter)

    WinMinimize("ahk_id " S.src.Hwnd)
    Sleep(900)
    LogF("EXP3 minimized visible={1} iconic={2} counter={3}", IsWinVisible(S.src.Hwnd)
        , IsWinIconic(S.src.Hwnd), S.counter)
    Shot("M1_thumb", S.shotX, S.shotY, 400, 300)
    ShotTargetWindow("M1_targetwindow")
    WinShot("M1_srcwindow", S.src.Hwnd)

    WinRestore("ahk_id " S.src.Hwnd)
    Sleep(1500)
    LogF("EXP3 restored visible={1} iconic={2} counter={3}", IsWinVisible(S.src.Hwnd)
        , IsWinIconic(S.src.Hwnd), S.counter)
    Shot("R1_thumb", S.shotX, S.shotY, 400, 300)

    ; Does re-issuing the thumbnail properties recover a stale thumbnail?
    if (S.thumbId) {
        hr := DwmUpdateThumbnail(S.thumbId, 10, 10, 410, 310, 255, 1)
        LogF("EXP3 re-DwmUpdateThumbnailProperties after restore hr={1}", hr)
    }
    Sleep(1500)
    Shot("R2_thumb", S.shotX, S.shotY, 400, 300)
    LogF("EXP3 after re-update counter={1}", S.counter)
}

Exp2_Notepad() {
    global S
    LogF("--- EXP2b: Notepad off-screen WinMove ---")
    baseline := WinGetList("ahk_exe notepad.exe")
    LogF("notepad baseline count={1}", baseline.Length)
    pid := 0
    try
        pid := Run("notepad.exe")   ; NOTE: AHK 2.0.19 returns "" here even on success
    catch as e
        LogF("notepad launch threw: {1}", e.Message)
    LogF("notepad Run returned type={1} value={2} (ignored)", Type(pid), String(pid))
    np := 0
    endTick := A_TickCount + 12000
    Loop {
        Sleep(250)
        try {
            for h in WinGetList("ahk_exe notepad.exe") {
                if (IsWinVisible(h) && !ContainsHwnd(baseline, h) && SafeTitle(h) != "") {
                    np := h
                    break
                }
            }
        }
        if (np || A_TickCount > endTick)
            break
    }
    if (!np) {
        LogF("EXP2b SKIP: no new visible notepad window within 12s")
        return
    }
    S.notepadHwnd := np
    LogF("notepad new hwnd={1} pid={2} class={3} title={4}", np, SafePid(np), SafeClass(np)
        , SafeTitle(np))
    WinGetPos(&nx, &ny, &nw, &nh, "ahk_id " np)
    LogF("EXP2b notepad initial pos={1},{2} {3}x{4}", nx, ny, nw, nh)
    WinMove(S.parkX, S.parkY, nw, nh, "ahk_id " np)
    Sleep(600)
    WinGetPos(&mx2, &my2, &mw2, &mh2, "ahk_id " np)
    LogF("EXP2b notepad WinMove requestedX={1} requestedY={2} sameSize={3}x{4} -> actual={5},{6} {7}x{8} movedAsRequested={9} visible={10} iconic={11}"
        , S.parkX, S.parkY, nw, nh, mx2, my2, mw2, mh2, (mx2 = S.parkX && my2 = S.parkY)
        , IsWinVisible(np), IsWinIconic(np))
    WinClose("ahk_id " np)
    Sleep(900)
    gone := 1
    try
        gone := WinExist("ahk_id " np) ? 0 : 1
    if (!gone) {
        LogF("EXP2b notepad still alive after WinClose; WinKill (our own untitled window only)")
        try
            WinKill("ahk_id " np)
        Sleep(600)
        try
            gone := WinExist("ahk_id " np) ? 0 : 1
    }
    LogF("EXP2b notepad closed={1}", gone)
    S.notepadHwnd := 0
}

Exp4_NoActivate() {
    global S
    LogF("--- EXP4: WS_EX_NOACTIVATE click ---")
    S.noAct := Gui("+AlwaysOnTop +E0x08000000 +E0x80 -DPIScale", "AHK_Spike_NoActivate")
    S.noAct.BackColor := 0x004020
    S.noAct.SetFont("s16 cWhite", "Segoe UI")
    S.noAct.AddText("x20 y80 w280 h40 +0x1", "NOACTIVATE probe")
    S.noAct.Show("x120 y720 w320 h200 NA")
    S.guis.Push(S.noAct)
    S.noActHwnd := S.noAct.Hwnd
    OnMessage(0x0200, OnMsgMouseMove)
    OnMessage(0x0201, OnMsgLButtonDown)
    OnMessage(0x0202, OnMsgLButtonUp)
    Sleep(700)

    ex := 0
    try
        ex := DllCall("user32\GetWindowLongPtrW", "Ptr", S.noActHwnd, "Int", -20, "Ptr")
    LogF("EXP4 exstyle=0x{1:X} hasNOACTIVATE={2} hasTOOLWINDOW={3}", ex, ((ex & 0x08000000) != 0)
        , ((ex & 0x80) != 0))

    ox := 0, oy := 0
    GetClientScreenOrigin(S.noActHwnd, &ox, &oy)
    cw := 0, ch := 0
    GetClientSize(S.noActHwnd, &cw, &ch)
    cx := ox + cw // 2
    cy := oy + ch // 2
    MouseGetPos(&mx, &my)
    fgBefore := FgHwnd()
    MouseMove(cx, cy, 0)
    Sleep(350)
    MouseClick("Left")
    Sleep(600)
    fgAfter := FgHwnd()
    MouseMove(mx, my, 0)
    LogF("EXP4 click at {1},{2} msg move={3} down={4} up={5}", cx, cy, S.msgCounts.move
        , S.msgCounts.down, S.msgCounts.up)
    LogF("EXP4 fg before={1} ({2}) after={3} ({4}) unchanged={5}", fgBefore, SafeTitle(fgBefore)
        , fgAfter, SafeTitle(fgAfter), (fgBefore = fgAfter))
}

Exp5_ForegroundHook() {
    global S
    LogF("--- EXP5: EVENT_SYSTEM_FOREGROUND hook ---")
    S.origFg := FgHwnd()
    LogF("EXP5 origFg={1} ({2})", S.origFg, SafeTitle(S.origFg))
    RegisterWinEventHook()
    Sleep(300)

    h1 := LaunchHelper("normal")
    if (!h1) {
        LogF("EXP5 SKIP: helper1 failed")
        return
    }
    p1 := SafePid(h1)
    Sleep(300)
    ret := DllCall("user32\SetForegroundWindow", "Ptr", h1, "Int")
    Sleep(700)
    LogF("EXP5 T0 no-own-click SetForegroundWindow(helper1) ret={1} fg={2} isHelper={3}", ret
        , FgHwnd(), (FgHwnd() = h1))
    FlushEvents("T0")

    ClickNoActivate()
    Sleep(300)
    LogF("EXP5 T1 after NOACTIVATE click fg={1} unchangedFromOrig={2}", FgHwnd()
        , (FgHwnd() = S.origFg))
    ret := DllCall("user32\SetForegroundWindow", "Ptr", h1, "Int")
    Sleep(800)
    LogF("EXP5 T1 own-click+SetForegroundWindow(helper1) ret={1} fg={2} isHelper={3}", ret
        , FgHwnd(), (FgHwnd() = h1))
    FlushEvents("T1")

    ; Focus probe Gui: a real click activates it, giving this process foreground rights,
    ; so helper2 (a child process) is allowed to self-activate and produce an external event.
    S.gFg := Gui("+AlwaysOnTop -DPIScale", "AHK_Spike_Focus")
    S.gFg.BackColor := 0x404060
    S.gFg.SetFont("s16 cWhite", "Segoe UI")
    S.gFg.AddText("x20 y80 w280 h40 +0x1", "focus probe")
    S.gFg.Show("x1500 y720 w320 h200 NA")
    S.guis.Push(S.gFg)
    Sleep(500)
    ClickGui(S.gFg.Hwnd)
    Sleep(700)
    LogF("EXP5 T2 own fg={1} isFocusGui={2}", FgHwnd(), (FgHwnd() = S.gFg.Hwnd))
    FlushEvents("T2click")

    h2 := LaunchHelper("activate")
    if (h2) {
        p2 := SafePid(h2)
        grant := DllCall("user32\AllowSetForegroundWindow", "UInt", p2, "Int")
        LogF("EXP5 T2 helper2 hwnd={1} pid={2} AllowSetForegroundWindow ret={3}", h2, p2, grant)
        Sleep(2500)
        LogF("EXP5 T2 after helper2 self-activation fg={1} isHelper2={2}", FgHwnd(), (FgHwnd() = h2))
        FlushEvents("T2")
    }

    ClickGui(S.gFg.Hwnd)
    Sleep(500)
    ret := DllCall("user32\SetForegroundWindow", "Ptr", S.origFg, "Int")
    Sleep(700)
    LogF("EXP5 restore SetForegroundWindow(origFg) ret={1} fg={2} ({3}) restored={4}", ret
        , FgHwnd(), SafeTitle(FgHwnd()), (FgHwnd() = S.origFg))
    FlushEvents("RESTORE")
    LogF("EXP5 helper1 pid={1} helper2 pid={2}", p1, p2)
}

ClickNoActivate() {
    global S
    if (!S.noActHwnd || !WinExist("ahk_id " S.noActHwnd))
        return 0
    ox := 0, oy := 0
    GetClientScreenOrigin(S.noActHwnd, &ox, &oy)
    cw := 0, ch := 0
    GetClientSize(S.noActHwnd, &cw, &ch)
    cx := ox + cw // 2
    cy := oy + ch // 2
    MouseGetPos(&mx, &my)
    MouseMove(cx, cy, 0)
    Sleep(120)
    MouseClick("Left")
    Sleep(300)
    MouseMove(mx, my, 0)
    return 1
}

ClickGui(hwnd) {
    if (!hwnd || !WinExist("ahk_id " hwnd))
        return 0
    ox := 0, oy := 0
    GetClientScreenOrigin(hwnd, &ox, &oy)
    cw := 0, ch := 0
    GetClientSize(hwnd, &cw, &ch)
    cx := ox + cw // 2
    cy := oy + ch // 2
    MouseGetPos(&mx, &my)
    MouseMove(cx, cy, 0)
    Sleep(120)
    MouseClick("Left")
    Sleep(300)
    MouseMove(mx, my, 0)
    return 1
}

OnMsgMouseMove(wParam, lParam, msg, hwnd) {
    global S
    if (hwnd = S.noActHwnd)
        S.msgCounts.move += 1
}

OnMsgLButtonDown(wParam, lParam, msg, hwnd) {
    global S
    if (hwnd = S.noActHwnd)
        S.msgCounts.down += 1
}

OnMsgLButtonUp(wParam, lParam, msg, hwnd) {
    global S
    if (hwnd = S.noActHwnd)
        S.msgCounts.up += 1
}

RegisterWinEventHook() {
    global S
    S.hookCb := CallbackCreate(SpikeWinEventProc)
    S.hook := DllCall("user32\SetWinEventHook", "UInt", 3, "UInt", 3, "Ptr", 0, "Ptr", S.hookCb
        , "UInt", 0, "UInt", 0, "UInt", 2, "Ptr")
    LogF("SetWinEventHook -> {1} cb={2}", S.hook, S.hookCb)
}

SpikeWinEventProc(hWinEventHook, event, hwnd, idObject, idChild, dwEventThread, dwmsEventTime) {
    global S
    try {
        h := Integer(hwnd)
        S.eventCount += 1
        S.events.Push({ tick: A_TickCount, hwnd: h, evTime: Integer(dwmsEventTime)
            , fg: Integer(DllCall("user32\GetForegroundWindow", "Ptr")) })
    }
}

FlushEvents(label) {
    global S
    if (S.events.Length = 0) {
        LogF("HOOKEV {1} none", label)
        return
    }
    for ev in S.events
        LogF("HOOKEV {1} tick={2} hwnd={3} ({4}) fgAtCb={5} evTime={6} deliveryMs={7}", label, ev.tick
            , ev.hwnd, SafeTitle(ev.hwnd), ev.fg, ev.evTime, (ev.tick - ev.evTime))
    S.events := []
}

LaunchHelper(mode) {
    global S
    hwndFile := S.shotDir . "\helper_" . mode . ".hwnd"
    resultFile := S.shotDir . "\helper_" . mode . ".result"
    for f in [hwndFile, resultFile] {
        try FileDelete(f)
    }
    cmd := Format('"{1}" /ErrorStdOut "{2}\helper.ahk" "{3}" "{4}" "{5}"'
        , A_AhkPath, S.scriptDir, hwndFile, mode, resultFile)
    try
        Run(cmd)
    catch as e
        LogF("LaunchHelper run FAIL: {1}", e.Message)
    want := "AHK_Spike_Helper_" . mode
    h := 0
    endTick := A_TickCount + 10000
    Loop {
        Sleep(150)
        try {
            for w in WinGetList("ahk_exe AutoHotkey64.exe")
                if (SafeTitle(w) = want) {
                    h := w
                    break
                }
        }
        if (h || A_TickCount > endTick)
            break
    }
    LogF("LaunchHelper mode={1} hwnd={2} pid={3}", mode, h, h ? SafePid(h) : 0)
    if (h)
        S.helpers.Push({ hwnd: h, pid: SafePid(h), mode: mode })
    return h
}

; --- general helpers -------------------------------------------------------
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

SafeClass(h) {
    if (!h)
        return ""
    try
        return WinGetClass("ahk_id " h)
    catch
        return ""
}

SafePid(h) {
    if (!h)
        return 0
    try
        return WinGetPID("ahk_id " h)
    catch
        return 0
}

IsWinVisible(h) {
    return DllCall("user32\IsWindowVisible", "Int", h)
}

IsWinIconic(h) {
    return DllCall("user32\IsIconic", "Int", h)
}

ContainsHwnd(list, h) {
    for x in list
        if (x = h)
            return true
    return false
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
        LogF("Shot FAIL {1}: {2}", name, e.Message)
    LogF("Shot {1} exit={2} counter={3} -> {4}", name, code, S.counter, out)
}

WinShot(name, hwnd) {
    global S
    out := S.shotDir . "\" . name . ".png"
    cmd := Format('powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{1}\capture-window.ps1" -Hwnd {2} -Out "{3}"'
        , S.scriptDir, hwnd, out)
    code := -1
    try
        code := RunWait(cmd, S.scriptDir, "Hide")
    catch as e
        LogF("WinShot FAIL {1}: {2}", name, e.Message)
    LogF("WinShot {1} exit={2} -> {3}", name, code, out)
}

ShotTargetWindow(name) {
    global S
    if (!S.dst || !WinExist("ahk_id " S.dst.Hwnd))
        return
    WinGetPos(&tx, &ty, &tw, &th, "ahk_id " S.dst.Hwnd)
    Shot(name, tx, ty, tw, th)
}

; --- DWM -------------------------------------------------------------------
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

; --- logging ---------------------------------------------------------------
LogF(fmt, args*) {
    global S
    try {
        fh := FileOpen(S.logPath, "a", "UTF-8")
        fh.Write("[" . A_TickCount . "] " . Format(fmt, args*) . "`n")
        fh.Close()
    }
}

; --- lifecycle -------------------------------------------------------------
SpikeOnError(err, mode) {
    LogF("ONERROR mode={1} what={2} extra={3} line={4} msg={5}", mode, err.What, err.Extra
        , err.Line, err.Message)
    Cleanup()
    try ExitApp(1)
}

Cleanup() {
    global S
    if (S.cleaned)
        return
    S.cleaned := true
    try SetTimer(TickSource, 0)
    if (S.hook) {
        try DllCall("user32\UnhookWinEvent", "Ptr", S.hook)
        S.hook := 0
    }
    if (S.hookCb) {
        try CallbackFree(S.hookCb)
        S.hookCb := 0
    }
    if (S.thumbId) {
        try DwmUnregisterThumbnail(S.thumbId)
        S.thumbId := 0
    }
    for h in S.helpers {
        try {
            if (h.hwnd && WinExist("ahk_id " h.hwnd))
                WinClose("ahk_id " h.hwnd)
        }
    }
    S.helpers := []
    Sleep(400)
    if (S.notepadHwnd) {
        try {
            if WinExist("ahk_id " S.notepadHwnd)
                WinClose("ahk_id " S.notepadHwnd)
        }
        Sleep(400)
        S.notepadHwnd := 0
    }
    for g in S.guis {
        try g.Destroy()
    }
    S.guis := []
    Sleep(300)
    if (S.origFg && WinExist("ahk_id " S.origFg)) {
        try {
            if (FgHwnd() != S.origFg) {
                DllCall("user32\SetForegroundWindow", "Ptr", S.origFg)
                Sleep(300)
            }
        }
        LogF("cleanup foreground={1} origFg={2} restored={3}", FgHwnd(), S.origFg
            , (FgHwnd() = S.origFg))
    }
    LogF("cleanup done")
}
