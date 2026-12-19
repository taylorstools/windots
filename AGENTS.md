# AGENTS.md

## What this repo is

WinDots: a personal, fully automated Windows 11 imaging workflow. It has three stages.

1. **NTLite** (by hand, on a Windows build machine): load a Windows 11 ISO (26H2 Pro, or
   IoT Enterprise LTSC), import `WinDots-NTLitePreset.xml`, add updates and .NET 3.5 per the
   README, apply and save with "trim editions".
2. **`New-WinDotsISO.ps1`** (build time, elevated, needs 7-Zip): takes the NTLite ISO
   (Pro or IoT Enterprise LTSC), exports the edition to a single-index `install.wim`, makes
   offline edits (default app associations, `iso/WinDots.reg` into the SOFTWARE, SYSTEM and
   Default user hives with a record of what it replaced in `ProgramData\WinDots\RegBaseline.xml`,
   the taskbar layout, the post-install bootstrap in
   `ProgramData\WinDots`, drive-root cleanup), trims `boot.wim` to the Setup index, renames
   `setup.exe` to `setup-windots.exe`, swaps in `startnet.cmd`, adds the answer file
   template as `\WinDots\autounattend.xml` (LTSC product key removed for other editions,
   the generic Pro key added for Pro) and builds a BIOS+UEFI ISO on the Desktop with
   `oscdimg.exe`.
3. **Install time and first logon:** see *Execution flow* below.

Files:

- `WinDots-NTLitePreset.xml`: the single NTLite preset for both Pro and LTSC.
- `New-WinDotsISO.ps1`, `WinDots.psm1`: ISO builder and the module shared by the builder
  and post-install.
- `iso/`: `startnet.cmd`, `autounattend.xml` (template with `__WINDOTS_USERNAME__` and
  `__WINDOTS_RUNID__` placeholders), `WinDots.reg` (every offline registry value;
  Phase 1 imports main's copy again at runtime and undoes what it has dropped since the
  build), `TaskbarLayout.xml`,
  `AppAssociations.xml`, `oscdimg.exe`.
- `postinstall/`: `Invoke-Bootstrap.ps1` (baked into the image), `Start-Phase1.ps1`,
  `Start-Phase2.ps1`, `Scripts/` (what scheduled tasks run), `Icons/` (binary `.ico`
  files for shortcuts), `topgrade.toml`, `WinDots.ahk`.
- `tools/`: maintenance scripts run by hand, never by post-install.
- `TODO.md`: the planning document for the move to 26H2 Pro and everything the
  scripts still need to implement. Check it before adding a setting, and update it when an
  item is done or a decision changes.

This file is read by every coding agent; `CLAUDE.md` only imports it, so make changes here.

## Execution flow (install time)

