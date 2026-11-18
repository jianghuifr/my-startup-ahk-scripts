#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
#Warn All, Off
; P0 EXP1d: does a cross-process PrintWindow(hwnd, PW_RENDERFULLCONTENT) on the parked,
; off-screen source refresh its DWM thumbnail to the current frame?
; (spike3 showed a one-frame update right after such a capture; spike4 showed that
;  RedrawWindow / thumbnail-property re-issue does NOT refresh.)
S := {}
S.scriptDir := A_ScriptDir
S.shotDir := A_ScriptDir . "\shots5"
S.logPath := A_ScriptDir . "\spike5.log"
S.guis := []
S.thumbId := 0
S.counter := 0
S.cleaned := false
S.src := 0
S.srcText := 0
S.dst := 0

OnError(E5)
try
    DirCreate(S.shotDir)
try {
    fh := FileOpen(S.logPath, "w", "UTF-8")
    fh.Close()
}
L5("=== EXP1d start ===")
try M5()
catch as e {
    L5("FATAL: {1} (line {2})", e.Message, e.Line)
    C5()
    ExitApp(1)
}
C5()
ExitApp(0)

M5() {
    global S
    S.parkX := SysGet(76) + SysGet(78) + 300
    S.parkY := SysGet(77) + 200
    S.src := Gui("+AlwaysOnTop -DPIScale", "AHK_Spike5_Source")
    S.src.BackColor := 0x000000
    S.src.SetFont("s48 bold cWhite", "Segoe UI")
    S.srcText := S.src.AddText("x0 y100 w400 h100 +0x1 +BackgroundTrans", "0000")
    S.src.Show("x900 y100 w400 h300 NA")
    S.guis.Push(S.src)
    S.dst := Gui("+AlwaysOnTop -DPIScale", "AHK_Spike5_Target")
    S.dst.BackColor := 0x202020
    S.dst.SetFont("s11 cWhite", "Segoe UI")
    S.dst.AddText("x10 y330 w420 h40", "DWM target: thumbnail rect (10,10)-(410,310)")
    S.dst.Show("x100 y100 w460 h400 NA")
    S.guis.Push(S.dst)
    ox := 0, oy := 0
    GetClientScreenOrigin(S.dst.Hwnd, &ox, &oy)
    S.shotX := ox + 10
    S.shotY := oy + 10
    reg := DwmRegisterThumbnail(S.dst.Hwnd, S.src.Hwnd)
    S.thumbId := reg.id
    L5("register hr={1} id={2}", reg.hr, reg.id)
    DwmUpdateThumbnail(S.thumbId, 10, 10, 410, 310, 255, 1)
    SetTimer(Tick5, 1000)
    Sleep(1200)
    Samp("S5_on1")
    Sleep(1300)
    Samp("S5_on2")

    WinGetPos(&x, &y, &w, &h, "ahk_id " S.src.Hwnd)
    WinMove(S.parkX, S.parkY, w, h, "ahk_id " S.src.Hwnd)
    Sleep(1300)
    Samp("S5_off1")
    Sleep(1300)
    Samp("S5_off2")

    L5("--- PrintWindow of parked source, sample 0.6s later ---")
    PrintWindowToFile(S.src.Hwnd, "s5_pw1")
    Sleep(600)
    Samp("S5_pw1_after")
    Sleep(1300)
    Samp("S5_pw1_later")

    L5("--- second PrintWindow ---")
    PrintWindowToFile(S.src.Hwnd, "s5_pw2")
    Sleep(600)
    Samp("S5_pw2_after")
    Sleep(1300)
    Samp("S5_pw2_later")
    L5("=== EXP1d done ===")
}

Tick5() {
    global S
    if (!S.src)
        return
    S.counter += 1
    S.srcText.Value := Format("{1:04}", S.counter)
    S.src.BackColor := (Mod(S.counter, 2) = 0) ? 0x000000 : 0x101060
}

Samp(name) {
    global S
    pre := S.counter
    Shot(name, S.shotX, S.shotY, 400, 300)
    L5("SAMPLE {1}: counterBefore={2} counterAfter={3}", name, pre, S.counter)
}

PrintWindowToFile(hwnd, name) {
    global S
    out := S.shotDir . "\" . name . ".png"
    cmd := Format('powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{1}\capture-window.ps1" -Hwnd {2} -Out "{3}"'
        , S.scriptDir, hwnd, out)
    code := -1
    try
        code := RunWait(cmd, S.scriptDir, "Hide")
    catch as e
        L5("PrintWindow FAIL: {1}", e.Message)
    L5("PrintWindow call {1} exit={2} counter={3}", name, code, S.counter)
}

FgHwnd() => DllCall("user32\GetForegroundWindow", "Ptr")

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
        L5("Shot FAIL {1}: {2}", name, e.Message)
    L5("Shot {1} exit={2} counter={3}", name, code, S.counter)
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

L5(fmt, args*) {
    global S
    try {
        fh := FileOpen(S.logPath, "a", "UTF-8")
        fh.Write("[" . A_TickCount . "] " . Format(fmt, args*) . "`n")
        fh.Close()
    }
}

E5(err, mode) {
    L5("ONERROR mode={1} line={2} msg={3}", mode, err.Line, err.Message)
    C5()
    try ExitApp(1)
}

C5() {
    global S
    if (S.cleaned)
        return
    S.cleaned := true
    try SetTimer(Tick5, 0)
    if (S.thumbId) {
        try DwmUnregisterThumbnail(S.thumbId)
        S.thumbId := 0
    }
    for g in S.guis {
        try g.Destroy()
    }
    S.guis := []
    L5("cleanup5 done")
}
