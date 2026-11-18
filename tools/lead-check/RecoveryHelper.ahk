#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
Persistent
; Lead acceptance helper: owns two windows in its OWN process, so the engine
; process can be killed without taking the windows down with it.
;
;   RecoveryHelper.ahk <hwndFile> <readyFile>
;
; Writes "hwnd1=0x...`nhwnd2=0x..." once both windows exist, then stays alive
; until its main window is closed (WM_CLOSE from the Lead script).

OnError(Helper_LogUncaught)

if (A_Args.Length < 2) {
    ExitApp(2)
}
hwndFile := A_Args[1]
readyFile := A_Args[2]

windows := []
loop 2 {
    index := A_Index
    w := Gui("+Resize", "LeadRecover " index)
    w.BackColor := (index = 1) ? 0x8A6D1F : 0x1F5F8A
    w.SetFont("s80 bold cWhite", "Segoe UI")
    w.AddText("w500 h260 Center", "R" index)
    w.Show("w560 h360 x" (400 + index * 80) " y" (300 + index * 70))
    windows.Push(w)
}

text := ""
for w in windows
    text .= "hwnd" A_Index "=" w.Hwnd "`n"
try FileDelete(hwndFile)
FileAppend(text, hwndFile, "UTF-8")
try FileDelete(readyFile)
FileAppend("ready`n", readyFile, "UTF-8")

Helper_LogUncaught(err, mode) {
    try FileAppend(FormatTime(, "HH:mm:ss") " uncaught: " err.Message " (" err.File ":" err.Line ")`n"
                 , A_ScriptDir "\recover-helper-error.log", "UTF-8")
    return 1
}
