; =============================================================================
; dwm.ahk -- DWM thumbnail, window-attribute and snapshot helpers
; -----------------------------------------------------------------------------
; Each card in the stage-manager strip is a DWM thumbnail of a parked window.  It
; is a snapshot, not a video feed: DWM stops refreshing the thumbnail of a window
; that no longer receives WM_PAINT, so the card keeps the frame the window had
; when it was parked.  Measured on this machine: RedrawWindow,
; DwmUpdateThumbnailProperties, hiding the window and leaving a sliver on screen
; all leave the thumbnail stale, but one PrintWindow(hwnd, memDC,
; PW_RENDERFULLCONTENT) makes the thumbnail show the current frame (which then
; freezes again until the next PrintWindow).  Dwm_Snapshot() performs that call
; with a cached scratch surface; the engine uses it once per window while parking
; and for the card under the pointer (Stage_ThumbHoverRedrawMs).
;
;   Dwm_RegisterThumbnail(src, dst, rect, opacity := 255) -> id (0 on failure)
;   Dwm_UpdateThumbnail(id, rect, opacity := 255, visible := true) -> bool
;   Dwm_UnregisterThumbnail(id)                 (id 0 is accepted and ignored)
;   Dwm_IsCloaked(hwnd) -> bool
;   Dwm_GetExtendedFrameBounds(hwnd, &x, &y, &w, &h) -> bool
;   Dwm_Snapshot(hwnd) -> bool
;   Dwm_ReleaseSnapshot()
;   Dwm_UsePhysicalPixelCoords() -> bool
;
; rect is {l, t, r, b}: for a thumbnail it is a rectangle in the DESTINATION
; window's client coordinates, for the frame bounds it is in physical screen
; coordinates.
;
; DWM always reports physical pixels, while window coordinates follow the
; calling thread's DPI context.  Dwm_UsePhysicalPixelCoords() puts this thread
; into the per-monitor-aware v2 context, so both use the same units at any
; display scaling (this machine runs at 175%).
; =============================================================================

#Include %A_LineFile%\..\..\logging.ahk

; DWM_THUMBNAIL_PROPERTIES.dwFlags
DWM_TNP_RECTDESTINATION      := 0x00000001
DWM_TNP_RECTSOURCE           := 0x00000002
DWM_TNP_OPACITY              := 0x00000004
DWM_TNP_VISIBLE              := 0x00000008
DWM_TNP_SOURCECLIENTAREAONLY := 0x00000010

; DwmGetWindowAttribute attribute numbers
DWMWA_EXTENDED_FRAME_BOUNDS  := 9
DWMWA_CLOAKED                := 14

; PrintWindow flag: render the full window content (not just the client area), so
; the snapshot matches what the DWM thumbnail shows.
PW_RENDERFULLCONTENT         := 0x00000002

; Cached scratch surface for Dwm_Snapshot; re-created only when the window size
; changes (a 4K surface is 33 MB, so it must not be allocated per call).
Dwm_SnapDc := 0
Dwm_SnapBitmap := 0
Dwm_SnapOldBitmap := 0
Dwm_SnapW := 0
Dwm_SnapH := 0
Dwm_SnapCalls := 0
Dwm_SnapSlowLogs := 0

; Put this thread in the PER_MONITOR_AWARE_V2 context so window coordinates are
; physical pixels and agree with every DWM rectangle.
Dwm_UsePhysicalPixelCoords() {
    try {
        ; DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4
        return DllCall("SetThreadDpiAwarenessContext", "Ptr", -4, "Ptr") ? true : false
    } catch {
        return false
    }
}

; Fill the DWM_THUMBNAIL_PROPERTIES struct (48 bytes; every member is 4-byte
; aligned on both 32- and 64-bit Windows).  The source rectangle is deliberately
; left alone, which means "the whole source window".
Dwm_ThumbnailProps(rect, opacity, visible) {
    props := Buffer(48, 0)
    flags := DWM_TNP_RECTDESTINATION | DWM_TNP_OPACITY | DWM_TNP_VISIBLE
    NumPut("UInt", flags, props, 0)
    NumPut("Int", rect.l, props, 4)
    NumPut("Int", rect.t, props, 8)
    NumPut("Int", rect.r, props, 12)
    NumPut("Int", rect.b, props, 16)
    NumPut("UChar", opacity, props, 36)
    NumPut("Int", visible ? 1 : 0, props, 40)
    return props
}

; Show src inside dst at the given client rectangle; 0 when the pair cannot be
; thumbnailed (a window on another desktop, a destroyed window, ...).
Dwm_RegisterThumbnail(src, dst, rect, opacity := 255) {
    id := 0
    hr := DllCall("dwmapi\DwmRegisterThumbnail", "Ptr", dst, "Ptr", src, "Ptr*", &id, "Int")
    if (hr != 0 || !id)
        return 0
    if (!Dwm_UpdateThumbnail(id, rect, opacity, true)) {
        DllCall("dwmapi\DwmUnregisterThumbnail", "Ptr", id)
        return 0
    }
    return id
}

; Move/resize and show/hide an existing thumbnail.
Dwm_UpdateThumbnail(id, rect, opacity := 255, visible := true) {
    if (!id)
        return false
    props := Dwm_ThumbnailProps(rect, opacity, visible)
    hr := DllCall("dwmapi\DwmUpdateThumbnailProperties", "Ptr", id, "Ptr", props, "Int")
    return hr = 0
}

Dwm_UnregisterThumbnail(id) {
    if (!id)
        return
    DllCall("dwmapi\DwmUnregisterThumbnail", "Ptr", id)
}

