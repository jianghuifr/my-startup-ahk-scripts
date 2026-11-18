; =============================================================================
; stage.ahk -- the stage-manager engine
; -----------------------------------------------------------------------------
; One window is on stage at a time; every other manageable window is parked off
; screen (still visible and normal) and shown as a card in the strip (strip.ahk)
; on the left edge of the primary screen.
;
; Stage-area reservation: while the strip is visible the engine reserves its width
; as a shell AppBar (ABM_NEW/SETPOS, ABE_LEFT), i.e. the desktop work area starts
; to the right of the strip.  Maximized windows then stop at the strip instead of
; extending underneath it, and Windows re-lays them out by itself when the
; reservation appears or disappears.  The reservation is owned by a hidden 1x1
; helper window (normal, not layered) and is removed as soon as the strip hides
; or the engine is disabled; a hard kill releases it automatically because the
; shell drops appbars whose owner window is gone.
; See Stage_ReserveSpace / Stage_SyncReservation() and the known limitations
; below.
;
; Known limitations:
;   * DWM does not refresh the thumbnail of a window that stopped receiving
;     WM_PAINT, so cards are snapshots, not a live video feed.  Repainting the
;     window (RedrawWindow) and re-sending thumbnail properties do not help;
;     only a PrintWindow snapshot makes DWM show the current frame (see
;     dwm.ahk / Dwm_Snapshot).  The engine therefore takes a snapshot of every
;     window while parking it (Stage_RedrawOnPark) and of the card under the
;     pointer every Stage_ThumbHoverRedrawMs (800 ms by default) - unhovered
;     cards can look frozen.
;   * A minimized window's card is blank: DWM reports nothing for it, and a
;     minimized/hidden window is not snapshotted.  Windows the user minimized are
;     therefore not managed at all; the only minimized parking is the degraded
;     fallback below.
;   * A window that clamps its own position back on screen is parked minimized
;     instead (logged as degraded), and its card may show blank.
;   * Windows on other monitors, dialogs, owned/tool windows and fullscreen
;     windows are not managed at all (see appwindow.ahk).
;   * A hard kill (not OnExit) leaves the parked windows off screen until the
;     next start runs Stage_Recover(); there is no external watchdog.
;   * Two engines in one session are not supported: the parking mark carries the
;     owner's PID and Stage_Recover() leaves windows of a running owner alone.
;   * The stage-area reservation assumes a taskbar along the top of the primary
;     monitor (verified here); a left-side taskbar is untested, only the primary
;     monitor is reserved, and another dock-style AppBar may make the shell
;     adjust the reserved rectangle (the adjusted rc is used).
;   * While the reservation is active the shell keeps ordinary windows out of the
;     reserved band: a window placed mostly inside the strip's width (x below the
;     strip width) can be nudged right by roughly 40 px when it is activated.
;     Measured shell behaviour, harmless to the feature; windows clear of the
;     strip are unaffected.
;   * Maximizing a non-resizable window still covers the whole monitor (Windows
;     behaviour for windows without WS_THICKFRAME), independent of the AppBar.
;
; Including this file does nothing.  The engine starts with Stage_Start() and only
; touches windows after Stage_Enable(); Stage_Start itself installs no timer that
; moves anything, which keeps it safe to include from a test.
;
;   Stage_Start(opts := 0)
;       opts: {pollMs: 350, parkGap: 60, testTargets: [hwnd, ...],
;              onCardsChanged: FuncObj(cards), onForeground: FuncObj(hwnd),
;              parkDx: 300, parkDy: 80, parkSlotDy: 40, parkVisiblePx: 0,
;              redrawOnPark: true, hoverRedrawMs: 800, expectMs: 500,
;              realExclusions: false, reserveSpace: true}
;       testTargets non-empty: only those windows are managed and every default
;       exclusion rule is skipped, but the strip's own window is still excluded.
;       realExclusions (test-only) makes testTargets ALSO pass appwindow.ahk's
;       real exclusion rules, so a test can exercise the production rules with
;       its own windows (e.g. to reproduce the "parked window is off the primary
;       monitor" regression).
;       onCardsChanged is called when the card set changes; onForeground is called
;       (deferred, from the foreground hook's timer) for every foreground event
;       that was not suppressed as our own activation - purely observational, for
;       tests and diagnostics; it must not move windows.
;       The parking/refresh options are documented on the constants below; the
;       snapshot knobs exist because DWM does not refresh the thumbnail of a
;       window that stopped painting.
;   Stage_Enable() / Stage_Disable() / Stage_Toggle() -> bool
;   Stage_IsEnabled() -> bool
;   Stage_Refresh()             reconcile now (new windows get parked)
;   Stage_Activate(hwnd)        bring that managed window to the stage
;   Stage_GetCards()            array of {hwnd, title, cls, parked}
;   Stage_Shutdown(*)           restore everything; idempotent (OnExit-safe)
;   Stage_Recover()             pull back windows a crashed run left off screen
;   Stage_GetPidMarker()        the AHK_Stage_Parked value this process writes
;
; Behaviour:
;   * enable is synchronous: when Stage_Enable() returns, the parking and the
;     strip are done, which is what the tests rely on;
;   * the foreground hook (EVENT_SYSTEM_FOREGROUND) only records the window and
;     defers the work to a -1 SetTimer.  When this engine brings a window to the
;     foreground it records that window plus a timestamp (Stage_ExpectFg /
;     Stage_ExpectTick) and ignores exactly that event for 500 ms, so the engine
;     does not fight its own activation while a real user switch right after it
;     is still handled;
;   * the poll repeats the same check as a fallback if the hook is unavailable;
;   * windows that vanish at any point are handled quietly: every callback is
;     wrapped in try/catch and re-checks IsWindow.
;
; Crash safety: a parked window carries the property AHK_Stage_Parked = our PID
; (SetPropW).  Stage_Recover() moves marked windows back to the primary work area
; when the marking process is gone, so a crash cannot leave a window lost off
; screen; winplace.ahk skips marked windows instead of dragging them back.
; =============================================================================

#Include %A_LineFile%\..\..\logging.ahk
#Include %A_LineFile%\..\..\appwindow.ahk
#Include %A_LineFile%\..\dwm.ahk
#Include %A_LineFile%\..\strip.ahk

Stage_LogTag := "StageManager"
Stage_Prop := "AHK_Stage_Parked"    ; must match the check in winplace.ahk
; How long a foreground event caused by our own activation is ignored.  The event
; arrives within ~0-32 ms; 500 ms only covers our own activation, while a real
; user switch right after it is handled normally.
Stage_ExpectMs := 500

; ---- Parking configuration (all overridable through Stage_Start opts) --------
; DWM stops refreshing the thumbnail of a window that no longer receives
; WM_PAINT, so a card freezes on the frame the window had when it was parked
; (measured on this machine; leaving a sliver of the window on screen did not
; help, and neither did RedrawWindow).  Two knobs deal with that, both kept as
; constants instead of being scattered over the code:
;   Stage_RedrawOnPark        take one PrintWindow snapshot while the window is
;                             still on screen, so the first card frame is current;
;   Stage_ThumbHoverRedrawMs  while the pointer rests on the strip, snapshot and
;                             re-thumbnail that one card this often (0 = off).
Stage_RedrawOnPark := true
Stage_ThumbHoverRedrawMs := 800
; Where parked windows go: outside the virtual screen by default.  A non-zero
; Stage_ParkVisiblePx keeps that many pixels on the right edge of the desktop,
; which may keep the application painting (at the price of a thin line there).
Stage_ParkDx := 300                 ; first slot starts this far right of the desktop
Stage_ParkDy := 80
Stage_ParkSlotDx := 60              ; stagger between parked windows (+x per slot)
Stage_ParkSlotDy := 40              ; stagger between parked windows (+y per slot)
Stage_ParkVisiblePx := 0

; ---- Stage-area reservation (all overridable through Stage_Start opts) ------
; While the strip is visible its width is reserved out of the desktop work area
; with the shell's AppBar mechanism, exactly like a docked toolbar: maximized
; windows then end at the strip instead of sliding underneath it.  ABM_NEW or
; SETPOS can be refused by the shell; the feature then quietly falls back to the
; old floating-strip behaviour.
Stage_ReserveSpace := true

ABM_NEW := 0
ABM_REMOVE := 1
ABM_QUERYPOS := 2
ABM_SETPOS := 3
ABE_LEFT := 0

Stage_Started := false
Stage_Enabled := false
Stage_ExitRegistered := false
Stage_Hook := 0
Stage_HookCb := 0
Stage_PollMs := 350
Stage_Opts := 0
Stage_Targets := Map()              ; testTargets hwnd -> true; empty = no filter
Stage_RealExclusions := false       ; test-only: apply the real exclusion rules to testTargets
Stage_Geometry := Map()             ; parked hwnd -> {x, y, w, h, minmax, slot, owned, degraded}
Stage_ParkOrder := []               ; parked hwnds in parking order
Stage_Slot := 0
Stage_StageHwnd := 0
Stage_Cards := []
Stage_OnCardsChanged := 0
Stage_OnForeground := 0
Stage_ExpectFg := 0                 ; foreground event this engine expects to cause
Stage_ExpectTick := 0
Stage_PendingFg := 0
Stage_Reserved := false             ; an AppBar reservation is currently active
Stage_ReserveHwnd := 0              ; owner window of that reservation
Stage_ReserveGui := 0               ; its Gui object

; =============================================================================
; Public API
; =============================================================================

Stage_Start(opts := 0) {
    global Stage_Started, Stage_Enabled, Stage_Opts, Stage_PollMs
         , Stage_ParkDx, Stage_ParkDy, Stage_ParkSlotDx, Stage_ParkSlotDy
         , Stage_ParkVisiblePx, Stage_RedrawOnPark, Stage_ThumbHoverRedrawMs
         , Stage_ReserveSpace, Stage_Targets, Stage_RealExclusions
         , Stage_OnCardsChanged, Stage_OnForeground, Stage_Geometry
         , Stage_ParkOrder, Stage_StageHwnd, Stage_Cards, Stage_ExpectFg
         , Stage_ExpectTick, Stage_ExpectMs, Stage_PendingFg
         , Stage_Slot, Stage_ExitRegistered, Stage_Hook, Stage_HookCb

    if (Stage_Started)
        return

    Stage_Opts := {pollMs: 350, parkGap: 60, testTargets: 0, onCardsChanged: 0
                 , onForeground: 0, realExclusions: false, reserveSpace: true
                 , parkDx: 300, parkDy: 80, parkSlotDy: 40, parkVisiblePx: 0
                 , redrawOnPark: true, hoverRedrawMs: 800, expectMs: 500}
    if (Type(opts) = "Object") {
        for key, value in opts.OwnProps()
            Stage_Opts.%key% := value
    }
    Stage_PollMs := Stage_Opts.pollMs
    ; parkGap (the documented option) is the x distance between two parked slots.
    Stage_ParkSlotDx := Stage_Opts.parkGap
    Stage_ParkDx := Stage_Opts.parkDx
    Stage_ParkDy := Stage_Opts.parkDy
    Stage_ParkSlotDy := Stage_Opts.parkSlotDy
    Stage_ParkVisiblePx := Stage_Opts.parkVisiblePx
    Stage_RedrawOnPark := Stage_Opts.redrawOnPark
    Stage_ThumbHoverRedrawMs := Stage_Opts.hoverRedrawMs
    Stage_ExpectMs := Stage_Opts.expectMs
    Stage_RealExclusions := Stage_Opts.realExclusions ? true : false
    Stage_ReserveSpace := Stage_Opts.reserveSpace ? true : false
    Strip_SetHoverRedrawMs(Stage_ThumbHoverRedrawMs)
    Stage_OnCardsChanged := Stage_Opts.onCardsChanged
    Stage_OnForeground := Stage_Opts.onForeground

    Stage_Targets := Map()
    if (IsObject(Stage_Opts.testTargets)) {
        for hwnd in Stage_Opts.testTargets {
            if (hwnd)
                Stage_Targets[hwnd] := true
        }
    }

    Stage_Geometry := Map()
    Stage_ParkOrder := []
    Stage_Slot := 0
    Stage_StageHwnd := 0
    Stage_Cards := []
    Stage_ExpectFg := 0
    Stage_ExpectTick := 0
    Stage_PendingFg := 0
    Stage_Enabled := false
    Stage_Started := true

    ; Window APIs must see hidden windows (owned popups, hidden tray windows) and
    ; the parking must not be delayed by the default 10 ms per window move.
    DetectHiddenWindows(true)
    SetWinDelay(-1)
    SetTitleMatchMode(2)

    Stage_InstallHook()
    if (!Stage_ExitRegistered) {
        OnExit(Stage_Shutdown)
        Stage_ExitRegistered := true
    }
}

Stage_Enable() {
    global Stage_Enabled, Stage_Started
    if (!Stage_Started)
        Stage_Start()
    if (Stage_Enabled)
        return true
    Stage_Enabled := true
    ; A stale reservation (e.g. left over from a previous enable) would make
    ; Strip_Start read the shifted work area and place the strip at x=350.
    Stage_ReleaseStageArea()
    Strip_Start(Stage_OnCardClick)
    Stage_Reconcile()
    ; Reconcile showed the strip when there are cards; only now reserve the space.
    Stage_SyncReservation()
    SetTimer(Stage_Poll, Stage_PollMs)
    return true
}

Stage_Disable() {
    global Stage_Enabled, Stage_StageHwnd, Stage_Cards
         , Stage_OnCardsChanged, Stage_Slot, Stage_Geometry

    if (!Stage_Enabled) {
        ; Still make sure nothing is left parked (Shutdown calls this too).
        Stage_ReleaseStageArea()
        Stage_RestoreAll()
        Stage_StageHwnd := 0
        return false
    }
    Stage_Enabled := false
    ; Release the work area reservation first: maximized windows widen back by
    ; themselves before the parked windows are restored.
    Stage_ReleaseStageArea()
    SetTimer(Stage_Poll, 0)
    Stage_RestoreAll()
    Stage_StageHwnd := 0
    Stage_Slot := 0
    Strip_SetCards([])
    Strip_Stop()
    if (Stage_Cards.Length) {
        Stage_Cards := []
        if (Stage_OnCardsChanged) {
            callback := Stage_OnCardsChanged
            try callback([])
        }
    }
    return true
}

Stage_Toggle() {
    if (Stage_IsEnabled())
        return Stage_Disable()
    return Stage_Enable()
}

Stage_IsEnabled() {
    global Stage_Enabled
    return Stage_Enabled
}

Stage_Refresh() {
    if (!Stage_IsEnabled())
        return false
    Stage_Reconcile()
    return true
}

; Bring a managed window to the stage: restore it, focus it, park the previous
; one.  alreadyForeground skips the focus call when the window got there on its
; own (foreground hook), which avoids a pointless SetForegroundWindow.
Stage_Activate(hwnd, alreadyForeground := false) {
    global Stage_Enabled, Stage_StageHwnd, Stage_ExpectFg, Stage_ExpectTick, Stage_Geometry

    if (!Stage_Enabled)
        return false
    if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
        return false
    if (hwnd = Strip_GetHwnd())
        return false
    if (!Stage_IsCandidate(hwnd))
        return false
    if (hwnd = Stage_StageHwnd) {
        if (!alreadyForeground)
            Stage_Focus(hwnd)
        return true
    }

    ; The foreground event this activation causes belongs to us: record exactly
    ; which window is expected and when, so only that event is ignored (see
    ; Stage_IsExpectedForeground).  An event for any other window - a real user
    ; switch right after our activation - is processed normally.
    Stage_ExpectFg := hwnd
    Stage_ExpectTick := A_TickCount
    previous := Stage_StageHwnd
    ; Bring the target back before the old window leaves, so the screen is never
    ; empty for a moment.
    if (Stage_Geometry.Has(hwnd))
        Stage_Unpark(hwnd)
    if (!alreadyForeground)
        Stage_Focus(hwnd)
    Stage_StageHwnd := hwnd
    if (previous && previous != hwnd)
        Stage_Park(previous)
    Stage_UpdateCards()
    return true
}

Stage_GetCards() {
    global Stage_Cards
    cards := []
    for card in Stage_Cards
        cards.Push({hwnd: card.hwnd, title: card.title, cls: card.cls, parked: card.parked})
    return cards
}

; The value written into AHK_Stage_Parked (the current process id); exposed so a
; test can verify the mark without hard-coding the property value.
Stage_GetPidMarker() {
    return DllCall("GetCurrentProcessId", "UInt")
}

; Remove every trace of the engine.  Safe to call twice, safe from OnExit.
Stage_Shutdown(*) {
    global Stage_Started, Stage_Enabled, Stage_Hook, Stage_HookCb
         , Stage_StageHwnd, Stage_Cards, Stage_Geometry, Stage_ParkOrder
         , Stage_PendingFg, Stage_Slot, Stage_Targets, Stage_ExpectFg
         , Stage_ExpectTick, Stage_RealExclusions

    if (Stage_Enabled)
        Stage_Disable()
    Stage_ReleaseStageArea()
    Stage_RestoreAll()
    SetTimer(Stage_Poll, 0)
    if (Stage_Hook) {
        DllCall("UnhookWinEvent", "Ptr", Stage_Hook)   ; NULL is harmless
        Stage_Hook := 0
    }
    if (Stage_HookCb) {
        CallbackFree(Stage_HookCb)
        Stage_HookCb := 0
    }
    Strip_Stop()
    ; Free the cached PrintWindow scratch surface (up to 33 MB at 4K).
    Dwm_ReleaseSnapshot()
    Stage_Enabled := false
    Stage_Started := false
    Stage_StageHwnd := 0
    Stage_Cards := []
    Stage_Geometry := Map()
    Stage_ParkOrder := []
    Stage_Targets := Map()
    Stage_RealExclusions := false
    Stage_PendingFg := 0
    Stage_ExpectFg := 0
    Stage_ExpectTick := 0
    Stage_Slot := 0
    Stage_Reserved := false
    Stage_ReserveHwnd := 0
    Stage_ReserveGui := 0
}

; Candidate windows for the current mode: the explicit test targets when there
; are any, otherwise every window appwindow.ahk accepts.  A window this engine
; already parked is always included: parking moved it off the primary monitor,
; so the geometry-based rules would reject it even though it is still ours.
Stage_Collect() {
    global Stage_Targets, Stage_RealExclusions, Stage_Geometry
    list := []
    if (Stage_Targets.Count) {
        ; Test mode: only the given windows - the strip's own window is always off
        ; limits, and realExclusions additionally applies the production rules.
        for hwnd, _ in Stage_Targets {
            if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
                continue
            if (hwnd = Strip_GetHwnd())
                continue
            if (Stage_Geometry.Has(hwnd)) {
                list.Push(hwnd)
                continue
            }
            if (Stage_RealExclusions && !APP_IsManageable(hwnd))
                continue
            list.Push(hwnd)
        }
        return list
    }
    for hwnd in WinGetList() {
        if (hwnd = Strip_GetHwnd())
            continue
        ; A parked window no longer passes the geometry-based rules (its centre is
        ; off the primary monitor); it is still this engine's window, so keep it.
        if (Stage_Geometry.Has(hwnd)) {
            list.Push(hwnd)
            continue
        }
        if (APP_IsManageable(hwnd))
            list.Push(hwnd)
    }
    return list
}

Stage_IsCandidate(hwnd) {
    global Stage_Targets, Stage_RealExclusions, Stage_Geometry
    if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
        return false
    if (hwnd = Strip_GetHwnd())
        return false
    ; A window this engine parked has been moved off the primary monitor, so the
    ; geometry-based exclusion rules (notably appwindow.ahk's "other monitor")
    ; no longer describe it.  It is still ours to manage.  This check MUST stay
    ; before the mode branches: without it, clicking a card, or following the
    ; foreground to a parked window, silently does nothing in real (non-test) mode.
    if (Stage_Geometry.Has(hwnd))
        return true
    if (Stage_Targets.Count) {
        if (!Stage_Targets.Has(hwnd))
            return false
        ; A test can opt into the production exclusion rules (realExclusions).
        if (Stage_RealExclusions)
            return APP_IsManageable(hwnd)
        return true
    }
    return APP_IsManageable(hwnd)
}

; =============================================================================
; Reconcile: pick the window on stage, park everything else, refresh the cards
; =============================================================================
Stage_Reconcile() {
    global Stage_StageHwnd, Stage_Geometry

    candidates := Stage_Collect()
    if (!candidates.Length) {
        Stage_StageHwnd := 0
        Stage_UpdateCards()
        return
    }

    stage := 0
    if (Stage_StageHwnd && Stage_ListHas(candidates, Stage_StageHwnd))
        stage := Stage_StageHwnd
    if (!stage) {
        foreground := 0
        try foreground := WinExist("A")
        if (foreground && Stage_ListHas(candidates, foreground))
            stage := foreground
    }
    if (!stage)
        stage := candidates[1]

    ; If a previous round parked the chosen window, bring it back first.
    if (Stage_Geometry.Has(stage))
        Stage_Unpark(stage)
    for hwnd in candidates {
        if (hwnd = stage)
            continue
        Stage_Park(hwnd)
    }
    Stage_StageHwnd := stage
    Stage_UpdateCards()
}

; =============================================================================
; Parking
; =============================================================================
Stage_Park(hwnd) {
    global Stage_Geometry, Stage_ParkOrder, Stage_Prop, Stage_Slot
         , Stage_ParkDx, Stage_ParkDy, Stage_ParkSlotDx, Stage_ParkSlotDy
         , Stage_ParkVisiblePx, Stage_RedrawOnPark, Stage_LogTag

    if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
        return false
    if (Stage_Geometry.Has(hwnd))
        return true
    try {
        ; A maximized window ignores WinMove; restore it first and remember the
        ; state so the window can be maximized again when it comes back.
        minmax := 0
        try minmax := WinGetMinMax("ahk_id " hwnd)
        if (minmax != 0)
            WinRestore("ahk_id " hwnd)
        WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
        if (w <= 0 || h <= 0) {
            LogWrite(Stage_LogTag, "not parking a window without a size: " Stage_WindowLabel(hwnd))
            return false
        }

        slot := Stage_Slot
        state := {x: x, y: y, w: w, h: h, minmax: minmax, slot: slot
                , owned: [], degraded: false}

        ; The parking position is configuration (see the constants at the top):
        ; either completely outside the virtual screen, staggered per slot, or -
        ; with Stage_ParkVisiblePx - pinned just outside the right edge with a
        ; small sliver still on screen.
        vx := SysGet(76)   ; SM_XVIRTUALSCREEN
        vy := SysGet(77)   ; SM_YVIRTUALSCREEN
        vw := SysGet(78)   ; SM_CXVIRTUALSCREEN
        right := vx + vw
        if (Stage_ParkVisiblePx > 0)
            parkX := right - Stage_ParkVisiblePx
        else
            parkX := right + Stage_ParkDx + slot * Stage_ParkSlotDx
        parkY := vy + Stage_ParkDy + slot * Stage_ParkSlotDy

        ; One PrintWindow snapshot while the window is still on screen: a window
        ; parked off screen stops painting, so the frame DWM already has is the
        ; one the card would keep showing.  Dwm_Snapshot makes that frame current
        ; (see dwm.ahk; RedrawWindow does not work for this).
        if (Stage_RedrawOnPark)
            Dwm_Snapshot(hwnd)

        ; Stamp before moving: if this process dies right after the move, the next
        ; start finds the mark and pulls the window back (Stage_Recover).
        DllCall("SetPropW", "Ptr", hwnd, "WStr", Stage_Prop
              , "Ptr", Stage_GetPidMarker())
        try WinMove(parkX, parkY, w, h, "ahk_id " hwnd)
        catch {
            DllCall("RemovePropW", "Ptr", hwnd, "WStr", Stage_Prop)
            return false
        }

        ; Some windows clamp themselves back on screen.  Minimizing is the
        ; fallback: the card thumbnail may show blank then, which is a known
        ; degradation but better than a window covering the screen.
        aX := 0
        aY := 0
        aW := 0
        aH := 0
        try WinGetPos(&aX, &aY, &aW, &aH, "ahk_id " hwnd)
        if (!Stage_ParkPositionAccepted(aX, aY, aW, aH)) {
            state.degraded := true
            LogWrite(Stage_LogTag, "window would not stay parked, parking it minimized: "
                   . Stage_WindowLabel(hwnd))
            try WinMinimize("ahk_id " hwnd)
        }

        ; Owned popups (a modal dialog, a palette) follow their owner off screen.
        Stage_ParkOwned(hwnd, state, parkX, parkY)

        Stage_Slot += 1
        Stage_Geometry[hwnd] := state
        Stage_ParkOrder.Push(hwnd)
        return true
    } catch as e {
        ; Never leave the mark behind on a window we could not park.
        try DllCall("RemovePropW", "Ptr", hwnd, "WStr", Stage_Prop)
        LogWrite(Stage_LogTag, "parking failed: " e.Message " (" Stage_WindowLabel(hwnd) ")")
        return false
    }
}

; Did the window really end up where the parking configuration wants it?  A
; window that clamps its own position back on screen is not parked at all; the
; caller falls back to minimizing it instead.
Stage_ParkPositionAccepted(x, y, w, h) {
    global Stage_ParkVisiblePx
    vx := SysGet(76)
    vw := SysGet(78)
    right := vx + vw
    if (Stage_ParkVisiblePx > 0) {
        ; Only the configured sliver may be inside the screen.
        return Abs(x - (right - Stage_ParkVisiblePx)) <= 2
    }
    return !APP_RectOnScreen(x, y, w, h)
}

; Move the visible owned windows of hwnd along with it, remembering their own
; rectangles so they come back unchanged.
Stage_ParkOwned(ownerHwnd, state, parkX, parkY) {
    global Stage_Prop
    if (!IsObject(state.owned))
        state.owned := []
    for owned in WinGetList() {
        if (owned = ownerHwnd)
            continue
        try {
            if (DllCall("GetWindow", "Ptr", owned, "UInt", 4, "Ptr") != ownerHwnd)   ; GW_OWNER
                continue
            if (!DllCall("IsWindowVisible", "Ptr", owned))
                continue
            minmax := 0
            try minmax := WinGetMinMax("ahk_id " owned)
            if (minmax != 0)
                WinRestore("ahk_id " owned)
            WinGetPos(&x, &y, &w, &h, "ahk_id " owned)
            if (w <= 0 || h <= 0)
                continue
            DllCall("SetPropW", "Ptr", owned, "WStr", Stage_Prop
                  , "Ptr", Stage_GetPidMarker())
            WinMove(parkX + 24, parkY + 24, w, h, "ahk_id " owned)
            state.owned.Push({hwnd: owned, x: x, y: y, w: w, h: h, minmax: minmax})
        } catch {
            continue
        }
    }
}

; Restore one parked window (and the owned popups that followed it) and remove
; the parking mark.  Safe for windows that vanished meanwhile.
Stage_Unpark(hwnd) {
    global Stage_Geometry, Stage_ParkOrder, Stage_Prop

    if (!Stage_Geometry.Has(hwnd)) {
        ; Not ours: do not touch it, and do not remove another instance's mark.
        return false
    }
    state := Stage_Geometry[hwnd]
    if (DllCall("IsWindow", "Ptr", hwnd)) {
        try {
            ; A window parked minimized (the degraded fallback) has to be restored
            ; before it can be placed; a normal window ignores the call.
            WinRestore("ahk_id " hwnd)
            WinMove(state.x, state.y, state.w, state.h, "ahk_id " hwnd)
            if (state.minmax = 1)
                WinMaximize("ahk_id " hwnd)
        } catch {
        }
        DllCall("RemovePropW", "Ptr", hwnd, "WStr", Stage_Prop)
    }
    if (IsObject(state.owned)) {
        for owned in state.owned {
            if (DllCall("IsWindow", "Ptr", owned.hwnd)) {
                try {
                    WinRestore("ahk_id " owned.hwnd)
                    WinMove(owned.x, owned.y, owned.w, owned.h, "ahk_id " owned.hwnd)
                    if (owned.minmax = 1)
                        WinMaximize("ahk_id " owned.hwnd)
                } catch {
                }
            }
            DllCall("RemovePropW", "Ptr", owned.hwnd, "WStr", Stage_Prop)
        }
    }
    Stage_Geometry.Delete(hwnd)
    remaining := []
    for parkedHwnd in Stage_ParkOrder {
        if (parkedHwnd != hwnd)
            remaining.Push(parkedHwnd)
    }
    Stage_ParkOrder := remaining
    return true
}

Stage_RestoreAll() {
    global Stage_ParkOrder, Stage_Geometry

    ; Reverse parking order, so the windows that were parked last (usually the
    ; most recently used ones) are placed back first.
    order := Stage_ParkOrder.Clone()
    while (order.Length)
        Stage_Unpark(order.Pop())
    ; Anything marked but not in the order (should not happen) is restored too.
    for hwnd, _ in Stage_Geometry.Clone()
        Stage_Unpark(hwnd)
    Stage_ParkOrder := []
}

; =============================================================================
; Stage area reservation (shell AppBar)
; -----------------------------------------------------------------------------
; The strip is a floating window, so without help a maximized window would keep
; its full monitor rectangle and slide underneath the cards.  While the strip is
; visible the engine therefore reserves the strip's width as an AppBar on the
; left edge of the primary monitor - the same mechanism a docked toolbar uses.
; Windows then reports a smaller work area, maximized windows stop at the strip,
; and already maximized windows are re-laid-out by the shell when the reservation
; appears or disappears.  ABM_REMOVE restores the work area exactly, and the
; shell drops the reservation by itself if the owner process dies.
;
; The owner is a hidden 1x1 window; a layered window was measured to make ABM_NEW
; ineffective, and the strip itself must not be the owner (the shell would reserve
; the strip's whole height as a giant band).
; =============================================================================

; Build an APPBARDATA (64-bit layout, 48 bytes): cbSize(0, UInt), hWnd(8, Ptr),
; uCallbackMessage(16, UInt), uEdge(20, UInt), rc(24..40, four Int), lParam(40).
Stage_AppBarData(hwnd, edge, left, top, right, bottom) {
    data := Buffer(48, 0)
    NumPut("UInt", 48, data, 0)         ; cbSize
    NumPut("Ptr", hwnd, data, 8)        ; hWnd
    NumPut("UInt", 0, data, 16)         ; uCallbackMessage (no callback needed)
    NumPut("UInt", edge, data, 20)      ; uEdge
    NumPut("Int", left, data, 24)
    NumPut("Int", top, data, 28)
    NumPut("Int", right, data, 32)
    NumPut("Int", bottom, data, 36)
    NumPut("Ptr", 0, data, 40)          ; lParam
    return data
}

; Register the strip width as a left AppBar.  False (with an info log) when the
; shell refuses; the caller then keeps the old floating-strip behaviour.
; The return type of SHAppBarMessage must be "UPtr": "UInt_PTR" makes AHK throw
; "Invalid return type".
Stage_ReserveStageArea() {
    global Stage_Reserved, Stage_ReserveHwnd, Stage_ReserveGui, Stage_LogTag
         , ABM_NEW, ABM_QUERYPOS, ABM_SETPOS, ABE_LEFT

    if (Stage_Reserved)
        return true
    if (A_PtrSize != 8) {
        LogWrite(Stage_LogTag, "appbar reservation refused (only the 64-bit APPBARDATA layout is implemented)")
        return false
    }

    ; 1x1 normal (non-layered) window hidden underneath the strip.
    ownerGui := Gui("+AlwaysOnTop -Caption +ToolWindow -DPIScale +E0x08000000"
                  , "AHK_StageManager_Reserve")
    bounds := Strip_GetBounds()
    ownerGui.Show("x" bounds.x " y" bounds.y " w1 h1 NA")
    hwnd := ownerGui.Hwnd
    width := Strip_GetWidth()

    MonitorGetWorkArea(MonitorGetPrimary(), &wl, &wt, &wr, &wb)
    data := Stage_AppBarData(hwnd, ABE_LEFT, wl, wt, wl + width, wb)
    if (!DllCall("shell32\SHAppBarMessage", "UInt", ABM_NEW, "Ptr", data, "UPtr")) {
        LogWrite(Stage_LogTag, "appbar reservation refused (ABM_NEW=0); strip stays floating")
        try ownerGui.Destroy()
        return false
    }
    ; Let the shell adjust the proposed rectangle first (other appbars, taskbar
    ; layout), then reserve the returned rectangle.
    DllCall("shell32\SHAppBarMessage", "UInt", ABM_QUERYPOS, "Ptr", data, "UPtr")
    left := NumGet(data, 24, "Int")
    top := NumGet(data, 28, "Int")
    right := NumGet(data, 32, "Int")
    bottom := NumGet(data, 36, "Int")
    if (!DllCall("shell32\SHAppBarMessage", "UInt", ABM_SETPOS, "Ptr", data, "UPtr")) {
        removeData := Stage_AppBarData(hwnd, ABE_LEFT, 0, 0, 0, 0)
        DllCall("shell32\SHAppBarMessage", "UInt", ABM_REMOVE, "Ptr", removeData, "UPtr")
        LogWrite(Stage_LogTag, "appbar reservation refused (ABM_SETPOS=0); strip stays floating")
        try ownerGui.Destroy()
        return false
    }

    Stage_Reserved := true
    Stage_ReserveHwnd := hwnd
    Stage_ReserveGui := ownerGui
    MonitorGetWorkArea(MonitorGetPrimary(), &al, &at, &ar, &ab)
    LogWrite(Stage_LogTag, "appbar reserved " width "px: rc=" left "," top "," right ","
           . bottom " work area left " wl " -> " al)
    return true
}

; Drop the reservation (idempotent) and destroy the owner window.  Maximized
; windows widen back by themselves.
Stage_ReleaseStageArea() {
    global Stage_Reserved, Stage_ReserveHwnd, Stage_ReserveGui, Stage_LogTag
         , ABM_REMOVE, ABE_LEFT

    if (!Stage_Reserved && !Stage_ReserveHwnd && !Stage_ReserveGui)
        return false
    wasReserved := Stage_Reserved
    if (Stage_ReserveHwnd) {
        data := Stage_AppBarData(Stage_ReserveHwnd, ABE_LEFT, 0, 0, 0, 0)
        DllCall("shell32\SHAppBarMessage", "UInt", ABM_REMOVE, "Ptr", data, "UPtr")
    }
    Stage_Reserved := false
    Stage_ReserveHwnd := 0
    if (Stage_ReserveGui) {
        try Stage_ReserveGui.Destroy()
        Stage_ReserveGui := 0
    }
    if (wasReserved) {
        MonitorGetWorkArea(MonitorGetPrimary(), &wl, &wt, &wr, &wb)
        LogWrite(Stage_LogTag, "appbar reservation removed; work area left=" wl)
    }
    return true
}

; Keep the reservation in step with the strip.  This is an idempotent state
; machine: it only registers/removes when the strip's visibility changes, never
; on every poll.
Stage_SyncReservation() {
    global Stage_ReserveSpace, Stage_Reserved
    if (!Stage_ReserveSpace) {
        if (Stage_Reserved)
            Stage_ReleaseStageArea()
        return false
    }
    if (Strip_IsVisible()) {
        if (!Stage_Reserved)
            return Stage_ReserveStageArea()
        return true
    }
    if (Stage_Reserved)
        Stage_ReleaseStageArea()
    return false
}

; =============================================================================
; Cards / strip
; =============================================================================
Stage_UpdateCards() {
    global Stage_StageHwnd, Stage_ParkOrder, Stage_Cards, Stage_OnCardsChanged

    cards := []
    for hwnd in Stage_ParkOrder {
        if (hwnd = Stage_StageHwnd)
            continue
        if (!DllCall("IsWindow", "Ptr", hwnd))
            continue
        cards.Push({hwnd: hwnd, title: Stage_SafeTitle(hwnd)
                  , cls: Stage_SafeClass(hwnd), parked: true})
    }

    changed := (cards.Length != Stage_Cards.Length)
    if (!changed) {
        for index, card in cards {
            if (card.hwnd != Stage_Cards[index].hwnd) {
                changed := true
                break
            }
        }
    }
    if (!changed) {
        ; Same cards: only thumbnails that are missing need work.
        Strip_EnsureThumbnails()
        return cards
    }

    Stage_Cards := cards
    list := []
    for card in cards
        list.Push(card.hwnd)
    Strip_SetCards(list)
    ; Strip_SetCards shows or hides the strip; keep the work-area reservation in
    ; step (idempotent: only a visibility change registers/removes the AppBar).
    Stage_SyncReservation()
    if (Stage_OnCardsChanged) {
        ; Pull the function out first: obj.fn() would pass the object as an
        ; extra argument.
        callback := Stage_OnCardsChanged
        try callback(cards)
    }
    return cards
}

; A card was clicked: put that window on stage.
Stage_OnCardClick(hwnd, *) {
    Stage_Activate(hwnd)
}

; =============================================================================
; Foreground hook
; =============================================================================
Stage_InstallHook() {
    global Stage_Hook, Stage_HookCb, Stage_LogTag
    static EVENT_SYSTEM_FOREGROUND   := 0x0003
    static WINEVENT_OUTOFCONTEXT     := 0x0000
    static WINEVENT_SKIPOWNPROCESS   := 0x0002

    Stage_HookCb := CallbackCreate(Stage_OnForegroundEvent, , 7)
    Stage_Hook := DllCall("SetWinEventHook"
        , "UInt", EVENT_SYSTEM_FOREGROUND, "UInt", EVENT_SYSTEM_FOREGROUND
        , "Ptr", 0, "Ptr", Stage_HookCb
        , "UInt", 0, "UInt", 0
        , "UInt", WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS
        , "Ptr")
    if (!Stage_Hook)
        LogWrite(Stage_LogTag, "SetWinEventHook failed, falling back to the poll")
    return Stage_Hook
}

; Called for every foreground change.  Only record it and hand the work back to
; the message queue; never move windows from inside the hook.
Stage_OnForegroundEvent(hook, event, hwnd, idObject, idChild, thread, time) {
    global Stage_Enabled, Stage_PendingFg
    if (idObject != 0 || idChild != 0)
        return
    if (!Stage_Enabled || !hwnd)
        return
    ; Ignore exactly the event our own activation causes (0-32 ms after it).
    if (Stage_IsExpectedForeground(hwnd))
        return
    Stage_PendingFg := hwnd
    SetTimer(Stage_ProcessForeground, -1)
}

; True for the one foreground event this engine is itself causing: the window it
; just asked for, within Stage_ExpectMs.  Any other window - including a real
; user switch right after our activation - is not expected and is handled.
Stage_IsExpectedForeground(hwnd) {
    global Stage_ExpectFg, Stage_ExpectTick, Stage_ExpectMs
    if (!hwnd || !Stage_ExpectFg || hwnd != Stage_ExpectFg)
        return false
    return (A_TickCount - Stage_ExpectTick) < Stage_ExpectMs
}

Stage_ProcessForeground() {
    global Stage_PendingFg, Stage_OnForeground
    hwnd := Stage_PendingFg
    Stage_PendingFg := 0
    if (!hwnd)
        return
    if (Stage_OnForeground) {
        ; Observational only (tests/diagnostics): never move windows from here.
        callback := Stage_OnForeground
        try callback(hwnd)
    }
    Stage_HandleForeground(hwnd)
}

; Make a managed window that became foreground the window on stage, unless the
; change was caused by us or the window is not ours to manage.
Stage_HandleForeground(hwnd) {
    global Stage_Enabled, Stage_StageHwnd

    if (!Stage_Enabled || !hwnd)
        return false
    if (hwnd = Stage_StageHwnd)
        return false
    if (!DllCall("IsWindow", "Ptr", hwnd))
        return false
    if (Stage_IsExpectedForeground(hwnd))
        return false
    if (!Stage_IsCandidate(hwnd))
        return false
    return Stage_Activate(hwnd, true)
}

; =============================================================================
; Poll: repair the strip, forget closed windows, and back up the hook
; =============================================================================
Stage_Poll() {
    global Stage_Enabled, Stage_Geometry, Stage_StageHwnd, Stage_ParkOrder
         , Stage_Prop, Stage_LogTag

    if (!Stage_Enabled)
        return
    ; Forget parked windows that were closed while they were parked: restoring is
    ; impossible and the card has to disappear.
    for hwnd, state in Stage_Geometry.Clone() {
        if (DllCall("IsWindow", "Ptr", hwnd))
            continue
        if (IsObject(state.owned)) {
            for owned in state.owned
                DllCall("RemovePropW", "Ptr", owned.hwnd, "WStr", Stage_Prop)   ; harmless
        }
        Stage_Geometry.Delete(hwnd)
    }
    if (Stage_StageHwnd && !DllCall("IsWindow", "Ptr", Stage_StageHwnd))
        Stage_StageHwnd := 0
    Stage_PruneParkOrder()
    ; The hook is the main trigger, but polling it too keeps the engine working
    ; if SetWinEventHook was refused (it can be blocked in some sessions).
    foreground := 0
    try foreground := WinExist("A")
    if (foreground)
        Stage_HandleForeground(foreground)
    Stage_UpdateCards()
    ; Keep the hover state honest (WM_MOUSEMOVE stops when the pointer leaves the
    ; strip) and optionally refresh the card under the pointer.
    Strip_PollHover()
    Strip_RefreshHovered()
}

Stage_PruneParkOrder() {
    global Stage_ParkOrder, Stage_Geometry
    remaining := []
    for hwnd in Stage_ParkOrder
        if (Stage_Geometry.Has(hwnd))
            remaining.Push(hwnd)
    Stage_ParkOrder := remaining
}

; =============================================================================
; Crash recovery
; =============================================================================
; Move windows that carry the parking mark back on screen when the process that
; parked them is gone.  Called once at startup; it touches no other window.
Stage_Recover() {
    global Stage_Prop, Stage_LogTag

    recovered := 0
    previous := DetectHiddenWindows(true)
    try {
        for hwnd in WinGetList() {
            try {
                if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
                    continue
                marker := DllCall("GetPropW", "Ptr", hwnd, "WStr", Stage_Prop, "Ptr")
                if (!marker)
                    continue
                ; A live stage manager still owns this window: leave it parked.
                if (marker != DllCall("GetCurrentProcessId", "UInt") && ProcessExist(marker))
                    continue
                ; A minimized window's reported position is meaningless; restore
                ; it first so the real rectangle can be read.
                if (WinGetMinMax("ahk_id " hwnd) = -1)
                    try WinRestore("ahk_id " hwnd)
                WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
                ; The window's centre decides: a parked window may keep a thin
                ; sliver on screen (Stage_ParkVisiblePx), but its centre is still
                ; outside every monitor, and that is what must come back.
                if (APP_MonitorIndexAt(x + w // 2, y + h // 2) = 0) {
                    Stage_CenterOnPrimary(&x, &y, &w, &h)
                    try WinMove(x, y, w, h, "ahk_id " hwnd)
                    recovered += 1
                }
                DllCall("RemovePropW", "Ptr", hwnd, "WStr", Stage_Prop)
            } catch {
                continue
            }
        }
    } finally {
        DetectHiddenWindows(previous)
    }
    if (recovered)
        LogWrite(Stage_LogTag, "recovered " recovered " window(s) left parked by a previous run")
    return recovered
}

; Place a rectangle inside the primary work area, a little left of and above the
; centre (where the eye lands first) instead of exactly centred.
Stage_CenterOnPrimary(&x, &y, &w, &h) {
    MonitorGetWorkArea(MonitorGetPrimary(), &left, &top, &right, &bottom)
    areaW := right - left
    areaH := bottom - top
    if (w > areaW)
        w := areaW
    if (h > areaH)
        h := areaH
    x := left + Round((areaW - w) * 0.36)
    y := top + Round((areaH - h) * 0.30)
}

; =============================================================================
; Small helpers
; =============================================================================
; Focus a window, working around the foreground lock like dshwin.ahk does.
Stage_Focus(hwnd) {
    if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
        return false
    try {
        if (WinGetMinMax("ahk_id " hwnd) = -1)
            WinRestore("ahk_id " hwnd)
    } catch {
    }
    try WinActivate("ahk_id " hwnd)
    if (WinActive("ahk_id " hwnd))
        return true

    ; The foreground lock can still refuse a background process.  Attaching to the
    ; foreground thread for the duration of the call is the standard way around.
    foreground := DllCall("GetForegroundWindow", "Ptr")
    if (!foreground) {
        DllCall("SetForegroundWindow", "Ptr", hwnd)
        return DllCall("GetForegroundWindow", "Ptr") = hwnd
    }
    foregroundThread := DllCall("GetWindowThreadProcessId", "Ptr", foreground, "Ptr", 0, "UInt")
    thisThread := DllCall("GetCurrentThreadId", "UInt")
    DllCall("AttachThreadInput", "UInt", thisThread, "UInt", foregroundThread, "Int", 1)
    DllCall("SetForegroundWindow", "Ptr", hwnd)
    DllCall("AttachThreadInput", "UInt", thisThread, "UInt", foregroundThread, "Int", 0)
    return DllCall("GetForegroundWindow", "Ptr") = hwnd
}

Stage_ListHas(list, hwnd) {
    for item in list
        if (item = hwnd)
            return true
    return false
}

Stage_SafeTitle(hwnd) {
    try
        return WinGetTitle("ahk_id " hwnd)
    return ""
}

Stage_SafeClass(hwnd) {
    try
        return WinGetClass("ahk_id " hwnd)
    return ""
}

; Compact window description for the log: handle, class and a shortened title.
Stage_WindowLabel(hwnd) {
    cls := Stage_SafeClass(hwnd)
    title := Stage_SafeTitle(hwnd)
    if (StrLen(title) > 40)
        title := SubStr(title, 1, 40) "..."
    return "0x" Format("{:X}", hwnd) " [" cls "] " title
}
