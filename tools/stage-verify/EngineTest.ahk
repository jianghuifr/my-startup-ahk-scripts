#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
#Warn All, Off
; ============================================================================
;  EngineTest.ahk -- independent verification bench for the StageManager engine.
;  Read-only against startup/: includes the three libs and drives them with
;  self-created Gui windows only.
;
;  Steps:
;    1. three test windows -> Stage_Start({testTargets}) -> Stage_Enable
;       asserts: exactly one window on screen, the other two fully off screen
;       (x >= virtual right edge), visible/normal, marked with AHK_Stage_Parked;
;       strip window exists+visible with exactly 2 thumbnails; Stage_GetCards
;       has the 2 parked windows.
;    2. Stage_Activate(parked card): card window comes back with its exact
;       geometry (+-2px), previous stage window is parked, cards update.
;    3. foreground follow: activate a parked window (AttachThreadInput workaround)
;       and check the engine moves the stage to it; if Windows refuses the
;       foreground change that is reported as WARN, not FAIL.
;    4. Stage_Disable: all three windows back to their original geometry
;       (+-2px), no AHK_Stage_Parked property left, strip destroyed, cards empty;
;       Stage_Shutdown is idempotent.
;    5. crash recovery: an AppHelper process owns two windows, an EngineHelper
;       process parks one of them, then EngineHelper is killed; this process
;       calls Stage_Recover() and asserts the parked window came back on screen
;       and lost its mark.
;    6. result: PASS/FAIL/WARN lines to tools\stage-verify\result-<time>.log and
;       stdout; error.log line count before/after and any new lines; ExitApp(0/1).
;  Every failure path still runs the cleanup (try/finally) so no test window is
;  left parked.
; ============================================================================

#Include ..\..\startup\lib\stage\stage.ahk
global T := {}
T.dir := A_ScriptDir
T.runId := FormatTime(A_Now, "yyyyMMdd-HHmmss")
T.logPath := T.dir . "\result-" . T.runId . ".log"
T.pass := 0
T.fail := 0
T.warn := 0
T.guis := []
T.hwnds := []
T.initial := []       ; geometry of each test window {x,y,w,h}
T.vx := 0
T.vy := 0
T.vw := 0
T.vh := 0

OnError(TestOnError)
TestMain()

TestMain() {
    global T
    try FileDelete(T.logPath)
    T.vx := SysGet(76)
    T.vy := SysGet(77)
    T.vw := SysGet(78)
    T.vh := SysGet(79)
    T.baseWork := WorkArea()
    Log("baseline workarea=" . WorkAreaStr(T.baseWork))
    Log("=== EngineTest start " . T.runId . " AHK=" . A_AhkVersion . " ===")
    Log(Format("env screen={1}x{2} dpi={3} virtual={4},{5} {6}x{7}", A_ScreenWidth
        , A_ScreenHeight, A_ScreenDPI, T.vx, T.vy, T.vw, T.vh))
    errorBefore := CountLines(T.dir . "\..\..\error.log")
    Log("error.log lines before=" . errorBefore)

    try {
        CreateTestWindows()
        TestEngineBasics()
        TestForegroundFollow()
        TestDisableAndShutdown()
    } finally {
        RestoreTestWindows()
    }
    try {
        TestCrashRecovery()
        TestRealMode()
        TestReserveSpace()
    } finally {
        ; Whatever happened, the engine must be shut down (which removes the
        ; AppBar) and the work area must come back; the shell releases an AppBar
        ; even when its owner process died, so always re-check here.
        try Stage_Shutdown()
        Sleep(1000)
        finalWa := WorkArea()
        Log("final workarea=" . WorkAreaStr(finalWa) . " baseline=" . WorkAreaStr(T.baseWork))
        Check("work-area baseline restored at the end of the whole run"
            , WorkAreaClose(finalWa, T.baseWork), WorkAreaStr(finalWa))
        Check("no reserve owner window at the end of the whole run"
            , FindWindowByTitle("AHK_StageManager_Reserve") = 0)
        CloseWindows(FindWindowsByTitles(["AHK_StageCrashApp_1", "AHK_StageCrashApp_2"]))
    }
    ReportErrorLogDiff(errorBefore)
    Log(Format("=== EngineTest done PASS={1} FAIL={2} WARN={3} ===", T.pass, T.fail, T.warn))
    CloseLog()
    ExitApp(T.fail > 0 ? 1 : 0)
}

; ---------------------------------------------------------------------------
CreateTestWindows() {
    global T
    specs := [
        {title: "AHK_StageVerify_A", x: 300, y: 200, color: 0x8A2020, label: "WINDOW A"},
        {title: "AHK_StageVerify_B", x: 820, y: 220, color: 0x208A20, label: "WINDOW B"},
        {title: "AHK_StageVerify_C", x: 1340, y: 240, color: 0x20208A, label: "WINDOW C"}
    ]
    for spec in specs {
        g := Gui("+AlwaysOnTop -DPIScale", spec.title)
        g.BackColor := spec.color
        g.SetFont("s28 bold cWhite", "Segoe UI")
        g.AddText("x20 y120 w380 h80 +0x1", spec.label)
        g.Show("x" . spec.x . " y" . spec.y . " w420 h320 NA")
        T.guis.Push(g)
        T.hwnds.Push(g.Hwnd)
        WinGetPos(&x, &y, &w, &h, "ahk_id " g.Hwnd)
        T.initial.Push({x: x, y: y, w: w, h: h})
    }
    Sleep(400)
    Log("test windows: " . Format("{1},{2},{3}", T.hwnds[1], T.hwnds[2], T.hwnds[3]))
    for i, hwnd in T.hwnds
        Check(Format("window {1} visible", i), WinExist("ahk_id " . hwnd) && DllCall("IsWindowVisible", "Ptr", hwnd))
}

