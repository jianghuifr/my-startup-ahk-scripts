; =============================================================================
; strip.ahk -- the card strip on the left edge of the primary screen
; -----------------------------------------------------------------------------
; A WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW popup: it never takes the focus, never
; appears in Alt+Tab or the taskbar.  Each card is a DWM thumbnail of a parked
; window, composited by the system, so the strip itself needs no per-frame timer
; and no screenshots.  The thumbnail is a snapshot: a parked window stops
; painting, so DWM freezes its frame and the card looks frozen.  The engine
; therefore takes a PrintWindow snapshot of the source of the hovered card on a
; timer (Stage_ThumbHoverRedrawMs, 800 ms by default) - hover a card to see its
; content move; it is not a continuous live feed.
;
; The strip is as tall as its cards (plus margins) and vertically centred in the
; work area; only when the cards no longer fit does it become full height and
; scroll with the wheel.
;
;   Strip_Start(onClick)        create the strip (hidden until cards arrive)
;   Strip_Stop()                unregister the thumbnails, destroy the window
;   Strip_SetCards(hwnds)       show these windows as cards, first one on top
;   Strip_IsVisible() -> bool
;   Strip_GetLayout()           array of {index, hwnd, x, y, w, h}: card
;                               rectangles in SCREEN coordinates (tests, hit tests)
;   Strip_GetHwnd()            0 when the strip is not created
;   Strip_GetWidth()           strip width in physical pixels (for the AppBar)
;   Strip_GetBounds()           {x, y, w, h} of the strip window in screen coords
;   Strip_EnsureThumbnails()    (re)register thumbnails that are missing
;   Strip_ScrollBy(delta)       scroll the cards (positive = towards the end)
;   Strip_GetThumbnailCount()   number of cards with a registered thumbnail
;   Strip_SetHoverRedrawMs(ms)  engine knob: snapshot the hovered card this often
;                               (0 = never; the engine sets 800 ms by default)
;   Strip_RefreshHovered()      called from the engine poll; see above
;   Strip_PollHover()           clear the hover when the pointer left the strip
;   Strip_RefreshThumbnail(hwnd) one-off PrintWindow snapshot + thumbnail update
;
; Clicking a card calls onClick(hwnd).  Both clicking and the wheel are handled
; with OnMessage plus our own hit testing because the window is NOACTIVATE: a
; normal GUI event would need the focus the strip deliberately never takes.
;
; The layout is in physical pixels: 200 logical pixels wide (175% scaling here
; makes that 350), 16:9 cards, 10 logical pixels of gap, and the strip starts at
; the work area's top so the top taskbar does not cover it.
; =============================================================================

#Include %A_LineFile%\..\dwm.ahk
#Include %A_LineFile%\..\..\logging.ahk

Strip_Gui := 0
Strip_Hwnd := 0
Strip_Visible := false
Strip_Cards := []              ; hwnds, first card on top
Strip_Thumbs := Map()          ; hwnd -> DWM thumbnail id
Strip_ThumbRetry := Map()      ; hwnd -> tick of the last failed registration
Strip_Scroll := 0
Strip_Hover := 0               ; 1-based index of the card under the pointer
Strip_OnClick := 0
; Optional hover refresh (see Strip_RefreshHovered): 0 disables it.  The engine
; sets this from its Stage_ThumbHoverRedrawMs option.
Strip_HoverRedrawMs := 0
Strip_LastHoverRedraw := 0
Strip_LastWheelTick := 0      ; dedupe between the OnMessage and hotkey wheel paths
Strip_Scale := 1.0
Strip_Width := 200
Strip_Margin := 8
Strip_Gap := 10
Strip_CardW := 184
Strip_CardH := 104
Strip_Pitch := 114
Strip_ClientH := 0
Strip_ScreenX := 0
Strip_ScreenY := 0
Strip_WorkTop := 0      ; top of the primary work area (below the top taskbar)
Strip_WorkH := 0        ; height of the primary work area

; WM_* used by the hit testing below.
Strip_WM_MOUSEMOVE   := 0x0200
Strip_WM_LBUTTONUP   := 0x0202
Strip_WM_MOUSEWHEEL  := 0x020A

