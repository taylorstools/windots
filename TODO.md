# WinDots 26H2 Pro: script follow-ups

The NTLite preset (`WinDots-NTLitePreset.xml`) only handles removals, compatibility locks and features. These registry settings were taken out of it so the preset doesn't depend on a hard-coded `.reg` path. They belong in the WinDots scripts instead.

The complete set of values is at the bottom of this file under **Full registry values** in `.reg` format (it replaces the old `WinDots-26H2Pro.reg`).

## Status (2026-12-04)

Implemented, needs a test build on the VM and on real hardware:

- `New-WinDotsISO.ps1`: Pro or LTSC (single index used whatever its name), UAC change removed, `iso/WinDots.reg` imported into SOFTWARE/SYSTEM/Default user, taskbar layout (Explorer, Notepad, Terminal (Admin), PowerShell ISE (Admin), Claude, VSCodium, Obsidian, Audacity, Firefox, Chrome), bootstrap baked into `ProgramData\WinDots`, LTSC key removed for other editions and the generic Pro key (`VK7JG-NPHTM-C97JM-9MPGT-3V66T`) added in the windowsPE pass for Pro, empty `AppAssociations.xml` skipped. Everything comes from `main`; there is no test-branch switch.
- `iso/WinDots.reg`: the full registry block below plus every "offline" item in this file, `UserPreferencesMask` (`90 32 07 80 10 00 00 00`), small taskbar buttons (`TaskbarSize` = 1). Phase 1 imports main's current copy again at runtime, key by key. Dec 2026: the builder records what the import replaced (`ProgramData\WinDots\RegBaseline.xml`), and Phase 1 first puts back the image's own values and keys for whatever main's copy has dropped since the build. Needs a rebuild and a test install (drop a value after building, check it's gone or back to the image's value).
- `startnet.cmd`: USB found by `\WinDots\autounattend.xml`, OS drive found by a run ID in the cached answer file (first match, no more "last match"), username and password prompts, passwords with leading `=`/space/`"` written correctly.
- `autounattend.xml`: username placeholder, no password, one auto sign-in, `/IMAGE/INDEX` 1, starts post-install.
- Post-install: `Invoke-Bootstrap.ps1` (drivers, Internet check), `Start-Phase1.ps1` (WinDots.reg again, Windows activation with a firmware-key fallback, running-OS settings, PS remoting, firewall scoping, Terminal (Admin) with Terminal's own icon, PowerShell ISE (Admin), Boot to NixOS with `postinstall/Icons/NixOS.ico`, NAS task, then the account password and auto sign-in with it into Phase 2), `Start-Phase2.ps1` (winget apps incl. Claude and MinGit, VSCodium, Obsidian, AutoHotkey, topgrade, NVCleanstall, then BitLocker TPM+PIN with PIN = password, recovery key on screen, permanent autologon via the module's LSA-secret `Enable-AutoLogon` instead of Sysinternals Autologon).
- `tools/Export-Drivers.ps1`, `tools/Remove-SupersededDrivers.ps1`.

Still open (values to capture or decide on the VM; deliberately not guessed):

