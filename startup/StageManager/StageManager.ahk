; =============================================================================
; StageManager.ahk -- stage-manager entry point
; -----------------------------------------------------------------------------
; Off by default.  Ctrl+Alt+S toggles it: the window that has the focus stays,
; every other application window is parked off screen and shows up as a card in a
; strip on the left edge of the primary screen.  Clicking a card (or focusing one
; of the parked windows through Alt+Tab) brings that window back and parks the
; previous one.  Cards are DWM snapshots of the parked windows: they freeze when
; a window is parked (Windows stops asking it to paint) and are refreshed while
; the pointer is over one of them - hover a card to see its content move.
;
; The engine lives in ..\lib\stage\stage.ahk; this file only wires it up:
; command line modes, the hotkey, crash recovery and the demo/self-test windows.
;
; Usage:
;   StageManager.ahk                    idle until Ctrl+Alt+S; never touches a
;                                       window before the first toggle
;   StageManager.ahk --demo [seconds]   three colored demo windows, only those
;                                       are managed, auto stop after 45 s
;   StageManager.ahk --self-test        enable -> activate the 2nd card -> disable
;                                       with geometry assertions; writes
;                                       tools\stage-verify\impl-self-test.log
;                                       and exits with code 0 (PASS) or 1 (FAIL)
;
; Demo windows are created by this script itself, and --self-test manages only
; windows it created too: neither mode can touch a real application window.
; =============================================================================

#Requires AutoHotkey v2.0
#SingleInstance Force
#NoTrayIcon
Persistent

SetWorkingDir(A_ScriptDir)
DetectHiddenWindows(true)
SetWinDelay(-1)
SetTitleMatchMode(2)

; The engine pulls in logging.ahk, appwindow.ahk, dwm.ahk and strip.ahk.
#Include ..\lib\stage\stage.ahk

; DWM reports physical pixels, so this thread must use physical pixels too or the
; thumbnails and the strip disagree at 175% display scaling.
Dwm_UsePhysicalPixelCoords()

; Demo/self-test windows created by this script.
DemoGuis := []
DemoPrevFg := 0

; An error in a timer or hotkey thread must not raise a modal dialog (it would
; freeze every timer); log it and let the next tick retry.
OnError(LogUncaught)
OnExit(StageManager_OnExit)

; Ctrl+Alt+S: enable/disable.  Nothing moves a window until the first enable.
^!s::Stage_Toggle()

; Command line modes first: they replace the normal idle behaviour.
if (A_Args.Length) {
    if (A_Args[1] = "--demo") {
        seconds := 45
        if (A_Args.Length >= 2 && IsInteger(A_Args[2]))
            seconds := Max(5, Integer(A_Args[2]))
        Stage_Recover()
        Demo_Run(seconds)
        return
    }
    if (A_Args[1] = "--self-test") {
        Stage_Recover()
        SelfTest_Run()
        return
    }
}

; Normal launch: pull back anything a previous (crashed) run left off screen,
; then start the engine without enabling it.
Stage_Recover()
Stage_Start()

; =============================================================================
; Demo mode
; =============================================================================
Demo_Run(seconds) {
    global DemoGuis, DemoPrevFg

    DemoGuis := []
    DemoPrevFg := 0
    try DemoPrevFg := WinExist("A")

    ; Three distinguishable windows whose text changes every second.  A parked
    ; window stops painting, so an unhovered card shows the frame it had when it
    ; was parked; hovering a card refreshes it and its counter visibly moves.
    colors := [0x7A1F1F, 0x1F3D7A, 0x1F6B45]
    x := 300
    y := 260
    loop 3 {
        index := A_Index
        ; Not named "gui": a local variable of that name would shadow the Gui
        ; class itself inside this function.
        window := Gui("+Resize", "Stage Demo " index)
        window.BackColor := colors[index]
        window.SetFont("s64 bold cWhite", "Segoe UI")
        text := window.AddText("w600 h300 Center", "0")
        window.Show("w680 h400 x" x " y" y)
        DemoGuis.Push({gui: window, text: text, count: 0})
        x += 130
        y += 110
    }

    targets := []
    for demo in DemoGuis
        targets.Push(demo.gui.Hwnd)

    ; Demo diagnostics: the foreground events that actually reached the engine and
    ; every card change, with timestamps.  A live run can then show whether a
    ; switch was driven by the foreground hook or by the poll fallback, and
    ; whether the busy guard swallowed an event.  Written to %TEMP%, never to the
    ; repository's error.log.
    try FileDelete(Demo_DiagnosticsFile())
    Stage_Start({testTargets: targets, pollMs: 250
               , onForeground: Demo_LogForeground
               , onCardsChanged: Demo_LogCards})
    Stage_Focus(targets[1])
    Stage_Enable()

    SetTimer(Demo_Tick, 1000)
    SetTimer(Demo_End.Bind(seconds), -seconds * 1000)
    Demo_Log("demo started: 3 windows, " seconds " s, only these are managed")
}