Strip_Start(onClick := 0) {
    global Strip_Gui, Strip_Hwnd, Strip_Visible, Strip_Scale, Strip_Width
         , Strip_Margin, Strip_Gap, Strip_CardW, Strip_CardH, Strip_Pitch
         , Strip_ClientH, Strip_ScreenX, Strip_ScreenY, Strip_WorkTop, Strip_WorkH
         , Strip_OnClick, Strip_Cards, Strip_Thumbs, Strip_ThumbRetry, Strip_Scroll
         , Strip_Hover, Strip_LastHoverRedraw, Strip_LastWheelTick

    if (Strip_Hwnd && DllCall("IsWindow", "Ptr", Strip_Hwnd)) {
        Strip_OnClick := onClick
        return Strip_Hwnd
    }

    Strip_OnClick := onClick
    Strip_Cards := []
    Strip_Thumbs := Map()
    Strip_ThumbRetry := Map()
    Strip_Scroll := 0
    Strip_Hover := 0
    Strip_LastHoverRedraw := 0
    Strip_LastWheelTick := 0

    ; -DPIScale keeps AHK from scaling the coordinates it is given, so everything
    ; here is physical pixels - the same unit DWM reports for thumbnails.  The
    ; scale comes from the window itself, falling back to the system DPI.
    g := Gui("+AlwaysOnTop -Caption +ToolWindow -DPIScale +E0x08000000 +E0x80"
           , "AHK_StageManager_Strip")
    g.MarginX := 0
    g.MarginY := 0
    g.BackColor := 0x1B1B20
    Strip_Gui := g
    Strip_Hwnd := g.Hwnd

    dpi := 0
    try dpi := DllCall("GetDpiForWindow", "Ptr", g.Hwnd, "UInt")
    if (!dpi)
        dpi := A_ScreenDPI
    Strip_Scale := (dpi > 0) ? dpi / 96 : 1.0
    if (Strip_Scale < 1)
        Strip_Scale := 1.0

    ; 200 logical pixels wide, cards 16:9, 10 logical pixels apart.
    Strip_Width := Round(200 * Strip_Scale)
    Strip_Margin := Round(8 * Strip_Scale)
    Strip_Gap := Round(10 * Strip_Scale)
    Strip_CardW := Strip_Width - 2 * Strip_Margin
    Strip_CardH := Round(Strip_CardW * 9 / 16)
    Strip_Pitch := Strip_CardH + Strip_Gap

    ; Anchored to the primary work area's top-left corner: the y offset skips the
    ; top taskbar.  The height is decided per card list by Strip_ApplyGeometry():
    ; it fits the cards while they fit, and only then becomes the whole work area
    ; so the list can scroll.
    MonitorGetWorkArea(MonitorGetPrimary(), &wl, &wt, &wr, &wb)
    Strip_ScreenX := wl
    Strip_WorkTop := wt
    Strip_WorkH := wb - wt
    Strip_ScreenY := Strip_WorkTop
    Strip_ClientH := Strip_WorkH

    Strip_Visible := false
    Strip_InstallMessageHandlers()
    return Strip_Hwnd
}

Strip_Stop() {
    global Strip_Gui, Strip_Hwnd, Strip_Visible, Strip_Cards, Strip_Thumbs
         , Strip_ThumbRetry, Strip_Scroll, Strip_Hover

    try {
        for _, id in Strip_Thumbs
            Dwm_UnregisterThumbnail(id)
    }
    Strip_Thumbs := Map()
    Strip_ThumbRetry := Map()
    Strip_Cards := []
    Strip_Hover := 0
    Strip_Scroll := 0
    Strip_Visible := false
    if (Strip_Gui) {
        try Strip_Gui.Destroy()
    }
    Strip_Gui := 0
    Strip_Hwnd := 0
}

Strip_IsVisible() {
    global Strip_Visible, Strip_Hwnd
    if (!Strip_Visible || !Strip_Hwnd)
        return false
    return DllCall("IsWindowVisible", "Ptr", Strip_Hwnd) ? true : false
}