- Proxy "Automatically detect settings" per-user value.
- Windows Terminal default profile to PowerShell 7 (PS7 isn't in the app list).
- `iso/AppAssociations.xml` is still empty (export from a PC with the defaults set: `Dism /Online /Export-DefaultAppAssociations:C:\AppAssociations.xml`).
- `postinstall/WinDots.ahk` (Win+T admin Terminal, Win+C color picker, Win+Shift+B Night light, Win+Shift+W next wallpaper, Win+Q quit app, Win+B Chrome, Win+K stay awake). Night light toggling edits an undocumented CloudStore blob. Dec 2026: rewritten for build 26300's format (on = `10 00`, not `02 01`; the old format made Windows drop its CloudStore copy), after the registry-only `elModo7/WindowsNightLight_CLI` was confirmed to work on the real PC; the new hotkey works there, quick presses too. Win+Shift+W and Win+K's notification replacing still need testing on the real PC.
- NAS: no credentials are stored; the NAS account must use the same username and password as Windows.
- README NTLite steps rework for Pro (below).

## Where to put them

`New-WinDotsISO.ps1`, in the "Mount Install.wim and Make Changes" region, reusing the hive load/unload code from the UAC block (the UAC value itself is being removed, see below):

- HKLM values: load `Windows\System32\Config\SOFTWARE` (the existing UAC block already does this).
- HKCU values: load `Users\Default\NTUSER.DAT` so new profiles get them on first logon.
- Option: save the **Full registry values** block as a `.reg` in `iso/`, download it with `Save-GitHubFile`, rewrite `HKEY_LOCAL_MACHINE\SOFTWARE` / `HKEY_CURRENT_USER` to the loaded hive names, then `reg import`. Reuse the unload retry loop.

The post-install script is only for things that need the running OS, such as actually enabling BitLocker with a PIN.

## Design rule: fetch from GitHub at runtime

Everything is downloaded from the repo at the moment it's needed, never baked into the image, so a fix pushed to `main` applies to the next install without rebuilding the ISO. `New-WinDotsISO.ps1` already works this way (module, `AppAssociations.xml`, `startnet.cmd`, `autounattend.xml`, `oscdimg.exe` all come from GitHub `main`).

**The one exception is the first-logon script that runs before there's a network connection** (working name `Install-WinDotsDrivers.ps1`):
1. `New-WinDotsISO.ps1` downloads it from the repo with `Save-GitHubFile` at build time and copies it into the mounted `install.wim` (e.g. `C:\WinDots\`).
2. At first logon it runs locally, offline:
   - driver folder prompt + `pnputil` install (see *Drivers*),
   - checks for an internet connection and, if there is none, asks to plug in Ethernet or pick Wi-Fi from the taskbar, then waits (the `ping` loop from `Download-PostInstallScript.bat` moves here).
3. Once online, it downloads the post-install script (and anything else) straight from the repo and runs it. From that point on nothing comes from the image.

Notes:
- That makes `Download-PostInstallScript.bat` redundant: fold it into this script, or keep the `.bat` as a thin launcher if something needs a `.cmd` entry point. Either way the local part must stay small and stable, since changing it means rebuilding the ISO.
- How it starts: a `FirstLogonCommands` entry in `autounattend.xml` (or a shortcut placed in the all-users Startup folder offline that the script removes when done). Nothing launches post-install today.
- The local copy is whatever was on `main` when the ISO was built; the rest is whatever is on `main` at install time. Keep the hand-off between them simple (e.g. it just downloads and runs `postinstall/Run-PostInstallScript.ps1`) so the two can't drift apart.
- Runtime fetch means a broken push to `main` breaks the next install. Decided: `main` only, no test-branch switch; try changes on the VM.
- Store **no** secrets in anything fetched from the repo (it's public); credentials stay prompted at runtime (`Get-Credential`, `Read-Host -AsSecureString`).

## Settings to add

### 26H2 taskbar
HKCU `Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced`
- `TaskbarAl` = 0 (left-aligned)
- `TaskbarGlomLevel` = 2, `MMTaskbarGlomLevel` = 2 (never combine, labels shown)
- `ShowCopilotButton` = 0, `Start_AccountNotifications` = 0
- Small buttons: **value not confirmed yet.** Probably `IconSizePreference` (a 26H2 snapshot showed 2). Toggle "Show smaller taskbar buttons" in Settings and compare before adding.

HKCU `Software\Microsoft\Windows\CurrentVersion\Search`
- `SearchboxTaskbarMode` = 0 (search hidden). Windows resets it at a profile's first sign-in (the VM install showed the search box), so the policy HKLM `SOFTWARE\Policies\Microsoft\Windows\Windows Search` `SearchOnTaskbarMode` = 0 is what hides it.

HKCU `Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`
- `AppsUseLightTheme` = 0, `SystemUsesLightTheme` = 0 (dark mode). The preset sets them for the default user, but the VM install still came up light: the first-sign-in theme overrides them. Phase 1's runtime import of `WinDots.reg` sets them for the account.

### Recall / Click to Do / Copilot
HKLM `SOFTWARE\Policies\Microsoft\Windows\WindowsAI`
- `DisableAIDataAnalysis` = 1, `AllowRecallEnablement` = 0, `TurnOffSavingSnapshots` = 1, `DisableClickToDo` = 1

HKLM and HKCU `...\Policies\Microsoft\Windows\WindowsCopilot`
- `TurnOffWindowsCopilot` = 1

### Widgets
Nothing to add. The preset removes the Widgets app (`MicrosoftWindows.Client.WebExperience`), so the taskbar button doesn't appear anyway. Leave out `TaskbarDa`, `AllowNewsAndInterests`, `EnableFeeds` and `ShellFeedsTaskbarViewMode`: the User Choice Protection Driver (`UCPD.sys`) blocks writes to them. NTLite reported all four as blocked when applying, and offline hive edits through `reg.exe` or PowerShell on the build host would likely be blocked the same way.

### Driver search (Windows Update is removed)
HKLM `SOFTWARE\Policies\Microsoft\Windows\DriverSearching`
- `DontSearchWindowsUpdate` = 1

HKLM `SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching`
- `SearchOrderConfig` = 0

HKLM `SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate`
- `ExcludeWUDriversInQualityUpdate` = 1, `SetDisableUXWUAccess` = 1
- `AU\NoAutoUpdate` = 1

Do **not** set `DoNotConnectToWindowsUpdateInternetLocations` or `DisableWindowsUpdateAccess`; they break Microsoft Store downloads.

HKLM `SOFTWARE\Policies\Microsoft\MRT`
- `DontOfferThroughWUAU` = 1

### Edge reinstall block (WebView2 stays allowed)
HKLM `SOFTWARE\Microsoft\EdgeUpdate`
- `DoNotUpdateToEdgeWithChromium` = 1

HKLM `SOFTWARE\Policies\Microsoft\EdgeUpdate`
- `InstallDefault` = 0
- `Install{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}` = 0 (Edge Stable)
- `Install{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}` = 1 (WebView2 Runtime)

Edge Update is removed, so WebView2 won't update itself: use `winget upgrade Microsoft.EdgeWebView2Runtime` or Host Refresh.

### BitLocker TPM+PIN
HKLM `SOFTWARE\Policies\Microsoft\FVE`
- `UseAdvancedStartup` = 1, `EnableBDEWithNoTPM` = 0
- `UseTPM` = 2, `UseTPMPIN` = 2, `UseTPMKey` = 2, `UseTPMKeyPIN` = 2
- `UseEnhancedPin` = 1 (alphanumeric PINs)
- `OSEnablePrebootInputProtectorsOnSlates` = 1 (PIN entry on Modern Standby laptops)
- `MinimumPIN` = 4 (allowed range 4-20; current Windows defaults to a 6-character minimum, and with a minimum under 6 Windows lengthens the TPM lockout period to compensate)
- `EncryptionMethodWithXtsOs` = 7 (XTS-AES 256 for the OS drive, so anything that turns BitLocker on uses it, not just the post-install script)
- `OSEncryptionType` = 1 (full drive encryption; 2 = used space only, 0 = let the user choose)

HKLM `SYSTEM\CurrentControlSet\Control\BitLocker`
- `PreventDeviceEncryption` = 1 so automatic device encryption doesn't start encrypting with a TPM-only protector during OOBE. **Already set by the preset** (NTLite tweak `BitLocker\PreventDeviceEncryption`); nothing to add offline. The post-install step below then turns BitLocker on with TPM+PIN itself.

### Visual effects (System Properties > Performance Options > Custom)

Desired state (Windows default in brackets where it differs):

| Setting | Desired |
|---|---|
| Animate controls and elements inside windows | Off (on) |
| Animate windows when minimizing and maximizing | Off (on) |
| Animations in the taskbar | Off (on) |
| Enable Peek | Off (on) |
| Fade or slide menus into view | Off (on) |
| Fade or slide ToolTips into view | Off (on) |
| Fade out menu items after clicking | Off (on) |
| Save taskbar thumbnail previews | Off |
| Show shadows under mouse pointer | **On** (off) |
| Show shadows under windows | On |
| Show thumbnails instead of icons | On |
| Show translucent selection rectangle | On |
| Show window contents while dragging | On |
| Slide open combo boxes | Off (on) |
| Smooth edges of screen fonts | On |
| Smooth-scroll list boxes | Off (on) |
| Use drop shadows for icon labels on the desktop | On |

Per-user (HKCU), so set it in the offline Default User hive from `New-WinDotsISO.ps1`:

- `Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects` `VisualFXSetting` = 3 (Custom)
- `Control Panel\Desktop\WindowMetrics` `MinAnimate` (REG_SZ) = `0` (min/max animation)
- `Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced`: `TaskbarAnimations` = 0, `IconsOnly` = 0, `ListviewAlphaSelect` = 1, `ListviewShadow` = 1
- `Software\Microsoft\Windows\DWM`: `EnableAeroPeek` = 0, `AlwaysHibernateThumbnails` = 0
- `Control Panel\Desktop`: `DragFullWindows` (REG_SZ) = `1`, `FontSmoothing` (REG_SZ) = `2`
- `Control Panel\Desktop` `UserPreferencesMask` (REG_BINARY): this single bitmask holds the menu, tooltip, menu-item fade, combo box, list box, cursor shadow and window shadow checkboxes (and probably "Animate controls"). Expected around `90 20 07 80 12 00 00 00` (Windows default is usually `9E 1E 07 80 12 00 00 00`), but **don't hand-compute it**: set the desired state once in the GUI on the test VM, then capture the exact bytes and the other values:
  ```powershell
  $Desktop = Get-ItemProperty -Path "HKCU:\Control Panel\Desktop"
  ($Desktop.UserPreferencesMask | ForEach-Object { $_.ToString("X2") }) -join " "
  Get-ItemProperty -Path "HKCU:\Control Panel\Desktop\WindowMetrics" -Name MinAnimate
  Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\DWM" | Select-Object EnableAeroPeek, AlwaysHibernateThumbnails
  ```
- Alternative: NTLite's Visuals page may expose these individually. If it does, setting them there would keep this in the preset (save under a new name and merge into `WinDots-NTLitePreset.xml`).

## Other registry values (also not in the preset)

These were in the same file, so they're currently not applied either. Some overlap with NTLite tweaks already in the preset.

- Start/search: HKCU `Software\Policies\Microsoft\Windows\Explorer\DisableSearchBoxSuggestions` = 1; HKLM `...\Windows\Windows Search`: `AllowCortana` 0, `DisableWebSearch` 1, `ConnectedSearchUseWeb` 0, `AllowCloudSearch` 0
- Content delivery: HKCU `ContentDeliveryManager` `SubscribedContent-*` = 0, `SoftLandingEnabled` 0; HKLM `CloudContent` `DisableConsumerAccountStateContent` 1, `DisableSoftLanding` 1
- Telemetry: HKLM `DataCollection` `AllowTelemetry` 0, `DisableOneSettingsDownloads` 1, `DoNotShowFeedbackNotifications` 1, `LimitDiagnosticLogCollection` 1, `LimitDumpCollection` 1
- Activity, ads, Find My Device, error reporting: `System` `PublishUserActivities`/`UploadUserActivities` 0, `AdvertisingInfo\DisabledByGroupPolicy` 1, `FindMyDevice\AllowFindMyDevice` 0, `Windows Error Reporting\Disabled` 1
- Defender/SmartScreen leftovers: `System\EnableSmartScreen` 0, `Windows Defender\Spynet` (`SpynetReporting` 0, `SubmitSamplesConsent` 2), Security Center `Notifications` disabled

## README rework (LTSC -> 26H2 Pro)

The README build steps are written for LTSC and need reworking for Pro. Known changes so far:

- Download source: Windows 11 Pro ISO instead of the IoT Enterprise LTSC ISO from massgrave; mount the **Pro** index in NTLite.
- Preset: `WinDots-NTLitePreset.xml` is the single preset for both Pro and IoT Enterprise LTSC (NTLite skips IDs not present in the loaded image). Keep the repo file as the master copy: NTLite drops entries missing from the loaded image when saving, so don't overwrite it from a GUI save.
- Apps from https://store.rg-adguard.net: only **Scan** (`9wzdncrfj3pv`) is still needed, since Calculator, Notepad and Snipping Tool ship in Pro. **Also download `Microsoft.VCLibs.120.00` (x64)** from the same Scan listing and add it under Package files with the Scan bundle. Scan is a Windows 8.1-era app that requires it, and without it Scan installs but silently fails to launch.
- Latest online updates: winget, Terminal, VCLibs 14, UI.Xaml and Windows App Runtime are already in Pro; only the cumulative update, the .NET cumulative update and the .NET 3.5 template are required. Updating the others is optional.
- After enqueuing the cumulative update, check that **Cumulative Update cache (LCU)** is ticked (kept). NTLite unticks it by default when it first appears. Loading the preset after queuing updates may keep it ticked.
- Apply: keep "Save the image and trim editions" so Pro ends up as index 1.

## Other 26H2 Pro breakages (outside the preset)

- **`New-WinDotsISO.ps1` edition name (blocker).** "Check Install.wim Indexes" only accepts an image named exactly `Windows 11 IOT Enterprise LTSC` and exits on anything else, so a Pro ISO fails here. Fix:
  - Make the edition a parameter, e.g. `-EditionName` defaulting to `"Windows 11 Pro"` (or accept a list of allowed names), and match it with `-eq`/`-in` as now.
  - Since NTLite's "trim editions" leaves a single index, an alternative is: if there's only one index, use it whatever its name; only filter by name when there are several.
  - Update the LTSC wording in the related messages too: the "does not contain an IOT Enterprise LTSC Edition index" error, the "Exporting IOT Enterprise LTSC index..." section text and the "Failed to export IOT Enterprise LTSC edition" error.
  - The ISO file name already comes from the image metadata (`$OS.ImageName`), so it needs no change.
- **Remove the UAC change from `New-WinDotsISO.ps1` (want UAC prompts back).** Delete the "Changing UAC consent prompt behavior..." block that sets `ConsentPromptBehaviorAdmin` = 0 (elevate without prompting). Without it Windows keeps its default (5 = prompt for consent on the secure desktop). Keep the hive load/unload retry code around as the template for the offline registry work above. Neither the preset nor `autounattend.xml` touches UAC, so nothing else to undo. With UAC on, the *Terminal (Admin)* and *Boot to NixOS* scheduled tasks and inline `sudo` are the intended ways around the prompt.
- `iso/autounattend.xml`: `/IMAGE/NAME` is `Windows 10 IoT Enterprise LTSC`, and the product key is the IoT Enterprise LTSC key. Pro needs its own key, or none so the digital licence activates it.
- README steps 6–7: winget, Terminal, Calculator, Notepad and Snipping Tool already ship in Pro. Only .NET 3.5, the cumulative update, the .NET cumulative update and the Scan app are still needed.
- README step 7/8: the Scan app (`Microsoft.WindowsScan` 6.3.9654.x, a Windows 8.1-era app) depends on `Microsoft.VCLibs.120.00` (>= 12.0.20501.1), which Pro doesn't include. Download the x64 `Microsoft.VCLibs.120.00_12.0.*_x64__8wekyb3d8bbwe.appx` from the same rg-adguard listing (ProductId `9wzdncrfj3pv`) and add it under Package files alongside the Scan bundle. Without it, Scan installs but silently fails to launch.
- `iso/AppAssociations.xml` was empty in the local checkout. Check it before the DISM import step runs.
- **`iso/startnet.cmd` fixes** (WinPE stage; Wi-Fi only works once drivers are in, see *Drivers* below):
  - **Wi-Fi prompt back in WinPE (Dec 2026, needs an ISO rebuild and a test):** now that drivers install from the USB by themselves (see *Drivers*), startnet.cmd asks for an optional SSID and password again and stages them in `ProgramData\WinDots\WiFi`; `Invoke-Bootstrap.ps1`'s `Connect-StagedWiFi` adds the profile (all users, WPA2 then WPA3) right after the driver step and deletes the files either way. If that doesn't get online, the Internet check still asks to connect (Ethernet, or Wi-Fi from the taskbar). The account prompts now read "Choose a username and password to login to this computer / (the password is also the BitLocker startup PIN):" with indented Username / Password / Type it again, errors indented below them.
  - **Drive detection takes the last match.** Both loops (`\sources\boot.wim` for the USB, `\Windows\explorer.exe` for the new OS) keep whichever letter matches last, so on a machine with a second disk that already has Windows (dual boot, old drive), the 8.3 strip and the staged password could land on the wrong drive. Use a marker instead: e.g. a `\WinDots.tag` file on the USB (copied into the ISO by `New-WinDotsISO.ps1`), and for the OS drive, record the target in `autounattend.xml` or check for a file the install just created (e.g. `\Windows\Panther\setupact.log` newer than WinPE start), and `goto` out of the loop on the first match.

## Preset changes to verify on the next test build (Dec 2026)

- Camera, microphone, Pictures and Videos library access now **Allow** (were Deny): check OBS, Audacity and browser calls see the camera/mic, and Photos can browse Pictures.
- App notifications back on (`ToastEnabled` = 0 tweak removed).
- Newly removed: WWAN (cellular) support, edition change support, MSDTC. Newly disabled features: XPS Services, VBScript, WMIC, Print Management Console. MapsBroker service disabled.
- VBScript off: if a winget/MSI install fails with error 2738 (VBScript custom action), that's the cause.
- Sysprep was considered and kept: NTLite flags its removal as dangerous (Setup/OOBE relies on parts of it).
- `sstackwow64` (Servicing stack - 32 bit) kept: removing it also deleted `SysWOW64\dpx.dll`, `UpdateCompression.dll` and `poqexec.exe`, which the 32-bit Delta Package Expander still needs. The 32-bit `expand.exe` then can't start, so AutoHotkey's 32-bit setup (it unpacks itself with `expand.exe`) installed only its shortcuts and `UX\AutoHotkeyUX.exe`, with no `v2` folder, and still exited 0. Confirmed on the ZBook's Pro USB install (Dec 2026): both files are there.

## Ideas from tiny11builder / AtlasOS / ReviOS

Reviewed tiny11maker.ps1, the AtlasOS playbook tweak list and the ReviOS change list (Nov 2026). Most of what they do is already covered by the preset (removed components, services, NTLite tweaks) or by the settings above. These are what's left.

### Add to `New-WinDotsISO.ps1` (offline hives, same load/unload pattern as the UAC block)

SOFTWARE hive:
- `Microsoft\Windows\CurrentVersion\ReserveManager` `ShippedWithReserves` = 0: no reserved update storage (~7 GB). Must be set before first boot. (tiny11, Atlas, ReviOS)
- `Microsoft\WindowsUpdate\Orchestrator\UScheduler\OutlookUpdate` and `...\DevHomeUpdate` `workCompleted` = 1, and delete `...\UScheduler_Oobe\OutlookUpdate` / `DevHomeUpdate`. Stops the update orchestrator reinstalling new Outlook / Dev Home (UsoSvc is kept). (tiny11)
- `Policies\Microsoft\Teams` `DisableInstallation` = 1; `Policies\Microsoft\Windows\Windows Mail` `PreventRun` = 1. Belt-and-braces against reinstalls. (tiny11)
- `Policies\Microsoft\SQMClient\Windows` `CEIPEnable` = 0. (Atlas)
- `Policies\Microsoft\Windows NT\DNSClient` `EnableMulticast` = 0: disable LLMNR (spoofable). It also turns off mDNS, so `.local` names stop resolving: the NAS is reached as `tower.lan` (router DNS) instead of `tower.local`, which on this network only resolves by multicast (found on the VM install: the NAS drive never mapped). (Atlas)
- Start pins: **not** the `ConfigureStartPins` policy (`Microsoft\PolicyManager\current\device\Start`). An empty list offline plus the taskbar's pins with `applyOnce` from Phase 2 did nothing on the VM, and a policy without `applyOnce` would lock the pins. Instead `New-WinDotsISO.ps1` copies `iso/start2.bin` into `Users\Default\AppData\Local\Packages\Microsoft.Windows.StartMenuExperienceHost_cw5n1h2txyewy\LocalState`, which a new profile copies at its first sign-in. The file can't be written by hand: pin Start the way it should be on a WinDots PC (the taskbar's apps, same order, nothing else), then copy `%LOCALAPPDATA%\Packages\Microsoft.Windows.StartMenuExperienceHost_cw5n1h2txyewy\LocalState\start2.bin` to `iso/`. Test on the VM that pins for apps Phase 2 installs show up once they're installed.

SYSTEM hive (needs `Windows\System32\Config\SYSTEM` loaded; use `ControlSet001`):
- `Control\Session Manager` `DisableWpbtExecution` = 1: blocks firmware (WPBT) from injecting OEM installers at boot, e.g. ASUS Armoury Crate / MyASUS auto-install on the ProArt. (ReviOS)
- `Control\Lsa` `RestrictAnonymous` = 1: no anonymous share enumeration. Doesn't affect normal file sharing. (Atlas)
- `Control\Power` `HibernateEnabled` = 0 and `HibernateEnabledDefault` = 0: hibernation off before first boot, so `hiberfil.sys` is never created. **Required, not optional:** the preset removes `winresume` (Resume from Hibernate), so if Windows ever hibernated (e.g. Modern Standby's "hibernate after" on battery) it could not resume and the session would be lost. Fast Startup is already off via the preset's `HiberbootEnabled` = 0.
- `Control\FileSystem` `NtfsDisableLastAccessUpdate` = 0x80000001: NTFS stops writing a "last accessed" timestamp on every file read (user-managed, disabled; the same value `fsutil behavior set disablelastaccess 1` writes). Set it in the offline hive: `fsutil` only affects the OS it runs on, so running it in WinPE wouldn't touch the installed system. Replaces the old `Disable_NTFS_Last_Access_Time_Stamp.bat`.

### Add to post-install (needs the running OS or a real user profile)

- Disable feature-flag usage reporting: `schtasks /Change /Disable /TN "\Microsoft\Windows\Flighting\FeatureConfig\UsageDataReporting"`. (Deleting value `CriticalMaintenance_UsageDataReporting` under `HKLM\SYSTEM\CurrentControlSet\Control\Ubpm` was dropped: only SYSTEM may write that key, so an administrator gets "Requested registry access is not allowed". The task is disabled either way.) (Atlas)
- Disable `\Microsoft\Windows\Application Experience\PcaPatchDbTask` (PcaSvc is already disabled). (Atlas)
- Auto folder type discovery off: `HKCU\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\Bags\AllFolders\Shell` `FolderType` (REG_SZ) = `NotSpecified`. Lives in UsrClass.dat, which doesn't exist offline, so it has to be set per user after logon. Noticeably faster Explorer on large folders. (Atlas, ReviOS)
- Fallback if the offline ReserveManager value isn't set: `DISM /Online /Set-ReservedStorageState /State:Disabled`.
- Hibernation fallback / cleanup: `powercfg /hibernate off` (deletes `hiberfil.sys` if it exists).
- Power modes (done in Phase 1, Dec 2026): Balanced plan (`powercfg /setactive SCHEME_BALANCED`; overlays only apply under it), Best performance plugged in, Balanced on battery. `HKLM\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes` `ActiveOverlayAcPowerScheme` = `ded574b5-45a0-4f42-8737-46345c09c238`, `ActiveOverlayDcPowerScheme` = `00000000-0000-0000-0000-000000000000` (REG_SZ; Best power efficiency is `961cc777-2547-4f9d-8174-7d86181b8a7a`). Only SYSTEM may write that key and powercfg has no switch for it, so a one-time SYSTEM task runs `reg add`. **To verify on a laptop:** Settings > System > Power shows the two modes after the reboot, and they survive further reboots.
- **PowerShell remoting (required).** Rework of the old `Enable-PSRemoting.bat`:
  ```powershell
  # Listener, WinRM service (automatic), firewall rule; also sets LocalAccountTokenFilterPolicy on client SKUs
  Enable-PSRemoting -Force -SkipNetworkProfileCheck

  # Hosts this machine may connect TO without Kerberos (workgroup). Scope it instead of "*".
  Set-Item -Path "WSMan:\localhost\Client\TrustedHosts" -Value "*.lan,*.local" -Force
  ```
  - `winrm quickconfig` from the old script is redundant; `Enable-PSRemoting` does the same work.
  - `TrustedHosts = *` lets this PC send NTLM credentials to any host without verifying it. Limit it to the home network's names (or add specific IPs).
  - `-SkipNetworkProfileCheck` stops it failing if a NIC is on a Public profile; on Public the firewall rule only allows the local subnet. `autounattend.xml` already sets `NetworkLocation` to Work (Private).
  - The preset keeps what this needs: the WinRM component and service, and Windows Firewall.

### BitLocker: enable TPM+PIN and back up the recovery key (post-install)

**Done (Dec 2026):** Phase 2's last restart skips the PIN: once encryption has finished it runs `Suspend-BitLocker -MountPoint $env:SystemDrive -RebootCount 1` (output dropped: the volume object holds the recovery password), so the PC comes up to the desktop by itself; Windows resumes protection once it has started, and every later boot asks for the PIN. To test on hardware: after the reboot, `Get-BitLockerVolume C:` shows ProtectionStatus On again.

Needs the FVE policy values above already in place (set offline), otherwise `-TpmAndPinProtector` is refused.

```powershell
$Pin = Read-Host -Prompt "BitLocker startup PIN" -AsSecureString

$Volume = Get-BitLockerVolume -MountPoint $env:SystemDrive
if (-not ($Volume.KeyProtector | Where-Object KeyProtectorType -eq "RecoveryPassword")) {
    Add-BitLockerKeyProtector -MountPoint $env:SystemDrive -RecoveryPasswordProtector | Out-Null
}

if ($Volume.VolumeStatus -eq "FullyDecrypted") {
    Enable-BitLocker -MountPoint $env:SystemDrive -EncryptionMethod XtsAes256 -TpmAndPinProtector -Pin $Pin -SkipHardwareTest
}
else {
    # Already encrypted (e.g. device encryption slipped through): add TPM+PIN, then drop the TPM-only protector.
    # Method and full/used-space can't be changed in place: if EncryptionMethod isn't XtsAes256, Disable-BitLocker, wait for decryption, and re-run.
    Add-BitLockerKeyProtector -MountPoint $env:SystemDrive -TpmAndPinProtector -Pin $Pin | Out-Null
    $Volume.KeyProtector | Where-Object KeyProtectorType -eq "Tpm" |
        ForEach-Object { Remove-BitLockerKeyProtector -MountPoint $env:SystemDrive -KeyProtectorId $_.KeyProtectorId | Out-Null }
}
```

- **Wanted end state:** XTS-AES 256, full drive (no `-UsedSpaceOnly`), protectors = `RecoveryPassword` + `TpmPin` only. Verify with `Get-BitLockerVolume -MountPoint $env:SystemDrive | Select-Object -Property EncryptionMethod, VolumeStatus, KeyProtector`.
- Full-drive encryption only makes the *initial* encryption slower (it writes over all free space once); after that it performs the same as used-space-only.
- `-SkipHardwareTest` starts encryption right away instead of waiting for a test reboot. Drop it on first runs on new hardware if you'd rather have the PIN prompt verified before encryption starts.
- **Done in Phase 2:** the recovery key stays on screen (Enter to go on, no `Clear-Host`), then Phase 2 finishes everything else and waits for encryption to complete (one status line with the percentage) and restarts by itself, with no key press. Full-drive encryption of a large SSD can take a while; the PC shows its progress the whole time.
- The PIN is entered pre-boot with a US layout and no IME. With `UseEnhancedPin` letters work, but stick to characters that are in the same place on every keyboard.
- **Recovery key backup.** Options, pick one or more:
  - **File, wherever you pick (done, Dec 2026):** after showing the key, Phase 2 opens a Save As dialog (`Save-RecoveryPasswordFile`) starting in `\\tower.lan\TaylorNAS` (Documents if the NAS can't be reached), file name `<PC name> BitLocker Recovery Key <key ID> <MM-dd-yyyy>.txt` (e.g. `TaylorPC BitLocker Recovery Key 8757B1EE-... 12-20-2026.txt`, the key ID without its braces; the PC name from the Tcpip `Hostname` value, which keeps Setup's case), holding the computer name, model, serial, key ID and recovery password. The UNC path, not T:, signing in as the account like the NAS task. A write error opens the dialog again; cancel falls back to "Press Enter once saved". Lock down the folder you keep them in. To test on the next install. The sketch below was the starting point.
    ```powershell
    (Get-BitLockerVolume -MountPoint $env:SystemDrive).KeyProtector |
        Where-Object KeyProtectorType -eq "RecoveryPassword" |
        Select-Object -Property @{ Name = "ComputerName"; Expression = { $env:COMPUTERNAME } }, KeyProtectorId, RecoveryPassword |
        Export-Csv -Path (Join-Path -Path $RecoveryKeyPath -ChildPath "$env:COMPUTERNAME-BitLocker.csv") -NoTypeInformation
    ```
  - **Password manager:** show the key on screen at the end of post-install and paste it into Bitwarden (or use the `bw` CLI, which needs an interactive unlock anyway).
  - **Microsoft account:** only possible if a Microsoft account is signed in to Windows. `NoConnectedUser` = 3 blocks that, so this route is out unless that tweak changes.
  - Never commit the key to the repo.

### Autologon after boot (BitLocker PIN is the real gate)

Use Sysinternals Autologon, downloaded, run once and deleted (nothing installed). It stores the password as an encrypted LSA secret (SYSTEM-only) instead of plain text in `HKLM\...\Winlogon\DefaultPassword`.

Why not plain text: BitLocker only protects the drive while it's off. In the running OS the Winlogon key is readable by standard users, so any process running as you could read the password and use it over RDP / PS remoting (both enabled) or for UAC credential prompts.

```powershell
$AutologonExe = Join-Path -Path $env:TEMP -ChildPath "Autologon64.exe"
Invoke-WebRequest -Uri "https://live.sysinternals.com/Autologon64.exe" -OutFile $AutologonExe -UseBasicParsing

$Credential = Get-Credential -UserName $env:USERNAME -Message "Password for autologon"
& $AutologonExe /accepteula $Credential.UserName "." $Credential.GetNetworkCredential().Password
if ($LASTEXITCODE -ne 0) { Write-Error "Autologon failed (exit $LASTEXITCODE)" }

Remove-Item -Path $AutologonExe -Force
```

- `"."` = local account. Check the Authenticode signature (`Get-AuthenticodeSignature`) before running if you want to be strict.
- The password is briefly visible on that process's command line (only during that call). Acceptable here.
- Turn off "only allow Windows Hello sign-in for Microsoft accounts" or autologon silently won't happen: HKLM `SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device` `DevicePasswordLessBuildVersion` = 0 (can go offline in `New-WinDotsISO.ps1`).
- Autologon only applies at boot. Sleep/lock still asks for Hello/PIN, which is what you want.
- Check whether `autounattend.xml` already has an `<AutoLogon>` block with `LogonCount` for first logon so the two don't fight (the unattend one wipes its values when the count runs out). Run this step after that has been used up.

### Taskbar shortcut: Terminal as admin, no UAC prompt

A scheduled task with "Run with highest privileges" starts elevated without a prompt; the shortcut just runs the task.

1. **Task (post-install, needs the running OS):**
   ```powershell
   $Action = New-ScheduledTaskAction -Execute "wt.exe"
   $Principal = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$env:USERNAME" -LogonType Interactive -RunLevel Highest
   $Settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan) -MultipleInstances Parallel

   Register-ScheduledTask -TaskName "Terminal (Admin)" -TaskPath "\WinDots\" -Action $Action -Principal $Principal -Settings $Settings -Force | Out-Null
   ```
   - The shortcut runs the task from the user's unelevated token. A task registered from an elevated session gets an access list for Administrators (deny-only in that token), and its principal only gets read (`FR`), so starting it unelevated (`schtasks /run` or the COM API) gets "Access is denied" and the shortcut does nothing (seen on the VM install). `Register-WinDotsElevatedTask` adds `(A;;GRGX;;;<user SID>)` with the Task Scheduler COM API's `SetSecurityDescriptor`.
   - `-ExecutionTimeLimit (New-TimeSpan)` (zero) = no 72-hour kill; `Parallel` allows more than one admin window.
   - `wt.exe` is an app execution alias in the user's `WindowsApps` folder (on PATH); `Start-Phase1.ps1` gives the task its full path, `$env:LOCALAPPDATA\Microsoft\WindowsApps\wt.exe`.
2. **Shortcut:** `%ProgramData%\Microsoft\Windows\Start Menu\Programs\Terminal (Admin).lnk`
   - Target: `C:\ProgramData\WinDots\Scripts\WinDotsLauncher.exe /task "\WinDots\Terminal (Admin)"`
   - `WinDotsLauncher.exe` is a small windowless program (`postinstall/Scripts/WinDotsLauncher.cs`, compiled by Phase 1 with `Add-Type`) that starts the task through the Task Scheduler COM API, so no console window flashes up. It replaced `conhost.exe --headless schtasks.exe /run ...`: after a restart, a headless conhost started from Explorer ran nothing until a console had been opened once, so the shortcuts only worked after that (seen on the VM and the laptop; Win+T, which runs `schtasks` straight from AutoHotkey, always worked). The background tasks (Mount NAS Drive, Sync Lock Screen, Topgrade, Remove Desktop App Shortcuts) and the slideshow's RunOnce had the same problem: at sign-in their `conhost --headless` failed with 0x80070003 ("The system cannot find the path specified") and ran nothing. They now run their scripts through `WinDotsLauncher.exe /hidden` (no console window, waits, passes the exit code back to Task Scheduler).
   - Icon: alias files don't carry icons reliably, so ship an `.ico` in the repo (or point at a Terminal icon in a stable path).
   - This file can be created offline in `New-WinDotsISO.ps1` (it's just a file in the image) or in post-install with `WScript.Shell` `CreateShortcut`.
3. **Pin it:** via the taskbar layout file, see *Taskbar pins* below. The `.lnk` can be created offline or in post-install; either way the pin appears after a reboot. If created offline, clicking it does nothing until post-install registers the task.
- Trade-off: any process running as you can trigger this task and get an admin Terminal without a prompt. UAC isn't a security boundary for an admin account anyway, and inline `sudo` (above) is similar, but it's worth knowing.

### "Boot to NixOS" shortcut (dual-boot machines with rEFInd)

Windows-side twin of the NixOS logout-screen "Windows" button: set rEFInd's next selection to NixOS, then restart. Based on https://gist.github.com/Darkhogg/82a651f40f835196df3b1bd1362f5b8c, but in PowerShell instead of the gist's compiled C++ + `.bat`.

How it works: rEFInd remembers the last chosen entry in the EFI variable `PreviousBoot` (GUID `36d08fa7-cf0b-42f5-8f14-68df73ed3740`) and pre-selects it. Writing "NixOS" there and rebooting makes rEFInd boot NixOS (any substring of the entry title matches).

1. **Script**, e.g. `Restart-ToNixOS.ps1`, saved by post-install to `$env:ProgramData\WinDots\` (admin-writable only; it runs elevated, so it must not live anywhere a standard user can edit):
   ```powershell
   param(
       [string]$EntryName = "NixOS"
   )

   Add-Type -TypeDefinition @"
   using System;
   using System.ComponentModel;
   using System.Runtime.InteropServices;

   public static class FirmwareVar {
       [StructLayout(LayoutKind.Sequential, Pack = 1)]
       struct TokenPrivileges { public uint Count; public long Luid; public uint Attributes; }

       [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
       [DllImport("advapi32.dll", SetLastError = true)]
       static extern bool OpenProcessToken(IntPtr Process, uint Access, out IntPtr Token);
       [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
       static extern bool LookupPrivilegeValue(string System, string Name, out long Luid);
       [DllImport("advapi32.dll", SetLastError = true)]
       static extern bool AdjustTokenPrivileges(IntPtr Token, bool DisableAll, ref TokenPrivileges NewState, uint Length, IntPtr Previous, IntPtr ReturnLength);
       [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
       public static extern bool SetFirmwareEnvironmentVariableEx(string Name, string Guid, byte[] Value, uint Size, uint Attributes);

       public static void EnablePrivilege(string Name) {
           IntPtr Token;
           if (!OpenProcessToken(GetCurrentProcess(), 0x28, out Token)) throw new Win32Exception();
           TokenPrivileges Tp = new TokenPrivileges { Count = 1, Attributes = 2 };
           if (!LookupPrivilegeValue(null, Name, out Tp.Luid)) throw new Win32Exception();
           if (!AdjustTokenPrivileges(Token, false, ref Tp, 0, IntPtr.Zero, IntPtr.Zero) || Marshal.GetLastWin32Error() != 0) throw new Win32Exception();
       }
   }
   "@

   try {
       [FirmwareVar]::EnablePrivilege("SeSystemEnvironmentPrivilege")

       # UTF-16LE entry name + NUL, as rEFInd writes a title
       $Data = [System.Text.Encoding]::Unicode.GetBytes($EntryName + [char]0)
       # Attributes 7 = non-volatile | boot service | runtime access
       if (-not [FirmwareVar]::SetFirmwareEnvironmentVariableEx("PreviousBoot", "{36d08fa7-cf0b-42f5-8f14-68df73ed3740}", $Data, $Data.Length, 7)) {
           throw [System.ComponentModel.Win32Exception]::new()
       }
   }
   catch {
       throw "Couldn't set rEFInd's PreviousBoot variable: $($_.Exception.Message)"
   }

   Restart-Computer -Force
   ```
   - Needs an elevated process: admins hold `SeSystemEnvironmentPrivilege` but it's disabled by default, hence `EnablePrivilege`. `AdjustTokenPrivileges` returns true even when it fails to enable it, so the code also checks for `ERROR_NOT_ALL_ASSIGNED`.
   - **Verify the byte layout against the NixOS side before trusting it.** On NixOS, `hexdump -C /sys/firmware/efi/efivars/PreviousBoot-36d08fa7-cf0b-42f5-8f14-68df73ed3740` after booting Windows: the first 4 bytes (`07 00 00 00`) are the efivarfs attribute header, not data; the rest (UTF-16LE name, `20 00`, `00 00`) is what `$Data` must match. Also compare with how your existing NixOS Python script writes it.
   - **`use_nvram`:** if rEFInd is set to `use_nvram false`, it keeps `PreviousBoot` in a file under its own folder on the ESP instead of NVRAM, and this method won't work. The NixOS script working via efivars means NVRAM is in use; keep it that way (or switch this script to writing the file on the ESP via `mountvol`).
2. **No UAC prompt:** same pattern as *Terminal (Admin)*: a scheduled task `\WinDots\Boot to NixOS` (the user as principal, `-RunLevel Highest`, plus an access entry letting the unelevated user run it; see *Terminal (Admin)*) running `powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "$env:ProgramData\WinDots\Restart-ToNixOS.ps1"`.
3. **Shortcut:** `Boot to NixOS.lnk` in the all-users Start Menu with target `WinDotsLauncher.exe /task "\WinDots\Boot to NixOS"`, NixOS icon (`.ico` in the repo). Pin via the taskbar layout file if wanted. One click restarts immediately, like the NixOS button; add a confirmation prompt only if accidental clicks become a problem.
4. **Only on dual-boot machines:** post-install should create the task and shortcut only when rEFInd is present, e.g. `bcdedit /enum firmware` lists an entry whose description contains "rEFInd", or make it an opt-in parameter.
- **BitLocker + rEFInd, first boot through it (done, Dec 2026):** with Secure Boot on, PCR 7 records the certificate that approved each boot loader. Setup and post-install boot Windows Boot Manager directly, so BitLocker (Phase 2) recorded that path, and moving rEFInd first afterwards brought the recovery screen ("Secure Boot policy has unexpectedly changed", `OSLoaderAuthoritySignature_EfiAuthority`): rEFInd adds its own signer. Now Phase 1 puts rEFInd's firmware entry first (`bcdedit /set {fwbootmgr} displayorder <id> /addfirst`, only when bcdedit shows its partition, since a reinstall can wipe it and leave the entry) and sets `PreviousBoot` to "Windows" (`Restart-ToNixOS.ps1 -NoRestart`) so the reboot into Phase 2 starts Windows through rEFInd. First dual-boot install (Dec 2026): rEFInd was put first, but the reboot preselected NixOS, because Phase 1 then wrote "Microsoft" (the title of a Windows entry rEFInd finds by scanning). NixOS's `refind.conf` has `scanfor manual` and menuentries "NixOS" and "Windows", and rEFInd keeps `PreviousBoot` in NVRAM (no `vars` folder); after picking Windows by hand it held "Boot Windows from disk-main-ESP" + NUL, no trailing space. Now "Windows", without the trailing space it used to add. To test on the next dual-boot install: Phase 2 starts by itself, and no recovery screen.
- **BitLocker + rEFInd updates:** with Secure Boot on, BitLocker binds to PCR 7/11 and a rEFInd that was in the chain when BitLocker was turned on is fine. With Secure Boot off it uses PCR 0/2/4/11, and updating rEFInd changes PCR 4, which triggers the recovery key prompt on the next Windows boot. Since rEFInd gets updated from NixOS, where you can't suspend BitLocker, the practical options are: keep Secure Boot on, use the recovery key once after a rEFInd update, or suspend from Windows first (`Suspend-BitLocker -MountPoint $env:SystemDrive -RebootCount 2`) when you know an update is coming.

### Lock screen off (straight to the sign-in prompt)

Skip the clock/picture screen that needs a key press or click before the PIN/password box, at boot (when autologon isn't used) and after locking or waking from sleep.

1. **Policy (offline, SOFTWARE hive):** HKLM `SOFTWARE\Policies\Microsoft\Windows\Personalization` `NoLockScreen` = 1. Microsoft documents this as Enterprise/Education only, but it's widely reported to work on Pro too; test on the VM.
2. **If the policy is ignored on Pro:** the preset already lists `microsoft.lockapp` (Windows Default Lock Screen) for removal, which should give the same result. The current VM still shows the lock screen, so check whether it was actually removed: `Test-Path "$env:SystemRoot\SystemApps\Microsoft.LockApp_cw5n1h2txyewy"` and `Get-AppxPackage -AllUsers -Name Microsoft.LockApp`. If it's still there, a compatibility lock is keeping it (check which one greys it out in NTLite's Components page), or the VM was built from an older preset.
- Doesn't affect Windows Hello (face/PIN prompt still appears) or the "require sign-in after sleep" setting.

### Inactivity: lock and screen off

- **Lock after 7 minutes without input:** HKLM `SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System` `InactivityTimeoutSecs` = 420 ("Interactive logon: Machine inactivity limit"), in `WinDots.reg`. Takes effect after a restart.
- **Screen**, set by `Start-Phase1.ps1` with `powercfg` on the active plan, plugged in and on battery: off after 7 minutes (`VIDEOIDLE` = 420), dimmed 15 seconds before that (`VIDEODIM` = 405), and off after 2 minutes on the lock or sign-in screen (`VIDEOCONLOCK` = 120). `VIDEODIM` and `VIDEOCONLOCK` are hidden settings (`powercfg /qh` shows them). Dimming only shows on screens whose brightness Windows controls (laptop panels, not most desktop monitors). The lock itself doesn't dim; the dim before the screen turns off is the warning.
- **Change brightness based on content** (content adaptive brightness, CABC; Settings > Display > Brightness) Off, in `iso/WinDots.reg`: `HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers` `CABCOption` = 0. Without the value Windows uses On battery only (Dec 2026 laptop install). Found by recording the registry and `powercfg /qh` before and after switching it to Off in Settings: that one value was new, nothing in the power plan changed. Not a power setting, so Phase 1's `powercfg` block doesn't cover it. Always and On battery only weren't recorded; they aren't needed. To check on the next laptop install: the drop-down shows Off.
- Verify on the VM and laptop: the lock at 7 minutes (the preset removes the screen savers, which this policy has used to lock), that a full-screen video longer than 7 minutes is neither locked nor blanked, and the 2-minute screen-off on the lock screen.

### Context menu (classic menu + custom entries)

**Classic (Windows 10-style) context menu:** already set by the preset (NTLite tweak writing the empty `InprocServer32` value for CLSID `{86ca1aa0-...}`), so nothing to add. The custom entries below are classic `shell` verbs, so they show directly in it. If a future build ever brings back the Windows 11 menu, the fix is HKCU `Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32` with an empty `(Default)` value, set post-install (it lives in `UsrClass.dat`).

Custom entries (machine-wide, so they can go in the offline SOFTWARE hive as `Classes\...`, or post-install under `HKLM:\SOFTWARE\Classes\...`):

| Where | Entry | Key | Command |
|---|---|---|---|
| Folder background (empty space) | Open in Terminal (Admin) | `Directory\Background\shell\WinDotsTerminalAdmin` (`MUIVerb`, `HasLUAShield` = ""), written by `Start-Phase1.ps1` | `"<ProgramData>\WinDots\Scripts\WinDotsLauncher.exe" /task "\WinDots\Terminal (Admin) Here" "%V\."` |
| `.ps1` files | Run as administrator | `SystemFileAssociations\.ps1\shell\runas` (`MUIVerb` = "Run as administrator") | `powershell.exe -NoProfile -NoExit -ExecutionPolicy Bypass -File "%1"` |
| `.ps1` files | Open in PowerShell ISE as administrator | `SystemFileAssociations\.ps1\shell\WinDotsIseAdmin` (`HasLUAShield` = "") | `powershell.exe -NoProfile -WindowStyle Hidden -Command "Start-Process -FilePath powershell_ise.exe -ArgumentList '\"%1\"' -Verb RunAs"` |
| Any file or folder | Copy as path (always, not only with Shift) | `AllFilesystemObjects\shell\windows.copyaspath` | built-in verb, see below |

- **Terminal (Admin):** no UAC prompt. `schtasks /run` can't pass a folder to a task, but the Task Scheduler COM API's `Run()` can, as the action's `$(Arg0)`: `WinDotsLauncher.exe /task` starts the *Terminal (Admin) Here* task (highest privileges; this user may run it) with the folder, and the task runs `WinDotsLauncher.exe /terminal` elevated, which starts `wt.exe -d .` with the folder as its working directory (on wt's command line, a `;` in a folder name would start a new command). Not in `WinDots.reg`: it needs the launcher and the task, both from Phase 1. `%V` is the folder; the trailing `\.` keeps drive roots like `C:\` from escaping the closing quote. Also add it under `Directory\shell` if you want it when right-clicking a folder itself.
- **Run as administrator (`.ps1`):** a verb key named `runas` is special: Explorer elevates it automatically and shows the shield, no wrapper needed. `SystemFileAssociations\.ps1` applies whatever app is the default for `.ps1`. `-NoExit` keeps the window open to read output/errors. Elevated scripts start in `System32`, so scripts must use `$PSScriptRoot` for relative paths. Swap `powershell.exe` for `pwsh.exe` if you want PowerShell 7.
- **ISE as administrator:** the preset now keeps the 64-bit ISE (`Microsoft.Windows.PowerShell.ISE` no longer disabled); only the 32-bit ISE (`powershellise32`) is removed. Re-import the preset before the next build. If a GUI-saved copy of the preset is used, check the ISE capability is still ticked on the Features page.
- **Copy as path:** Windows 11's own verb, normally Shift+right-click only (or Ctrl+Shift+C). Making it always visible: create `AllFilesystemObjects\shell\windows.copyaspath` with `CanonicalName` = `{707C7BC6-685A-4A4D-A275-3966A5A3EFAA}`, `CommandStateHandler` = `{3B1599F9-E00A-4BBF-AD3E-B3F99FA87779}`, `CommandStateSync` = "", `Description` = `@shell32.dll,-30406`, `Icon` = `imageres.dll,-5302`, `InvokeCommandOnSelection` = 1 (DWORD), `MUIVerb` = `@shell32.dll,-30329`, `VerbHandler` = `{f3d06e7c-1e45-4a26-847e-f9fcdee59be0}`, `VerbName` = `copyaspath`. Covers files and folders (including empty ones). For the folder *background* (copy the current folder's path) add a plain command verb under `Directory\Background\shell`: `powershell.exe -NoProfile -WindowStyle Hidden -Command "Set-Clipboard -Value '%V'"` (breaks on paths containing `'`; acceptable or handle with an env var).
- Verify each on the test VM with the classic menu on; `powershell.exe -WindowStyle Hidden` still flashes a window briefly, use `conhost.exe --headless powershell.exe ...` if that bothers you.

### NAS auto-mount (avoid Explorer hangs on an offline share)

Explorer freezes when a mapped drive's server is slow or down. Instead of a persistent mapping, a logon task owns the drive: every 30 s it checks whether the NAS answers on SMB (TCP 445, 1 s timeout); online and not mapped → map it; offline and mapped → remove it.

```powershell
param(
    [string]$Server = "tower.lan",
    [string]$RemotePath = "\\tower.lan\TaylorNAS",
    [string]$DriveLetter = "T:",
    [int]$IntervalSeconds = 30,
    [int]$TimeoutMs = 1000
)

function Test-SmbPort {
    param(
        [string]$ComputerName,
        [int]$TimeoutMs
    )

    $Client = New-Object System.Net.Sockets.TcpClient
    try {
        $Client.ConnectAsync($ComputerName, 445).Wait($TimeoutMs) -and $Client.Connected
    }
    catch {
        $false
    }
    finally {
        $Client.Dispose()
    }
}

while ($true) {
    $Online  = Test-SmbPort -ComputerName $Server -TimeoutMs $TimeoutMs
    $Mapping = Get-SmbMapping -LocalPath $DriveLetter -ErrorAction SilentlyContinue

    if ($Online -and $Mapping -and $Mapping.Status -ne "OK") {
        # Stale mapping left over from an outage: drop it so it's recreated cleanly
        Remove-SmbMapping -LocalPath $DriveLetter -Force -ErrorAction SilentlyContinue
        $Mapping = $null
    }

    if ($Online -and -not $Mapping) {
        New-SmbMapping -LocalPath $DriveLetter -RemotePath $RemotePath -Persistent $false -ErrorAction SilentlyContinue | Out-Null
    }
    elseif (-not $Online -and $Mapping) {
        Remove-SmbMapping -LocalPath $DriveLetter -Force -ErrorAction SilentlyContinue
    }

    Start-Sleep -Seconds $IntervalSeconds
}
```

- **Non-persistent mapping on purpose:** a persistent one makes Explorer try to reconnect it at logon and on every browse, which is exactly the hang. The script recreates it each logon instead.
- **Mapping API (done):** `Mount-NasDrive.ps1` maps with `net use`, not `New-SmbMapping`. A `New-SmbMapping` drive worked from PowerShell but never showed in Explorer, as Explorer isn't told about it.
- **Credentials:** none stored. The NAS account uses the same username and password as Windows, which Windows passes to the NAS by itself. If they ever differ: `cmdkey /add:tower.lan /user:<nas user> /pass` (prompts for the password); `New-SmbMapping` uses it automatically.
- **Task:** registered by post-install for the user, trigger *At log on*, principal = the user with `-LogonType Interactive -RunLevel Limited` (**not** elevated: mapped drives belong to the logon session, and a drive mapped from an elevated token doesn't show in Explorer). Settings: `-ExecutionTimeLimit (New-TimeSpan)` (no limit), `-MultipleInstances IgnoreNew`, `-RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)`, `-AllowStartIfOnBatteries -DontStopIfGoingOnBatteries`. Action: `WinDotsLauncher.exe /hidden powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\WinDots\Scripts\Mount-NasDrive.ps1"` (script fetched from the repo by post-install; `New-WinDotsHiddenTaskAction`). A loop rather than a repeating trigger because Task Scheduler's minimum repeat interval is 1 minute.
- **Admin windows seeing `T:`:** set HKLM `SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System` `EnableLinkedConnections` = 1 (offline). Without it, drives mapped in the normal session are invisible to elevated processes (and vice versa), which is the `T:` admin/non-admin mismatch you hit before.
- NAS folders pinned in Quick access on purpose (Dec 2026): Phase 2's `Add-QuickAccessPin` pins `T:\` and `T:\jellyfin`, as on the main PC (only when `T:` is mapped at that point). Explorer resolves pins on open and can stall for a moment while the NAS is down, until the next check removes the drive; accepted. That stall is also why this checks every 30 s rather than minutes.
- `Get-SmbMapping` / `New-SmbMapping` / `Remove-SmbMapping` are from the built-in `SmbShare` module. `.local` resolves via mDNS; if that's ever slow, use the NAS's DNS name from OPNsense or its IP.

### Taskbar pins

**Taskbar layout file (offline) covers everything**, including apps post-install installs later: tested, pins for apps that don't exist yet show up once the app is installed and the machine reboots. Write it to the Default profile:
`Users\Default\AppData\Local\Microsoft\Windows\Shell\LayoutModification.xml`

```xml
<?xml version="1.0" encoding="utf-8"?>
<LayoutModificationTemplate
    xmlns="http://schemas.microsoft.com/Start/2014/LayoutModification"
    xmlns:defaultlayout="http://schemas.microsoft.com/Start/2014/FullDefaultLayout"
    xmlns:start="http://schemas.microsoft.com/Start/2014/StartLayout"
    xmlns:taskbar="http://schemas.microsoft.com/Start/2014/TaskbarLayout"
    Version="1">
  <CustomTaskbarLayoutCollection PinListPlacement="Replace">
    <defaultlayout:TaskbarLayout>
      <taskbar:TaskbarPinList>
        <taskbar:DesktopApp DesktopApplicationID="Microsoft.Windows.Explorer" />
        <taskbar:UWA AppUserModelID="Microsoft.WindowsTerminal_8wekyb3d8bbwe!App" />
        <taskbar:DesktopApp DesktopApplicationLinkPath="%ALLUSERSPROFILE%\Microsoft\Windows\Start Menu\Programs\Terminal (Admin).lnk" />
      </taskbar:TaskbarPinList>
    </defaultlayout:TaskbarLayout>
  </CustomTaskbarLayoutCollection>
</LayoutModificationTemplate>
```

- `PinListPlacement="Replace"` drops Microsoft's default pins (Edge and Store pins would otherwise be broken or unwanted). Order in the XML = order on the taskbar.
- Store/inbox apps use `taskbar:UWA` with the AUMID (get them with `Get-StartApps`); desktop apps use `DesktopApplicationLinkPath` to a `.lnk` (environment variables allowed) or `DesktopApplicationID`.
- Pins for apps installed by post-install appear after the next reboot, so make sure post-install ends with one (or put those installs before an existing reboot).
- Keep the file in the repo (e.g. `iso/TaskbarLayout.xml`) and copy it in, rather than building it in the script.
- **Pin list:** done in `iso/TaskbarLayout.xml`. The VSCodium and Obsidian shortcut paths are what their machine-wide installers normally create; check them on the first install.

**pttb.exe: not needed.** Only fall back to it if a specific app refuses to pin from the layout file. If so: download from GitHub releases, run as the signed-in user, delete; run it last, since an Explorer restart wipes its pins.

### Software installs (post-install, winget)

**Claude tray icon off (Dec 2026):** Phase 2's `Disable-ClaudeTrayIcon` sets `"preferences": {"menuBarEnabled": false}` in `%APPDATA%\Claude\claude_desktop_config.json` (merged into an existing file), after closing a Claude its installer started from `%LOCALAPPDATA%\AnthropicClaude`. Read from the app's code (19.x, the packaged build on the Claude VM), not documented: with it off there is no tray icon and closing the main window quits the app ("Quitting app on main window close since tray is disabled"); it is the app's Settings toggle, and it is in the list of preferences the app carries over when it moves its data to a newer (MSIX) install. To test on the next install: no tray icon, and closing the window leaves no `claude` process. Checked on the Claude VM (winget reinstall, 2026-12-11): winget installs the per-user build in `%LOCALAPPDATA%\AnthropicClaude` (18.57950.2, which updates itself in place to 19.9903.1), settings in `%APPDATA%\Claude`; it writes no `claude_desktop_config.json` in its first 45 s, so Phase 2 usually creates the file; 18.x has the same `menuBarEnabled` default (on) and close behaviour.

Rule: **winget, machine-wide MSI first; else a machine-wide installer of any type; per-user (`%LOCALAPPDATA%`) installers only as a last resort.** winget defaults to *user* scope when a package offers both, so always pass `--scope machine`, and pass `--installer-type wix` where a package offers an MSI alongside an EXE.

What each package offers (checked against the winget-pkgs manifests, Dec 2026):

| App | winget ID | Installer used | Extra args |
|---|---|---|---|
| Bitwarden | `Bitwarden.Bitwarden` | NSIS, machine (`/allusers`) | `--scope machine` (it also has a per-user scope, which winget would pick by default) |
| Google Chrome | `Google.Chrome` | MSI (Enterprise standalone), machine | `--scope machine` |
| Mozilla Firefox | `Mozilla.Firefox` | NSIS, machine (no MSI in winget) | `--scope machine` |
| 7-Zip | `7zip.7zip` | MSI, machine | `--scope machine --installer-type wix` |
| VLC | `VideoLAN.VLC` | MSI, machine | `--scope machine --installer-type wix` |
| Audacity | `Audacity.Audacity` | MSI only (scope not declared; installs to `%ProgramFiles%\Audacity 4`) | none; check it lands in Program Files |
| qBittorrent | `qBittorrent.qBittorrent` | NSIS, machine | `--scope machine` |
| AutoHotkey v2 | `AutoHotkey.AutoHotkey` | EXE, machine (`/elevate`) | `--scope machine` (also has per-user) |
| OBS Studio | `OBSProject.OBSStudio` | NSIS, machine | `--scope machine` |
| topgrade | `topgrade-rs.topgrade` | portable zip | `--scope machine` (see topgrade section) |

```powershell
$Apps = @(
    [pscustomobject]@{ Id = "Bitwarden.Bitwarden";     ExtraArgs = @("--scope", "machine") }
    [pscustomobject]@{ Id = "Google.Chrome";           ExtraArgs = @("--scope", "machine") }
    [pscustomobject]@{ Id = "Mozilla.Firefox";         ExtraArgs = @("--scope", "machine") }
    [pscustomobject]@{ Id = "7zip.7zip";               ExtraArgs = @("--scope", "machine", "--installer-type", "wix") }
    [pscustomobject]@{ Id = "VideoLAN.VLC";            ExtraArgs = @("--scope", "machine", "--installer-type", "wix") }
    [pscustomobject]@{ Id = "Audacity.Audacity";       ExtraArgs = @() }
    [pscustomobject]@{ Id = "qBittorrent.qBittorrent"; ExtraArgs = @("--scope", "machine") }
    [pscustomobject]@{ Id = "AutoHotkey.AutoHotkey";   ExtraArgs = @("--scope", "machine") }
    [pscustomobject]@{ Id = "OBSProject.OBSStudio";    ExtraArgs = @("--scope", "machine") }
    [pscustomobject]@{ Id = "topgrade-rs.topgrade";    ExtraArgs = @("--scope", "machine") }
)

$Results = $Apps | ForEach-Object {
    Write-Host "Installing $($_.Id)"
    & winget install --id $_.Id --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity @($_.ExtraArgs)
    [pscustomobject]@{ Id = $_.Id; ExitCode = $LASTEXITCODE }
}

$Results | Where-Object ExitCode -ne 0 | ForEach-Object { Write-Host "  $($_.Id) failed (exit $($_.ExitCode))" -ForegroundColor Yellow }
```

- Run it as the signed-in admin user, elevated (post-install already is), **not as SYSTEM**: winget is per-user and unreliable under SYSTEM.
- winget may not be registered yet at the very first logon (App Installer finishes provisioning in the background). Wait until `Get-Command winget` succeeds and `winget source update` works before starting.
- `--installer-type` needs a reasonably current winget (Phase 2's `Update-Winget` installs the newest stable release first; the image's is as old as the ISO). On a re-run, "already installed" also comes back as a non-zero code, so check which code it is before treating it as a failure.
- Updates: `Invoke-Topgrade.ps1` runs `winget upgrade --all` (with the agreements accepted and interactivity off; topgrade's own winget step is disabled because it passes neither and stalls at an agreement prompt), which keeps each app's installed scope/type. Chrome (Google Updater service) and Firefox (Mozilla Maintenance Service) also update themselves.
- Bitwarden's machine-wide install will likely prompt for UAC when it updates itself; topgrade's elevated run covers it, so its own update prompts can be ignored.
- Pins for any of these go in the taskbar layout file; they appear after the post-install reboot.

### AutoHotkey + startup script (post-install)

- Installed by the *Software installs* step below (`AutoHotkey.AutoHotkey`, v2, `--scope machine`).
- Keep the `.ahk` in the repo (e.g. `postinstall/WinDots.ahk`), download it with `Save-GitHubFile` to a per-user folder (e.g. `$env:LOCALAPPDATA\WinDots\`).
- Starting it at logon, two options:
  - **Startup-folder shortcut to `AutoHotkey64_UIA.exe`** (recommended): UI Access lets hotkeys work in elevated windows without running the script as admin. Needs AHK installed in Program Files (winget's default); check the UIA exe exists after a silent install.
  - **Scheduled task at logon with "Run with highest privileges"**: also works in elevated windows, but anything the script launches runs elevated too.
- A plain Startup shortcut to `AutoHotkey64.exe` is fine if no hotkeys need to work in admin windows.

### Automatic app updates with topgrade

- `winget install --id topgrade-rs.topgrade --exact --scope machine`. It's a portable zip package: without `--scope machine` it lands in `%LOCALAPPDATA%\Microsoft\WinGet\Packages`; with it, `%ProgramFiles%\WinGet\Packages` with the command link in `%ProgramFiles%\WinGet\Links` (on the machine PATH). Add it to the *Software installs* list.
- Config: run `topgrade --edit-config` once to create it, then ship the repo's copy to that path. Disable steps that don't apply:
  ```toml
  [misc]
  disable = ["system", "winget"]   # Windows Update: removed. winget: the task script runs it itself
  assume_yes = true
  ask_retry = false   # was no_retry before topgrade 18; an unknown key makes topgrade ignore the whole file
  ```
  Check what other steps it detects on the first manual run (Microsoft Store, PowerShell modules, Scoop/WSL if present) and disable any you don't want.
- Schedule: a task at logon plus daily, as the signed-in user with "Run with highest privileges" (winget machine-scope installers need elevation; user-scope ones need the user's context, so not SYSTEM). It runs with no window (`WinDotsLauncher.exe /hidden`) and logs to `ProgramData\WinDots\Logs\Topgrade`, so nothing in it may prompt.
- WebView2 gets updated through the winget step, which covers the "Edge Update is removed" gap noted above.

### Drivers (no Windows Update, no OEM tools)

Windows Update is removed, so nothing fetches drivers automatically. The goal is INF-only drivers (no DCU/HPIA/Armoury Crate/Intel DSA services or apps), present at first boot so Wi-Fi works during post-install.

**Source the drivers per model (build machine, occasionally):**
- **Keep doing the "harvest" approach** (it's the cleanest): on a machine that has every driver installed (via HPIA, a normal Windows install with WU, or the OEM's support page), export the third-party drivers and store them on the NAS as `Drivers\<Model>\`. Refresh it when you want newer drivers, not every build.
  ```powershell
  param(
      [Parameter(Mandatory)]
      [string]$DriverRoot
  )

  $Model = (Get-CimInstance -ClassName Win32_ComputerSystem).Model
  $Destination = Join-Path -Path $DriverRoot -ChildPath $Model

  Get-WindowsDriver -Online |
      Where-Object { $_.ProviderName -notmatch "NVIDIA" } |
      ForEach-Object {
          $Target = Join-Path -Path $Destination -ChildPath "$($_.ClassName)\$(Split-Path -Path $_.OriginalFileName -Leaf)"
          & pnputil.exe /export-driver $_.Driver $Target | Out-Null
          [pscustomobject]@{ Driver = $_.Driver; Class = $_.ClassName; Provider = $_.ProviderName; Version = $_.Version; ExitCode = $LASTEXITCODE }
      }
  ```
  - Skips NVIDIA (Phase 2 installs that driver).
  - **Review the `SoftwareComponent` class folder before keeping it.** Those INFs are what install OEM services and pull companion apps (Realtek/Dolby/Waves audio services, Asus/HP system services, etc.). Keep only what a device actually needs to function (some audio DSP and hotkey components do); delete the rest. Everything else (Net, Bluetooth, Display, System, HIDClass, Extension...) is plain drivers.
- **Faster starting points than a full harvest install, for OEMs that offer them** (all INF-only, made for SCCM/MDT, no apps):
  - Dell: *Dell Command | Deploy* driver packs (one CAB per model).
  - HP: HP driver packs; or `New-HPDriverPack` from the HP Client Management Script Library (PowerShell module, run on the build machine only, never installed on the target) to build an INF-only pack for a platform.
  - Lenovo: SCCM driver packs.
  - Asus: none, so harvest (as now) is the way.
  - Intel publishes "for IT admins" driver-only ZIPs for Wi-Fi, Bluetooth and graphics; good for refreshing those three without Intel's apps.
- Avoid SDIO/Snappy-style driver packs: generic or mismatched drivers, BSOD risk (already seen).

**Install them at first logon with a folder picker (before anything needs the network):**

Flow: Windows installs as usual; at first logon, before the internet check, a prompt asks whether to install drivers. Yes opens a folder picker; point it at the model's driver folder (copied over from a USB stick, or on the NAS if Ethernet already works), and `pnputil` installs everything in it. Then the Internet check (Ethernet, or Wi-Fi picked from the taskbar) and the rest of post-install.

```powershell
Add-Type -AssemblyName System.Windows.Forms

$Answer = Read-Host -Prompt "Install drivers from a folder? (Y/N)"

if ($Answer -eq "Y") {
    # Owner window kept on top so the dialog doesn't open behind the console
    $Owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true }
    $Dialog = New-Object System.Windows.Forms.FolderBrowserDialog -Property @{
        Description         = "Select the folder containing this PC's drivers"
        ShowNewFolderButton = $false
    }

    if ($Dialog.ShowDialog($Owner) -eq [System.Windows.Forms.DialogResult]::OK) {
        Write-Host "Installing drivers from $($Dialog.SelectedPath)..."
        & pnputil.exe /add-driver (Join-Path -Path $Dialog.SelectedPath -ChildPath "*.inf") /subdirs /install

        if ($LASTEXITCODE -eq 3010) { Write-Host "Some drivers need a reboot to finish installing." }
        elseif ($LASTEXITCODE -ne 0) { Write-Host "pnputil exited with $LASTEXITCODE; check the output above." -ForegroundColor Yellow }
    }

    $Owner.Dispose()
}
```
- **Found by itself (Dec 2026, needs an ISO rebuild and a test):** `Invoke-Bootstrap.ps1`'s `Find-DriverFolder` looks on every drive but the system drive, up to three folders deep, for a folder named after this PC's model (Win32_ComputerSystem.Model, made safe the same way as `Export-Drivers.ps1`) with a `Drivers.csv` in it; the newest export wins. Found: it installs without asking. Not found (or an export from before Drivers.csv): the Y/N prompt and folder picker as before. `-DriverRoot` stays required; export to the Ventoy USB (e.g. `V:\Drivers`), whose data partition gets a drive letter at first logon.
- Asks once. `/subdirs` picks up every INF under the chosen folder, so put everything for the machine (harvested drivers, an Intel Wi-Fi ZIP, etc.) under one parent folder.
- `pnputil` exit codes: 0 = installed, 3010 = installed, reboot needed, 259 = no matching device or a newer driver already in use. On a whole folder (`/subdirs`) it returns one code for everything, and can return 259 even when packages installed (seen on a real install, Dec 2026). So `Invoke-Bootstrap.ps1` now adds one INF at a time (Microsoft's advice for usable exit codes), counts installed / not needed / failed, and lists the devices still without a driver (`Win32_PnPEntity` `ConfigManagerErrorCode` 28).
- `/add-driver` also stages INFs that don't match any device into the driver store, so point it at a per-model folder, not a folder of every model's drivers.
- **Software components (Dec 2026, done, needs an ISO rebuild and a test on the HP and ASUS laptops).** Driver packages come as a driver, an Extension (model settings) and SoftwareComponents (vendor services and apps). Harvesting everything brought ~40 extra processes on an HP (Intel Graphics Command Center and Control Panel, HP audio analytics...). Now `Export-Drivers.ps1` exports everything (NVIDIA too) plus `Drivers.csv`; the bootstrap installs drivers and extensions only (`Get-InfClass`; `hpcustomcapext.inf` skipped too) and saves the folder to `DriverFolder.txt`; `Start-Phase1.ps1` installs the allowlisted components (`hpqkbsoftwarecompnent.inf`: HP Fn keys; `amdocl*.inf`, `amdwin*.inf`: AMD OpenCL and support; `ipfppm_sw.inf`: Intel's PPM Provisioning Package, added Dec 2026 after the ZBook 8 G1i showed it as a code 28 device, a `.ppkg` with Intel's processor power-management and scheduling tuning per CPU family and no service) and disables driver services nothing needs. ASUS's Fn keys and keyboard backlight run through `ASUSOptimization`, which comes with the System-class `asussci2.inf` (not a software component) and stays on; its other services (App Service, Software Manager, Switch, System Analysis, System Diagnosis) are turned off, matching a working ASUS where only `ASUSOptimization` runs. `tools/Install-DriverSoftware.ps1` installs anything else from the folder by hand. Check after the next installs: Fn keys, keyboard backlight, sound, and that the AMD and Dolby services being off costs nothing.
  - First HP ZBook install with it (Dec 2026): the 8 components were skipped, only the HP hotkey one installed, ~81 running services. But `HPAudioAnalytics` was running: it wasn't there yet when Phase 1 turned services off. The turn-off is now `Disable-WinDotsDriverService` in the module, run in Phase 1 and again in Phase 2 (after the reboot and the NVIDIA driver), with `NVWMI` added. Still there by design: Intel HDCP/HECI (`cplspcon`, `cphs`, from the graphics driver; protected video), Intel Dynamic Tuning (`esifsvc`; thermals), Intel Bluetooth (`ibtsiva`), NVIDIA Display Container (Control Panel). Left alone: Conexant/Synaptics audio (`CxAudioSvc`, `CxUtilSvc`, `MicTray64`, `Flow`, `FlowTray`), installed by the audio driver itself; only this test laptop has it. The process count is mostly svchost: with plenty of RAM each service gets its own.
  - HP System Information (`AD2F1837.HPSystemInformation`, the Store app behind Fn+Esc) was installed too, even with `PreventDeviceMetadataFromNetwork`. It comes from `hpqkbsoftwarecompnent.inf`'s AddSoftware (SoftwareType 2, a Store app), which the policy doesn't cover. Phase 2 removes it for all users and marks it Deprovisioned (`Remove-UnwantedStoreApp`), with Synaptics' HP touchpad app (`SynapticsIncorporated.SynHPCommercialDApp`, from `synpd.inf` the same way). NVIDIA Control Panel (from `nvbli.inf`) stays. Check after the next HP install that it doesn't come back after a reboot; HP's forums say the Hotkey UWP service reinstalls it.
  - First ASUS ProArt PX13 install (Dec 2026): no problem devices, `ASUSOptimization` the only ASUS service running. Three gaps, now handled: AMD's graphics driver (`u0206168.inf`) installed AMD Install Manager by itself, with a daily update task (an MSI from the driver's own folder, not a software component; Phase 2 uninstalls it, `Remove-UnwantedVendorApp`); the `\ASUS Update Checker 2.0` logon task failed with 1722 because ASUS Software Manager is off (Phase 1 disables it); and the NVIDIA Control Panel never came, because device setup never ran the driver's AddSoftware request for it (its log was empty; Phase 2 now installs it from the Store, `Install-NvidiaControlPanel`). `amdwin*.inf` turned out to be only RapidFire and AMD's tray icon.
- **winget hash mismatches (Dec 2026):** Chrome's manifest points at Google's "latest" MSI, so between a Chrome release and the manifest update winget refuses the download, and `--ignore-security-hash` is refused when elevated. Phase 2 now installs such a package from its winget-pkgs manifest with the downloaded file's hash (`Install-WingetAppIgnoringHash`; `LocalManifestFiles` on only meanwhile). Needs winget 1.29+: older ones quit with 0x8A150001 on any `--manifest` install (removing the Internet mark fails, winget-cli PR 6127), hence `Update-Winget`. Tested elevated on the Claude VM with PuTTY's MSI (machine scope): installs. A portable package (jq) fails from a local manifest when elevated (0x8A15007D, PortableFlow), so this doesn't help portable/zip packages (topgrade, MinGit), whose links are versioned anyway.
  - Delivery Optimization (HP install, Dec 2026): it downloaded 14 of 17 packages fine; 3 fell back to WinINet, 67 s lost in total, 60 of them on Chrome. Left as it is.
- **Store app updates (Dec 2026):** Phase 2's `Start-StoreAppUpdate` has the Store look for updates and start them (`AppInstallManager.SearchForAllUpdatesAsync`, run as the signed-in user), after the NVIDIA step so winget is done before App Installer updates; they finish in the background. Tested on the image: 18 updates found and started, Windows Terminal's included, and the Terminal window it ran in stayed open. VRRM Imaging's way (the MDM bridge's `UpdateScanMethod`) is still there even with the MDM component removed, but only SYSTEM may call it, so it would need a one-time SYSTEM task.
- `powershell.exe` 5.1 runs STA by default, which `FolderBrowserDialog` needs. Worth adding as `Get-FolderPicker` in `WinDots.psm1` next to `Get-FilePicker`.
- **Why first logon and not WinPE:** Setup's WinPE has no PowerShell/.NET (so no folder picker without adding ADK optional components to `boot.wim`), and in full Windows `pnputil /install` installs drivers immediately, so Wi-Fi works right after.
- **Has to run locally, before the network is needed:** this is the one script baked into the image instead of fetched at runtime. See *Design rule: fetch from GitHub at runtime* near the top.
- **Nothing launches `Download-PostInstallScript.bat` yet.** It isn't referenced by `autounattend.xml` (FirstLogonCommands only sets password-never-expires and deletes the unattend files), the ISO script or the preset. The local first-logon script replaces it; see the design rule section.
- Boot-critical storage drivers (Intel VMD/RST) are the one exception: if Setup can't see the disk, that driver has to be loaded in WinPE (`drvload <inf>` in startnet.cmd before Setup, or added to `boot.wim`). Only matters on machines with VMD/RAID enabled.
- **Maintenance:** the *remove superseded drivers* script below cleans up after later driver updates.

### Remove WinRE and the Recovery partition (post-install)

Done in `Start-Phase1.ps1` (*Storage and power*), before Phase 2 turns on BitLocker. Setup on 24H2 and later adds a Recovery partition (~1 GB) after C:\ by itself, even with WinRE (`winre`) and Reset this PC (`systemreset`) removed by the preset and no partition asked for. Phase 1:

1. `reagentc /disable` when `ReAgentc.exe` exists (errors ignored: WinRE is normally already gone).
2. Takes over and deletes `C:\Recovery` (`takeown` + `icacls`), and deletes `System32\Recovery\Winre.wim` if there is one.
3. Removes every Recovery partition on Windows' own disk (GPT type `{de94bba4-06d1-4d40-a16a-bfd50179d6ac}`, or MBR type `0x27`) and grows C:\ into the space with `Resize-Partition` to `Get-PartitionSupportedSize`'s `SizeMax`.
   - Only reclaims the space if the Recovery partition sat right after C:\ (Setup's layout). If it was before C:\, it's still removed and the space stays unallocated (a yellow line says so).
   - Other disks, and a NixOS install, are left alone. On a dual-boot disk shared with another Windows, that Windows loses its Recovery partition too.
   - Any failure is a yellow line, not a failed phase.
- Verify on the VM: `Get-Partition` shows no Recovery partition and C:\ ends at the end of the disk; `reagentc /info` says Disabled.
- Nothing else depends on it here: BitLocker's recovery key screen comes from the boot manager, not WinRE, and Reset this PC / Startup Repair are already gone. Keep a WinDots USB around as the recovery path instead.
- Alternative that avoids the partition entirely: a `DiskConfiguration` block in `autounattend.xml` with just EFI, MSR and Windows partitions. Not used, because Setup is left to prompt for the install partition (dual boot).

### NVIDIA driver (post-install)

**Unattended with TinyNvidiaUpdateChecker (Dec 2026; replaces NVCleanstall, to test on an NVIDIA laptop):** Phase 2's `Install-NvidiaDriver` runs TinyNvidiaUpdateChecker (GPL-3.0, winget `Hawaii_Beach.TinyNvidiaUpdateChecker`, portable; needs 7-Zip and the .NET Desktop Runtime its manifest names, 8 for v1.29.0 although its source has moved to 10) with `--quiet --confirm-dl --noprompt` and a written config: minimal install with `Display.Driver, NvCpl, HDAudio, PhysX` (the NVCleanstall choices: driver, Legacy Control Panel, HD Audio, PhysX), Game Ready, and the GPU's PCI device ID. On notebooks it adds `NVPCF` (NV Platform Controllers, the last NVCleanstall choice) and `PPC` (USB-C driver; not chosen in NVCleanstall, but it can't be turned off there). It strips the EULA, telemetry and ad URLs from NVIDIA's setup files and runs `setup.exe /s /noreboot` (no `-clean`; irrelevant on a fresh install). Read from its source (v1.29.0):
- With `--confirm-dl` a failed extraction exits instead of falling back to the full installer, but with no 7-Zip found it turns minimal install off and runs the full one, so Phase 2 checks for 7-Zip first.
- A missing config key opens a dialog even with `--quiet`, so every key is written; a missing .NET runtime opens one that never closes, so the runtime is checked first.
- v1.29.0 shows its GPU picker unattended when there are two NVIDIA GPUs (fixed after the release); the `GPU ID` key answers it.
- The .NET runtime is installed only when missing, and uninstalled with winget afterwards when Phase 2 installed it.
- Tested on the Claude VM (no NVIDIA GPU): exits 1 in ~17 s, "No NVIDIA GPU was detected".
- HP ZBook (Quadro P2000, Dec 2026): the driver installed (32.0.15.8180), but v1.29.0 stayed running for 20+ minutes with no child process and no window, after NVIDIA's `setup.exe` had exited (its source waits on that process, then exits; the line it hangs on wasn't found). Phase 2 now stops it once the driver is on the GPU and it has had no child process for 60 s, when the GPU had no NVIDIA driver before it started (an update download to an installed driver looks the same). Check on the next ZBook install.
- HP ZBook 8 G1i (`PCI\VEN_10DE&DEV_28BA`, Dec 2026): exit 1, no driver. The GPU is a 3D controller (hybrid graphics) that no driver matched, not even Microsoft Basic Display Adapter (problem 28), so it isn't in `Win32_VideoController`, the only place TinyNvidiaUpdateChecker looks ("Unable to retrieve an NVIDIA GPU for driver lookup"). With `--quiet` it prints nothing at all (`ConsoleHelper` returns early), so redirecting its output doesn't help. Fix: Phase 1 installs the driver folder's NVIDIA drivers (the bootstrap skips them) when the GPU isn't a display adapter, and TinyNvidiaUpdateChecker then updates them in Phase 2. Its hang guard now waits for a new driver version instead of any driver. Phase 2 checks the GPU and the battery first (on battery it won't install at 15% or less) and says which one failed. To test on the ZBook 8 G1i.

Success = an NVIDIA-named video controller afterwards. Otherwise there is no fallback (decided: no NVCleanstall backup): the reason is shown in red at the step and again at the end of Phase 2, and the driver is installed by hand. Its GPU lookup officially targets GeForce (Quadro/RTX workstation detection since v1.28): check the ZBook's workstation GPU. `Invoke-Bootstrap.ps1` (baked in) and `tools/Export-Drivers.ps1` still say "NVCleanstall" in a message and a comment; fix at the next ISO rebuild.

The earlier NVCleanstall plan, kept for reference (no longer used): if an NVIDIA GPU is present, download NVCleanstall and **run it without installing it** to install the driver. Options chosen there (Dec 2026): tweaks Disable Installer Telemetry & Advertising, Unattended Express Installation (no automatic reboot), Perform a Clean Installation; components Display Driver, Legacy Control Panel, HD Audio via HDMI, PhysX, NV Platform Controllers.

1. **Detect the GPU before any driver is installed.** Without a driver it shows up as "Microsoft Basic Display Adapter" or "3D Video Controller", so match on the PCI vendor ID (`VEN_10DE` = NVIDIA) and the display-class code (`CC_03xx`), not on the device name. The class-code check skips NVIDIA HDMI audio functions, which share the same vendor ID:
   ```powershell
   $NvidiaGpu = Get-CimInstance -ClassName Win32_PnPEntity |
       Where-Object {
           $_.PNPDeviceID -like "PCI\VEN_10DE*" -and
           (@($_.HardwareID) + @($_.CompatibleID)) -match '^PCI\\VEN_10DE&CC_03'
       }

   if ($NvidiaGpu) { Write-Host "NVIDIA GPU found: $($NvidiaGpu[0].Name)" }
   ```
   Verify the pattern against the laptop's real hardware IDs (Device Manager > Details > Hardware Ids / Compatible Ids).
2. **Get NVCleanstall without installing it.** The `.exe` runs the app directly; `/install` is what triggers its own installer, so just don't pass it. TechPowerUp's download page goes through a mirror form, so there's no stable direct URL. Options:
   - `winget download --id TechPowerUp.NVCleanstall --download-directory <dir>` (downloads the installer without installing; confirm the package ID with `winget search NVCleanstall`), or
   - host the `.exe` yourself and fetch it with the existing `Save-GitHubFile` / `Save-AzureFile` helpers (pinned version, no third-party dependency).
3. **Run it and wait.** `Start-Process -FilePath $NvCleanstallExe -Wait`, then carry on. NVCleanstall downloads the driver itself, so this needs the network (the post-install launcher already waits for connectivity).
4. **It won't be fully unattended.** NVCleanstall has no documented command-line options for picking components or tweaks, so this step is interactive: the script opens it and you click through your chosen options. Even its "Unattended express installation" mode has been reported to still prompt for confirmation when used from a built package.
5. **Fully unattended fallback, if that matters later:** download the driver from NVIDIA and run `setup.exe -s -n Display.Driver` (NVIDIA's documented silent, display-driver-only install; exit code 0 = success, 1 = success with reboot required). This gives a clean driver install but without NVCleanstall's extra tweaks (MSI mode, telemetry removal, etc.).

### Maintenance script: remove superseded drivers (not post-install)

Safer replacement for the old `Cleanup_DriverStore_Folder.bat` (which ran `pnputil /d` on `oem1`..`oem600` and so deleted *every* unused third-party driver, including ones for unplugged devices; risky with no Windows Update to re-fetch them). A fresh install has nothing to clean, so make this an on-demand maintenance script (e.g. after GPU driver updates; old NVIDIA packages are ~1 GB each).

Logic: group third-party driver packages by original INF name + provider, keep the newest version in each group, and delete only the older ones. No `/force`, so anything still in use is skipped.

```powershell
$OldDrivers = Get-WindowsDriver -Online |
    Group-Object -Property { Split-Path -Path $_.OriginalFileName -Leaf }, ProviderName |
    Where-Object { $_.Count -gt 1 } |
    ForEach-Object {
        $_.Group |
            Sort-Object -Property { [version]$_.Version } -Descending |
            Select-Object -Skip 1
    }

foreach ($Driver in $OldDrivers) {
    Write-Host "Removing $($Driver.Driver) ($($Driver.ProviderName) $($Driver.Version))"
    & pnputil.exe /delete-driver $Driver.Driver

    if ($LASTEXITCODE -ne 0) {
        Write-Host "  Skipped: in use or removal failed (exit $LASTEXITCODE)" -ForegroundColor Yellow
    }
}
```

- `Get-WindowsDriver -Online` (no `-All`) returns only third-party (`oem*.inf`) packages, never inbox drivers.
- `OriginalFileName` is the full DriverStore path (it differs per version folder), so the grouping uses just its file name, e.g. `nv_dispi.inf`.
- Add a `-WhatIf`-style dry run that just lists `$OldDrivers` before deleting.

### Optional QoL (HKCU; Default User hive offline or post-install)

- **Clipboard history on by default (wanted):** HKCU `Software\Microsoft\Clipboard` `EnableClipboardHistory` = 1, in the offline Default User hive from `New-WinDotsISO.ps1` so Win+V works without the "Turn on" prompt. The preset already allows it (NTLite tweak `System\AllowClipboardHistory` = 1) and keeps the Clipboard User Service. Cross-device clipboard sync won't work (`EnableCdp` = 0, Shared Experiences removed), which is fine.

- **End task on taskbar right-click (wanted):** HKCU `...\Explorer\Advanced\TaskbarDeveloperSettings` `TaskbarEndTask` = 1, in the offline Default User hive.
- Full path in Explorer title: `...\Explorer\CabinetState` `FullPath` = 1
- Detailed copy dialog: `...\Explorer\OperationStatusManager` `EnthusiastMode` = 1
- No " - Shortcut" suffix: `...\Explorer\NamingTemplates` `ShortcutNameTemplate` (REG_SZ) = `"%s.lnk"`
- Full-quality wallpaper: `Control Panel\Desktop` `JPEGImportQuality` = 100
- No low-disk-space nags: `...\Policies\Explorer` `NoLowDiskSpaceChecks` = 1
- AutoPlay off: `...\Explorer\AutoplayHandlers` `DisableAutoplay` = 1
- Preview pane on: `...\Explorer\Modules\GlobalSettings\DetailsContainer` `DetailsContainer` = hex `02,00,00,00,01,00,00,00` (`01,00,00,00,02,...` is the Details pane; checked on the Claude VM 2026-12-11, new windows pick it up), plus the TXT previewer on text/code extensions in HKLM `SOFTWARE\Classes\.ext\shellex\{8895b1c6-...}`. No PDF preview (Edge's previewer is gone), no Office preview without Office.
- Sudo: HKLM `SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo` `Enabled` = **1** (force new window, Microsoft's recommended mode). 3 = inline, which lets an unelevated process in the same console feed input to the elevated one; only use it if you accept that risk. With the Terminal (Admin) shortcut, new-window mode costs little.
- Background apps, second half of the toggle: HKCU `SOFTWARE\Microsoft\Windows\CurrentVersion\Search` `BackgroundAppGlobalToggle` = 0. Settings writes this alongside `BackgroundAccessApplications\GlobalUserDisabled` = 1, which the preset already sets as an NTLite tweak. Set both so they match. (Taylor's old setup script)

### From Chris Titus winutil

Most winutil tweaks are already covered by the preset or the items above (activity history, consumer features, telemetry, Wi-Fi Sense, Game DVR, Copilot, Edge, OneDrive, Home/Gallery, Bing search, background apps, classic context menu (already default on the VM), dark theme, file extensions, hidden files, Task View, Widgets, End task, hibernation, visual effects). Worth adding:

Offline (`New-WinDotsISO.ps1`):
- **Detailed BSoD:** SYSTEM `ControlSet001\Control\CrashControl` `DisplayParameters` = 1 (and `DisableEmoticon` = 1). Shows the stop code parameters and the faulting driver on the blue screen. Especially useful because the pagefile is off, so there are no crash dumps.
- **PowerShell 7 telemetry off:** SYSTEM `ControlSet001\Control\Session Manager\Environment` `POWERSHELL_TELEMETRY_OPTOUT` (REG_SZ) = `1` (machine-wide environment variable; harmless if PS7 is never installed).
- **Sticky Keys shortcut off (pressing Shift 5x in games):** Default User `Control Panel\Accessibility\StickyKeys` `Flags` (REG_SZ) = `506`.
- **Verbose logon/shutdown status messages:** SOFTWARE `Microsoft\Windows\CurrentVersion\Policies\System` `VerboseStatus` = 1. Shows what Windows is waiting on during boot/shutdown; handy for diagnosing a hang on a heavily stripped build.
- **Teredo off:** SOFTWARE `Policies\Microsoft\Windows\TCPIP\v6Transition` `Teredo_State` (REG_SZ) = `Disabled`. IPv6-over-IPv4 tunnelling; only Xbox Live party/P2P used it and Xbox is removed.
- **Hardware clock as UTC (for dual-booting with Linux/NixOS):** SYSTEM `ControlSet001\Control\TimeZoneInformation` `RealTimeIsUniversal` (REG_QWORD) = 1, so Windows reads the hardware clock as UTC like Linux and the clock doesn't jump between OSes.

Post-install:
- If PowerShell 7 is installed via winget, set it as the Windows Terminal default profile.

Skipped from winutil: Prefer IPv4 / Disable IPv6 (Microsoft advises against; breaks things), Disable Fullscreen Optimizations (per-game, debated), Disable Notification Tray/Calendar (want the stock taskbar), Set Hibernation as default (hibernation is being disabled), Create Restore Point (System Restore is removed), Storage Sense / Disk Cleanup / Delete Temp Files (nothing to clean on a fresh install), Intel vPro LMS, Adobe, DNS, O&O ShutUp10, Center Taskbar, Snap tweaks, NumLock, Mouse Acceleration (left at Windows default) (preferences or not applicable).

Location tracking: **off**, handled in the preset (`location` and `mobilepc_location` components removed, `lfsvc` Geolocation service disabled, plus the existing `System\AllowLocation` = 0 tweak). Night Light still works with a manual schedule; only "Sunset to sunrise" and automatic time zone need location. The time zone comes from `autounattend.xml` (`US Mountain Standard Time`) and has to be changed by hand when travelling.

### From Win11Debloat / Sophia Script / 2026 tweak round-ups (Dec 2026)

Most of what these do is already covered (preset, settings above, Atlas/Revi/winutil items). New and worth adding:

**Offline (`New-WinDotsISO.ps1`; HKCU = Default User hive):**
- **No startup delay for startup apps:** HKCU `Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize` `StartupDelayInMSec` = 0 (and `WaitForIdleState` = 0). Windows otherwise holds Startup-folder/Run apps back for several seconds after sign-in; noticeable with AutoHotkey and Bitwarden at logon. (Win11Debloat)
- **Block OEM companion apps / device metadata downloads:** HKLM `SOFTWARE\Policies\Microsoft\Windows\Device Metadata` `PreventDeviceMetadataFromNetwork` = 1. Stops Windows pulling device metadata/branding and the OEM "companion app" offers that come with it (Armoury Crate-style prompts) when new hardware is detected. Fits the INF-only driver approach. Verify on the Asus that no companion-app prompt/auto-install still happens via the Store. (Win11Debloat: "stop automatic installation of device companion apps")
- **Hide the Settings Home page** (Microsoft 365 / Game Pass / account promos): HKLM `SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer` `SettingsPageVisibility` (REG_SZ) = `hide:home`. (Win11Debloat)
- **Last Active Click** (clicking a grouped taskbar icon cycles to the last-used window instead of showing thumbnails): HKCU `...\Explorer\Advanced` `LastActiveClick` = 1. (Win11Debloat)
- **Stop Windows changing the default printer** to the last one used: HKCU `Software\Microsoft\Windows NT\CurrentVersion\Windows` `LegacyDefaultPrinterMode` = 1.

**Post-install:**
- **No network during Modern Standby on battery** (stops wake-ups and battery drain in sleep on laptops): `powercfg /setdcvalueindex SCHEME_CURRENT SUB_NONE CONNECTIVITYINSTANDBY 0` then `powercfg /setactive SCHEME_CURRENT`. Only matters on Modern Standby machines (`powercfg /a` shows "Standby (S0 Low Power Idle)"); leave the AC value alone. (Win11Debloat)
- **Disable leftover telemetry scheduled tasks, if present** (most go with the removed CEIP/compatibility components, but check): `\Microsoft\Windows\Application Experience\` `Microsoft Compatibility Appraiser`, `ProgramDataUpdater`; `\Microsoft\Windows\Customer Experience Improvement Program\` `Consolidator`, `UsbCeip`; `\Microsoft\Windows\Autochk\Proxy`; `\Microsoft\Windows\Feedback\Siuf\` `DmClient`, `DmClientOnScenarioDownload`; `\Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector`. Use `Get-ScheduledTask -TaskPath ... -TaskName ... -ErrorAction SilentlyContinue | Disable-ScheduledTask` so missing ones are skipped. (Win11Debloat)

**Preset follow-up:**
- Done: the preset now sets `DeliveryOptimization\DODownloadMode` = 0 (HTTP only, no peer-to-peer) instead of the deprecated 100 (Bypass). Verify Store installs still work on the next test build.

### From hardentools (security; matters more with Defender removed)

With Defender, SmartScreen and Smart App Control gone there's no antivirus, ASR rules or reputation check, so blocking the classic malware launchers is worth more than usual. From hardentools' list, the parts that fit (Office/Acrobat/ASR items don't apply: no Office, ASR needs Defender):

**Offline (`New-WinDotsISO.ps1`):**
- **Disable Windows Script Host** (blocks `.vbs`/`.js`/`.wsf` scripts run by `wscript.exe`/`cscript.exe`, a common malware dropper): HKLM `SOFTWARE\Microsoft\Windows Script Host\Settings` `Enabled` = 0. Doesn't affect PowerShell, AutoHotkey, or the `WScript.Shell` COM object used to create shortcuts.
- **Open risky script/file types in Notepad instead of running them** on double-click: `.hta`, `.js`, `.jse`, `.vbs`, `.vbe`, `.wsf`, `.wsh`, `.scf`. Set each ProgID's `shell\open\command` (e.g. `htafile`, `JSFile`, `JSEFile`, `VBSFile`, `VBEFile`, `WSFFile`, `WSHFile`) in the offline SOFTWARE hive (`Classes\<ProgID>\shell\open\command` = `notepad.exe "%1"`). The preset removes legacy Notepad (`notepad`), so `System32\notepad.exe` may not exist; plain `notepad.exe` resolves to the Store Notepad's app execution alias. Test a double-click on a `.vbs` on the VM. Leave `.scr`/`.pif` alone or test first: they're executables, and remapping them can break screensaver previews. Hardentools does this per user; machine-wide in the image covers every user.
- **AutoRun off for all drives** (complements `DisableAutoplay` above, which only covers the AutoPlay prompt): HKLM `SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer` `NoDriveTypeAutoRun` = 0xFF and `NoAutorun` = 1.
- **LSA protection** (stops unprotected processes reading LSASS memory / injecting code, i.e. credential dumping): HKLM `SYSTEM\CurrentControlSet\Control\Lsa` `RunAsPPL` = 2 (on, without the UEFI lock, so it can be turned off again without a firmware reset). Check the Event Viewer `LSA` / `CodeIntegrity` logs on the test VM for blocked plugins (some third-party credential providers / VPN clients load into LSASS).

**Decide:**
- UAC level: Windows' default (`ConsentPromptBehaviorAdmin` = 5, prompt for apps, secure desktop) is what you get once the `New-WinDotsISO.ps1` change is removed. Hardentools goes further with "Always notify" (= 2, also prompts for Windows settings changes). Default is probably the right balance with the Terminal (Admin) task and sudo around.

**Decided (Dec 2026):** downloads aren't marked with the mark of the web (`HKCU\...\Policies\Attachments` `SaveZoneInformation` = 1, in `iso/WinDots.reg`), so there's no "Open File - Security Warning". With SmartScreen, Smart App Control, Defender and Office gone, the mark mostly fed that prompt (clicked through by habit) and `RemoteSigned`, which `Unblock-File` gets around anyway. `Policies\Associations` `LowRiskFileTypes` = `.exe;.msi` (skips the prompt for those types even when marked) was added as well: winget marks the installers it downloads for a local manifest itself (Phase 2's hash-mismatch installs), and AutoHotkey's setup stopped at the prompt.

**Not taken:** blocking `powershell.exe`/`cmd.exe` from Explorer (you use both), Office macro/OLE/DDE and Acrobat settings (not installed), ASR rules and Defender PUA (Defender removed).

### From Microsoft 25H2/26H2 baselines, CIS, ASD and the 26H2 AI policies (Dec 2026)

**Offline (`New-WinDotsISO.ps1`, SOFTWARE/SYSTEM hives):**
- **NetBIOS name resolution off:** HKLM `SOFTWARE\Policies\Microsoft\Windows NT\DNSClient` `EnableNetbios` = 0 (policy "Configure NetBIOS settings"; 0 = disabled on all adapters). The 25H2 Microsoft baseline now disables it everywhere; it's spoofable and only matters for bare single-label names. LLMNR is already off. Reach the NAS by its DNS name `tower.lan`, not bare `tower` (nor `tower.local`, which needs mDNS). Verify the value mapping against the ADMX on the VM (`gpedit` > Network > DNS Client).
- **WPAD off** (proxy auto-discovery, a MITM vector on untrusted Wi-Fi): HKLM `SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\WinHttp` `DisableWpad` = 1 (CIS L1). Also turn off Settings > Network & internet > Proxy > "Automatically detect settings" (per-user; capture the value on the VM if you want to script it), since browsers use that setting rather than WinHTTP.
- **Experimental agentic features off (enforce the default):** HKLM `SYSTEM\CurrentControlSet\Services\IsoEnvBroker` `Enabled` = 0. Only matters if the service still exists after the preset's AI removals.
- **Copilot key (laptops that have one), done:** `WinDots.ahk` opens Claude on Win+Shift+F23, what the key sends, not the Set Copilot Hardware Key policy: it only takes a Store app's AUMID, and winget installs Claude's desktop app (`com.squirrel.AnthropicClaude.claude`). Earlier notes: the Copilot app is removed, so remap the key. Policy "Set Copilot Hardware Key" (User Configuration > Windows Components > Windows Copilot, `WindowsAI/SetCopilotHardwareKey`) takes an app AUMID, e.g. `Microsoft.WindowsTerminal_8wekyb3d8bbwe!App`. Or set it in Settings > Personalization > Text input > Customize Copilot key and capture the value.

**Post-install:**
- **Scope RDP and WinRM to the LAN:** `Get-NetFirewallRule -DisplayGroup "Remote Desktop", "Windows Remote Management" | Set-NetFirewallRule -RemoteAddress LocalSubnet`. Both are enabled for home use; this stops them answering anything outside the local subnet (hotel/coffee-shop networks). Add your VPN/Tailscale range to `-RemoteAddress` if you ever connect in that way. Group names are English-locale display groups; verify with `Get-NetFirewallRule -DisplayGroup "Remote Desktop"` on the VM.

**Considered and not added:**
- **Administrator protection** (`TypeOfAdminApprovalMode` = 2, JIT admin via a hidden separate admin account; enabled in Microsoft's 24H2-26H2 baselines): breaks this setup. Elevated apps run as a different profile, so mapped NAS drives aren't visible to them, and elevated scheduled tasks can't run interactively, which kills the *Terminal (Admin)* and *Boot to NixOS* no-prompt shortcuts. Revisit if those stop mattering.
- **Disable Settings agent / agent connectors** (26H2 `WindowsAI` policies): Microsoft's CSP docs list them as not applicable to Pro. Most of the AI stack is removed by the preset anyway.
- **AI actions in File Explorer:** only appear in the modern context menu (the classic menu is in use), and the apps behind them (Paint, Teams, M365 Copilot) are removed; Photos is the only one left.
- **Memory integrity (HVCI) / Credential Guard:** turned off in `WinDots.reg` (`HypervisorEnforcedCodeIntegrity` `Enabled` = 0, `Lsa` `LsaCfgFlags` = 0). The preset's `deviceguard` removal only takes out the Device Guard WMI provider (`Win32_DeviceGuard` gives "Provider load failure", and Windows Security can't show the state); the secure kernel, `LsaIso` and `NgcIso` are core files. On the first LTSC ZBook install (Dec 2026) both were on: memory integrity by the clean-install default, Credential Guard by Enterprise's default (`LsaCfgFlagsDefault` = 2). VBS itself stays on for Windows Hello's isolated container (`NgcIso`); Hyper-V keeps the hypervisor running anyway.
- **Drop Tray** (drag-to-share flyout): doesn't appear on a stock 26H2 Pro VM or the NTLite build, so nothing to turn off. Revisit only if it shows up after a Host Refresh.
- **IPPS-only printing / Windows Protected Print mode:** home printers usually lack trusted certificates / need OEM drivers for scanning. Not worth the breakage.

### Considered and skipped

- Win32PrioritySeparation 0x26, disable Fault Tolerant Heap: debated/marginal gains; revisit only if gaming latency is a problem.
- Windows Search `RespectPowerModes` = 1 (from Taylor's old setup script): the Search indexer is removed, so it has no effect.
- Disable paging executive, HPET/dynamic tick BCD changes, disable memory compression, core-parking/ultra power plans: placebo or actively bad for a laptop's battery and thermals.
- svchost split threshold: see the winutil notes (crash isolation and Xbox services).
- Disable NetBT (ReviOS): breaks NetBIOS name resolution and some file-sharing scenarios.
- Disable `dam` (Desktop Activity Moderator, ReviOS): part of Modern Standby battery management on laptops.
- Intel TSX, CFG for Vanguard: not relevant (EAC only). VBS itself stays on for Windows Hello; memory integrity and Credential Guard are off (see above).
- Hyper-V off (Dec 2026): Claude desktop needs Virtual Machine Platform, and its services (`HvHost`, `HNS`, `SharedAccess`) were the only Hyper-V ones running on the LTSC ZBook at idle; `vmms` wasn't. Removing `Microsoft-Hyper-V-All` would only drop Hyper-V Manager, and turning off NTLite's Hyper-V compatibility lock could take components Virtual Machine Platform needs.
- Gaming "FPS" registry values (`NetworkThrottlingIndex`, `MouseDataQueueSize`, fullscreen-optimization registry edits, Nagle/`TcpAckFrequency`/`TcpNoDelay`): placebo or obsolete on current Windows 11.
- Registry cleaners and "RAM cleaner" tools: no benefit, can break things or make memory use worse.
- Turning off CPU security mitigations (Spectre/Meltdown) for speed: trades security for small gains.
- Unticking "Allow files on this drive to have contents indexed" on C:\: only affects the Windows Search indexer, which the preset removes, so it changes nothing.
- Compact OS (`<Compact>` in autounattend or `compact /CompactOS:always`): saves a few GB on a trimmed image, but files replaced by updates/Host Refresh are written back uncompressed, so it needs re-running after every update round. Not worth it on these drive sizes.
- `MenuShowDelay`, `HungAppTimeout` / `WaitToKillAppTimeout` / `AutoEndTasks`: menu delay is moot with animations off; the shutdown timeouts risk losing unsaved work for a second or two saved.

### Check on the test VM

- **Pagefile: off, by choice (confirmed on the VM).** The preset's NTLite tweak `Memory Management\PagingFiles1` = `-:\pagefile.sys` disables it: on the test VM `Win32_PageFileUsage` returned nothing and `AutomaticManagedPagefile` is False. Nothing to add to the scripts. Trade-offs accepted: the commit limit equals physical RAM (watch for allocation failures with Hyper-V VMs or heavy games) and no crash dumps are written. If dumps are ever needed, a `DedicatedDumpFile` under `CrashControl` can provide them without a pagefile.

- The preset's NTLite tweak `System\NoConnectedUser` = 3 blocks Microsoft accounts entirely. Confirm the Microsoft Store can still sign in and download apps that require an account. If it can't, lower it to 1 (blocks only adding an MSA to Windows sign-in) in the preset.

- USB install (`startnet.cmd`, external NVMe on the ZBook), checked Dec 2026: Windows doesn't run as a portable workspace (`PortableOperatingSystem` False, internal NVMe online, `NewDiskPolicy` OnlineAll), the TPM is used, and Phase 2's BitLocker TPM+PIN finished (C: fully encrypted). The internal disk's BitLocker volume shows as a locked drive letter. No USB branch needed.

- Microsoft Store on LTSC (Phase 2's `Install-MicrosoftStore`, `wsreset -i`): works on IoT Enterprise LTSC (ZBook, Dec 2026). The fallback, if it ever stops working, is abbodi1406's offline Store package (https://github.com/stdin82/htfx/releases), added in NTLite.

## Full registry values

Formerly `WinDots-26H2Pro.reg`. `TaskbarDa` and the Widgets `AllowNewsAndInterests` policy were already removed (UCPD-protected). Save as UTF-16 LE with BOM if writing it back out as a `.reg` for `reg import`.

```reg
Windows Registry Editor Version 5.00

; WinDots 26H2 Pro registry tweaks.
; To be imported into the offline image by New-WinDotsISO.ps1 (HKLM -> loaded SOFTWARE hive, HKCU -> loaded Default User hive).
; Kept to policies and per-user prefs only: nothing here creates files or folders, so New-WinDotsISO.ps1 is unaffected.

; --- Taskbar: search hidden, labels shown (never combine), no Copilot/Widgets buttons ---
[HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Search]
"SearchboxTaskbarMode"=dword:00000000

[HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced]
"TaskbarGlomLevel"=dword:00000002
"MMTaskbarGlomLevel"=dword:00000002
"ShowCopilotButton"=dword:00000000
"Start_AccountNotifications"=dword:00000000

; --- Start / search: no web results, no suggestions ---
[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\Explorer]
"DisableSearchBoxSuggestions"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Windows Search]
"AllowCortana"=dword:00000000
"DisableWebSearch"=dword:00000001
"ConnectedSearchUseWeb"=dword:00000000
"AllowCloudSearch"=dword:00000000

; --- Content delivery / suggestions ---
[HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager]
"SoftLandingEnabled"=dword:00000000
"SubscribedContent-310093Enabled"=dword:00000000
"SubscribedContent-338388Enabled"=dword:00000000
"SubscribedContent-338389Enabled"=dword:00000000
"SubscribedContent-353694Enabled"=dword:00000000
"SubscribedContent-353696Enabled"=dword:00000000
"RotatingLockScreenOverlayEnabled"=dword:00000000

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\CloudContent]
"DisableConsumerAccountStateContent"=dword:00000001
"DisableSoftLanding"=dword:00000001

; --- Copilot, Recall, Click to Do (Widgets values omitted: UCPD-protected; app is removed) ---
[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot]
"TurnOffWindowsCopilot"=dword:00000001

[HKEY_CURRENT_USER\Software\Policies\Microsoft\Windows\WindowsCopilot]
"TurnOffWindowsCopilot"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsAI]
"DisableAIDataAnalysis"=dword:00000001
"AllowRecallEnablement"=dword:00000000
"TurnOffSavingSnapshots"=dword:00000001
"DisableClickToDo"=dword:00000001

; --- Telemetry / diagnostics / activity ---
[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\DataCollection]
"AllowTelemetry"=dword:00000000
"DisableOneSettingsDownloads"=dword:00000001
"DoNotShowFeedbackNotifications"=dword:00000001
"LimitDiagnosticLogCollection"=dword:00000001
"LimitDumpCollection"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\System]
"PublishUserActivities"=dword:00000000
"UploadUserActivities"=dword:00000000
"EnableSmartScreen"=dword:00000000

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo]
"DisabledByGroupPolicy"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\FindMyDevice]
"AllowFindMyDevice"=dword:00000000

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting]
"Disabled"=dword:00000001

