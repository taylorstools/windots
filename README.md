# WinDots

Fully reproducible and scripted Windows installation, because I got sick of reinstalling Windows. Using NTLite and PowerShell scripts, no MDT or Configuration Manager.

## Creating a New Windows ISO

### NTLite Steps

1. Download a Windows 11 IoT Enterprise LTSC 2024 ISO from massgrave: https://massgrave.dev/windows_ltsc_links

2. Open NTLite. Image tab > Add > "Image (ISO, WIM, ESD, SWM)". Select the Windows 11 LTSC ISO you just downloaded.

3. Mount the Windows 11 IOT Enterprise LTSC index.

4. Download the WinDots-NTLitePreset.xml file from the root of this repo. In NTLite, click the Preset tab > Import. Select the downloaded xml preset. Double click the preset from the Preset menu to apply it.

5. In the left hand menu in NTLite, click Updates. In the Toolbar tab, click Add > Template > .NET Framework 3.5.

6. In NTLite, Add > Latest online updates. Check the following items:

   **Cumulative update:**
   - The latest cumulative update

   **.NET Framework:**
   - The latest .NET Framework 3.5 and 4.8.1 cumulative update

   **Apps & features:**
   - Windows Package Manager (App Installer, WinGet)
   - Microsoft.UI.Xaml v2.8
   - Microsoft Visual C++ UWP Desktop Runtime Package (Microsoft.VCLibs.140.00.UWPDesktop)
   - Microsoft Visual C++ UWP Runtime Package (Microsoft.VCLibs.140.00.UWPDesktop)
   - Windows App Runtime (Microsoft.WindowsAppRuntime.1.8)
   - Windows App Runtime 2 (Microsoft.WindowsAppRuntime.2.2.0)
   - Windows Terminal

   Everything else can be unchecked. Click Download, wait for all selected items to download, then click Enqueue.

7. Navigate to https://store.rg-adguard.net to download several packages. Change the first dropdown to ProductId and the other dropdown to Retail. Enter the following ProductIds into the text field and click the checkmark to load results. Download the latest .msixbundle/.appxbundle for each app.
   - Calculator: 9wzdncrfhvn5
   - Notepad: 9msmlrh6lzf3
   - Snipping Tool: 9mz95kl8mr0l
   - Scan: 9wzdncrfj3pv

8. In NTLite, Add > Package files > select all 4 downloaded packages to add them. Change the "Clean update backup" option in the ribbon to "DISM ResetBase".

9. In the left hand menu in NTLite, click Apply. Set these options:
   - Saving mode: Save the image and trim editions.
   - Image format: Standard, editable (WIM).
   - Options: Create ISO > Select where you want the ISO to be saved and give it a name.
   - In the ribbon, click Process.

### Run the Script on the ISO

1. After NTLite creates your Windows ISO, open Windows Terminal as admin and run this command to run the script on this repo:

   ```powershell
   iwr -useb https://raw.githubusercontent.com/taylorstools/windots/main/New-WinDotsISO.ps1 | iex
   ```

## Installing Windows

Boot the WinDots USB. The command window asks for:

0. **Install target**: `Y` to install to an external USB drive (Windows Setup refuses those): it lists the disks, takes a USB disk's number and `ERASE`, then partitions the disk and applies the image itself, without Setup. Check the size: the WinDots USB is a USB disk too.
1. **Wi-Fi** (optional): the network name and password. Post-install connects to it once the drivers are in, then deletes them from the disk.
2. **Username**: 1-20 letters, digits, `.`, `_` or `-`.
3. **Password**, typed twice. It is also the **BitLocker startup PIN**, typed before Windows starts with a US keyboard layout, so: 4-20 plain ASCII characters. It is shown as you type.

Otherwise Windows Setup then asks where to install. The account is created without a password; post-install sets it at the end of Phase 1.

## Post-install

Runs by itself after Setup, in a Windows Terminal window, signing in automatically between reboots. Logs go to `C:\ProgramData\WinDots\Logs`.