Strip_GetHwnd() {
    global Strip_Hwnd
    return Strip_Hwnd
}

; Width of the strip in physical pixels; the engine reserves exactly this much
; desktop width as an AppBar while the strip is visible.
Strip_GetWidth() {
    global Strip_Width
    return Strip_Width
}

Strip_GetBounds() {
    global Strip_ScreenX, Strip_ScreenY, Strip_Width, Strip_ClientH
    ; The rectangle of the strip window itself; hit testing and tests use it, so
    ; it follows the content-fitting height below.
    return {x: Strip_ScreenX, y: Strip_ScreenY, w: Strip_Width, h: Strip_ClientH}
}

; Decide the window height for the current cards.  While the cards fit in the
; work area the strip is exactly as tall as the content plus its top/bottom
; margins and vertically centred, so it does not cover the whole left edge; once
; they do not fit it becomes the whole work area and the list scrolls.
Strip_ApplyGeometry() {
    global Strip_Gui, Strip_Hwnd, Strip_Cards, Strip_Pitch, Strip_Gap, Strip_Margin
         , Strip_Width, Strip_ClientH, Strip_ScreenX, Strip_ScreenY
         , Strip_WorkTop, Strip_WorkH, Strip_Visible

    if (!Strip_Hwnd)
        return
    if (!Strip_Cards.Length) {
        Strip_ClientH := Strip_WorkH
        Strip_ScreenY := Strip_WorkTop
        return
    }
    content := Strip_Cards.Length * Strip_Pitch - Strip_Gap
    wanted := content + 2 * Strip_Margin
    if (wanted <= Strip_WorkH) {
        Strip_ClientH := wanted
        Strip_ScreenY := Strip_WorkTop + (Strip_WorkH - wanted) // 2
    } else {
        Strip_ClientH := Strip_WorkH
        Strip_ScreenY := Strip_WorkTop
    }
    ; Move/resize without activating; the thumbnails keep their client
    ; rectangles, which only depends on the card index and the scroll.
    if (Strip_Visible) {
        DllCall("SetWindowPos", "Ptr", Strip_Hwnd, "Ptr", 0
              , "Int", Strip_ScreenX, "Int", Strip_ScreenY
              , "Int", Strip_Width, "Int", Strip_ClientH
              , "UInt", 0x0014)   ; SWP_NOZORDER | SWP_NOACTIVATE
    }
}

; Replace the card list; thumbnails for windows that stay keep working, the rest
; are unregistered.  Called by the engine whenever the parked set changes.
Strip_SetCards(hwnds) {
    global Strip_Cards, Strip_Thumbs, Strip_ThumbRetry, Strip_Scroll, Strip_Hover
    if (!Strip_Hwnd)
        return

    keep := Map()
    for hwnd in hwnds
        keep[hwnd] := true
    for hwnd, id in Strip_Thumbs.Clone() {
        if (!keep.Has(hwnd)) {
            Dwm_UnregisterThumbnail(id)
            Strip_Thumbs.Delete(hwnd)
        }
    }
    for hwnd, _ in Strip_ThumbRetry.Clone()
        if (!keep.Has(hwnd))
            Strip_ThumbRetry.Delete(hwnd)

    Strip_Cards := []
    for hwnd in hwnds
        Strip_Cards.Push(hwnd)
    Strip_Hover := 0
    Strip_ApplyGeometry()

    if (Strip_Cards.Length) {
        Strip_Show()
        Strip_ScrollClamp()
        Strip_EnsureThumbnails()
        Strip_UpdateLayout()
    } else {
        Strip_Hide()
    }
}

Strip_Show() {
    global Strip_Gui, Strip_Visible, Strip_ScreenX, Strip_ScreenY, Strip_Width, Strip_ClientH
    if (!Strip_Gui || Strip_Visible)
        return
    ; NA: show without activating, so the strip can never steal the focus.
    try Strip_Gui.Show("x" Strip_ScreenX " y" Strip_ScreenY
                     . " w" Strip_Width " h" Strip_ClientH " NA")
    Strip_Visible := true
}