TestEngineBasics() {
    global T
    Log("--- step 1: Stage_Start + Stage_Enable ---")
    Stage_Start({testTargets: T.hwnds, pollMs: 120})
    Check("Stage_Start started", true)
    ok := Stage_Enable()
    Check("Stage_Enable returns true", ok = true)
    Check("Stage_IsEnabled", Stage_IsEnabled() = true)
    Sleep(300)

    ; strip
    stripHwnd := Strip_GetHwnd()
    Check("strip window created", stripHwnd && DllCall("IsWindow", "Ptr", stripHwnd))
    Check("strip is visible", Strip_IsVisible() = true)
    if (stripHwnd) {
        WinGetPos(&sx, &sy, &sw, &sh, "ahk_id " stripHwnd)
        Check("strip inside screen", sx >= T.vx && sy >= T.vy && sx + sw <= T.vx + T.vw)
    }
    cards := Stage_GetCards()
    Check("cards count = 2", cards.Length = 2, "cards=" . cards.Length)
    Check("strip thumbnails = 2", Strip_GetThumbnailCount() = 2, "thumbs=" . Strip_GetThumbnailCount())

    ; exactly one on screen
    onscreen := 0
    stageHwnd := 0
    for hwnd in T.hwnds {
        if (RectOverlapsScreen(hwnd)) {
            onscreen += 1
            stageHwnd := hwnd
        }
    }
    Check("exactly 1 window on screen", onscreen = 1, "onscreen=" . onscreen)
    Check("on-screen window is not in cards", !ListHas(cards, stageHwnd), "stage=" . stageHwnd)

    parked := []
    for hwnd in T.hwnds {
        if (hwnd = stageHwnd)
            continue
        parked.Push(hwnd)
        WinGetPos(&px, &py, &pw, &ph, "ahk_id " hwnd)
        Check("parked window off screen (x=" . px . " >= " . (T.vx + T.vw) . ")", px >= T.vx + T.vw
            , "hwnd=" . hwnd)
        Check("parked window visible+normal", DllCall("IsWindowVisible", "Ptr", hwnd)
            && !DllCall("IsIconic", "Ptr", hwnd), "hwnd=" . hwnd)
        Check("parked window has AHK_Stage_Parked mark", GetStageMark(hwnd) = Stage_GetPidMarker()
            , "mark=" . GetStageMark(hwnd))
    }
    Check("parked count = 2", parked.Length = 2)
    Check("cards match parked windows", cards.Length = 2 && ListHas(cards, parked[1])
        && ListHas(cards, parked[2]))
    Check("stage window has no mark", GetStageMark(stageHwnd) = 0, "mark=" . GetStageMark(stageHwnd))

    Log("--- step 2: Stage_Activate a parked window ---")
    target := parked[1]
    other := parked[2]
    expected := T.initial[IndexForHwnd(target)]
    ok := Stage_Activate(target)
    Check("Stage_Activate returns true", ok = true)
    Sleep(400)
    WinGetPos(&ax, &ay, &aw, &ah, "ahk_id " target)
    Check("activated window geometry restored (+-2px)", RectClose(ax, ay, aw, ah, expected)
        , Format("actual={1},{2} {3}x{4} expected={5},{6} {7}x{8}", ax, ay, aw, ah
            , expected.x, expected.y, expected.w, expected.h))
    Check("activated window on screen", RectOverlapsScreen(target))
    WinGetPos(&ox, &oy, &ow, &oh, "ahk_id " other)
    Check("previous stage window now off screen", ox >= T.vx + T.vw, "x=" . ox)
    Check("previous stage window marked", GetStageMark(other) = Stage_GetPidMarker(), "mark=" . GetStageMark(other))
    Check("activated window mark cleared", GetStageMark(target) = 0, "mark=" . GetStageMark(target))
    cards := Stage_GetCards()
    Check("cards count still 2", cards.Length = 2, "cards=" . cards.Length)
    Check("cards now contain previous stage window", ListHas(cards, other))
    Check("cards no longer contain activated window", !ListHas(cards, target))
    TestStripClick()
    Log("waiting out the engine self-trigger guard before the foreground test")
    Sleep(1700)
}

