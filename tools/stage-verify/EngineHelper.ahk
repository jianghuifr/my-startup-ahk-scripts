#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
#Warn All, Off
; EngineHelper for the EngineTest crash-recovery case: starts a StageManager engine
; in its own process, parks the given windows, reports its PID and then waits to be
; killed (which is the whole point: simulate a crashed stage manager).
#Include ..\..\startup\lib\stage\stage.ahk
hwndFile := A_Args.Length >= 1 ? A_Args[1] : ""
readyFile := A_Args.Length >= 2 ? A_Args[2] : ""
targets := []
if (hwndFile != "") {
    try {
        txt := Trim(FileRead(hwndFile, "UTF-8"))
        for part in StrSplit(txt, ",") {
            part := Trim(part)
            if (part != "")
                targets.Push(IntFromString(part))
        }
    }
}
Stage_Start({testTargets: targets, pollMs: 120})
Stage_Enable()
if (readyFile != "") {
    try {
        fh := FileOpen(readyFile, "w", "UTF-8")
        fh.Write(DllCall("GetCurrentProcessId", "UInt"))
        fh.Close()
    }
}
SetTimer(Quit, -60000)
return

Quit() {
    Stage_Shutdown()
    ExitApp(0)
}

IntFromString(str) {
    v := 0
    for ch in StrSplit(Trim(str), "") {
        code := Ord(ch)
        if (code < 48 || code > 57)
            return v
        v := v * 10 + (code - 48)
    }
    return v
}

