#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
; Lead regression for the real-mode card-click bug (user report: clicking a card
; did nothing).  Uses two windows owned by an EXTERNAL helper process and
; realExclusions:true, so the production exclusion rules are actually in play.
;
;   ClickBugRepro.ahk <hwndFile> <outFile>
;
; Phase 1  realExclusions enable -> one window on stage, one parked (sanity).
; Phase 2  assert the parked window still counts as a candidate even though the
;          geometry rule (APP_ExclusionReason) says "other monitor".
; Phase 3  click the card through the strip's own window messages -> the window
;          must come back on screen, get the focus, lose its parking mark.
; Phase 4  click the other card back, then feed a parked window through
;          Stage_HandleForeground() (what Alt+Tab does) -> must be accepted.
;
; Exit code 0 = PASS, 1 = FAIL.  Everything is restored before exiting.

#Include ..\..\startup\lib\stage\stage.ahk
Dwm_UsePhysicalPixelCoords()

if (A_Args.Length < 2)
    ExitApp(2)
hwndFile := A_Args[1]
outFile := A_Args[2]

lines := []
results := []
Log(line) {
    global lines
    lines.Push(line)
}
Check(name, ok, detail := "") {
    global results
    results.Push(ok)
    Log((ok ? "PASS: " : "FAIL: ") name (detail != "" ? " | " detail : ""))
}
FindCard(hwnd) {
    for card in Strip_GetLayout()
        if (card.hwnd = hwnd)
            return card
    return 0
}
; Post the same messages a real mouse click produces, in client coordinates of
; the strip.  PostMessage (not a physical click) keeps this test independent of
; whatever window happens to be topmost on the user's desktop.
ClickCard(hwnd) {
    card := FindCard(hwnd)
    if (!card)
        return false
    bounds := Strip_GetBounds()
    x := card.x - bounds.x + card.w // 2
    y := card.y - bounds.y + card.h // 2
    lParam := (y << 16) | (x & 0xFFFF)
    strip := Strip_GetHwnd()
    PostMessage(0x0201, 1, lParam, , "ahk_id " strip)     ; WM_LBUTTONDOWN, MK_LBUTTON
    PostMessage(0x0202, 0, lParam, , "ahk_id " strip)     ; WM_LBUTTONUP
    return true
}

targets := []
for line in StrSplit(FileRead(hwndFile, "UTF-8"), "`n", "`r") {
    if (Trim(line) = "")
        continue
    targets.Push(Integer(Trim(SubStr(line, InStr(line, "=") + 1))))
}
if (targets.Length < 2) {
    FileAppend("FAIL need 2 target windows, got " targets.Length "`n", outFile, "UTF-8")
    ExitApp(1)
}
original := Map()
for hwnd in targets {
    WinGetPos(&ox, &oy, &ow, &oh, "ahk_id " hwnd)
    original[hwnd] := {x: ox, y: oy, w: ow, h: oh}
}

Stage_Start({testTargets: targets, realExclusions: true, pollMs: 250})
Stage_Enable()
Sleep(300)

parked := 0
onStage := 0
for hwnd in targets {
    if (Stage_Geometry.Has(hwnd))
        parked := hwnd
    else
        onStage := hwnd
}
Check("one window staged, one parked", parked && onStage, "onStage=" onStage " parked=" parked)
Check("one card exists", Strip_GetLayout().Length = 1, "cards=" Strip_GetLayout().Length)
Check("production rules would reject the parked geometry", APP_ExclusionReason(parked) = "other monitor"
    , "reason='" APP_ExclusionReason(parked) "'")
Check("parked window is still a candidate", Stage_IsCandidate(parked))

; ---- click the card -> window must come back, focused, unmarked ------------
clicked := ClickCard(parked)
Sleep(400)
WinGetPos(&cx, &cy, &cw, &ch, "ahk_id " parked)
saved := original[parked]
Check("card click reached the strip", clicked)
Check("clicked window restored its geometry", Abs(cx - saved.x) <= 2 && Abs(cy - saved.y) <= 2
    , "pos=" cx "," cy " expected=" saved.x "," saved.y)
Check("clicked window is in the foreground", WinActive("ahk_id " parked) = parked)
Check("clicked window lost its parking mark", !DllCall("GetPropW", "Ptr", parked, "WStr", "AHK_Stage_Parked", "Ptr"))
Check("the previous stage window is parked now", Stage_Geometry.Has(onStage))

; ---- click back -------------------------------------------------------------
ClickCard(onStage)
Sleep(400)
WinGetPos(&bx, &by, &bw, &bh, "ahk_id " onStage)
saved := original[onStage]
Check("second card click works too", Abs(bx - saved.x) <= 2 && Abs(by - saved.y) <= 2
    , "pos=" bx "," by " expected=" saved.x "," saved.y)
Check("previous window is parked again", Stage_Geometry.Has(parked))

; ---- Alt+Tab path: really move the foreground to the parked window ---------
; Calling Stage_HandleForeground() alone is not what Alt+Tab does: the engine's
; poll reads the REAL foreground and would undo a simulated switch.  So do the
; real thing - make the parked window foreground - and let the engine's hook and
; poll follow it on their own, exactly like a user pressing Alt+Tab.
Stage_Focus(parked)
Sleep(700)   ; hook is delivered in tens of ms; the poll backs it up
WinGetPos(&fx, &fy, &fw, &fh, "ahk_id " parked)
savedParked := original[parked]
Check("foreground follow brought the parked window on screen", APP_RectOnScreen(fx, fy, fw, fh)
    , "pos=" fx "," fy " " fw "x" fh)
Check("foreground follow restored its geometry", Abs(fx - savedParked.x) <= 2 && Abs(fy - savedParked.y) <= 2
    , "pos=" fx "," fy " expected=" savedParked.x "," savedParked.y)
Check("foreground-followed window is in the foreground", WinActive("ahk_id " parked) = parked)
Check("foreground follow cleared its parking mark", !DllCall("GetPropW", "Ptr", parked, "WStr", "AHK_Stage_Parked", "Ptr"))
Check("foreground follow parked the previous window", Stage_Geometry.Has(onStage))

; ---- cleanup: everything must come back exactly ----------------------------
Stage_Disable()
Sleep(300)
restored := true
for hwnd in targets {
    WinGetPos(&rx, &ry, &rw, &rh, "ahk_id " hwnd)
    saved := original[hwnd]
    if (Abs(rx - saved.x) > 2 || Abs(ry - saved.y) > 2 || Abs(rw - saved.w) > 2 || Abs(rh - saved.h) > 2)
        restored := false
}
Check("disable restored every geometry", restored)
Check("no parking mark remains", !DllCall("GetPropW", "Ptr", targets[1], "WStr", "AHK_Stage_Parked", "Ptr")
    && !DllCall("GetPropW", "Ptr", targets[2], "WStr", "AHK_Stage_Parked", "Ptr"))
Stage_Shutdown()

failed := 0
for ok in results
    if (!ok)
        failed += 1
Log("RESULT: " (failed ? "FAIL" : "PASS") " (" (results.Length - failed) " passed, " failed " failed)")
try FileDelete(outFile)
text := ""
for line in lines
    text .= line "`n"
FileAppend(text, outFile, "UTF-8")
ExitApp(failed ? 1 : 0)

