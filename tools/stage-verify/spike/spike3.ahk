#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
#Warn All, Off
; ============================================================================
;  P0 EXP1b: clean experiment "does a window that is parked fully off-screen
;  keep painting, and does its DWM thumbnail keep updating?"
;  Also tests the two candidate mitigations:
;    - forcing a repaint (RedrawWindow / cross-process RedrawWindow)
;    - leaving a small sliver of the window on-screen
;  Sources: (a) self Gui, (b) animated Gui in an external process, (c) Notepad
;  with its edit control text changed through WM_SETTEXT.
;  All own windows use -DPIScale; nothing else on the desktop is touched.
; ============================================================================

S := {}
S.scriptDir := A_ScriptDir
S.shotDir := A_ScriptDir . "\shots3"
S.logPath := A_ScriptDir . "\spike3.log"
S.guis := []
S.thumbId := 0
S.cleaned := false
S.counter := 0
S.paintCount := 0
S.eraseCount := 0
S.forceRedraw := false
S.src := 0
S.srcText := 0
S.dst := 0
S.animHwnd := 0
S.notepadHwnd := 0
S.notepadEdit := 0
S.textA := ""
S.textB := ""

OnError(Spike3OnError)
try
    DirCreate(S.shotDir)
try {
    fh := FileOpen(S.logPath, "w", "UTF-8")
    fh.Close()
}
LogF("=== P0 EXP1b start AHK={1} ===", A_AhkVersion)

try {
    Main()
} catch as e {
    LogF("FATAL: {1} (line {2})", e.Message, e.Line)
    Cleanup3()
    ExitApp(1)
}
Cleanup3()
ExitApp(0)

Main() {
    global S
    S.vx := SysGet(76)
    S.vy := SysGet(77)
    S.vw := SysGet(78)
    S.vh := SysGet(79)
    S.parkX := S.vx + S.vw + 300
    S.parkY := S.vy + 200
    S.sliverX := S.vx + S.vw - 8
    S.sliver1X := S.vx + S.vw - 1
    LogF("env screen={1}x{2} dpi={3} virtual={4},{5} {6}x{7} parkX={8} sliver8X={9} sliver1X={10}"
        , A_ScreenWidth, A_ScreenHeight, A_ScreenDPI, S.vx, S.vy, S.vw, S.vh, S.parkX, S.sliverX, S.sliver1X)
    LogF("env foreground={1} ({2})", FgHwnd(), SafeTitle(FgHwnd()))
    Loop 8
        S.textA .= "ABCDEFGHIJ"
    Loop 8
        S.textB .= "9876543210"

    CreateSelfSourceAndTarget()
    PhaseSelfOnscreen()
    PhaseSelfParked()
    PhaseSelfForceRedraw()
    PhaseSelfPartial()
    PhaseAnim()
    PhaseNotepad()
    LogF("=== EXP1b done ===")
}

CreateSelfSourceAndTarget() {
    global S
    S.src := Gui("+AlwaysOnTop -DPIScale", "AHK_Spike3_Source")
    S.src.BackColor := 0x000000
    S.src.SetFont("s48 bold cWhite", "Segoe UI")
    S.srcText := S.src.AddText("x0 y100 w400 h100 +0x1 +BackgroundTrans", "0000")
    S.src.Show("x900 y100 w400 h300 NA")
    S.guis.Push(S.src)

    S.dst := Gui("+AlwaysOnTop -DPIScale -MinimizeBox -MaximizeBox", "AHK_Spike3_Target")
    S.dst.BackColor := 0x202020
    S.dst.SetFont("s11 cWhite", "Segoe UI")
    S.dst.AddText("x10 y330 w420 h40", "DWM target: thumbnail rect (10,10)-(410,310)")
    S.dst.Show("x100 y100 w460 h400 NA")
    S.guis.Push(S.dst)

    ox := 0, oy := 0
    GetClientScreenOrigin(S.dst.Hwnd, &ox, &oy)
    S.shotX := ox + 10
    S.shotY := oy + 10
    RegisterThumb(S.src.Hwnd)
    OnMessage(0x000F, OnPaint)
    OnMessage(0x0014, OnErase)
    SetTimer(TickSource, 1000)
    Sleep(300)
}

TickSource() {
    global S
    if (!S.src)
        return
    S.counter += 1
    S.srcText.Value := Format("{1:04}", S.counter)
    S.src.BackColor := (Mod(S.counter, 2) = 0) ? 0x000000 : 0x101060
    if (S.forceRedraw) {
        DllCall("user32\RedrawWindow", "Ptr", S.src.Hwnd, "Ptr", 0, "Ptr", 0, "UInt", 0x1 | 0x100 | 0x80)
    }
}

