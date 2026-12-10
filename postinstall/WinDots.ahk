; WinDots AutoHotkey v2 startup script.
; Start-Phase2.ps1 downloads it to %LOCALAPPDATA%\WinDots\WinDots.ahk and starts it at
; sign-in from the Startup folder with AutoHotkey64_UIA.exe, so the hotkeys also work while
; an elevated window is in front.
;
;   Win+T          Terminal as administrator: switches to it, minimizes it when it's
;                  already in front, or opens one (the \WinDots\Terminal (Admin) task, so
;                  no UAC prompt). A normal Terminal window doesn't count.
;   Win+C          Color picker: click copies the color under the cursor as #RRGGBB;
;                  Esc or right-click cancels. Replaces Windows' Copilot shortcut.
;   Win+Shift+B    Night light on/off.
;   Win+Shift+W    Next wallpaper of the shuffled slideshow (a random one without it).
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

#c::StartColorPicker()

#+b::ToggleNightLight()

#+w::NextWallpaper()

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

; Night light has no API; its state is a CloudStore value that Windows applies when it
; changes. Build 26300 writes it like this (older builds marked on with 02 01, which these
; builds reject, after which Windows drops its CloudStore copy until Settings rebuilds it):
;   43 42 01 00 0A 02 01 00 2A 06 <changed, Unix seconds> 2A 2B 0E <inner length>
;   [43 42 01 00 (10 00 = on) D0 0A 02 C6 14 <changed, FILETIME> 00] 00 00 00
; The times are varints. The whole value is rewritten, as Settings does. The settings value
; (strength, schedule) gets a new change time too, as when its strength is changed: a
; registry-only tool that worked on this build wrote both.
; The registry copy can lag behind the screen; when it does, a second press does it.
ToggleNightLight() {
    static Key := "HKCU\Software\Microsoft\Windows\CurrentVersion\CloudStore\Store\DefaultAccount\Current\default$windows.data.bluelightreduction."
    static StateKey := Key "bluelightreductionstate\windows.data.bluelightreduction.bluelightreductionstate"
    static SettingsKey := Key "settings\windows.data.bluelightreduction.settings"

    try {
        State := HexToBytes(RegRead(StateKey, "Data"))
    }
    catch {
        ShowTip("Night light isn't set up yet. Turn it on and off once in Settings > Display.")
        return
    }

    ; On: 10 00 straight after the inner "43 42 01 00" header, which follows "2A 2B 0E" and
    ; the inner length byte
    IsOn := false
    Loop State.Length - 9 {
        if (State[A_Index] = 0x2A && State[A_Index + 1] = 0x2B && State[A_Index + 2] = 0x0E) {
            IsOn := (State[A_Index + 4] = 0x43 && State[A_Index + 8] = 0x10 && State[A_Index + 9] = 0x00)
            break
        }
    }

    ; Windows ignores a change whose time isn't later than the last one's, so a second press
    ; within the same second would do nothing
    Seconds := DateDiff(A_NowUTC, "19700101000000", "Seconds")
    if (State.Length > 11 && State[9] = 0x2A && State[10] = 0x06)
        Seconds := Max(Seconds, FromVarint(State, 11) + 1)
    FileTime := Seconds * 10000000 + 116444736000000000

    Inner := [0x43, 0x42, 0x01, 0x00]
    if !IsOn
        Inner.Push(0x10, 0x00)
    Inner.Push(0xD0, 0x0A, 0x02, 0xC6, 0x14, ToVarint(FileTime)*)
    Inner.Push(0x00)

    State := [0x43, 0x42, 0x01, 0x00, 0x0A, 0x02, 0x01, 0x00, 0x2A, 0x06, ToVarint(Seconds)*]
    State.Push(0x2A, 0x2B, 0x0E, Inner.Length, Inner*)
    State.Push(0x00, 0x00, 0x00)

    ; The settings value starts with the same header: its change time follows "2A 06" at byte 9
    try {
        Settings := HexToBytes(RegRead(SettingsKey, "Data"))
        if (Settings.Length > 11 && Settings[9] = 0x2A && Settings[10] = 0x06) {
            StampLength := 1
            while (Settings[10 + StampLength] >= 0x80)
                StampLength++
            Settings.RemoveAt(11, StampLength)
            Settings.InsertAt(11, ToVarint(Seconds)*)
            RegWrite(BytesToHex(Settings), "REG_BINARY", SettingsKey, "Data")
        }
    }

    RegWrite(BytesToHex(State), "REG_BINARY", StateKey, "Data")
    ShowTip("Night light " (IsOn ? "off" : "on"))
}