Strip_Hide() {
    global Strip_Gui, Strip_Visible
    if (!Strip_Gui || !Strip_Visible)
        return
    try Strip_Gui.Hide()
    Strip_Visible := false
}

; (Re)register thumbnails that are missing.  A failed registration is retried no
; more than every two seconds, so a window that cannot be thumbnailed does not
; cost a DWM call on every poll.
Strip_EnsureThumbnails() {
    global Strip_Cards, Strip_Hwnd, Strip_Thumbs, Strip_ThumbRetry
    if (!Strip_Hwnd || !Strip_Cards.Length)
        return
    for i, hwnd in Strip_Cards {
        if (Strip_Thumbs.Has(hwnd) && Strip_Thumbs[hwnd])
            continue
        if (!DllCall("IsWindow", "Ptr", hwnd))
            continue
        if (Strip_ThumbRetry.Has(hwnd) && A_TickCount - Strip_ThumbRetry[hwnd] < 2000)
            continue
        id := Dwm_RegisterThumbnail(hwnd, Strip_Hwnd, Strip_CardRect(i), 255)
        if (id) {
            Strip_Thumbs[hwnd] := id
            ; Map.Delete throws on a missing key in AHK v2, so check first.
            if (Strip_ThumbRetry.Has(hwnd))
                Strip_ThumbRetry.Delete(hwnd)
        } else {
            Strip_ThumbRetry[hwnd] := A_TickCount
        }
    }
}

; Client-coordinate rectangle of the 1-based card index, honouring the scroll.
Strip_CardRect(index) {
    global Strip_Margin, Strip_Pitch, Strip_CardW, Strip_CardH, Strip_Scroll
    top := Strip_Margin + (index - 1) * Strip_Pitch - Strip_Scroll
    return {l: Strip_Margin, t: top, r: Strip_Margin + Strip_CardW, b: top + Strip_CardH}
}

Strip_ScrollClamp() {
    global Strip_Cards, Strip_Pitch, Strip_Gap, Strip_Margin, Strip_ClientH, Strip_Scroll
    content := Strip_Cards.Length * Strip_Pitch - Strip_Gap
    view := Strip_ClientH - 2 * Strip_Margin
    maxScroll := Max(0, content - view)
    Strip_Scroll := Max(0, Min(maxScroll, Strip_Scroll))
}

Strip_ScrollBy(delta) {
    global Strip_Scroll
    Strip_Scroll += Round(delta)
    Strip_ScrollClamp()
    Strip_UpdateLayout()
}

; Wheel fallback: Windows routes WM_MOUSEWHEEL to the *focused* window when the
; window under the pointer belongs to the foreground process (which only happens
; in the demo/self-test modes, where the engine process owns the focused test
; window).  A hover-scoped hotkey keeps scrolling working in that case too; in
; normal use the strip's own OnMessage handler is what receives the wheel.
#HotIf Strip_MouseOver()
WheelUp::Strip_WheelFromHotkey(-1)
WheelDown::Strip_WheelFromHotkey(1)
#HotIf

Strip_MouseOver() {
    global Strip_Hwnd
    if (!Strip_Hwnd || !DllCall("IsWindowVisible", "Ptr", Strip_Hwnd))
        return false
    bounds := Strip_GetBounds()
    mx := 0
    my := 0
    MouseGetPos(&mx, &my)
    return (mx >= bounds.x && mx < bounds.x + bounds.w
         && my >= bounds.y && my < bounds.y + bounds.h)
}

Strip_WheelFromHotkey(direction) {
    global Strip_LastWheelTick, Strip_Pitch
    ; Do not scroll twice when the window message path already handled this notch.
    if (A_TickCount - Strip_LastWheelTick < 80)
        return
    Strip_ScrollBy(direction * Strip_Pitch)
}

