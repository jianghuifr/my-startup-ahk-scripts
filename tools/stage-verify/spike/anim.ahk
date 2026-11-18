#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
; External animated window (separate process) used by the P0 spike as a "real app" analogue:
; big high-contrast counter + background alternating black/navy once per second.
G := {}
g := Gui("+AlwaysOnTop -DPIScale", "AHK_Spike_Anim")
g.OnEvent("Close", AnimClose)
g.BackColor := 0x000000
g.SetFont("s48 bold cWhite", "Segoe UI")
txt := g.AddText("x0 y100 w400 h100 +0x1 +BackgroundTrans", "0000")
g.Show("x1300 y700 w400 h300 NA")
G.g := g
G.txt := txt
G.n := 0
SetTimer(Tick, 1000)
SetTimer(Quit, -30000)
return

AnimClose(g) {
    ExitApp(0)
}

Tick() {
    global G
    if (!G.HasOwnProp("g"))
        return
    G.n += 1
    G.txt.Value := Format("{1:04}", G.n)
    G.g.BackColor := (Mod(G.n, 2) = 0) ? 0x000000 : 0x101060
}

Quit() {
    ExitApp(0)
}
