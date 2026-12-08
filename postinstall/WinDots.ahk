; WinDots AutoHotkey v2 startup script.
; Start-Phase2.ps1 downloads it to %LOCALAPPDATA%\WinDots\WinDots.ahk and starts it at
; sign-in from the Startup folder with AutoHotkey64_UIA.exe, so the hotkeys also work while
; an elevated window is in front.
;
;   Win+T          Terminal as administrator: switches to it, minimizes it when it's
;                  already in front, or opens one (the \WinDots\Terminal (Admin) task, so
;                  no UAC prompt). A normal Terminal window doesn't count.
;   Win+Shift+C    Color picker: click copies the color under the cursor as #RRGGBB;
;                  Esc or right-click cancels.
;   Win+Shift+B    Night light on/off.
;   Win+Q          Quits the app in front (closes all of its windows).
;   Win+B          Chrome.
;   Win+K          Stay awake on/off: no dimming, screen off, inactivity lock or sleep
;                  until pressed again or sign-out. Replaces Windows' Cast shortcut.
;   Copilot key    Claude (laptops that have one). Not the SetCopilotHardwareKey policy:
;                  that only takes a Store app, and winget installs Claude's desktop app.

#Requires AutoHotkey v2.0
#SingleInstance Force

; Physical pixels on every monitor, so the color picker reads the pixel under the cursor
DllCall("SetThreadDpiAwarenessContext", "Ptr", -4, "Ptr")
CoordMode("Mouse", "Screen")
CoordMode("Pixel", "Screen")

; Notifications (Win+K's) say they're from System, with the Windows logo, not AutoHotkey:
; Windows files a tray notification under its process's app ID and shows the name and icon
; registered for that ID. Invoke-Topgrade.ps1 sends its failure notifications under the same
; ID. The tray icon was added before this ran, so it's added again under the new ID.
NotificationKey := "HKCU\Software\Classes\AppUserModelId\WinDots"
NotificationIcon := A_WinDir "\System32\@WLOGO_96x96.png"
RegWrite("System", "REG_SZ", NotificationKey, "DisplayName")
if FileExist(NotificationIcon)
    RegWrite(NotificationIcon, "REG_SZ", NotificationKey, "IconUri")
DllCall("shell32\SetCurrentProcessExplicitAppUserModelID", "WStr", "WinDots")
A_IconHidden := true
A_IconHidden := false

TerminalWindows := "ahk_class CASCADIA_HOSTING_WINDOW_CLASS ahk_exe WindowsTerminal.exe"
Picking := false
Picker := 0
StayAwake := false

;region Hotkeys

#t:: {
    if Hwnd := FindAdminTerminal() {
        if WinActive(Hwnd)
            WinMinimize(Hwnd)
        else
            WinActivate(Hwnd)
        return
    }

    Run('schtasks.exe /run /tn "\WinDots\Terminal (Admin)"', , "Hide")

    ; A window started by a task doesn't always get the focus, so bring it forward
    Deadline := A_TickCount + 10000
    while (A_TickCount < Deadline) {
        Sleep(200)
        if Hwnd := FindAdminTerminal() {
            WinActivate(Hwnd)
            return
        }
    }
}

#+c::StartColorPicker()

#+b::ToggleNightLight()

#q::QuitActiveApp()

#b::Run("chrome.exe")

#k::ToggleStayAwake()

; The Copilot key sends Win+Shift+F23. Claude runs one instance, so starting it again just
; brings its window up, also from the notification area.
#+F23::Run("shell:AppsFolder\com.squirrel.AnthropicClaude.claude")

#HotIf Picking
LButton::StopColorPicker(true)
RButton::StopColorPicker(false)
Esc::StopColorPicker(false)
#HotIf

;endregion Hotkeys

;region Terminal

; The admin Terminal window nearest the front, or 0
FindAdminTerminal() {
    for Hwnd in WinGetList(TerminalWindows) {
        if IsElevated(WinGetPID(Hwnd))
            return Hwnd
    }
    return 0
}