; True when DWM reports the window as cloaked: it lives on another virtual
; desktop, is a suspended UWP app, and so on.  It exists, but nothing of it is
; on screen.
Dwm_IsCloaked(hwnd) {
    cloaked := Buffer(4, 0)
    hr := DllCall("dwmapi\DwmGetWindowAttribute", "Ptr", hwnd, "UInt", DWMWA_CLOAKED
                , "Ptr", cloaked, "UInt", 4, "Int")
    return (hr = 0) ? (NumGet(cloaked, 0, "UInt") != 0) : false
}

; Render a window's current content once, so its DWM thumbnail stops showing a
; stale frame.  See the file header for why PrintWindow is used instead of
; RedrawWindow.  A window that is parked off screen may stop painting, so this is
; the only way to bring a card up to date; the engine calls it once per window
; while parking and for the hovered card.
;
; The scratch DC/bitmap are cached and reused (re-created only when the window
; size changes); the content itself is thrown away.  PrintWindow runs in the
; target application's context, so an unresponsive application can block it -
; that is why it is never called in a loop over every parked window.
Dwm_Snapshot(hwnd) {
    global PW_RENDERFULLCONTENT, Dwm_SnapDc, Dwm_SnapBitmap, Dwm_SnapOldBitmap
         , Dwm_SnapW, Dwm_SnapH, Dwm_SnapCalls, Dwm_SnapSlowLogs

    if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
        return false
    w := 0
    h := 0
    try WinGetPos(, , &w, &h, "ahk_id " hwnd)
    if (w <= 0 || h <= 0)
        return false
    ; Do not allocate an absurd scratch surface for a window that cannot be a
    ; normal card anyway.
    if (w > 6000 || h > 6000)
        return false

    if (!Dwm_SnapDc || w != Dwm_SnapW || h != Dwm_SnapH)
        Dwm_PrepareSnapshotSurface(w, h)
    if (!Dwm_SnapDc)
        return false

    startTick := A_TickCount
    ok := DllCall("PrintWindow", "Ptr", hwnd, "Ptr", Dwm_SnapDc
                , "UInt", PW_RENDERFULLCONTENT, "Int")
    elapsed := A_TickCount - startTick
    Dwm_SnapCalls += 1
    ; Log the first few calls and any call that is slow enough to be felt (the
    ; hover refresh runs every 400 ms); both are rare, so the shared log stays
    ; quiet.
    if (Dwm_SnapCalls <= 3 || (elapsed > 50 && Dwm_SnapSlowLogs < 5)) {
        if (elapsed > 50)
            Dwm_SnapSlowLogs += 1
        LogWrite("StageManager", "Dwm_Snapshot " (ok ? "ok" : "failed") " in "
               . elapsed " ms for " w "x" h " window " hwnd)
    }
    return ok ? true : false
}

; (Re)create the cached memory DC + bitmap used by Dwm_Snapshot.
Dwm_PrepareSnapshotSurface(w, h) {
    global Dwm_SnapDc, Dwm_SnapBitmap, Dwm_SnapOldBitmap, Dwm_SnapW, Dwm_SnapH

    Dwm_ReleaseSnapshot()
    screenDc := DllCall("GetDC", "Ptr", 0, "Ptr")
    if (!screenDc)
        return false
    dc := DllCall("CreateCompatibleDC", "Ptr", screenDc, "Ptr")
    bmp := DllCall("CreateCompatibleBitmap", "Ptr", screenDc, "Int", w, "Int", h, "Ptr")
    DllCall("ReleaseDC", "Ptr", 0, "Ptr", screenDc)
    if (!dc || !bmp) {
        if (dc)
            DllCall("DeleteDC", "Ptr", dc)
        if (bmp)
            DllCall("DeleteObject", "Ptr", bmp)
        return false
    }
    old := DllCall("SelectObject", "Ptr", dc, "Ptr", bmp, "Ptr")
    Dwm_SnapDc := dc
    Dwm_SnapBitmap := bmp
    Dwm_SnapOldBitmap := old
    Dwm_SnapW := w
    Dwm_SnapH := h
    return true
}

; Free the cached snapshot surface (called on shutdown; harmless when empty).
Dwm_ReleaseSnapshot() {
    global Dwm_SnapDc, Dwm_SnapBitmap, Dwm_SnapOldBitmap, Dwm_SnapW, Dwm_SnapH

    if (Dwm_SnapDc) {
        if (Dwm_SnapOldBitmap)
            try DllCall("SelectObject", "Ptr", Dwm_SnapDc, "Ptr", Dwm_SnapOldBitmap, "Ptr")
        try DllCall("DeleteDC", "Ptr", Dwm_SnapDc)
        Dwm_SnapDc := 0
    }
    if (Dwm_SnapBitmap) {
        try DllCall("DeleteObject", "Ptr", Dwm_SnapBitmap)
        Dwm_SnapBitmap := 0
    }
    Dwm_SnapOldBitmap := 0
    Dwm_SnapW := 0
    Dwm_SnapH := 0
}

; Visible (DWM extended-frame) bounds in physical screen coordinates, which
; exclude the invisible resize border a window sized to the monitor would have
; outside the screen.  False when DWM cannot report them.
Dwm_GetExtendedFrameBounds(hwnd, &x, &y, &w, &h) {
    rect := Buffer(16, 0)
    hr := DllCall("dwmapi\DwmGetWindowAttribute", "Ptr", hwnd, "UInt", DWMWA_EXTENDED_FRAME_BOUNDS
                , "Ptr", rect, "UInt", 16, "Int")
    if (hr != 0)
        return false
    left := NumGet(rect, 0, "Int")
    top := NumGet(rect, 4, "Int")
    right := NumGet(rect, 8, "Int")
    bottom := NumGet(rect, 12, "Int")
    x := left
    y := top
    w := right - left
    h := bottom - top
    return true
}