; Push the current card rectangles into the DWM thumbnails.  Thumbnails scrolled
; out of view are made invisible instead of being asked to draw outside.
Strip_UpdateLayout() {
    global Strip_Cards, Strip_Thumbs, Strip_Hover, Strip_ClientH
    if (!Strip_Hwnd || !Strip_Cards.Length)
        return
    for i, hwnd in Strip_Cards {
        if (!Strip_Thumbs.Has(hwnd))
            continue
        id := Strip_Thumbs[hwnd]
        if (!id)
            continue
        rect := Strip_CardRect(i)
        visible := (rect.b > 0 && rect.t < Strip_ClientH)
        ; Dim the cards that are not under the pointer; with no hovered card all
        ; of them are fully opaque.
        opacity := (Strip_Hover = 0 || Strip_Hover = i) ? 255 : 190
        Dwm_UpdateThumbnail(id, rect, opacity, visible)
    }
}

; Number of cards that currently have a registered DWM thumbnail.  Equals the
; card count when everything is fine; a test can assert on it to catch a
; thumbnail registration problem that would otherwise only show as blank cards.
Strip_GetThumbnailCount() {
    global Strip_Thumbs
    return Strip_Thumbs.Count
}

; -----------------------------------------------------------------------------
; Thumbnail freshness
; -----------------------------------------------------------------------------
; Parking a window off screen can stop it from receiving WM_PAINT, in which case
; its DWM thumbnail freezes on the last frame.  These helpers give the engine two
; narrowly scoped ways to fight that without repainting every parked window:
;
;   Strip_RefreshThumbnail(hwnd)  force one paint of that window, then re-send
;                                 its thumbnail rectangle to DWM;
;   Strip_RefreshHovered(now)     do that for the card under the pointer, at most
;                                 once per Strip_HoverRedrawMs.
;
; Both are no-ops while Strip_HoverRedrawMs is 0; the engine sets it from
; Stage_ThumbHoverRedrawMs (800 ms by default).
Strip_SetHoverRedrawMs(ms) {
    global Strip_HoverRedrawMs
    Strip_HoverRedrawMs := ms
}

; The hwnd of the card under the pointer, 0 when none.
Strip_GetHover() {
    global Strip_Hover, Strip_Cards
    if (!Strip_Hover || Strip_Hover < 1 || Strip_Hover > Strip_Cards.Length)
        return 0
    return Strip_Cards[Strip_Hover]
}

Strip_IndexOf(hwnd) {
    global Strip_Cards
    for index, cardHwnd in Strip_Cards
        if (cardHwnd = hwnd)
            return index
    return 0
}

Strip_RefreshThumbnail(hwnd) {
    global Strip_Thumbs
    if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
        return false
    ; Take a PrintWindow snapshot of the source (the only thing that brings a
    ; frozen DWM thumbnail up to date), then re-send its rectangle so the
    ; composited thumbnail is re-read.
    Dwm_Snapshot(hwnd)
    index := Strip_IndexOf(hwnd)
    if (!index || !Strip_Thumbs.Has(hwnd))
        return false
    return Dwm_UpdateThumbnail(Strip_Thumbs[hwnd], Strip_CardRect(index), 255, true)
}

; WM_MOUSEMOVE only arrives while the pointer is inside the window, so a card
; would stay "hovered" (dimmed, and the refresh target) after the pointer left.
; The engine's poll calls this to correct that.
Strip_PollHover() {
    global Strip_Hwnd, Strip_Hover
    if (!Strip_Hwnd || !Strip_Hover)
        return false
    under := 0
    MouseGetPos(, , &under)
    if (under = Strip_Hwnd)
        return false
    Strip_Hover := 0
    Strip_UpdateLayout()
    return true
}

; Called from the engine's poll (only while enabled): refresh the card under the
; pointer at the configured interval.  nowTick lets a caller pass its own clock.
Strip_RefreshHovered(nowTick := 0) {
    global Strip_HoverRedrawMs, Strip_LastHoverRedraw
    if (Strip_HoverRedrawMs <= 0)
        return false
    hwnd := Strip_GetHover()
    if (!hwnd)
        return false
    if (!nowTick)
        nowTick := A_TickCount
    if (nowTick - Strip_LastHoverRedraw < Strip_HoverRedrawMs)
        return false
    Strip_LastHoverRedraw := nowTick
    return Strip_RefreshThumbnail(hwnd)
}