```
WinPE boots
  -> startnet.cmd (baked into boot.wim), batch only
     finds the USB by \WinDots\autounattend.xml; asks whether to install to a USB disk
     (Setup refuses those; a USB disk's number, then ERASE); asks for Wi-Fi (optional: SSID,
     password), username, password (password = BitLocker PIN, 4-20 chars); writes the
     template to X:\Windows\Temp with the username and a run ID filled in; for a USB disk:
     diskpart (GPT: EFI, MSR, Windows), DISM /Apply-Image, bcdboot, the answer file copied
     to Windows\Panther\unattend.xml; otherwise runs setup-windots.exe /Unattend /NoReboot
     and finds the new OS drive by the run ID in <drive>:\Windows\Panther\unattend.xml;
     8.3 names off; stages
     ProgramData\WinDots\Account\Password.txt (and WiFi\SSID.txt, WiFi\Password.txt); reboots
  -> Setup: account created with NO password, auto sign-in once
  -> FirstLogonCommands: password never expires, delete cached answer files,
     Register-WinDotsPhase -Phase 1 -StartNow
  -> "\WinDots\WinDots Post-Install" logon task -> Start-WinDotsPhase              Phase 1
     ProgramData\WinDots\Invoke-Bootstrap.ps1 (baked in, offline-capable): locks the
     folder down, DPAPI-encrypts the staged password for the PC (Password.dat), drivers (this
     model's Export-Drivers folder, <any drive>\..\<Model> with Drivers.csv, found by itself,
     else a folder picker; pnputil, drivers and extensions only, no SoftwareComponent INFs; the
     folder is saved to DriverFolder.txt), the staged Wi-Fi network added (netsh, all users;
     staged files deleted), Internet check (if offline, asks for Ethernet or Wi-Fi from the
     taskbar and carries on once online), Update-WinDotsModule, then Invoke-GitHubScript postinstall/Start-Phase1.ps1 (same
     scope): WinDots.reg again (main's current copy; first, values and keys the image's copy
     set and main's has dropped go back to the image's own, from RegBaseline.xml), Windows
     activation, the allowlisted software components from the driver folder (and its NVIDIA
     drivers when the NVIDIA GPU has no driver at all, which TinyNvidiaUpdateChecker can't
     see) and driver services turned off, running-OS settings, tasks, shortcuts (on rEFInd
     dual-boot PCs, rEFInd first in the boot order and set to start Windows, so BitLocker
     records booting through it); the account password (the NAS task signs in with it),
     Register-WinDotsPhase -Phase 2, Enable-AutoLogon -LogonCount 3 with the password, reboot
  -> same task -> ProgramData\WinDots\Start-Phase2.ps1                           Phase 2
     winget apps (MinGit among them), AutoHotkey script, topgrade task, NVIDIA driver
     (TinyNvidiaUpdateChecker unattended; an error at the end if it fails); then
     at the very end: BitLocker TPM+PIN (PIN = password), encrypting at once, and the
     recovery key on screen, then a Save As dialog for it (starting in the NAS share),
     permanent Enable-AutoLogon with the
     password, Unregister-WinDotsPhase, delete the stored password and phase scripts, wait
     for encryption to finish, suspend BitLocker for one restart (so the PC comes up without
     the PIN), reboot by itself
```

- One logon task points at whichever phase runs next; a phase that fails leaves it in
  place, so signing in again reruns that phase. Keep phases safe to rerun.
- The password is set at the end of Phase 1. `Password.dat` is encrypted with DPAPI for
  the PC (`Save-WinDotsAccountPassword`), not the user, because the user's DPAPI key
  changes when the password is set and Phase 2 still needs it. Anything else that is
  DPAPI-protected for the user (Credential Manager entries) must be saved after the
  password is set, so in Phase 2.
- Never print the password or the BitLocker recovery key through `Write-Host`: transcripts
  capture it. The key goes to the console with `[Console]::WriteLine`.

## The single most important thing

**Everything is fetched from GitHub at runtime.** `New-WinDotsISO.ps1` imports
`WinDots.psm1` and downloads every repo file it uses from
`raw.githubusercontent.com/taylorstools/windots/main/...`, and post-install fetches its
phases and task scripts the same way. So:

- Local, uncommitted or unpushed changes have no effect on a build or an install.
- `main` is the only branch: there is no test-branch switch. A push to `main` changes the
  next ISO build and the next install, so treat it as a deploy and try it on the VM.
- The one exception is what runs before there is a network: `WinDots.psm1` and
  `postinstall/Invoke-Bootstrap.ps1` are copied into the image at build time.
  `Invoke-Bootstrap.ps1` updates the module from GitHub as soon as it is online. Keep the
  bootstrap small and stable; changing it means rebuilding the ISO. A module change that
  the bootstrap itself needs (anything it calls before `Update-WinDotsModule`) also needs
  a rebuild.
- The repo is public. Never commit secrets; prompt for credentials at runtime
  (`Get-Credential`, `Read-Host -AsSecureString`).

## NTLite preset rules

- The repo copy of `WinDots-NTLitePreset.xml` is the master. An NTLite GUI save drops
  entries for components missing from the loaded image, can re-add the LCU removal and can
  switch the save mode, so never overwrite the repo file from a GUI save.
- In NTLite's Components page, unticked means removed; greyed means held by a
  compatibility lock.