HexToBytes(Hex) {
    Bytes := []
    Loop StrLen(Hex) // 2
        Bytes.Push(Integer("0x" SubStr(Hex, A_Index * 2 - 1, 2)))
    return Bytes
}

BytesToHex(Bytes) {
    Hex := ""
    for Byte in Bytes
        Hex .= Format("{:02X}", Byte)
    return Hex
}

; Little-endian base-128: 7 bits a byte, high bit set on every byte but the last
ToVarint(Number) {
    Bytes := []
    while (Number >= 0x80) {
        Bytes.Push((Number & 0x7F) | 0x80)
        Number >>= 7
    }
    Bytes.Push(Number)
    return Bytes
}

FromVarint(Bytes, Start) {
    Number := 0
    Shift := 0
    Loop Bytes.Length - Start + 1 {
        Byte := Bytes[Start + A_Index - 1]
        Number |= (Byte & 0x7F) << Shift
        if (Byte < 0x80)
            break
        Shift += 7
    }
    return Number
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
    static LastTip := 0

    StayAwake := !StayAwake

    ; ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED, or ES_CONTINUOUS alone to clear
    DllCall("SetThreadExecutionState", "UInt", StayAwake ? 0x80000003 : 0x80000000, "UInt")
    SetTimer(NudgeIdleTime, StayAwake ? 30000 : 0)

    ; Windows queues a notification until the one on screen goes away. Removing the tray
    ; icon for a moment takes that one down, so a quick second press shows at once.
    if (A_TickCount - LastTip < 7000) {
        TrayTip()
        A_IconHidden := true
        Sleep(200)
        A_IconHidden := false
    }

    TrayTip(StayAwake ? "PC will now stay awake" : "PC will now dim, lock and sleep", "Power", "Mute")
    LastTip := A_TickCount
}

NudgeIdleTime() {
    ; MOUSEEVENTF_MOVE by 0, 0
    if (A_TimeIdle >= 30000)
        DllCall("mouse_event", "UInt", 0x1, "Int", 0, "Int", 0, "UInt", 0, "UPtr", 0)
}

;endregion Stay awake

;region Wallpaper

; IDesktopWallpaper, the interface Settings uses; Explorer hosts it. With the slideshow
; Set-WallpaperSlideshow.ps1 sets up (shuffled), the next picture is a random one, and the
; slideshow carries on from it. Without a slideshow, a random picture from the wallpapers
; folder is set instead. Sync-LockScreen.ps1 makes the lock screen match either way.
NextWallpaper() {
    static Folder := EnvGet("ProgramData") "\WinDots\Wallpapers\wallpapers"

    try {
        Desktop := ComObject("{C2CF3110-460E-4fc1-B9D0-8A1C0C9CC4BD}", "{B92B56A9-8B55-4E14-9A89-0199BBB6F93B}")

        ; GetStatus (vtable 17); DSS_SLIDESHOW = 2
        ComCall(17, Desktop, "Int*", &Status := 0)

        if (Status & 2) {
            ; AdvanceSlideshow (16): every monitor, DSD_FORWARD
            ComCall(16, Desktop, "Ptr", 0, "Int", 0)
            return
        }

        Pictures := []
        Loop Files Folder "\*.*"
            if (A_LoopFileExt ~= "i)^(jpe?g|png|bmp|webp)$")
                Pictures.Push(A_LoopFileFullPath)

        if !Pictures.Length {
            ShowTip("No wallpapers in " Folder " yet.")
            return
        }

        ; SetWallpaper (3): every monitor
        ComCall(3, Desktop, "Ptr", 0, "WStr", Pictures[Random(1, Pictures.Length)])
    }
    catch as Err {
        ShowTip("Could not change the wallpaper: " Err.Message)
    }
}

;endregion Wallpaper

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