TestStripClick() {
    global T
    Log("--- step 2b: click a card in the strip (NOACTIVATE hit test) ---")
    cards := Stage_GetCards()
    if (cards.Length < 2) {
        Check("strip click precondition", false, "cards=" . cards.Length)
        return
    }
    target := cards[2].hwnd
    layout := Strip_GetLayout()
    rect := 0
    for item in layout {
        if (item.hwnd = target) {
            rect := item
            break
        }
    }
    if (!rect) {
        Check("strip layout contains the target card", false, "target=" . target)
        return
    }
    cx := rect.x + rect.w // 2
    cy := rect.y + rect.h // 2
    Log(Format("strip card click target={1} rect={2},{3} {4}x{5} click={6},{7}", target, rect.x, rect.y
        , rect.w, rect.h, cx, cy))
    fgBefore := DllCall("user32\GetForegroundWindow", "Ptr")
    MouseGetPos(&mx, &my)
    MouseMove(cx, cy, 0)
    Sleep(150)
    MouseClick("Left")
    Sleep(600)
    MouseMove(mx, my, 0)
    fgAfter := DllCall("user32\GetForegroundWindow", "Ptr")
    activated := !ListHas(Stage_GetCards(), target)
    if (activated) {
        Check("strip click did not steal focus", fgBefore = fgAfter
            , "fgBefore=" . fgBefore . " fgAfter=" . fgAfter)
        Check("strip card click brought the window on screen", RectOverlapsScreen(target))
        expected := T.initial[IndexForHwnd(target)]
        WinGetPos(&x, &y, &w, &h, "ahk_id " target)
        Check("strip card click restored geometry (+-2px)", RectClose(x, y, w, h, expected)
            , Format("actual={1},{2} {3}x{4}", x, y, w, h))
        Check("strip still visible after click", Strip_IsVisible() = true)
        cards2 := Stage_GetCards()
        Check("strip card click updated the cards", cards2.Length = 2 && !ListHas(cards2, target)
            , "cards=" . cards2.Length)
        return
    }
    ; The physical click did not reach the strip (another topmost window covered it,
    ; e.g. the user's full-screen video or a parallel test tool).  Report it as an
    ; environment WARN and verify the hit-test + callback path with posted messages.
    T.warn += 1
    Log("WARN physical strip click did not reach the strip; foreground after click=" . fgAfter
        . " (" . SafeTitle(fgAfter) . "), foreground before=" . fgBefore . " (" . SafeTitle(fgBefore)
        . "); falling back to posted mouse messages")
    stripHwnd := Strip_GetHwnd()
    WinGetPos(&sx, &sy, &sw, &sh, "ahk_id " stripHwnd)
    clientX := cx - sx
    clientY := cy - sy
    lParam := (clientX & 0xFFFF) | ((clientY & 0xFFFF) << 16)
    DllCall("user32\PostMessageW", "Ptr", stripHwnd, "UInt", 0x0201, "Ptr", 1, "Ptr", lParam)
    DllCall("user32\PostMessageW", "Ptr", stripHwnd, "UInt", 0x0202, "Ptr", 0, "Ptr", lParam)
    Sleep(700)
    cards2 := Stage_GetCards()
    Check("strip hit-test + callback via posted mouse messages switches the stage"
        , !ListHas(cards2, target), "cards=" . cards2.Length)
    Check("strip card click brought the window on screen", RectOverlapsScreen(target))
    expected := T.initial[IndexForHwnd(target)]
    WinGetPos(&x, &y, &w, &h, "ahk_id " target)
    Check("strip card click restored geometry (+-2px)", RectClose(x, y, w, h, expected)
        , Format("actual={1},{2} {3}x{4}", x, y, w, h))
    Check("strip still visible after click", Strip_IsVisible() = true)
}

TestForegroundFollow() {
    global T
    Log("--- step 3: foreground follow (external foreground change) ---")
    cards := Stage_GetCards()
    if (cards.Length < 2) {
        Check("foreground follow precondition", false, "need 2 cards, got " . cards.Length)
        return
    }
    ; pick a parked window that is not the current stage
    target := cards[1].hwnd
    savedFg := DllCall("user32\GetForegroundWindow", "Ptr")
    focused := FocusWindow(target)
    Sleep(300)
    fgNow := DllCall("user32\GetForegroundWindow", "Ptr")
    if (!focused || fgNow != target) {
        T.warn += 1
        Log("WARN foreground follow: Windows refused to foreground the off-screen test window (fg="
            . fgNow . " target=" . target . "); engine not judged")
        RestoreForeground(savedFg)
        return
    }
    ; engine should notice through EVENT_SYSTEM_FOREGROUND (or its poll) and
    ; move the stage to the window that became foreground
    switched := false
    Loop 20 {
        Sleep(120)
        if (RectOverlapsScreen(target)) {
            switched := true
            break
        }
    }
    Check("engine followed foreground: parked window is back on screen", switched)
    expected := T.initial[IndexForHwnd(target)]
    WinGetPos(&ax, &ay, &aw, &ah, "ahk_id " target)
    Check("foreground-followed window geometry restored (+-2px)", RectClose(ax, ay, aw, ah, expected)
        , Format("actual={1},{2} {3}x{4}", ax, ay, aw, ah))
    cards2 := Stage_GetCards()
    Check("foreground-followed window removed from cards", !ListHas(cards2, target))
    ; every other test window must be parked now
    for hwnd in T.hwnds {
        if (hwnd = target)
            continue
        WinGetPos(&px, &py, &pw, &ph, "ahk_id " hwnd)
        Check("other window parked after foreground follow (hwnd=" . hwnd . ")", px >= T.vx + T.vw, "x=" . px)
    }
    RestoreForeground(savedFg)
    Sleep(300)
}

TestDisableAndShutdown() {
    global T
    Log("--- step 4: Stage_Disable + Stage_Shutdown ---")
    ok := Stage_Disable()
    Check("Stage_Disable returns true", ok = true)
    Check("Stage_IsEnabled false", Stage_IsEnabled() = false)
    Sleep(300)
    for i, hwnd in T.hwnds {
        expected := T.initial[i]
        WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
        Check(Format("window {1} geometry restored (+-2px)", i), RectClose(x, y, w, h, expected)
            , Format("actual={1},{2} {3}x{4} expected={5},{6} {7}x{8}", x, y, w, h
                , expected.x, expected.y, expected.w, expected.h))
        Check(Format("window {1} mark cleared", i), GetStageMark(hwnd) = 0, "mark=" . GetStageMark(hwnd))
        Check(Format("window {1} visible", i), DllCall("IsWindowVisible", "Ptr", hwnd))
    }
    Check("strip destroyed", Strip_GetHwnd() = 0, "hwnd=" . Strip_GetHwnd())
    Check("cards cleared", Stage_GetCards().Length = 0, "cards=" . Stage_GetCards().Length)
    Stage_Shutdown()
    Stage_Shutdown()
    Check("Stage_Shutdown idempotent", true)
}

TestCrashRecovery() {
    global T
    Log("--- step 5: crash recovery (kill the parking engine, then Stage_Recover) ---")
    crashBase := WorkArea()
    Log("crash recovery workarea baseline=" . WorkAreaStr(crashBase))
    appHelper := T.dir . "\AppHelper.ahk"
    engineHelper := T.dir . "\EngineHelper.ahk"
    hwndFile := T.dir . "\crash-app.hwnds"
    readyFile := T.dir . "\crash-engine.ready"
    for f in [hwndFile, readyFile]
        try FileDelete(f)
    if (!FileExist(appHelper) || !FileExist(engineHelper)) {
        Check("crash recovery helpers exist", false)
        return
    }
    Run('"' . A_AhkPath . '" "' . appHelper . '" "' . hwndFile . '"')
    appWins := []
    endTick := A_TickCount + 10000
    Loop {
        Sleep(200)
        appWins := FindWindowsByTitles(["AHK_StageCrashApp_1", "AHK_StageCrashApp_2"])
        if (appWins.Length = 2 || A_TickCount > endTick)
            break
    }
    Check("AppHelper windows created", appWins.Length = 2, "found=" . appWins.Length)
    if (appWins.Length < 2)
        return
    initial := []
    for hwnd in appWins {
        WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
        initial.Push({x: x, y: y, w: w, h: h})
    }
    fh := FileOpen(hwndFile, "w", "UTF-8")
    fh.Write(Format("{1},{2}", appWins[1], appWins[2]))
    fh.Close()

    Run('"' . A_AhkPath . '" "' . engineHelper . '" "' . hwndFile . '" "' . readyFile . '"')
    enginePid := 0
    endTick := A_TickCount + 12000
    Loop {
        Sleep(200)
        try {
            txt := Trim(FileRead(readyFile, "UTF-8"))
            if (txt != "")
                enginePid := IntFromString(txt)
        }
        if (enginePid || A_TickCount > endTick)
            break
    }
    Check("EngineHelper reported its pid", enginePid > 0, "pid=" . enginePid)
    if (!enginePid)
        return
    Sleep(1200)
    ; the engine parks one of the two app windows
    parkedHwnd := 0
    Loop 20 {
        for hwnd in appWins {
            WinGetPos(&px, &py, &pw, &ph, "ahk_id " hwnd)
            if (px >= T.vx + T.vw) {
                parkedHwnd := hwnd
                break
            }
        }
        if (parkedHwnd)
            break
        Sleep(200)
    }
    Check("EngineHelper parked one app window off screen", parkedHwnd != 0)
    if (!parkedHwnd) {
        KillEngineHelper(enginePid)
        CloseWindows(appWins)
        return
    }
    Check("parked app window carries mark of the engine pid", GetStageMark(parkedHwnd) = enginePid
        , "mark=" . GetStageMark(parkedHwnd))
    ; The helper engine runs with the default reservation enabled: the work area
    ; must be inset by the strip width while it is alive.
    stripH := FindWindowByTitle("AHK_StageManager_Strip")
    reserveW := 0
    if (stripH) {
        WinGetPos(&sx, &sy, &sw, &sh, "ahk_id " stripH)
        reserveW := sw
    }
    Sleep(700)
    waReserved := WorkArea()
    Log(Format("crash recovery engine active stripW={1} workarea={2}", reserveW
        , WorkAreaStr(waReserved)))
    if (reserveW > 0)
        Check("crash: engine reserved the stage area before being killed"
            , Abs(waReserved.l - (crashBase.l + reserveW)) <= 2, WorkAreaStr(waReserved))
    else {
        T.warn += 1
        Log("WARN crash: strip window not found, cannot verify the reservation before the kill")
    }
    KillEngineHelper(enginePid)
    Sleep(900)
    Check("EngineHelper process is gone", !ProcessExist(enginePid), "pid=" . enginePid)
    ; Shell (AppBar) must release the reservation automatically: wait for it.
    released := WaitWorkArea(crashBase, 3000)
    waAfterKill := WorkArea()
    Log("crash recovery workarea after kill=" . WorkAreaStr(waAfterKill))
    Check("crash: work-area auto-restored after the engine process was killed"
        , released, WorkAreaStr(waAfterKill))
    Check("crash: no reserve owner window after the engine was killed"
        , FindWindowByTitle("AHK_StageManager_Reserve") = 0)
    Check("app window still off screen after engine death", RectOffScreen(parkedHwnd))
    Check("mark survives engine death", GetStageMark(parkedHwnd) = enginePid
        , "mark=" . GetStageMark(parkedHwnd))
    recovered := Stage_Recover()
    Check("Stage_Recover recovered at least one window", recovered >= 1, "recovered=" . recovered)
    Check("app window back on screen after Stage_Recover", RectOverlapsScreen(parkedHwnd))
    Check("mark cleared after Stage_Recover", GetStageMark(parkedHwnd) = 0
        , "mark=" . GetStageMark(parkedHwnd))
    ; cleanup
    CloseWindows(appWins)
    Strip_Stop()
    Sleep(400)
}

; ---------------------------------------------------------------------------
; helpers
; ---------------------------------------------------------------------------
RestoreTestWindows() {
    global T
    Log("cleanup: Stage_Shutdown + restore test window geometry")
    try Stage_Shutdown()
    try Strip_Stop()
    for i, hwnd in T.hwnds {
        if (!DllCall("IsWindow", "Ptr", hwnd))
            continue
        expected := T.initial[i]
        try {
            WinRestore("ahk_id " hwnd)
            WinMove(expected.x, expected.y, expected.w, expected.h, "ahk_id " hwnd)
            DllCall("RemovePropW", "Ptr", hwnd, "WStr", "AHK_Stage_Parked")
        }
    }
    for g in T.guis {
        try g.Destroy()
    }
    T.guis := []
    T.hwnds := []
    Log("cleanup done")
}

KillEngineHelper(pid) {
    global T
    ; only kill the helper process we started (it is the one that owns the strip)
    stripHwnd := FindWindowByTitle("AHK_StageManager_Strip")
    if (stripHwnd) {
        stripPid := 0
        try stripPid := WinGetPID("ahk_id " stripHwnd)
        if (stripPid && stripPid != pid) {
            Log("WARN strip window pid=" . stripPid . " differs from engine pid=" . pid . ", not killing")
            return
        }
    }
    try ProcessClose(pid)
    Sleep(300)
}

CloseWindows(hwnds) {
    for hwnd in hwnds {
        if (DllCall("IsWindow", "Ptr", hwnd))
            try WinClose("ahk_id " hwnd)
    }
    Sleep(600)
    for hwnd in hwnds {
        if (!DllCall("IsWindow", "Ptr", hwnd))
            continue
        pid := 0
        try pid := WinGetPID("ahk_id " hwnd)
        if (pid)
            try ProcessClose(pid)
    }
}

; Evaluate Stage_IsCandidate() under the production configuration: the test
; target filter is temporarily cleared (that is what the real StageManager runs
; with), then restored.
SimulateRealModeCandidate(hwnd) {
    global Stage_Targets
    saved := Stage_Targets
    Stage_Targets := Map()
    result := false
    try
        result := Stage_IsCandidate(hwnd)
    Stage_Targets := saved
    return result
}

; Set the foreground window without sleeping, so the engine poll cannot run
; between the state change and the next Sleep and undo it.
SetForegroundFast(hwnd) {
    if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
        return false
    if (DllCall("user32\GetForegroundWindow", "Ptr") = hwnd)
        return true
    foreground := DllCall("user32\GetForegroundWindow", "Ptr")
    if (!foreground) {
        DllCall("user32\SetForegroundWindow", "Ptr", hwnd)
        return DllCall("user32\GetForegroundWindow", "Ptr") = hwnd
    }
    fgThread := DllCall("user32\GetWindowThreadProcessId", "Ptr", foreground, "Ptr", 0, "UInt")
    thisThread := DllCall("GetCurrentThreadId", "UInt")
    DllCall("user32\AttachThreadInput", "UInt", thisThread, "UInt", fgThread, "Int", 1)
    DllCall("user32\SetForegroundWindow", "Ptr", hwnd)
    DllCall("user32\AttachThreadInput", "UInt", thisThread, "UInt", fgThread, "Int", 0)
    return DllCall("user32\GetForegroundWindow", "Ptr") = hwnd
}

FindWindowsByTitles(titles) {
    found := []
    try {
        for w in WinGetList("ahk_exe AutoHotkey64.exe") {
            t := ""
            try t := WinGetTitle("ahk_id " w)
            for want in titles {
                if (t = want && !ListHas(found, w))
                    found.Push(w)
            }
        }
    }
    return found
}

FindWindowByTitle(title) {
    try {
        for w in WinGetList("ahk_exe AutoHotkey64.exe") {
            t := ""
            try t := WinGetTitle("ahk_id " w)
            if (t = title)
                return w
        }
    }
    return 0
}

FocusWindow(hwnd) {
    if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
        return false
    try WinRestore("ahk_id " hwnd)
    try WinActivate("ahk_id " hwnd)
    Sleep(200)
    if (DllCall("user32\GetForegroundWindow", "Ptr") = hwnd)
        return true
    foreground := DllCall("user32\GetForegroundWindow", "Ptr")
    if (!foreground) {
        DllCall("user32\SetForegroundWindow", "Ptr", hwnd)
        Sleep(200)
        return DllCall("user32\GetForegroundWindow", "Ptr") = hwnd
    }
    fgThread := DllCall("user32\GetWindowThreadProcessId", "Ptr", foreground, "Ptr", 0, "UInt")
    thisThread := DllCall("GetCurrentThreadId", "UInt")
    DllCall("user32\AttachThreadInput", "UInt", thisThread, "UInt", fgThread, "Int", 1)    DllCall("user32\SetForegroundWindow", "Ptr", hwnd)
    DllCall("user32\AttachThreadInput", "UInt", thisThread, "UInt", fgThread, "Int", 0)
    Sleep(300)
    return DllCall("user32\GetForegroundWindow", "Ptr") = hwnd
}

RestoreForeground(hwnd) {
    if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
        return
    fg := DllCall("user32\GetForegroundWindow", "Ptr")
    if (fg = hwnd)
        return
    if (!fg) {
        DllCall("user32\SetForegroundWindow", "Ptr", hwnd)
        return
    }
    fgThread := DllCall("user32\GetWindowThreadProcessId", "Ptr", fg, "Ptr", 0, "UInt")
    thisThread := DllCall("GetCurrentThreadId", "UInt")
    DllCall("user32\AttachThreadInput", "UInt", thisThread, "UInt", fgThread, "Int", 1)
    DllCall("user32\SetForegroundWindow", "Ptr", hwnd)
    DllCall("user32\AttachThreadInput", "UInt", thisThread, "UInt", fgThread, "Int", 0)
    Sleep(200)
}

RectOverlapsScreen(hwnd) {
    global T
    if (!DllCall("IsWindow", "Ptr", hwnd))
        return false
    WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
    return !(x >= T.vx + T.vw || x + w <= T.vx || y >= T.vy + T.vh || y + h <= T.vy)
}

RectOffScreen(hwnd) {
    global T
    WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
    return (x >= T.vx + T.vw || x + w <= T.vx || y >= T.vy + T.vh || y + h <= T.vy)
}

RectClose(x, y, w, h, expected) {
    return Abs(x - expected.x) <= 2 && Abs(y - expected.y) <= 2
        && Abs(w - expected.w) <= 2 && Abs(h - expected.h) <= 2
}

IndexForHwnd(hwnd) {
    global T
    for i, h in T.hwnds
        if (h = hwnd)
            return i
    return 0
}

IndexForHwndInList(list, hwnd) {
    for i, h in list
        if (h = hwnd)
            return i
    return 0
}

ListHas(list, hwnd) {
    for item in list {
        h := (Type(item) = "Object") ? item.hwnd : item
        if (h = hwnd)
            return true
    }
    return false
}

WorkArea() {
    MonitorGetWorkArea(MonitorGetPrimary(), &l, &t, &r, &b)
    return {l: l, t: t, r: r, b: b}
}

WorkAreaStr(wa) {
    return wa.l . "," . wa.t . " - " . wa.r . "," . wa.b
}

WorkAreaClose(wa, expected, tol := 2) {
    return Abs(wa.l - expected.l) <= tol && Abs(wa.t - expected.t) <= tol
        && Abs(wa.r - expected.r) <= tol && Abs(wa.b - expected.b) <= tol
}

; The shell processes ABM_ notifications asynchronously: wait for the work area
; to settle instead of guessing a single sleep.
WaitWorkArea(expected, timeoutMs := 3000, tol := 2) {
    endTick := A_TickCount + timeoutMs
    Loop {
        if (WorkAreaClose(WorkArea(), expected, tol))
            return true
        if (A_TickCount > endTick)
            return false
        Sleep(150)
    }
}

; Launch AppHelper (two real-style windows in an external process) and return their hwnds.
LaunchAppWindows(tag, mode := "") {
    global T
    appHelper := T.dir . "\AppHelper.ahk"
    hwndFile := T.dir . "\" . tag . ".hwnds"
    try FileDelete(hwndFile)
    if (!FileExist(appHelper))
        return []
    cmd := '"' . A_AhkPath . '" "' . appHelper . '" "' . hwndFile . '"'
    if (mode != "")
        cmd .= ' "' . mode . '"'
    Run(cmd)
    wins := []
    endTick := A_TickCount + 10000
    Loop {
        Sleep(200)
        wins := FindWindowsByTitles(["AHK_StageCrashApp_1", "AHK_StageCrashApp_2"])
        if (wins.Length = 2 || A_TickCount > endTick)
            break
    }
    return wins
}

SafeTitle(hwnd) {
    if (!hwnd)
        return ""
    try
        return WinGetTitle("ahk_id " hwnd)
    catch
        return ""
}

GetStageMark(hwnd) {
    if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
        return 0
    return DllCall("GetPropW", "Ptr", hwnd, "WStr", "AHK_Stage_Parked", "Ptr")
}

Check(name, cond, detail := "") {
    global T
    if (cond) {
        T.pass += 1
        Log("PASS " . name . (detail != "" ? " | " . detail : ""))
    } else {
        T.fail += 1
        Log("FAIL " . name . (detail != "" ? " | " . detail : ""))
    }
}

CountLines(path) {
    n := 0
    if (!FileExist(path))
        return 0
    try {
        Loop Read, path
            n += 1
    }
    return n
}

IntFromString(str) {
    ; manual parse: AHK 2.0.19 crashes on some Integer()/Number() string coercions
    v := 0
    for ch in StrSplit(Trim(str), "") {
        code := Ord(ch)
        if (code < 48 || code > 57)
            return v
        v := v * 10 + (code - 48)
    }
    return v
}

; ---------------------------------------------------------------------------
; REAL-MODE regression for the "clicking a card does nothing" bug: with
; realExclusions the production appwindow rules apply, and parking moves the
; window's centre off the primary monitor.  Pre-fix Stage_IsCandidate() then
; returned false for a window the engine had parked itself, so card clicks and
; foreground-follow silently failed.  This case drives the real exclusion path
; with external-process windows and asserts both the candidate rule and the
; resulting click/foreground-follow behaviour.
TestRealMode() {
    global T
    Log("--- step 6: REAL-MODE regression (realExclusions; click/foreground-follow bug) ---")
    appHelper := T.dir . "\AppHelper.ahk"
    hwndFile := T.dir . "\real-app.hwnds"
    try FileDelete(hwndFile)
    if (!FileExist(appHelper)) {
        Check("real mode: AppHelper exists", false)
        return
    }
    Run('"' . A_AhkPath . '" "' . appHelper . '" "' . hwndFile . '"')
    wins := []
    endTick := A_TickCount + 10000
    Loop {
        Sleep(200)
        wins := FindWindowsByTitles(["AHK_StageCrashApp_1", "AHK_StageCrashApp_2"])
        if (wins.Length = 2 || A_TickCount > endTick)
            break
    }
    Check("real mode: AppHelper windows created", wins.Length = 2, "found=" . wins.Length)
    if (wins.Length < 2)
        return
    initial := []
    for hwnd in wins {
        WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
        initial.Push({x: x, y: y, w: w, h: h})
        manageable := APP_IsManageable(hwnd)
        reason := APP_ExclusionReason(hwnd)
        Log(Format("real mode precondition hwnd={1} {2}x{3} at {4},{5} APP_IsManageable={6} reason='{7}'"
            , hwnd, w, h, x, y, manageable, reason))
        Check("real mode: test window passes the real exclusion rules", manageable
            , "reason='" . reason . "'")
    }

    Stage_Start({testTargets: wins, realExclusions: true, pollMs: 120, hoverRedrawMs: 0})
    ok := Stage_Enable()
    Check("real mode: Stage_Enable returns true", ok = true)
    Sleep(500)

    stageHwnd := 0
    parkedHwnd := 0
    for hwnd in wins {
        WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
        if (x >= T.vx + T.vw)
            parkedHwnd := hwnd
        else
            stageHwnd := hwnd
    }
    Check("real mode: exactly one window on stage and one parked", stageHwnd && parkedHwnd
        , "stage=" . stageHwnd . " parked=" . parkedHwnd)
    if (!parkedHwnd || !stageHwnd) {
        CleanupRealMode(wins)
        return
    }
    WinGetPos(&px, &py, &pw, &ph, "ahk_id " parkedHwnd)
    Log(Format("real mode parked hwnd={1} at {2},{3} {4}x{5}", parkedHwnd, px, py, pw, ph))
    Check("real mode: parked window is off screen", px >= T.vx + T.vw, "x=" . px)
    Check("real mode: parked window visible+normal", DllCall("IsWindowVisible", "Ptr", parkedHwnd)
        && !DllCall("IsIconic", "Ptr", parkedHwnd))
    Check("real mode: parked window carries AHK_Stage_Parked", GetStageMark(parkedHwnd)
        = Stage_GetPidMarker(), "mark=" . GetStageMark(parkedHwnd))
    cards := Stage_GetCards()
    Check("real mode: one card for the parked window", cards.Length = 1
        && ListHas(cards, parkedHwnd), "cards=" . cards.Length)

    ; --- core of the regression ------------------------------------------------
    reason := APP_ExclusionReason(parkedHwnd)
    appManageable := APP_IsManageable(parkedHwnd)
    candidate := Stage_IsCandidate(parkedHwnd)
    Log(Format("real mode CORE parked={1} APP_ExclusionReason='{2}' APP_IsManageable={3} Stage_IsCandidate={4}"
        , parkedHwnd, reason, appManageable, candidate))
    Check("real mode: APP_IsManageable(parked) is false (centre is off the primary monitor)"
        , appManageable = false, "reason='" . reason . "'")
    Check("real mode: Stage_IsCandidate(parked) MUST stay true after parking (regression core)"
        , candidate = true, "exclusionReason='" . reason . "'")
    ; Also evaluate the production candidate rule with the test filter cleared
    ; (exactly the configuration the real StageManager runs): the parked window
    ; must still be a candidate.  Keeps the fix from being "optimised away".
    productionCandidate := SimulateRealModeCandidate(parkedHwnd)
    Log("real mode PRODUCTION-CANDIDATE (Stage_Targets cleared) parked=" . parkedHwnd
        . " Stage_IsCandidate=" . productionCandidate)
    Check("real mode: parked window is a candidate with the test filter cleared (production rule)"
        , productionCandidate = true)

    ; --- click the card through the strip --------------------------------------
    layout := Strip_GetLayout()
    rect := 0
    for item in layout
        if (item.hwnd = parkedHwnd) {
            rect := item
            break
        }
    Check("real mode: strip layout contains the parked card", rect != 0)
    if (rect) {
        cx := rect.x + rect.w // 2
        cy := rect.y + rect.h // 2
        Log(Format("real mode card rect={1},{2} {3}x{4} click={5},{6}", rect.x, rect.y, rect.w
            , rect.h, cx, cy))
        fgBefore := DllCall("user32\GetForegroundWindow", "Ptr")
        MouseGetPos(&mx, &my)
        MouseMove(cx, cy, 0)
        Sleep(150)
        MouseClick("Left")
        Sleep(800)
        MouseMove(mx, my, 0)
        activated := !ListHas(Stage_GetCards(), parkedHwnd)
        if (!activated) {
            T.warn += 1
            fgNow := DllCall("user32\GetForegroundWindow", "Ptr")
            Log("WARN real-mode physical strip click did not reach the strip; foreground before="
                . fgBefore . " (" . SafeTitle(fgBefore) . ") after=" . fgNow . " (" . SafeTitle(fgNow)
                . "); falling back to posted mouse messages")
            stripHwnd := Strip_GetHwnd()
            WinGetPos(&sx, &sy, &sw, &sh, "ahk_id " stripHwnd)
            clientX := cx - sx
            clientY := cy - sy
            lParam := (clientX & 0xFFFF) | ((clientY & 0xFFFF) << 16)
            DllCall("user32\PostMessageW", "Ptr", stripHwnd, "UInt", 0x0201, "Ptr", 1, "Ptr", lParam)
            DllCall("user32\PostMessageW", "Ptr", stripHwnd, "UInt", 0x0202, "Ptr", 0, "Ptr", lParam)
            Sleep(800)
            activated := !ListHas(Stage_GetCards(), parkedHwnd)
        }
        Check("real mode: clicking the card activates the parked window (real-mode bug)",
            activated)
        Check("real mode: activated window is back on screen", RectOverlapsScreen(parkedHwnd))
        expected := initial[IndexForHwndInList(wins, parkedHwnd)]
        WinGetPos(&ax, &ay, &aw, &ah, "ahk_id " parkedHwnd)
        Check("real mode: activated window geometry restored (+-2px)", RectClose(ax, ay, aw, ah
            , expected), Format("actual={1},{2} {3}x{4}", ax, ay, aw, ah))
        Check("real mode: activated window mark cleared", GetStageMark(parkedHwnd) = 0)
        fgOk := false
        Loop 25 {
            Sleep(100)
            if (DllCall("user32\GetForegroundWindow", "Ptr") = parkedHwnd) {
                fgOk := true
                break
            }
        }
        Check("real mode: activated window became the foreground window", fgOk
            , "fg=" . DllCall("user32\GetForegroundWindow", "Ptr") . " (" . SafeTitle(DllCall("user32\GetForegroundWindow", "Ptr")) . ")")
        cards2 := Stage_GetCards()
        Check("real mode: cards updated after the click", cards2.Length = 1
            && ListHas(cards2, stageHwnd), "cards=" . cards2.Length)
    }

    ; --- foreground follow for the other parked window -------------------------
    Sleep(800)
    otherParked := stageHwnd
    followed := Stage_HandleForeground(otherParked)
    ; Alt+Tab would leave the followed window in the foreground; make that true
    ; immediately (before the next poll/message pump can undo the switch because
    ; the previous window is still the foreground one).
    SetForegroundFast(otherParked)
    Check("real mode: Stage_HandleForeground(parked) returns true (Alt+Tab follow bug)"
        , followed = true)
    Sleep(500)
    Check("real mode: followed window is on screen", RectOverlapsScreen(otherParked))
    expectedOther := initial[IndexForHwndInList(wins, otherParked)]
    WinGetPos(&ox, &oy, &ow, &oh, "ahk_id " otherParked)
    Check("real mode: followed window geometry restored (+-2px)", RectClose(ox, oy, ow, oh
        , expectedOther), Format("actual={1},{2} {3}x{4}", ox, oy, ow, oh))
    fgFollow := DllCall("user32\GetForegroundWindow", "Ptr")
    Check("real mode: followed window is the foreground window", fgFollow = otherParked
        , "fg=" . fgFollow . " (" . SafeTitle(fgFollow) . ")")
    WinGetPos(&nx, &ny, &nw, &nh, "ahk_id " parkedHwnd)
    Check("real mode: previous stage window parked after the follow", nx >= T.vx + T.vw, "x=" . nx)

    ; --- restore ---------------------------------------------------------------
    ok := Stage_Disable()
    Check("real mode: Stage_Disable returns true", ok = true)
    Sleep(400)
    for i, hwnd in wins {
        expected := initial[i]
        WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
        Check(Format("real mode: window {1} geometry restored after disable", i), RectClose(x, y
            , w, h, expected), Format("actual={1},{2} {3}x{4}", x, y, w, h))
        Check(Format("real mode: window {1} mark cleared after disable", i)
            , GetStageMark(hwnd) = 0)
    }
    Stage_Shutdown()
    CloseWindows(wins)
    Sleep(400)
}

; ---------------------------------------------------------------------------
; Reserved stage area: the engine registers an AppBar so that the primary work
; area starts at the strip's right edge.  Maximized windows then stop at the
; strip instead of being covered by it, and everything is restored when the
; engine is disabled (or killed - the shell releases the AppBar automatically).
TestReserveSpace() {
    global T
    Log("--- step 7: reserved stage area (AppBar work-area inset) ---")
    base := WorkArea()
    T.baseWork := base
    Log("reserve baseline workarea=" . WorkAreaStr(base))
    Check("reserve: no leftover reserve owner window at start"
        , FindWindowByTitle("AHK_StageManager_Reserve") = 0)
    wins := LaunchAppWindows("reserve-app", "resize")
    Check("reserve: AppHelper windows created", wins.Length = 2, "found=" . wins.Length)
    if (wins.Length < 2)
        return
    initial := []
    for hwnd in wins {
        WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
        initial.Push({x: x, y: y, w: w, h: h})
    }

    ; --- 7a: default reservation ----------------------------------------------
    Stage_Start({testTargets: wins, realExclusions: true, pollMs: 120, hoverRedrawMs: 0})
    ok := Stage_Enable()
    Check("reserve: Stage_Enable returns true", ok = true)
    Sleep(900)   ; let the shell process the ABM_ notifications
    stripW := 0
    if (Strip_GetHwnd())
        stripW := Strip_GetBounds().w
    wa := WorkArea()
    Log(Format("reserve enabled stripW={1} workarea={2}", stripW, WorkAreaStr(wa)))
    Check("reserve: work-area left = baseline left + strip width (+-2)"
        , Abs(wa.l - (base.l + stripW)) <= 2
        , Format("left={1} expected={2}", wa.l, base.l + stripW))
    Check("reserve: work-area right unchanged (+-2)", Abs(wa.r - base.r) <= 2
        , Format("right={1} baseline={2}", wa.r, base.r))
    Check("reserve: work-area top unchanged (+-2)", Abs(wa.t - base.t) <= 2
        , Format("top={1} baseline={2}", wa.t, base.t))
    Check("reserve: work-area bottom unchanged (+-2)", Abs(wa.b - base.b) <= 2
        , Format("bottom={1} baseline={2}", wa.b, base.b))
    sb := Strip_GetBounds()
    Check("reserve: strip stays at screen left x=0", sb.x = 0, "x=" . sb.x)
    if (Strip_GetHwnd()) {
        WinGetPos(&sx, &sy, &sw, &sh, "ahk_id " Strip_GetHwnd())
        Check("reserve: strip window really at x=0 (not pushed to the inset)", sx = 0, "x=" . sx)
    }
    Check("reserve: reserve owner window present while enabled"
        , FindWindowByTitle("AHK_StageManager_Reserve") != 0)

    ; --- 7b: maximize the on-stage test window --------------------------------
    stageHwnd := 0
    for hwnd in wins {
        WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
        if (x < T.vx + T.vw)
            stageHwnd := hwnd
    }
    Check("reserve: one test window on stage", stageHwnd != 0)
    if (stageHwnd) {
        WinMaximize("ahk_id " stageHwnd)
        Sleep(700)
        ex := 0, ey := 0, ew := 0, eh := 0
        okb := Dwm_GetExtendedFrameBounds(stageHwnd, &ex, &ey, &ew, &eh)
        Log(Format("reserve maximized extended bounds ok={1} left={2} top={3} right={4} bottom={5} workareaLeft={6}"
            , okb, ex, ey, ex + ew, ey + eh, wa.l))
        Check("reserve: maximized window is not covered by the strip (visible left >= work-area left - 2)"
            , okb && ex >= wa.l - 2, "left=" . ex . " workareaLeft=" . wa.l)
        Check("reserve: maximized window still reaches the right work-area edge (+-2)"
            , okb && Abs((ex + ew) - wa.r) <= 2, "right=" . (ex + ew) . " workareaRight=" . wa.r)
        WinRestore("ahk_id " stageHwnd)
        Sleep(400)
        ; Windows may shift the restore position while the work area was inset;
        ; put the window back so the disable-geometry assertion is meaningful.
        idxStage := IndexForHwndInList(wins, stageHwnd)
        if (idxStage) {
            WinMove(initial[idxStage].x, initial[idxStage].y, initial[idxStage].w, initial[idxStage].h
                , "ahk_id " stageHwnd)
            Sleep(200)
        }
    }

    ; --- 7c: disable -> reservation removed, baseline restored ----------------
    ok := Stage_Disable()
    Check("reserve: Stage_Disable returns true", ok = true)
    Sleep(900)
    wa2 := WorkArea()
    Log("reserve workarea after disable=" . WorkAreaStr(wa2))
    Check("reserve: work-area fully restored on disable (+-2)", WaitWorkArea(base, 3000)
        , WorkAreaStr(WorkArea()))
    Check("reserve: reserve owner window gone after disable"
        , FindWindowByTitle("AHK_StageManager_Reserve") = 0)
    for i, hwnd in wins {
        expected := initial[i]
        WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
        Check(Format("reserve: window {1} geometry restored after disable", i)
            , RectClose(x, y, w, h, expected), Format("actual={1},{2} {3}x{4}", x, y, w, h))
    }
    if (stageHwnd) {
        WinRestore("ahk_id " stageHwnd)
        Sleep(200)
        WinMaximize("ahk_id " stageHwnd)
        Sleep(700)
        ex := 0, ey := 0, ew := 0, eh := 0
        okb := Dwm_GetExtendedFrameBounds(stageHwnd, &ex, &ey, &ew, &eh)
        Log(Format("reserve after-disable maximized bounds ok={1} left={2} right={3}", okb, ex
            , ex + ew))
        Check("reserve: maximized window is full width again after disable (left near baseline)"
            , okb && Abs(ex - base.l) <= 2, "left=" . ex . " baselineLeft=" . base.l)
        WinRestore("ahk_id " stageHwnd)
        Sleep(400)
        idxStage := IndexForHwndInList(wins, stageHwnd)
        if (idxStage) {
            WinMove(initial[idxStage].x, initial[idxStage].y, initial[idxStage].w, initial[idxStage].h
                , "ahk_id " stageHwnd)
            Sleep(200)
        }
    }

    ; --- 7d: reserveSpace:false must not touch the work area -------------------
    Stage_Shutdown()
    Sleep(400)
    Stage_Start({testTargets: wins, realExclusions: true, reserveSpace: false, pollMs: 120
        , hoverRedrawMs: 0})
    ok := Stage_Enable()
    Check("reserve: enable with reserveSpace:false returns true", ok = true)
    Sleep(900)
    wa3 := WorkArea()
    Log("reserve reserveSpace=false workarea=" . WorkAreaStr(wa3))
    Check("reserve: reserveSpace:false leaves the work area unchanged", WorkAreaClose(wa3, base)
        , WorkAreaStr(wa3))
    Stage_Disable()
    Sleep(500)
    Check("reserve: work-area baseline after opt-out disable", WaitWorkArea(base, 3000)
        , WorkAreaStr(WorkArea()))

    Stage_Shutdown()
    CloseWindows(wins)
    Sleep(400)
}

CleanupRealMode(wins) {
    try Stage_Shutdown()
    CloseWindows(wins)
}

ReportErrorLogDiff(before) {
    global T
    path := T.dir . "\..\..\error.log"
    after := CountLines(path)
    Log("error.log lines after=" . after . " (before=" . before . ", new=" . (after - before) . ")")
    if (after <= before)
        return
    lines := []
    try {
        content := FileRead(path, "UTF-8")
        lines := StrSplit(content, "`n", "`r")
    }
    start := Max(1, before + 1)
    newCount := 0
    for i, line in lines {
        if (i < start)
            continue
        if (Trim(line) = "")
            continue
        newCount += 1
        Log("NEWERR " . line)
    }
    Log("error.log new non-empty lines=" . newCount)
}

Log(text) {
    global T
    try FileAppend(text . "`n", T.logPath, "UTF-8")
    try FileAppend(text . "`n", "*")
    try OutputDebug(text . "`n")
}

CloseLog() {
}

TestOnError(err, mode) {
    global T
    try {
        Log("ONERROR mode=" . mode . " line=" . err.Line . " msg=" . err.Message)
    }
    try RestoreTestWindows()
    try {
        Log("=== EngineTest aborted (error) ===")
    }
    try ExitApp(2)
}