OnPaint(wParam, lParam, msg, hwnd) {
    global S
    if (hwnd = S.src.Hwnd)
        S.paintCount += 1
}

OnErase(wParam, lParam, msg, hwnd) {
    global S
    if (hwnd = S.src.Hwnd)
        S.eraseCount += 1
}

RegisterThumb(srcHwnd) {
    global S
    if (S.thumbId) {
        try DwmUnregisterThumbnail(S.thumbId)
        S.thumbId := 0
    }
    reg := DwmRegisterThumbnail(S.dst.Hwnd, srcHwnd)
    S.thumbId := reg.id
    LogF("DwmRegisterThumbnail dst={1} src={2} hr={3} id={4}", S.dst.Hwnd, srcHwnd, reg.hr, reg.id)
    if (S.thumbId)
        LogF("DwmUpdateThumbnailProperties hr={1}", DwmUpdateThumbnail(S.thumbId, 10, 10, 410, 310, 255, 1))
}

Sample(name) {
    global S
    pre := S.counter
    prePaint := S.paintCount
    preTick := A_TickCount
    Shot(name, S.shotX, S.shotY, 400, 300)
    LogF("SAMPLE {1}: counterBefore={2} counterAfter={3} paintDelta={4} eraseTotal={5} tickBefore={6} tickAfter={7}"
        , name, pre, S.counter, (S.paintCount - prePaint), S.eraseCount, preTick, A_TickCount)
}

PhaseSelfOnscreen() {
    global S
    LogF("--- P1 SELF onscreen (control) ---")
    Sleep(1500)
    p0 := S.paintCount
    Sample("T_on1")
    Sleep(1200)
    Sample("T_on2")
    WinGetPos(&x, &y, &w, &h, "ahk_id " S.src.Hwnd)
    LogF("P1 state pos={1},{2} {3}x{4} visible={5} paintDelta={6} eraseTotal={7}", x, y, w, h
        , IsWinVisible(S.src.Hwnd), (S.paintCount - p0), S.eraseCount)
    ShotTargetWindow("T_on_target")
    WinShot("T_on_src", S.src.Hwnd)
}

PhaseSelfParked() {
    global S
    LogF("--- P2 SELF parked fully off-screen ---")
    WinGetPos(&x, &y, &w, &h, "ahk_id " S.src.Hwnd)
    WinMove(S.parkX, S.parkY, w, h, "ahk_id " S.src.Hwnd)
    Sleep(1200)
    WinGetPos(&px, &py, &pw, &ph, "ahk_id " S.src.Hwnd)
    p0 := S.paintCount
    LogF("P2 parked pos={1},{2} {3}x{4} visible={5} iconic={6}", px, py, pw, ph
        , IsWinVisible(S.src.Hwnd), IsWinIconic(S.src.Hwnd))
    Sample("T_off1")
    Sleep(1200)
    Sample("T_off2")
    Sleep(1200)
    Sample("T_off3")
    Sleep(1200)
    Sample("T_off4")
    LogF("P2 paintDelta={1} eraseTotal={2}", (S.paintCount - p0), S.eraseCount)
    ShotTargetWindow("T_off_target")
    WinShot("T_off_src", S.src.Hwnd)
}

PhaseSelfForceRedraw() {
    global S
    LogF("--- P3 SELF parked + in-process RedrawWindow forced repaint each tick ---")
    S.forceRedraw := true
    Sleep(1600)
    p0 := S.paintCount
    Sample("T_force1")
    Sleep(1200)
    Sample("T_force2")
    Sleep(1200)
    Sample("T_force3")
    Sleep(1200)
    Sample("T_force4")
    S.forceRedraw := false
    LogF("P3 paintDelta={1} eraseTotal={2}", (S.paintCount - p0), S.eraseCount)
    ShotTargetWindow("T_force_target")
}

PhaseSelfPartial() {
    global S
    LogF("--- P4 SELF partially visible: 8px sliver, then 1px sliver ---")
    WinGetPos(&x, &y, &w, &h, "ahk_id " S.src.Hwnd)
    WinMove(S.sliverX, S.parkY, w, h, "ahk_id " S.src.Hwnd)
    Sleep(1400)
    p0 := S.paintCount
    Sample("T_p8_1")
    Sleep(1200)
    Sample("T_p8_2")
    Sleep(1200)
    Sample("T_p8_3")
    LogF("P4 sliver8 paintDelta={1} pos={2},{3} visible={4}", (S.paintCount - p0), S.sliverX
        , S.parkY, IsWinVisible(S.src.Hwnd))
    WinMove(S.sliver1X, S.parkY, w, h, "ahk_id " S.src.Hwnd)
    Sleep(1400)
    p0 := S.paintCount
    Sample("T_p1_1")
    Sleep(1200)
    Sample("T_p1_2")
    LogF("P4 sliver1 paintDelta={1} pos={2},{3} visible={4}", (S.paintCount - p0), S.sliver1X
        , S.parkY, IsWinVisible(S.src.Hwnd))
    ShotTargetWindow("T_partial_target")
}