**Phase 1** (the bootstrap is baked into the image, because it runs before there is a network):
- Installs this model's drivers from the folder `tools/Export-Drivers.ps1` made, which it finds by itself on any attached drive (e.g. `-DriverRoot V:\Drivers` on the Ventoy USB you install from); only when there is none does it ask for a folder. The drivers and their extensions, but not the vendors' software components (services and apps).
- Connects to the Wi-Fi network entered in Setup, if any.
- Checks for an Internet connection. If there is none, it asks you to plug in Ethernet or pick a Wi-Fi network from the taskbar, and carries on by itself once the PC is online.
- Waits for an Internet connection, updates itself from GitHub, applies the current `iso/WinDots.reg` again (so registry changes pushed since the ISO was built still apply), activates Windows if it isn't yet (falling back to the firmware's key), installs the few vendor software components that are worth having (HP's Fn keys, AMD's OpenCL and support components, Intel's processor power-management tuning) and turns off the driver services nothing needs (MyASUS's helpers, AMD and HP telemetry), names `C:\` Windows, then applies the system settings (among them the Best performance power mode plugged in and Balanced on battery, and PowerShell remoting and the `C$` admin share open to the local subnet), scheduled tasks and shortcuts that need the running OS, sets your password (so the NAS drive can sign in from Phase 2 on) and reboots, signing in automatically with it.

**Phase 2**:
- Installs the Microsoft Store if the image has none (IoT Enterprise LTSC, with `wsreset -i`), then the apps with winget (including MinGit, a minimal Git: `git` on the PATH, no Git Bash or Explorer menu; Claude with its tray icon off, so closing its window quits it), the AutoHotkey startup script, topgrade and its task, Quick access pins (Music above Pictures, then `C:\`, the NAS drive and `T:\jellyfin`), and, if there is an NVIDIA GPU, a trimmed NVIDIA driver installed unattended with TinyNvidiaUpdateChecker (driver, Control Panel, HDMI audio, PhysX, and on laptops NV Platform Controllers and the USB-C driver; the .NET runtime it needs is uninstalled afterwards). A GPU that came up with no driver at all, which TinyNvidiaUpdateChecker can't see, gets the driver folder's NVIDIA drivers in Phase 1 for it to update. If that fails, the end of Phase 2 says so in red and the driver is left to install by hand. The NVIDIA Control Panel comes from the Store if the driver didn't bring it, and the AMD Install Manager that AMD's graphics driver installs is removed. Then cleans up the component store (DISM `/ResetBase`) and runs Disk Cleanup, and starts updates to the Microsoft Store's apps, which finish in the background.
- Turns on BitLocker (XTS-AES 256, TPM+PIN with your password as the PIN) and **shows the recovery key once, on screen**. A Save As dialog opens on the NAS share (Documents if the NAS can't be reached), with the file name `TaylorPC BitLocker Recovery Key <key ID> <MM-dd-yyyy>.txt`: save it wherever you like, or cancel and save the key somewhere safe yourself.
- Turns on permanent automatic sign-in, waits for the drive to finish encrypting, suspends BitLocker for one restart and reboots, so the PC comes up to the desktop by itself. From the restart after that, the BitLocker PIN is asked before Windows starts.

The NAS drive (`T:`) signs in with your Windows username and password, so give the NAS account the same ones.

If a phase stops on an error, fix the cause and sign out and back in: the same phase runs again.

### Changing the password later

Automatic sign-in keeps the password as an LSA secret. After changing the password (Ctrl+Alt+Del > Change a password), store the new one, or sign-in stops at the password prompt:

```powershell
Import-Module "$env:ProgramData\WinDots\WinDots.psm1"; Enable-AutoLogon -Password (Read-Host -AsSecureString -Prompt "New password")
```

The BitLocker PIN does not change with it. To change the PIN: `manage-bde -changepin C:`. The NAS account's password has to change to match, too.

### Hotkeys (WinDots.ahk)

| Keys | Does |
| --- | --- |
| Win+T | Terminal as administrator: switches to it, minimizes it if it's already in front, or opens one (no UAC prompt) |
| Win+C | Color picker: click copies `#RRGGBB`; Esc or right-click cancels |
| Win+Shift+B | Night light on/off |
| Win+Shift+W | Next wallpaper of the shuffled slideshow (a random one) |
| Win+Q | Quits the app in front (all its windows) |
| Win+B | Chrome |
| Win+K | Stay awake on/off: no dimming, screen off, inactivity lock or sleep until pressed again |
| Copilot key | Claude (laptops that have one) |

## Tools

- `tools/Export-Drivers.ps1`: exports every third-party driver package of a fully-driven PC (software components and NVIDIA included) to `<DriverRoot>\<Model>\<Class>\<INF name>`, with a `Drivers.csv` listing each one's devices and services. Run it elevated.
- `tools/Install-DriverSoftware.ps1`: lists the packages in a driver folder that the PC doesn't have yet (the software components WinDots left out, for example) and installs the ones you pick by number. Defaults to the folder picked during the install. Run it elevated.
- `tools/Remove-SupersededDrivers.ps1`: deletes older versions of driver packages (`-WhatIf` to preview).