; Path of the demo diagnostics log (never the shared error.log).
Demo_DiagnosticsFile() {
    return A_Temp "\stage-demo-diagnostics.log"
}

Demo_Log(text) {
    try FileAppend(FormatTime(, "HH:mm:ss") " tick=" A_TickCount " " text "`n"
                 , Demo_DiagnosticsFile())
}

Demo_LogForeground(hwnd) {
    Demo_Log("foreground hwnd=" hwnd " title=" Stage_SafeTitle(hwnd) " active=" WinActive("ahk_id " hwnd))
}

Demo_LogCards(cards) {
    list := ""
    for card in cards
        list .= (list = "" ? "" : ",") card.hwnd
    Demo_Log("cards=" cards.Length " [" list "]")
}

Demo_Tick() {
    global DemoGuis
    for demo in DemoGuis {
        demo.count += 1
        Demo_SetText(demo.text, String(demo.count))
    }
}

Demo_End(*) {
    global DemoPrevFg
    Demo_Log("demo finished")
    Stage_Shutdown()
    Demo_Destroy()
    if (DemoPrevFg)
        Stage_Focus(DemoPrevFg)
    ExitApp()
}

Demo_Destroy() {
    global DemoGuis
    SetTimer(Demo_Tick, 0)
    for demo in DemoGuis {
        try demo.gui.Destroy()
    }
    DemoGuis := []
}

; Text controls accept .Text in v2; fall back to the Win32 call if a control type
; ever refuses it, so a demo tick can never throw.
Demo_SetText(control, text) {
    try {
        control.Text := text
        return true
    } catch {
    }
    try {
        DllCall("SetWindowTextW", "Ptr", control.Hwnd, "WStr", text)
        return true
    } catch {
        return false
    }
}