; The card rectangles in screen coordinates, for tests and for the hit test.
Strip_GetLayout() {
    global Strip_Cards, Strip_ScreenX, Strip_ScreenY, Strip_CardW, Strip_CardH, Strip_ClientH
    layout := []
    for i, hwnd in Strip_Cards {
        rect := Strip_CardRect(i)
        layout.Push({index: i, hwnd: hwnd
                   , x: Strip_ScreenX + rect.l, y: Strip_ScreenY + rect.t
                   , w: Strip_CardW, h: Strip_CardH
                   , visible: (rect.b > 0 && rect.t < Strip_ClientH)})
    }
    return layout
}

; =============================================================================
; Input: OnMessage + own hit testing (the strip never has the focus)
; =============================================================================
Strip_InstallMessageHandlers() {
    global Strip_WM_MOUSEMOVE, Strip_WM_LBUTTONUP, Strip_WM_MOUSEWHEEL
    OnMessage(Strip_WM_MOUSEMOVE, Strip_OnMouseMove)
    OnMessage(Strip_WM_LBUTTONUP, Strip_OnLButtonUp)
    OnMessage(Strip_WM_MOUSEWHEEL, Strip_OnMouseWheel)
}

Strip_OnMouseMove(wParam, lParam, msg, hwnd) {
    global Strip_Hwnd, Strip_Hover, Strip_HoverRedrawMs, Strip_LastHoverRedraw
    if (!Strip_Hwnd || hwnd != Strip_Hwnd)
        return
    index := Strip_HitTest(Strip_LoWord(lParam), Strip_HiWord(lParam))
    if (index = Strip_Hover)
        return
    Strip_Hover := index
    Strip_UpdateLayout()
    ; Entering a card refreshes it at once, so the card under the pointer is
    ; current without waiting for the next poll tick.
    if (Strip_HoverRedrawMs > 0) {
        hovered := Strip_GetHover()
        if (hovered) {
            Strip_LastHoverRedraw := A_TickCount
            Strip_RefreshThumbnail(hovered)
        }
    }
}

Strip_OnLButtonUp(wParam, lParam, msg, hwnd) {
    global Strip_Hwnd, Strip_Cards, Strip_OnClick
    if (!Strip_Hwnd || hwnd != Strip_Hwnd)
        return
    index := Strip_HitTest(Strip_LoWord(lParam), Strip_HiWord(lParam))
    if (!index)
        return
    if (index < 1 || index > Strip_Cards.Length)
        return
    ; Copy the handle out before the callback runs: activating a card changes the
    ; card list, and the clicked window must not be lost in that.
    target := Strip_Cards[index]
    fn := Strip_OnClick
    if (fn)
        fn(target)
}

Strip_OnMouseWheel(wParam, lParam, msg, hwnd) {
    global Strip_Hwnd, Strip_Pitch, Strip_LastWheelTick
    if (!Strip_Hwnd || hwnd != Strip_Hwnd)
        return
    delta := Strip_HiWord(wParam)       ; multiples of WHEEL_DELTA (120)
    if (!delta)
        return
    Strip_LastWheelTick := A_TickCount
    ; Positive delta means the wheel rolled up: move towards the first card.
    Strip_ScrollBy(-Round(delta * Strip_Pitch / 120))
}

; 1-based card index under client coordinates, 0 when none.
Strip_HitTest(mx, my) {
    global Strip_Cards
    if (!Strip_Cards.Length)
        return 0
    ; Loop by index: an Array itself is enumerable, its Length is not.
    loop Strip_Cards.Length {
        index := A_Index
        rect := Strip_CardRect(index)
        if (mx >= rect.l && mx < rect.r && my >= rect.t && my < rect.b)
            return index
    }
    return 0
}

Strip_LoWord(value) {
    n := value & 0xFFFF
    return (n > 0x7FFF) ? n - 0x10000 : n
}

Strip_HiWord(value) {
    n := (value >> 16) & 0xFFFF
    return (n > 0x7FFF) ? n - 0x10000 : n
}