; True for a process running as administrator. This script isn't elevated, and Windows may
; not let it open an elevated process's token, so a token it can't open counts as elevated
; (only Terminal windows on this desktop are checked).
IsElevated(Pid) {
    ; PROCESS_QUERY_LIMITED_INFORMATION
    if !hProcess := DllCall("OpenProcess", "UInt", 0x1000, "Int", false, "UInt", Pid, "Ptr")
        return false

    Elevated := true
    hToken := 0

    ; TOKEN_QUERY, then TokenElevation (20)
    if DllCall("Advapi32\OpenProcessToken", "Ptr", hProcess, "UInt", 0x8, "Ptr*", &hToken) {
        Elevation := 0
        Size := 0
        if DllCall("Advapi32\GetTokenInformation", "Ptr", hToken, "Int", 20, "UInt*", &Elevation, "UInt", 4, "UInt*", &Size)
            Elevated := (Elevation != 0)
        DllCall("CloseHandle", "Ptr", hToken)
    }

    DllCall("CloseHandle", "Ptr", hProcess)
    return Elevated
}

;endregion Terminal

;region Color picker

StartColorPicker() {
    global Picking, Picker

    if Picking
        return

    Picker := Gui("+AlwaysOnTop -Caption +ToolWindow +Border")
    Picker.MarginX := 6
    Picker.MarginY := 6
    Picker.SetFont("s10", "Consolas")
    Picker.AddText("w24 h24 +Border vSwatch")
    Picker.AddText("x+6 yp+4 w70 vHex", "#000000")
    Picker.Show("Hide AutoSize")

    Picking := true
    UpdateColorPicker()
    SetTimer(UpdateColorPicker, 30)
}

UpdateColorPicker() {
    if !Picking
        return

    MouseGetPos(&X, &Y)
    Color := SubStr(PixelGetColor(X, Y), 3)

    Picker["Swatch"].Opt("+Background" Color)
    Picker["Swatch"].Redraw()
    Picker["Hex"].Value := "#" Color

    ; Beside the cursor, never under it, so the picker doesn't read its own pixels; flipped
    ; to the other side near a screen edge
    Picker.GetPos(, , &Width, &Height)
    PickerX := X + 16
    PickerY := Y + 16

    Loop MonitorGetCount() {
        MonitorGetWorkArea(A_Index, &Left, &Top, &Right, &Bottom)
        if (X >= Left && X < Right && Y >= Top && Y < Bottom) {
            if (PickerX + Width > Right)
                PickerX := X - 16 - Width
            if (PickerY + Height > Bottom)
                PickerY := Y - 16 - Height
            break
        }
    }

    Picker.Show("x" PickerX " y" PickerY " NoActivate")
}

StopColorPicker(Copy) {
    global Picking

    SetTimer(UpdateColorPicker, 0)
    Picking := false
    Picker.Destroy()

    if !Copy
        return

    MouseGetPos(&X, &Y)
    Hex := "#" SubStr(PixelGetColor(X, Y), 3)
    A_Clipboard := Hex
    ShowTip("Copied " Hex)
}

;endregion Color picker

;region Night light