PhaseAnim() {
    global S
    LogF("--- P5 EXTERNAL process animated window ---")
    ; park the self source far away so it does not matter any more
    WinMove(S.parkX, S.parkY, 424, 364, "ahk_id " S.src.Hwnd)
    h := LaunchAnim()
    if (!h) {
        LogF("P5 SKIP: anim helper failed")
        return
    }
    S.animHwnd := h
    RegisterThumb(h)
    Sleep(1500)
    Sample("X_on1")
    Sleep(1200)
    Sample("X_on2")
    ShotTargetWindow("X_on_target")

    WinGetPos(&ax, &ay, &aw, &ah, "ahk_id " h)
    WinMove(S.parkX, S.parkY, aw, ah, "ahk_id " h)
    Sleep(1300)
    WinGetPos(&px, &py, &pw, &ph, "ahk_id " h)
    LogF("P5 anim parked pos={1},{2} {3}x{4} visible={5}", px, py, pw, ph, IsWinVisible(h))
    Sample("X_off1")
    Sleep(1200)
    Sample("X_off2")
    Sleep(1200)
    Sample("X_off3")
    ShotTargetWindow("X_off_target")
    WinShot("X_off_src", h)

    ; cross-process forced repaint: this is what an implementation could do to parked windows
    LogF("P5 forcing cross-process RedrawWindow on anim hwnd={1}", h)
    idx := 1
    Loop 3 {
        DllCall("user32\RedrawWindow", "Ptr", h, "Ptr", 0, "Ptr", 0, "UInt", 0x1 | 0x100 | 0x80)
        Sleep(800)
        Sample("X_force" . idx)
        idx += 1
    }
    ShotTargetWindow("X_force_target")

    WinMove(S.sliverX, S.parkY, aw, ah, "ahk_id " h)
    Sleep(1400)
    LogF("P5 anim sliver8 pos={1},{2} visible={3}", S.sliverX, S.parkY, IsWinVisible(h))
    Sample("X_part1")
    Sleep(1200)
    Sample("X_part2")
    ShotTargetWindow("X_partial_target")

    try WinClose("ahk_id " h)
    Sleep(600)
    S.animHwnd := 0
}