; =============================================================================
; Self-test: enable -> activate the second card -> disable, with assertions
; =============================================================================
SelfTest_Run() {
    global DemoGuis

    outputFile := StageManager_RepoRoot() "\tools\stage-verify\impl-self-test.log"
    lines := []
    passed := 0
    failed := 0
    DemoGuis := []
    previousForeground := 0
    try previousForeground := WinExist("A")

    try {
        ; Four windows: one goes on stage, so there are three cards and the
        ; second one is never the last - exactly the required sequence.
        colors := [0x6B1F1F, 0x1F3D6B, 0x1F6B45, 0x5A1F6B]
        x := 320
        y := 260
        loop 4 {
            index := A_Index
            ; See Demo_Run: never name a local variable "gui".
            window := Gui("+Resize", "Stage Selftest " index)
            window.BackColor := colors[index]
            window.SetFont("s40 bold cWhite", "Segoe UI")
            text := window.AddText("w560 h240 Center", "window " index)
            window.Show("w640 h360 x" x " y" y)
            DemoGuis.Push({gui: window, text: text, count: 0})
            x += 110
            y += 90
        }
        Sleep(300)   ; let the windows appear before their geometry is read
        ; Work area with no reservation yet; the AppBar checks compare against it.
        MonitorGetWorkArea(MonitorGetPrimary(), &baseL, &baseT, &baseR, &baseB)

        targets := []
        original := Map()
        startOK := true
        for demo in DemoGuis {
            hwnd := demo.gui.Hwnd
            targets.Push(hwnd)
            WinGetPos(&ox, &oy, &ow, &oh, "ahk_id " hwnd)
            original[hwnd] := {x: ox, y: oy, w: ow, h: oh}
            if (!APP_RectOnScreen(ox, oy, ow, oh))
                startOK := false
            if (DllCall("GetPropW", "Ptr", hwnd, "WStr", "AHK_Stage_Parked", "Ptr"))
                startOK := false
        }
        SelfTest_Check(&lines, &passed, &failed, "four demo windows start on screen and unmarked", startOK)

        ; Make the first window the stage deterministically; the focus could be
        ; anywhere when the test starts.
        Stage_Focus(targets[1])
        Sleep(150)

        Stage_Start({testTargets: targets, pollMs: 200})
        Stage_Enable()
        Sleep(250)   ; the reconcile is synchronous; this lets queued events settle

        SelfTest_Check(&lines, &passed, &failed, "enable reports enabled", Stage_IsEnabled())

        strip := Strip_GetHwnd()
        stripStyle := 0
        if (strip)
            stripStyle := WinGetExStyle("ahk_id " strip)
        SelfTest_Check(&lines, &passed, &failed, "strip window exists", strip != 0 && DllCall("IsWindow", "Ptr", strip))
        SelfTest_Check(&lines, &passed, &failed, "strip is visible", Strip_IsVisible())
        SelfTest_Check(&lines, &passed, &failed, "strip is WS_EX_NOACTIVATE", (stripStyle & 0x08000000) != 0)
        SelfTest_Check(&lines, &passed, &failed, "strip is WS_EX_TOOLWINDOW", (stripStyle & 0x00000080) != 0)
        SelfTest_Check(&lines, &passed, &failed, "strip is found by its title", WinExist("AHK_StageManager_Strip") != 0)
        SelfTest_Check(&lines, &passed, &failed, "strip does not take the focus", WinActive("ahk_id " strip) = 0)

        cards := Stage_GetCards()
        SelfTest_Check(&lines, &passed, &failed, "three cards for four windows (one is on stage)", cards.Length = 3)
        SelfTest_Check(&lines, &passed, &failed, "every card has a registered thumbnail", Strip_GetThumbnailCount() = 3)

        layout := Strip_GetLayout()
        bounds := Strip_GetBounds()
        layoutOK := (layout.Length = 3)
        if (layoutOK) {
            for rect in layout {
                if (rect.x < bounds.x || rect.x + rect.w > bounds.x + bounds.w)
                    layoutOK := false
                if (rect.y < bounds.y || rect.y + rect.h > bounds.y + bounds.h)
                    layoutOK := false
            }
        }
        SelfTest_Check(&lines, &passed, &failed, "card layout lies inside the strip", layoutOK)

        ; Exactly one window on screen: the other three are parked, off screen and
        ; marked.
        offScreen := 0
        marked := 0
        for hwnd in targets {
            WinGetPos(&px, &py, &pw, &ph, "ahk_id " hwnd)
            if (!APP_RectOnScreen(px, py, pw, ph))
                offScreen += 1
            if (DllCall("GetPropW", "Ptr", hwnd, "WStr", "AHK_Stage_Parked", "Ptr"))
                marked += 1
        }
        SelfTest_Check(&lines, &passed, &failed, "three parked windows are off screen", offScreen = 3)
        SelfTest_Check(&lines, &passed, &failed, "three parked windows carry the parking mark", marked = 3)

        ; ---- stage area reservation (AppBar) ---------------------------------
        ; While the strip is visible its width is taken out of the desktop work
        ; area, so a maximized window stops at the strip instead of covering it.
        stripWidth := Strip_GetWidth()
        MonitorGetWorkArea(MonitorGetPrimary(), &resL, &resT, &resR, &resB)
        SelfTest_Check(&lines, &passed, &failed
                     , "reservation moves the work area's left edge by the strip width (" baseL "->" resL ")"
                     , Abs(resL - (baseL + stripWidth)) <= 2)
        stripBounds := Strip_GetBounds()
        SelfTest_Check(&lines, &passed, &failed, "the strip keeps its place at the unreserved left edge"
                     , Abs(stripBounds.x - baseL) <= 1)
        WinMaximize("ahk_id " targets[1])
        Sleep(400)
        frameOK := Dwm_GetExtendedFrameBounds(targets[1], &fx, &fy, &fw, &fh)
        SelfTest_Check(&lines, &passed, &failed
                     , "a maximized window stops at the reserved strip (frame left " fx ")"
                     , frameOK && fx >= baseL + stripWidth - 2)
        ; Maximize/restore under an AppBar can leave a slightly adjusted restore
        ; rect in Windows; put the window back exactly where the test expects it.
        WinRestore("ahk_id " targets[1])
        Sleep(200)
        savedFirst := original[targets[1]]
        WinMove(savedFirst.x, savedFirst.y, savedFirst.w, savedFirst.h, "ahk_id " targets[1])
        Sleep(250)

        ; Activate the second card: it must come back to its own geometry and the
        ; previous stage window must be parked instead.
        if (cards.Length >= 2) {
            clicked := cards[2].hwnd
            Stage_Activate(clicked)
            Sleep(350)
            WinGetPos(&cx, &cy, &cw, &ch, "ahk_id " clicked)
            saved := original[clicked]
            geometryOK := (Abs(cx - saved.x) <= 2 && Abs(cy - saved.y) <= 2
                        && Abs(cw - saved.w) <= 2 && Abs(ch - saved.h) <= 2)
            SelfTest_Check(&lines, &passed, &failed, "activating the second card restores its geometry", geometryOK)
            SelfTest_Check(&lines, &passed, &failed, "the activated window is in the foreground", WinActive("ahk_id " clicked) = clicked)

            previous := targets[1]
            WinGetPos(&qx, &qy, &qw, &qh, "ahk_id " previous)
            SelfTest_Check(&lines, &passed, &failed, "the previous stage window got parked", !APP_RectOnScreen(qx, qy, qw, qh))
            SelfTest_Check(&lines, &passed, &failed, "the card list follows the swap", Stage_GetCards().Length = 3)
        } else {
            SelfTest_Check(&lines, &passed, &failed, "activating the second card restores its geometry", false)
        }

        ; Disable puts everything back and leaves no marks behind.  A window that
        ; is maximized while the reservation disappears has to get the full width
        ; back by itself (the shell re-lays out maximized windows).
        stageHwnd := 0
        cardsForStage := Stage_GetCards()
        for hwnd in targets {
            if (!SelfTest_ListHas(cardsForStage, hwnd)) {
                stageHwnd := hwnd
                break
            }
        }
        if (stageHwnd)
            WinMaximize("ahk_id " stageHwnd)
        Sleep(350)
        Stage_Disable()
        Sleep(400)
        MonitorGetWorkArea(MonitorGetPrimary(), &afterL, &afterT, &afterR, &afterB)
        SelfTest_Check(&lines, &passed, &failed
                     , "disable restores the work area exactly (" baseL "," baseT "," baseR "," baseB ")"
                     , afterL = baseL && afterT = baseT && afterR = baseR && afterB = baseB)
        if (stageHwnd) {
            fullOK := Dwm_GetExtendedFrameBounds(stageHwnd, &gx, &gy, &gw, &gh)
            SelfTest_Check(&lines, &passed, &failed
                         , "a maximized window gets the full width back after disable (frame left " gx ")"
                         , fullOK && gx <= baseL + 2)
            WinRestore("ahk_id " stageHwnd)
            Sleep(200)
            savedStage := original[stageHwnd]
            WinMove(savedStage.x, savedStage.y, savedStage.w, savedStage.h, "ahk_id " stageHwnd)
            Sleep(300)
        }
        restored := true
        cleared := true
        mismatch := ""
        for hwnd in targets {
            WinGetPos(&rx, &ry, &rw, &rh, "ahk_id " hwnd)
            saved := original[hwnd]
            if (Abs(rx - saved.x) > 2 || Abs(ry - saved.y) > 2
             || Abs(rw - saved.w) > 2 || Abs(rh - saved.h) > 2) {
                restored := false
                if (mismatch = "")
                    mismatch := " hwnd=" hwnd " got=" rx "," ry " " rw "x" rh
                              . " expected=" saved.x "," saved.y " " saved.w "x" saved.h
            }
            if (DllCall("GetPropW", "Ptr", hwnd, "WStr", "AHK_Stage_Parked", "Ptr"))
                cleared := false
        }
        SelfTest_Check(&lines, &passed, &failed, "disable restores every geometry" mismatch, restored)
        SelfTest_Check(&lines, &passed, &failed, "disable clears every parking mark", cleared)
        SelfTest_Check(&lines, &passed, &failed, "disable reports disabled", !Stage_IsEnabled())
        SelfTest_Check(&lines, &passed, &failed, "the strip is gone after disable", Strip_GetHwnd() = 0)

        ; A second toggle cycle must work too: the strip is re-created and the same
        ; geometry comes back.  The real use of the feature is repeated toggling.
        Stage_Enable()
        Sleep(250)
        secondOff := 0
        for hwnd in targets {
            WinGetPos(&sx, &sy, &sw, &sh, "ahk_id " hwnd)
            if (!APP_RectOnScreen(sx, sy, sw, sh))
                secondOff += 1
        }
        SelfTest_Check(&lines, &passed, &failed, "a second enable parks three windows again"
                     , secondOff = 3 && Strip_IsVisible() && Stage_GetCards().Length = 3)
        Stage_Disable()
        Sleep(250)
        secondRestored := true
        for hwnd in targets {
            WinGetPos(&tx, &ty, &tw, &th, "ahk_id " hwnd)
            saved := original[hwnd]
            if (Abs(tx - saved.x) > 2 || Abs(ty - saved.y) > 2
             || Abs(tw - saved.w) > 2 || Abs(th - saved.h) > 2)
                secondRestored := false
        }
        SelfTest_Check(&lines, &passed, &failed, "a second disable restores every geometry", secondRestored)
        MonitorGetWorkArea(MonitorGetPrimary(), &secondL, &secondT, &secondR, &secondB)
        SelfTest_Check(&lines, &passed, &failed, "the second disable also restores the work area"
                     , secondL = baseL && secondT = baseT && secondR = baseR && secondB = baseB)

        ; The shutdown path has to be safe when called twice (OnExit + explicit).
        Stage_Shutdown()
        Stage_Shutdown()
        SelfTest_Check(&lines, &passed, &failed, "shutdown is idempotent", true)
    } catch as e {
        failed += 1
        lines.Push("FAIL: self-test aborted: " e.Message " (" e.File ":" e.Line ")")
    }

    Demo_Destroy()
    SelfTest_RestoreForeground(previousForeground)
    SelfTest_Write(outputFile, lines, passed, failed)
    ExitApp(failed ? 1 : 0)
}