; Night light has no API; its state is a CloudStore blob. The bytes 02 01 straight after
; the inner "43 42 01 00" header mean on, and the byte before that header is the inner
; length. The varint after "2A 06" near the start is when it last changed, in Unix
; seconds; it has to move forward for Windows to apply the change.
ToggleNightLight() {
    static Key := "HKCU\Software\Microsoft\Windows\CurrentVersion\CloudStore\Store\DefaultAccount\Current\default$windows.data.bluelightreduction.bluelightreductionstate\windows.data.bluelightreduction.bluelightreductionstate"

    try {
        Hex := RegRead(Key, "Data")
    }
    catch {
        ShowTip("Night light has no state yet. Turn it on once in Settings > Display.")
        return
    }

    Bytes := []
    Loop StrLen(Hex) // 2
        Bytes.Push(Integer("0x" SubStr(Hex, A_Index * 2 - 1, 2)))

    ; The inner length byte follows "2A 2B 0E"
    LengthAt := 0
    Loop Bytes.Length - 7 {
        if (Bytes[A_Index] = 0x2A && Bytes[A_Index + 1] = 0x2B && Bytes[A_Index + 2] = 0x0E) {
            LengthAt := A_Index + 3
            break
        }
    }

    if (!LengthAt || Bytes[LengthAt + 1] != 0x43 || Bytes[LengthAt + 2] != 0x42) {
        ShowTip("Night light's state isn't in the expected format; nothing changed.")
        return
    }

    FlagAt := LengthAt + 5
    IsOn := (FlagAt < Bytes.Length && Bytes[FlagAt] = 0x02 && Bytes[FlagAt + 1] = 0x01)

    if IsOn {
        Bytes.RemoveAt(FlagAt, 2)
        Bytes[LengthAt] -= 2
    }
    else {
        Bytes.InsertAt(FlagAt, 0x02, 0x01)
        Bytes[LengthAt] += 2
    }

    ; Replace the change time (before the inner part, so LengthAt is used up by now)
    Loop LengthAt - 3 {
        if (Bytes[A_Index] = 0x2A && Bytes[A_Index + 1] = 0x06) {
            StampAt := A_Index + 2
            StampLength := 1
            while (Bytes[StampAt + StampLength - 1] >= 0x80)
                StampLength++

            Seconds := DateDiff(A_NowUTC, "19700101000000", "Seconds")
            Stamp := []
            while (Seconds >= 0x80) {
                Stamp.Push((Seconds & 0x7F) | 0x80)
                Seconds >>= 7
            }
            Stamp.Push(Seconds)

            Bytes.RemoveAt(StampAt, StampLength)
            Bytes.InsertAt(StampAt, Stamp*)
            break
        }
    }

    Hex := ""
    for Byte in Bytes
        Hex .= Format("{:02X}", Byte)

    RegWrite(Hex, "REG_BINARY", Key, "Data")
    ShowTip("Night light " (IsOn ? "off" : "on"))
}

;endregion Night light

;region Stay awake

; SetThreadExecutionState keeps the screen on and the PC out of sleep for as long as this
; script runs, the way a playing video does. The inactivity lock (InactivityTimeoutSecs,
; 7 minutes) goes by the last input instead, so while idle a mouse move of 0 pixels every
; 30 seconds resets that; it doesn't move the pointer. Turning it off hands everything
; back to the power plan's timeouts.
ToggleStayAwake() {
    global StayAwake

    StayAwake := !StayAwake

    ; ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED, or ES_CONTINUOUS alone to clear
    DllCall("SetThreadExecutionState", "UInt", StayAwake ? 0x80000003 : 0x80000000, "UInt")
    SetTimer(NudgeIdleTime, StayAwake ? 30000 : 0)

    TrayTip(StayAwake ? "PC will now stay awake" : "PC will now dim, lock and sleep", "Power", "Mute")
}

NudgeIdleTime() {
    ; MOUSEEVENTF_MOVE by 0, 0
    if (A_TimeIdle >= 30000)
        DllCall("mouse_event", "UInt", 0x1, "Int", 0, "Int", 0, "UInt", 0, "UPtr", 0)
}

;endregion Stay awake

;region Windows

; Closes every window of the app in front, like Quit on a Mac. Explorer and Store apps
; share a process with other windows, so for those only the window in front closes.
QuitActiveApp() {
    if !Hwnd := WinExist("A")
        return

    if (WinGetClass(Hwnd) ~= "^(Progman|WorkerW|Shell_TrayWnd|Shell_SecondaryTrayWnd)$")
        return

    Exe := WinGetProcessName(Hwnd)

    if (Exe = "explorer.exe" || Exe = "ApplicationFrameHost.exe") {
        WinClose(Hwnd)
        return
    }

    for Window in WinGetList("ahk_pid " WinGetPID(Hwnd)) {
        ; App windows only: no owner window (GW_OWNER = 4) and not a tool window
        if (!DllCall("GetWindow", "Ptr", Window, "UInt", 4, "Ptr") && !(WinGetExStyle(Window) & 0x80))
            WinClose(Window)
    }
}

ShowTip(Text) {
    ToolTip(Text)
    SetTimer(() => ToolTip(), -1500)
}

;endregion Windows