- Component IDs not present in the loaded image are skipped, which is what lets one
  preset serve Pro and LTSC.
- Edit the XML in place and keep its encoding: UTF-8 **with** BOM, CRLF line endings,
  tab indentation. After editing, check the XML still parses and, where the NTLite MCP
  tools are available, run `preset_validate` and look for new dangerous removals.
- Compatibility locks are deliberate (Store, Hyper-V, EAC, printing, scanning, Wi-Fi,
  Bluetooth, BitLocker TPM, RDP, VPN, Night Light, file sharing and others). Don't turn
  one off to allow a removal without asking.
- Updates and .NET 3.5 are added by hand per the README, not in the preset.

## Environment constraints

- **Windows PowerShell 5.1** for everything that runs on the installed OS and for the ISO
  builder. No PS 6+/7+ syntax or cmdlets (`??`, ternaries, `-AsHashtable`, etc.).
- **Setup's WinPE has no PowerShell or .NET.** Anything that runs there is batch
  (`startnet.cmd`) and can only use what Setup's `boot.wim` includes. It has `find`,
  `fsutil`, `ping`, `reg`, `wpeutil`, `wpeinit`, `xcopy`, `robocopy`, `diskpart`, DISM,
  `netsh`, `bcdedit` and `bcdboot`, but **no `findstr`, `timeout`, `choice`, `more`,
  `sort` or `where`**. Check the list (`7z l -ba boot.wim`, the Setup index) before
  calling anything else; prefer cmd built-ins.
- Offline registry edits: HKLM through the image's `Windows\System32\Config\SOFTWARE` /
  `SYSTEM` hives, HKCU through `Users\Default\NTUSER.DAT` (applies to new profiles).
  `UsrClass.dat` (`HKCU\Software\Classes`) doesn't exist offline, so those values go in
  post-install. Add offline values to `iso/WinDots.reg` (roots `HKEY_LOCAL_MACHINE\SOFTWARE`,
  `HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet`, `HKEY_CURRENT_USER` only; anything else
  stops the build). Phase 1 imports the same file into the running system, key by key, so
  every value must be safe to apply twice and must make sense for the signed-in user too.
  To drop a setting, delete its lines: Phase 1 puts back what the image had before the
  build's import (the builder records it in `RegBaseline.xml`; ISOs built before that
  have none), so no `"Name"=-` lines are needed for it. Use `Mount-RegistryHive` /
  `Dismount-RegistryHive` for any other hive work; a lingering handle blocks the image
  dismount.
- Scripts, the module, `.cmd`/`.bat`, `.reg` and `.xml` files under `iso/` are ASCII/UTF-8
  **without** BOM, CRLF line endings. A BOM breaks `startnet.cmd`. Markdown files may use
  LF. The module stays pure ASCII; build other characters from code points.
- `startnet.cmd` runs with delayed expansion off so `!` in typed passwords survives; turn
  it on only in a short `setlocal` block to write a typed value out (`> file echo(!Var!`).
  Anything substituted into the answer file must be validated first.
- The target image has Windows Update, Defender, Windows Search, Edge and many other
  components removed (see the preset and `TODO.md`). Don't rely on them: no WU for
  drivers or features, no `Get-MpPreference`, no Edge.

## Module helpers (`WinDots.psm1`)

Use the existing helpers instead of raw cmdlets where one fits:

| Instead of | Use |
| --- | --- |
| `Write-Host` for headings/status | `Write-Banner` (once, at the top of each entry script), `Write-Heading`, `Write-Section`, `Write-Step` |
| `throw` / bare error text at the top level | `Show-Error` (`-ErrorRecord $_`) then `exit 1` |
| `Invoke-WebRequest` | `Save-WebFile`; `Save-GitHubFile` for repo files |
| `New-Item -ItemType Directory` | `New-Folder` |
| `Remove-Item` | `Remove-Path`; `Remove-SystemDrivePath` for drive-root cleanup (keeps a whitelist; add to it rather than working around it) |
| `New-ItemProperty` / `reg add` | `Set-RegValue`, `Remove-RegValue` |
| `Read-Host` yes/no | `Read-YesNo`; `Wait-Host` for "press any key" |
| An admin check | `Confirm-Admin` |
| A file-open / folder dialog | `Get-FilePicker` / `Get-FolderPicker` |
| `reg load` / `reg unload` | `Mount-RegistryHive` / `Dismount-RegistryHive -NoFail` |
| Parsing a `.reg` file | `ConvertFrom-RegFile` |
| Running a repo script | `Invoke-GitHubScript` (caller's scope); `Save-WinDotsTaskScript` for what a scheduled task runs |
| A fatal error in a post-install phase | `Exit-WinDots` (each phase also has a `trap` that calls it) |
| Winlogon auto sign-in values | `Enable-AutoLogon` / `Disable-AutoLogon` (password as an LSA secret) |
| A post-install phase task | `Register-WinDotsPhase` / `Unregister-WinDotsPhase` |
| An elevated no-UAC shortcut target | `Register-WinDotsElevatedTask` + `New-Shortcut` |

Post-install files live in `Get-WinDotsRoot` (`C:\ProgramData\WinDots`), locked to SYSTEM
and Administrators by `Protect-WinDotsFolder`: scripts there run elevated. Task scripts go
in `postinstall/Scripts/`, never in a `-Command` string. All tasks go under `\WinDots\`.

Put a new function in `WinDots.psm1` when more than one script uses it; otherwise keep it
in the script, in a `#region Functions` block before the steps that call it.

## Testing

There is no CI and no test suite. Changes are verified by building an ISO and installing
it on the Proxmox test VM (and on real hardware for drivers, BitLocker and Hello). Be
careful with anything that touches disks, partitions, mounted images or boot files: a bad
dismount corrupts a wim.

## PowerShell style

- PowerShell 5.1 unless stated otherwise; Windows 10+ / Server targets.
- Idiomatic and pipeline-first: `Get-Thing | Where-Object | Select-Object` over manual
  loops.
- PascalCase for all variables (including locals) and functions. Clear, concise names
  (`Get-StoreStatus`).
- Organize scripts into named `#region` / `#endregion` blocks, not `#-----` divider
  banners.
- Comments only where they earn their place; no boilerplate doc blocks on small scripts.
  Comment-based help on module functions follows the existing `.SYNOPSIS` /
  `.DESCRIPTION` / `.EXAMPLE` shape.
- Only real, documented cmdlets and parameters. Name the module and show `Import-Module`
  for anything not in the base OS. Don't invent plausible-looking parameters.
- Never grow arrays with `+=`. Use the pipeline, `ForEach-Object`, or `@()`.
- Work with objects. Never parse `Format-Table` / `Format-List` output.
- Prefer double quotes. Single quotes only where the string must stay literal (`$`,
  backticks, regex patterns, passwords). Here-strings for multi-line content. Avoid
  needless escaping and backticks.
- `try`/`catch` only where it adds value; in `catch` use `$_.Exception.Message`, then
  handle or rethrow. Check `$LASTEXITCODE` after external tools (`dism`, `reg`, `7z`,
  `oscdimg`, `pnputil`, `winget`).
- Errors: `Write-Error` or `throw` (or `Show-Error` in the builder). Status output:
  `Write-Host` or the module's `Write-*` helpers. Don't use `Write-Verbose` or assume the
  caller passes `-Verbose`.
- No hard-coded secrets or machine-specific paths. Expose configurable values as
  parameters with sensible defaults.
- Output objects, not text, from functions and scripts whose output is data.
- Sanity-check as if running on a real machine before finalizing; state trade-offs and
  assumptions briefly after the code.

## Working agreement

Show a diff and wait for approval before changing any file, even when the change was
explicitly requested.

Whenever you change a script, set the `Last Updated:` line in its comment-based help
(`.NOTES`) to today's date (`yyyy-MM-dd`) in the same diff, however small the change. A
script with no `Last Updated:` line is left without one.

Files change on disk often. Don't assume the version you read earlier is still current;
read it again before editing.

Don't commit or push unless asked.