SelfTest_Check(&lines, &passed, &failed, name, ok) {
    if (ok) {
        passed += 1
        lines.Push("PASS: " name)
    } else {
        failed += 1
        lines.Push("FAIL: " name)
    }
}

SelfTest_ListHas(cards, hwnd) {
    for card in cards {
        if (card.hwnd = hwnd)
            return true
    }
    return false
}

SelfTest_RestoreForeground(hwnd) {
    if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
        return false
    return Stage_Focus(hwnd)
}

SelfTest_Write(outputFile, lines, passed, failed) {
    try {
        SplitPath(outputFile, , &dir)
        DirCreate(dir)
        file := FileOpen(outputFile, "w", "UTF-8")
        file.Write("StageManager self-test " FormatTime(, "yyyy-MM-dd HH:mm:ss") "`n")
        for line in lines
            file.Write(line "`n")
        file.Write("RESULT: " (failed ? "FAIL" : "PASS")
                 . " (" passed " passed, " failed " failed)`n")
        file.Close()
    } catch as e {
        LogWrite("StageManager", "self-test log could not be written: " e.Message)
    }
}

; =============================================================================
; Misc
; =============================================================================
StageManager_RepoRoot() {
    ; startup\StageManager -> startup -> repository root
    SplitPath(A_ScriptDir, , &startupDir)
    SplitPath(startupDir, , &rootDir)
    return rootDir
}

; Engine OnExit already restored the windows; this only cleans up demo windows.
StageManager_OnExit(reason, code) {
    Demo_Destroy()
    if (reason = "Error" || reason = "Critical")
        LogWrite("StageManager", "exit reason: " reason " code: " code)
}

LogUncaught(err, mode) {
    text := err.Message
    if (err.HasProp("File") && err.File != "")
        text .= " (" err.File ":" err.Line ")"
    LogWrite("StageManager", "Uncaught error: " text)
    return 1   ; suppress the modal dialog
}