; --- Windows Update removed: stop driver/MRT offers if any WU client remains.
;     Store-related WU policies are deliberately NOT set (they break Store downloads). ---
[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate]
"ExcludeWUDriversInQualityUpdate"=dword:00000001
"SetDisableUXWUAccess"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU]
"NoAutoUpdate"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows\DriverSearching]
"DontSearchWindowsUpdate"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching]
"SearchOrderConfig"=dword:00000000

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\MRT]
"DontOfferThroughWUAU"=dword:00000001

; --- Edge removed: block reinstall of the browser, leave WebView2 allowed ---
[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\EdgeUpdate]
"DoNotUpdateToEdgeWithChromium"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\EdgeUpdate]
"InstallDefault"=dword:00000000
"Install{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}"=dword:00000000
"Install{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}"=dword:00000001

; --- Defender / Security Center leftovers ---
[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows Defender]
"DisableAntiSpyware"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet]
"SpynetReporting"=dword:00000000
"SubmitSamplesConsent"=dword:00000002

[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Notifications]
"DisableNotifications"=dword:00000001
"DisableEnhancedNotifications"=dword:00000001

; --- BitLocker: allow TPM+PIN at startup, enhanced (alphanumeric) PINs,
;     and pre-boot PIN entry on Modern Standby / slate devices ---
[HKEY_LOCAL_MACHINE\SOFTWARE\Policies\Microsoft\FVE]
"UseAdvancedStartup"=dword:00000001
"EnableBDEWithNoTPM"=dword:00000000
"UseTPM"=dword:00000002
"UseTPMPIN"=dword:00000002
"UseTPMKey"=dword:00000002
"UseTPMKeyPIN"=dword:00000002
"UseEnhancedPin"=dword:00000001
"OSEnablePrebootInputProtectorsOnSlates"=dword:00000001
"MinimumPIN"=dword:00000004
"EncryptionMethodWithXtsOs"=dword:00000007
"OSEncryptionType"=dword:00000001

; --- Stop automatic device encryption so post-install can enable TPM+PIN itself ---
[HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\BitLocker]
"PreventDeviceEncryption"=dword:00000001
```
