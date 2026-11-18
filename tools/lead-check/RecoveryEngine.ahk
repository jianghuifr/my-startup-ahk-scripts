#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
; Lead acceptance helper: runs the real engine against two EXTERNAL windows
; (owned by RecoveryHelper.ahk), then waits to be killed.  Being force-killed is
; the crash simulation; its OnExit cleanup must therefore NOT run.
;
;   RecoveryEngine.ahk <hwndFile> <enabledFile>

#Include ..\..\startup\lib\stage\stage.ahk
if (A_Args.Length < 2)
    ExitApp(2)
hwndFile := A_Args[1]
enabledFile := A_Args[2]

Dwm_UsePhysicalPixelCoords()

targets := []
try {
    content := FileRead(hwndFile, "UTF-8")
    for line in StrSplit(content, "`n", "`r") {
        if (Trim(line) = "")
            continue
        pos := InStr(line, "=")
        if (!pos)
            continue
        value := Trim(SubStr(line, pos + 1))
        targets.Push(Integer(value))
    }
} catch as e {
    FileAppend("FAIL could not read targets: " e.Message "`n", enabledFile, "UTF-8")
    ExitApp(1)
}
if (targets.Length != 2) {
    FileAppend("FAIL expected 2 targets, got " targets.Length "`n", enabledFile, "UTF-8")
    ExitApp(1)
}

; OnExit left installed on purpose: if this script is closed gracefully it
; restores the windows, which is exactly what a real run would do.  The crash
; test kills the process, so this handler never runs.
Stage_Start({testTargets: targets, pollMs: 250})
Stage_Enable()
Sleep(300)

lines := []
for hwnd in targets {
    WinGetPos(&x, &y, &w, &h, "ahk_id " hwnd)
    lines.Push("hwnd=" hwnd " pos=" x "," y " " w "x" h)
}
text := ""
for line in lines
    text .= line "`n"
try FileDelete(enabledFile)
FileAppend(text, enabledFile, "UTF-8")
; Keep the engine alive until it is killed.
SetTimer(() => "", 60000)