PhaseNotepad() {
    global S
    LogF("--- P6 Notepad (real Win32 app) with WM_SETTEXT edit changes ---")
    baseline := WinGetList("ahk_exe notepad.exe")
    try
        Run("notepad.exe")
    catch as e
        LogF("P6 notepad launch threw: {1}", e.Message)
    np := 0
    endTick := A_TickCount + 12000
    Loop {
        Sleep(250)
        try {
            for h in WinGetList("ahk_exe notepad.exe")
                if (IsWinVisible(h) && !ContainsHwnd(baseline, h) && SafeTitle(h) != "") {
                    np := h
                    break
                }
        }
        if (np || A_TickCount > endTick)
            break
    }
    if (!np) {
        LogF("P6 SKIP: no new notepad window")
        return
    }
    S.notepadHwnd := np
    LogF("P6 notepad hwnd={1} pid={2} class={3} title={4}", np, SafePid(np), SafeClass(np)
        , SafeTitle(np))
    WinMove(1200, 300, 900, 600, "ahk_id " np)
    Sleep(700)
    ; enumerate child controls
    S.childList := []
    cb := CallbackCreate(EnumChildrenCb)
    DllCall("user32\EnumChildWindows", "Ptr", np, "Ptr", cb, "Ptr", 0)
    CallbackFree(cb)
    edit := 0
    for k in S.childList {
        cls := SafeClass(k)
        LogF("P6 notepad child hwnd={1} class={2}", k, cls)
        if (!edit && (InStr(cls, "Edit") || InStr(cls, "Ric")))
            edit := k
    }
    if (!edit) {
        LogF("P6 SKIP: no edit child found")
        try WinClose("ahk_id " np)
        Sleep(600)
        S.notepadHwnd := 0
        return
    }
    S.notepadEdit := edit
    LogF("P6 notepad edit hwnd={1}", edit)
    RegisterThumb(np)
    Sleep(1000)
    SetEditText("A")
    Sleep(300)
    Sample("N_on1")
    Sleep(900)
    SetEditText("B")
    Sleep(300)
    Sample("N_on2")
    ShotTargetWindow("N_on_target")

    WinGetPos(&nx, &ny, &nw, &nh, "ahk_id " np)
    WinMove(S.parkX, S.parkY, nw, nh, "ahk_id " np)
    Sleep(1200)
    LogF("P6 notepad parked pos={1},{2} visible={3}", S.parkX, S.parkY, IsWinVisible(np))
    SetEditText("A")
    Sleep(300)
    Sample("N_off1")
    Sleep(900)
    SetEditText("B")
    Sleep(300)
    Sample("N_off2")
    Sleep(900)
    SetEditText("A")
    Sleep(300)
    Sample("N_off3")
    ShotTargetWindow("N_off_target")
    WinShot("N_off_src", np)

    LogF("P6 forcing cross-process RedrawWindow on notepad hwnd={1}", np)
    idx := 1
    Loop 2 {
        DllCall("user32\RedrawWindow", "Ptr", np, "Ptr", 0, "Ptr", 0, "UInt", 0x1 | 0x100 | 0x80)
        SetEditText((Mod(idx, 2) = 1) ? "A" : "B")
        Sleep(900)
        Sample("N_force" . idx)
        idx += 1
    }

    WinGetPos(&nx2, &ny2, &nw2, &nh2, "ahk_id " np)
    WinMove(S.sliverX, S.parkY, nw2, nh2, "ahk_id " np)
    Sleep(1400)
    SetEditText("A")
    Sleep(300)
    Sample("N_part1")
    Sleep(900)
    SetEditText("B")
    Sleep(300)
    Sample("N_part2")
    ShotTargetWindow("N_partial_target")

    try WinClose("ahk_id " np)
    Sleep(800)
    gone := 1
    try
        gone := WinExist("ahk_id " np) ? 0 : 1
    if (!gone) {
        LogF("P6 notepad still alive after WinClose; WinKill")
        try WinKill("ahk_id " np)
        Sleep(500)
    }
    S.notepadHwnd := 0
    S.notepadEdit := 0
}

EnumChildrenCb(hChild, lParam) {
    global S
    S.childList.Push(hChild)
    return 1
}

SetEditText(which) {
    global S
    if (!S.notepadEdit)
        return
    txt := (which = "A") ? S.textA : S.textB
    DllCall("user32\SendMessageW", "Ptr", S.notepadEdit, "UInt", 0x000C, "Ptr", 0, "Str", txt, "Ptr")
}

LaunchAnim() {
    global S
    cmd := Format('"{1}" /ErrorStdOut "{2}\anim.ahk"', A_AhkPath, S.scriptDir)
    try
        Run(cmd)
    catch as e
        LogF("LaunchAnim FAIL: {1}", e.Message)
    h := 0
    endTick := A_TickCount + 8000
    Loop {
        Sleep(150)
        try {
            for w in WinGetList("ahk_exe AutoHotkey64.exe")
                if (SafeTitle(w) = "AHK_Spike_Anim") {
                    h := w
                    break
                }
        }
        if (h || A_TickCount > endTick)
            break
    }
    LogF("LaunchAnim hwnd={1} pid={2}", h, h ? SafePid(h) : 0)
    return h
}

; --- shared helpers --------------------------------------------------------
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

LogF(fmt, args*) {
    global S
    try {
        fh := FileOpen(S.logPath, "a", "UTF-8")
        fh.Write("[" . A_TickCount . "] " . Format(fmt, args*) . "`n")
        fh.Close()
    }
}

Spike3OnError(err, mode) {
    LogF("ONERROR mode={1} what={2} extra={3} line={4} msg={5}", mode, err.What, err.Extra
        , err.Line, err.Message)
    Cleanup3()
    try ExitApp(1)
}

Cleanup3() {
    global S
    if (S.cleaned)
        return
    S.cleaned := true
    try SetTimer(TickSource, 0)
    if (S.thumbId) {
        try DwmUnregisterThumbnail(S.thumbId)
        S.thumbId := 0
    }
    if (S.notepadHwnd) {
        try {
            if WinExist("ahk_id " S.notepadHwnd)
                WinClose("ahk_id " S.notepadHwnd)
        }
        Sleep(300)
        S.notepadHwnd := 0
    }
    if (S.animHwnd) {
        try {
            if WinExist("ahk_id " S.animHwnd)
                WinClose("ahk_id " S.animHwnd)
        }
        S.animHwnd := 0
    }
    for g in S.guis {
        try g.Destroy()
    }
    S.guis := []
    LogF("cleanup3 done")
}



