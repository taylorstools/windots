<#
.SYNOPSIS
    Phase 2, the last phase. Installs software, then sets the account password, turns on
    BitLocker with the same value as its PIN and permanent auto sign-in, waits for the
    drive to finish encrypting and reboots by itself.

.DESCRIPTION
    Downloaded to ProgramData\WinDots by Register-WinDotsPhase at the end of Phase 1 and
    run by the WinDots Post-Install logon task at the next sign-in.

    Software:
    - the winget apps in $Apps, machine-wide wherever the package offers it,
    - AutoHotkey's startup script (postinstall/WinDots.ahk) and its Startup shortcut,
    - topgrade's config (postinstall/topgrade.toml) and its logon + daily task,
    - a task that keeps removing the desktop shortcuts installers add (logon + every 30 min),
    - NVCleanstall, run without installing it, when an NVIDIA GPU is present (interactive),
    - Phase 1's driver services turned off again, for those that only appear after its
      reboot or with the NVIDIA driver (Disable-WinDotsDriverService),
    - Store apps the drivers pulled in removed (HP System Information, Synaptics' HP
      touchpad app).

    A winget package whose download no longer matches its manifest's hash (Chrome, between a
    release and the manifest update) is installed anyway, from its manifest with the new hash
    (Install-WingetAppIgnoringHash).

    Then, at the very end, with the account password Phase 1 set (asked for here, and set
    again, only when its stored copy is gone):
    - BitLocker on the system drive: XTS-AES 256, full drive, TPM+PIN with the password as
      the PIN, plus a recovery password, which is shown on screen once and stays there.
      Encryption starts at once (no hardware test reboot),
    - permanent auto sign-in with the password (BitLocker's PIN is the real gate),
    - the post-install task, the stored password and the phase scripts are removed,
    - once the drive is fully encrypted (or straight away without BitLocker), it reboots
      with no key press.

.EXAMPLE
    Run automatically by the WinDots Post-Install logon task. To run it again by hand from
    an elevated Windows PowerShell:

    & "$env:ProgramData\WinDots\Start-Phase2.ps1"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-11

    Logs to ProgramData\WinDots\Logs\Phase2 <time>.log. The recovery password is written
    straight to the console, so it is not in the log. Requires Windows PowerShell 5.1, run
    elevated, as the account post-install set up (winget is per-user, not for SYSTEM).
#>

$ErrorActionPreference = "Stop"
$Host.UI.RawUI.WindowTitle = "WinDots - Phase 2"

#region WinDots module

$WinDotsModule = Join-Path $env:ProgramData "WinDots\WinDots.psm1"

if (Test-Path -LiteralPath $WinDotsModule) {
    Import-Module -Name $WinDotsModule -Force
}
else {
    throw "WinDots module is missing from $WinDotsModule! Exiting..."
}

#endregion WinDots module

#region Logging

Start-WinDotsLog -Name "Phase2"

trap {
    if (Get-Command -Name Exit-WinDots -ErrorAction SilentlyContinue) {
        Exit-WinDots -ErrorRecord $_
    }

    break
}

#endregion Logging

#region Functions

function Wait-Winget {
    <#
    .SYNOPSIS
        Waits until winget is registered for this user and its sources answer.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [int]$TimeoutMinutes = 10
    )

    $Deadline = (Get-Date).AddMinutes($TimeoutMinutes)

    while ((Get-Date) -lt $Deadline) {
        if (Get-Command -Name "winget.exe" -ErrorAction SilentlyContinue) {
            & {
                $ErrorActionPreference = "Continue"
                & winget.exe source update 2>&1 | Out-Null
            }

            if ($LASTEXITCODE -eq 0) { return $true }
        }

        Write-Step "Waiting for winget to be ready..."
        Start-Sleep -Seconds 10
    }

    $false
}

function Install-WingetApp {
    <#
    .SYNOPSIS
        Installs winget packages and returns one result per package.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]]$App
    )

    # winget's codes for "already installed / nothing to upgrade", "reboot to finish" and
    # "installer hash does not match" (0x8A150011)
    $AlreadyInstalled = @(-1978335189, -1978335135)
    $RebootRequired   = @(-1978334967, 3010)
    $HashMismatch     = -1978335215

    $App | ForEach-Object {
        Write-Section "Installing $($_.Id)..."

        & winget.exe install --id $_.Id --exact --source winget --silent `
            --accept-package-agreements --accept-source-agreements --disable-interactivity @($_.ExtraArgs)

        $ExitCode = $LASTEXITCODE

        if ($ExitCode -eq $HashMismatch) {
            Write-Step "The download doesn't match winget's hash (a release newer than winget's manifest); installing it anyway..." -TextColor Yellow
            $Retry = Install-WingetAppIgnoringHash -App $_

            if ($null -ne $Retry) {
                $ExitCode = $Retry
            }
        }

        $Status = if ($ExitCode -eq 0) { "Installed" }
            elseif ($ExitCode -in $AlreadyInstalled) { "AlreadyInstalled" }
            elseif ($ExitCode -in $RebootRequired) { "RebootRequired" }
            else { "Failed" }

        [pscustomobject]@{ Id = $_.Id; Status = $Status; ExitCode = $ExitCode }
    }
}

function Install-WingetAppIgnoringHash {
    <#
    .SYNOPSIS
        Installs a winget package whose download no longer matches its manifest's hash.
        Returns winget's exit code, or nothing when it couldn't try.

    .DESCRIPTION
        Packages that download from a vendor's "latest version" link (Google Chrome) fail
        whenever the vendor releases before the winget-pkgs manifest catches up. winget's own
        --ignore-security-hash is refused when running as administrator, as Phase 2 does, so
        this gets the same result another way: it reads the manifest's version and both hashes
        from winget's newest log, downloads that version's manifest from the winget-pkgs
        repository, puts in the hash of what was actually downloaded, and installs from it
        (--manifest; the LocalManifestFiles admin setting is on only meanwhile).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$App
    )

    $LogFolder = Join-Path $env:LOCALAPPDATA "Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\DiagOutputDir"
    $Log = Get-ChildItem -LiteralPath $LogFolder -Filter "WinGet-*.log" -File -ErrorAction SilentlyContinue |
        Sort-Object -Property LastWriteTime |
        Select-Object -Last 1

    $Text = if ($Log) { [System.IO.File]::ReadAllText($Log.FullName) } else { "" }

    if ($Text -notmatch 'Manifest fields: Name \[[^\]]*\], Version \[([^\]]+)\]') {
        Write-Step "Could not find the package version in winget's log." -TextColor Yellow
        return
    }

    $Version = $Matches[1]

    if ($Text -notmatch 'SHA256 in manifest \[([0-9A-Fa-f]{64})\] does not match download \[([0-9A-Fa-f]{64})\]') {
        Write-Step "Could not find the hashes in winget's log." -TextColor Yellow
        return
    }

    $Expected = $Matches[1]
    $Actual   = $Matches[2]

    # winget-pkgs keeps each version's manifest in manifests/<first letter>/<Id with dots as folders>/<version>
    $ManifestPath = "manifests/{0}/{1}/{2}" -f $App.Id.Substring(0, 1).ToLower(), ($App.Id -replace '\.', '/'), $Version
    $Listing = Save-WebFile -Uri "https://api.github.com/repos/microsoft/winget-pkgs/contents/$ManifestPath" -Quiet

    if (-not $Listing) {
        Write-Step "Could not get the $Version manifest from winget-pkgs." -TextColor Yellow
        return
    }

    $ManifestFolder = Join-Path $env:TEMP "WinDots-Manifest-$($App.Id)"
    Remove-Path -Path $ManifestFolder

    $Files = @(
        # In parentheses: 5.1's ConvertFrom-Json passes a JSON array on as one object
        ($Listing.Content | ConvertFrom-Json) |
            Where-Object { $_.name -like "*.yaml" } |
            ForEach-Object { Save-WebFile -Uri $_.download_url -DownloadDirectory $ManifestFolder }
    )

    $Patched = @(
        $Files | Where-Object { $_ } | ForEach-Object {
            $Yaml = [System.IO.File]::ReadAllText($_)

            # -replace ignores case: manifests write hashes in upper case, the log in lower
            if ($Yaml -match [regex]::Escape($Expected)) {
                [System.IO.File]::WriteAllText($_, ($Yaml -replace [regex]::Escape($Expected), $Actual), (New-Object System.Text.UTF8Encoding($false)))
                $_
            }
        }
    )

    if (-not $Patched) {
        Write-Step "The downloaded manifest doesn't have the hash winget expected; not installing." -TextColor Yellow
        Remove-Path -Path $ManifestFolder
        return
    }

    & winget.exe settings --enable LocalManifestFiles | Out-Null

    try {
        & winget.exe install --manifest $ManifestFolder --silent `
            --accept-package-agreements --accept-source-agreements --disable-interactivity @($App.ExtraArgs) | Out-Null

        $LASTEXITCODE
    }
    finally {
        & winget.exe settings --disable LocalManifestFiles | Out-Null
        Remove-Path -Path $ManifestFolder
    }
}

function Remove-UnwantedStoreApp {
    <#
    .SYNOPSIS
        Removes Store apps that drivers pull in, for all users, and keeps Windows from
        provisioning them again.

    .DESCRIPTION
        Runs after Phase 1's reboot, by which time the drivers have brought them in. Each one
        is removed for every user and from the provisioned packages, and its package family
        is marked Deprovisioned, so new users and feature updates don't get it back.
        - HP System Information (AD2F1837.HPSystemInformation): comes with HP's hotkey
          support, for Fn+Esc.
        - Synaptics' HP touchpad app (SynapticsIncorporated.SynHPCommercialDApp): comes with
          the touchpad driver; Windows Settings covers the touchpad without it.
    #>
    [CmdletBinding()]
    param(
        [string[]]$Name = @("AD2F1837.HPSystemInformation", "SynapticsIncorporated.SynHPCommercialDApp")
    )

    $Deprovisioned = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\Deprovisioned"

    $Removed = @(
        # A failure only warns: Phase 2 goes on without it
        foreach ($AppName in $Name) {
            try {
                Get-AppxProvisionedPackage -Online -ErrorAction Stop | Where-Object DisplayName -eq $AppName | ForEach-Object {
                    Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -AllUsers -ErrorAction Stop | Out-Null
                }

                foreach ($Package in @(Get-AppxPackage -AllUsers -Name $AppName -ErrorAction Stop)) {
                    New-Item -Path (Join-Path $Deprovisioned $Package.PackageFamilyName) -Force | Out-Null
                    Remove-AppxPackage -Package $Package.PackageFullName -AllUsers -ErrorAction Stop
                    $AppName
                }
            }
            catch {
                Write-Step "Could not remove $($AppName): $($_.Exception.Message)" -TextColor Yellow
            }
        }
    )

    if ($Removed) {
        Write-Step "Removed: $(($Removed | Sort-Object -Unique) -join ', ')."
    }
    else {
        Write-Step "None installed."
    }
}

function Install-AutoHotkeyScript {
    <#
    .SYNOPSIS
        Downloads WinDots.ahk and starts it at sign-in from the user's Startup folder.

    .DESCRIPTION
        Uses AutoHotkey64_UIA.exe when the installer created it (needs AutoHotkey in
        Program Files): UI Access lets hotkeys work in elevated windows without running
        the script elevated.
    #>
    [CmdletBinding()]
    param()

    $AhkFolder = Join-Path $env:ProgramFiles "AutoHotkey\v2"
    $AhkExe    = @(
        @("AutoHotkey64_UIA.exe", "AutoHotkey64.exe") |
            ForEach-Object { Join-Path $AhkFolder $_ } |
            Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }
    )[0]

    if (-not $AhkExe) {
        Write-Step "AutoHotkey v2 is not in $AhkFolder; skipping the startup script." -TextColor Yellow
        return
    }

    $ScriptFolder = Join-Path $env:LOCALAPPDATA "WinDots"
    Remove-Path -Path (Join-Path $ScriptFolder "WinDots.ahk")

    $AhkScript = @(Save-GitHubFile -Files "postinstall/WinDots.ahk" -DownloadDirectory $ScriptFolder)[0]

    if (-not $AhkScript) {
        Write-Step "Could not download WinDots.ahk; skipping the startup script." -TextColor Yellow
        return
    }

    New-Shortcut -Path (Join-Path ([Environment]::GetFolderPath("Startup")) "WinDots.ahk.lnk") `
        -TargetPath $AhkExe -Arguments "`"$AhkScript`"" -WorkingDirectory $ScriptFolder `
        -Description "WinDots AutoHotkey script"

    Write-Step "WinDots.ahk starts at sign-in with $(Split-Path -Path $AhkExe -Leaf)." -TextColor Green
}

function Register-TopgradeTask {
    <#
    .SYNOPSIS
        Ships topgrade's config and runs topgrade at sign-in and daily.

    .DESCRIPTION
        Runs as this user with highest privileges: winget's machine-scope installers need
        elevation, its user-scope ones need the user, so not SYSTEM.
    #>
    [CmdletBinding()]
    param()

    $Config = @(Save-GitHubFile -Files "postinstall/topgrade.toml" -DownloadDirectory $env:TEMP)[0]

    if ($Config) {
        Move-Item -LiteralPath $Config -Destination (Join-Path $env:APPDATA "topgrade.toml") -Force
    }
    else {
        Write-Step "Could not download topgrade.toml; topgrade will use its defaults." -TextColor Yellow
    }

    $Script = Save-WinDotsTaskScript -Name "Invoke-Topgrade.ps1"

    $LogonTrigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:COMPUTERNAME\$env:USERNAME"
    # Let the desktop and startup apps settle first
    $LogonTrigger.Delay = "PT5M"

    $TaskParams = @{
        TaskName    = "Topgrade"
        TaskPath    = "\WinDots\"
        Description = "Updates every app with topgrade at sign-in and daily."
        # No window. Nothing in the run may prompt, as nobody would see it
        Action      = New-WinDotsHiddenTaskAction -Script $Script
        Trigger     = @($LogonTrigger, (New-ScheduledTaskTrigger -Daily -At "12:00"))
        Principal   = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$env:USERNAME" -LogonType Interactive -RunLevel Highest
        Settings    = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
                          -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 2)
    }

    Register-ScheduledTask @TaskParams -Force | Out-Null
    Write-Step "topgrade runs at sign-in and daily at noon." -TextColor Green
}

function Register-DesktopShortcutTask {
    <#
    .SYNOPSIS
        Removes the desktop shortcuts installers add, now, at sign-in and every 30 minutes.

    .DESCRIPTION
        App updates put deleted desktop shortcuts back, so this repeats; Invoke-Topgrade.ps1
        also starts it after each run. Remove-DesktopAppShortcut.ps1 says which shortcuts
        count as an app's. Highest privileges, for the Public Desktop.
    #>
    [CmdletBinding()]
    param()

    $Script = Save-WinDotsTaskScript -Name "Remove-DesktopAppShortcut.ps1"

    $TaskParams = @{
        TaskName    = "Remove Desktop App Shortcuts"
        TaskPath    = "\WinDots\"
        Description = "Removes the desktop shortcuts installers and app updates add, and keeps the ones you made."
        Action      = New-WinDotsHiddenTaskAction -Script $Script
        # No RepetitionDuration: repeats indefinitely
        Trigger     = @(
                          New-ScheduledTaskTrigger -AtLogOn -User "$env:COMPUTERNAME\$env:USERNAME"
                          New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 30)
                      )
        Principal   = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$env:USERNAME" -LogonType Interactive -RunLevel Highest
        Settings    = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
                          -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
    }

    Register-ScheduledTask @TaskParams -Force | Out-Null
    Start-ScheduledTask -TaskPath "\WinDots\" -TaskName "Remove Desktop App Shortcuts"
    Write-Step "App shortcuts are removed from the desktop now, at sign-in and every 30 minutes." -TextColor Green
}

function Install-NvidiaDriver {
    <#
    .SYNOPSIS
        Runs NVCleanstall, without installing it, when an NVIDIA GPU is present.

    .DESCRIPTION
        Get-NvidiaGpu finds the GPU even without a driver; Phase 1 skipped NVIDIA's drivers
        in the driver folder for this. NVCleanstall has no command-line options for its
        components or tweaks, so this opens it and waits for you to click through.
    #>
    [CmdletBinding()]
    param()

    $NvidiaGpu = Get-NvidiaGpu

    if (-not $NvidiaGpu) {
        Write-Step "No NVIDIA GPU found."
        return
    }

    Write-Step "NVIDIA GPU found: $($NvidiaGpu.Name)"

    # Not %TEMP%\NVCleanstall: that is NVCleanstall's own work folder, which it empties while
    # copying the installer files, and it can't delete its own running .exe from there
    $Download = Join-Path $env:TEMP "WinDots-NVCleanstall"
    Remove-Path -Path $Download

    # The package's installer is the app itself; it only installs with /install
    & winget.exe download --id TechPowerUp.NVCleanstall --exact --source winget `
        --download-directory $Download --accept-package-agreements --accept-source-agreements --disable-interactivity

    $Exe = Get-ChildItem -Path $Download -Filter "*.exe" -File -Recurse -ErrorAction SilentlyContinue |
        Select-Object -First 1

    if ($LASTEXITCODE -ne 0 -or -not $Exe) {
        Write-Step "Could not download NVCleanstall (winget exit code $LASTEXITCODE). Install the driver by hand." -TextColor Yellow
        return
    }

    Write-Section "Opening NVCleanstall. Pick your options and install the driver; this continues when it closes." `
        -TextColor Black -BackgroundColor Yellow

    Start-Process -FilePath $Exe.FullName -Wait
    Remove-Path -Path $Download
}


function Enable-SystemDriveBitLocker {
    <#
    .SYNOPSIS
        Turns on BitLocker for the system drive with TPM+PIN and a recovery password.

    .DESCRIPTION
        Wanted end state: XTS-AES 256, full drive, protectors RecoveryPassword + TpmPin
        only. Needs the FVE policy values iso/WinDots.reg sets offline, or the TPM+PIN
        protector is refused. A drive that is already encrypted (device encryption slipped
        through) gets TPM+PIN added and its TPM-only protector removed; its method can't be
        changed in place. Warnings are silenced because BitLocker's cmdlets print the
        recovery password in one, which the log would keep.

        Returns the recovery password protectors, or nothing when BitLocker was skipped.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [securestring]$Pin
    )

    $Tpm = Get-Tpm

    if (-not $Tpm.TpmPresent -or -not $Tpm.TpmReady) {
        Write-Step "No ready TPM (present: $($Tpm.TpmPresent), ready: $($Tpm.TpmReady)); skipping BitLocker." -TextColor Yellow
        return
    }

    # BitLocker refuses a PIN while a disc, or a VM's attached ISO, is in a drive ("detected
    # bootable media (CD or DVD)"). Eject it, or ask for it to be removed when that doesn't work.
    $LoadedDiscs = { @(Get-CimInstance -ClassName Win32_CDROMDrive | Where-Object MediaLoaded) }

    if (& $LoadedDiscs) {
        $Computer = (New-Object -ComObject Shell.Application).Namespace(17)

        & $LoadedDiscs | ForEach-Object {
            $Item = $Computer.ParseName($_.Drive)
            if ($Item) { $Item.InvokeVerb("Eject") }
        }

        Start-Sleep -Seconds 5
    }

    while ($Loaded = & $LoadedDiscs) {
        Write-Step "Remove the disc or ISO in $($Loaded.Drive -join ', '): BitLocker won't add a PIN while one is in a drive." -TextColor Yellow
        Wait-Host "Press any key once it's out..."
    }

    $Drive  = $env:SystemDrive
    $Volume = Get-BitLockerVolume -MountPoint $Drive

    # BitLocker's cmdlets report failures as non-terminating errors from their own module, which
    # the script's Stop preference doesn't reach: -ErrorAction Stop makes a failure throw, so a
    # BitLocker that didn't turn on isn't reported as on.
    if (-not ($Volume.KeyProtector | Where-Object KeyProtectorType -eq "RecoveryPassword")) {
        Add-BitLockerKeyProtector -MountPoint $Drive -RecoveryPasswordProtector `
            -WarningAction SilentlyContinue -ErrorAction Stop | Out-Null
    }

    if ($Volume.VolumeStatus -eq "FullyDecrypted") {
        # -SkipHardwareTest starts encrypting now instead of after a test reboot
        Enable-BitLocker -MountPoint $Drive -EncryptionMethod XtsAes256 -TpmAndPinProtector -Pin $Pin `
            -SkipHardwareTest -WarningAction SilentlyContinue -ErrorAction Stop | Out-Null
    }
    else {
        if ($Volume.EncryptionMethod -ne "XtsAes256") {
            Write-Step "$Drive\ is already encrypted with $($Volume.EncryptionMethod), not XtsAes256. Decrypt it and run Phase 2 again to change that." -TextColor Yellow
        }

        if (-not ($Volume.KeyProtector | Where-Object KeyProtectorType -eq "TpmPin")) {
            Add-BitLockerKeyProtector -MountPoint $Drive -TpmAndPinProtector -Pin $Pin `
                -WarningAction SilentlyContinue -ErrorAction Stop | Out-Null
        }

        $Volume.KeyProtector | Where-Object KeyProtectorType -eq "Tpm" | ForEach-Object {
            Remove-BitLockerKeyProtector -MountPoint $Drive -KeyProtectorId $_.KeyProtectorId `
                -WarningAction SilentlyContinue -ErrorAction Stop | Out-Null
        }
    }

    $Volume = Get-BitLockerVolume -MountPoint $Drive
    Write-Step "BitLocker: $($Volume.VolumeStatus), $($Volume.EncryptionMethod), protectors: $(($Volume.KeyProtector.KeyProtectorType) -join ', ')." -TextColor Green

    $Volume.KeyProtector | Where-Object KeyProtectorType -eq "RecoveryPassword"
}

function Show-RecoveryPassword {
    <#
    .SYNOPSIS
        Shows the BitLocker recovery password on screen only.

    .DESCRIPTION
        Writes straight to the console, which the transcript does not capture, so the key
        never lands in the log. Waits for Enter so it can be saved somewhere safe, and
        leaves it on screen while the drive encrypts.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]]$Protector
    )

    Write-Section "Save your BitLocker recovery key somewhere safe now." `
        -TextColor Black -BackgroundColor Yellow

    foreach ($Item in $Protector) {
        [Console]::WriteLine("")
        [Console]::WriteLine("  Computer:     $env:COMPUTERNAME")
        [Console]::WriteLine("  Key ID:       $($Item.KeyProtectorId)")
        [Console]::WriteLine("  Recovery key: $($Item.RecoveryPassword)")
    }

    [Console]::WriteLine("")
    Read-Host -Prompt "Press Enter once the recovery key is saved" | Out-Null
}

function Wait-SystemDriveEncryption {
    <#
    .SYNOPSIS
        Waits until BitLocker has finished encrypting the system drive, with a progress bar.

    .DESCRIPTION
        Redraws one progress bar line after each check, straight to the console, so the
        transcript doesn't get a line for every check. Returns once the drive is no longer
        being encrypted: fully encrypted, or stopped (then with a warning), so the reboot
        is never held up forever.
    #>
    [CmdletBinding()]
    param(
        [ValidateRange(1, 600)]
        [int]$IntervalSeconds = 5
    )

    $Drive  = $env:SystemDrive
    $Volume = Get-BitLockerVolume -MountPoint $Drive -ErrorAction Stop

    $BarWidth = 40
    $Filled   = [string][char]0x2588
    $Empty    = [string][char]0x2591
    $Color    = [Console]::ForegroundColor

    [Console]::WriteLine("")

    while ($true) {
        $Percent = [int]$Volume.EncryptionPercentage
        $Done    = [int][math]::Floor($BarWidth * $Percent / 100)

        $Line    = "`r[{0}{1}] {2,3}%   " -f ($Filled * $Done), ($Empty * ($BarWidth - $Done)), $Percent

        [Console]::ForegroundColor = "White"
        [Console]::Write($Line)
        [Console]::ForegroundColor = $Color

        if ([string]$Volume.VolumeStatus -ne "EncryptionInProgress") {
            break
        }

        Start-Sleep -Seconds $IntervalSeconds
        $Volume = Get-BitLockerVolume -MountPoint $Drive -ErrorAction Stop
    }

    [Console]::WriteLine("")

    if ([string]$Volume.VolumeStatus -eq "FullyEncrypted") {
        Write-Section "$Drive\ is fully encrypted." -TextColor Green
    }
    else {
        Write-Section "BitLocker stopped encrypting $Drive\ at $Percent%. It is $($Volume.VolumeStatus). Restarting anyway; it picks up again after the restart." -TextColor Yellow
    }
}

#endregion Functions

#region Prerequisites

Write-Banner
Write-Step "PHASE 2"

Confirm-Admin
Enable-KeepAwake

# Phase 1's auto sign-in got us here; the end of this phase sets the permanent one
Disable-AutoLogon

Write-Section "Checking the Internet connection..."

while (-not (Wait-InternetConnectivity -TimeoutSec 60)) {
    Write-Step "No Internet connection. Plug in Ethernet or pick a Wi-Fi network from the taskbar." -TextColor Yellow
    Wait-Host "Press any key to check again..."
}

Update-WinDotsModule

#endregion Prerequisites

#region Software

Write-Heading "Software"

Write-Section "Checking winget..."

if (-not (Wait-Winget)) {
    Exit-WinDots -Message "winget did not become ready. Sign out and back in to run Phase 2 again."
}

# winget, machine-wide MSI first; else a machine-wide installer of any type; per-user only as
# a last resort. winget picks the user scope when a package offers both, so always pass it.
$Apps = @(
    # nullsoft: winget otherwise prefers its MSIX, then refuses an MSIX for all users
    [pscustomobject]@{ Id = "Bitwarden.Bitwarden";     ExtraArgs = @("--scope", "machine", "--installer-type", "nullsoft") }
    [pscustomobject]@{ Id = "Google.Chrome";           ExtraArgs = @("--scope", "machine") }
    [pscustomobject]@{ Id = "Mozilla.Firefox";         ExtraArgs = @("--scope", "machine") }
    [pscustomobject]@{ Id = "7zip.7zip";               ExtraArgs = @("--scope", "machine", "--installer-type", "wix") }
    [pscustomobject]@{ Id = "VideoLAN.VLC";            ExtraArgs = @("--scope", "machine", "--installer-type", "wix") }
    [pscustomobject]@{ Id = "Audacity.Audacity";       ExtraArgs = @() }
    [pscustomobject]@{ Id = "qBittorrent.qBittorrent"; ExtraArgs = @("--scope", "machine") }
    [pscustomobject]@{ Id = "AutoHotkey.AutoHotkey";   ExtraArgs = @("--scope", "machine") }
    [pscustomobject]@{ Id = "OBSProject.OBSStudio";    ExtraArgs = @("--scope", "machine") }
    [pscustomobject]@{ Id = "topgrade-rs.topgrade";    ExtraArgs = @("--scope", "machine") }
    # Minimal Git: git.exe and Git Credential Manager, no Git Bash, GUI or Explorer menu
    [pscustomobject]@{ Id = "Git.MinGit";              ExtraArgs = @("--scope", "machine") }
    # Per-user: its only all-users installer is an MSIX, which winget can't install for all
    # users ("Device wide install for msix type is not supported in packaged context")
    [pscustomobject]@{ Id = "Anthropic.Claude";        ExtraArgs = @("--scope", "user") }
    # !runcode: its installer opens VSCodium when it finishes, even silent
    [pscustomobject]@{ Id = "VSCodium.VSCodium";       ExtraArgs = @("--scope", "machine", "--custom", "/MERGETASKS=!runcode") }
    [pscustomobject]@{ Id = "Obsidian.Obsidian";       ExtraArgs = @("--scope", "machine") }
)

$Results = Install-WingetApp -App $Apps

Write-Section "AutoHotkey startup script..."
Install-AutoHotkeyScript

Write-Section "topgrade..."
Register-TopgradeTask

Write-Section "Desktop app shortcuts..."
Register-DesktopShortcutTask

Write-Section "NVIDIA driver..."
Install-NvidiaDriver

# Again after Phase 1's: some driver services only appear after the reboot (HP's audio
# analytics) or with the NVIDIA driver just installed (NVWMI)
Write-Section "Turning off driver services nothing here needs..."
Disable-WinDotsDriverService

Write-Section "Removing Store apps that came with the drivers..."
Remove-UnwantedStoreApp

$Failed = @($Results | Where-Object Status -eq "Failed")

#endregion Software

#region Password, BitLocker and auto sign-in

Write-Heading "Account and BitLocker"

# Phase 1 set it; its stored copy is encrypted for this PC, so it can still be read
$Password = Get-WinDotsAccountPassword

if (-not $Password) {
    # Set again, so the PIN, the password and auto sign-in all match
    Write-Section "The stored account password is gone. Type the password you want for $env:USERNAME."
    $Password = Read-WinDotsAccountPassword
    Set-LocalUser -Name $env:USERNAME -Password $Password
    Write-Step "Password set." -TextColor Green
}

Write-Section "Turning on BitLocker (TPM+PIN, PIN = your password)..."

$RecoveryProtectors = $null

try {
    $RecoveryProtectors = @(Enable-SystemDriveBitLocker -Pin $Password)
}
catch {
    Show-Error "Could not turn on BitLocker. Turn it on by hand after the reboot." -ErrorRecord $_
}

if ($RecoveryProtectors) {
    Show-RecoveryPassword -Protector $RecoveryProtectors
}

Write-Section "Turning on automatic sign-in..."
Enable-AutoLogon -Password $Password
$Password = $null

#endregion Password, BitLocker and auto sign-in

#region Complete

Write-Section "Cleaning up..."

Unregister-WinDotsPhase
Remove-WinDotsAccountPassword

Get-ChildItem -Path (Get-WinDotsRoot) -File |
    Where-Object { $_.Name -like "Start-Phase*.ps1" -or $_.Name -eq "Invoke-Bootstrap.ps1" } |
    Remove-Path

Write-Heading "WinDots Complete" -TextColor Green -BorderColor Green

if ($Failed) {
    Write-Section "These apps failed to install; run winget again for them:" -TextColor Yellow
    $Failed | ForEach-Object { Write-Step "- $($_.Id) (exit code $($_.ExitCode))" -TextColor Yellow }
    Write-Step "winget's logs: $env:LOCALAPPDATA\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\DiagOutputDir" -TextColor Yellow
}

if ($RecoveryProtectors) {
    Write-Section "From now on the BitLocker PIN (your password) is asked before Windows starts."
    Write-Section "Waiting for BitLocker to finish encrypting $env:SystemDrive\. The PC restarts by itself when it's done."

    try {
        Wait-SystemDriveEncryption
    }
    catch {
        Show-Error "Could not check BitLocker encryption on $env:SystemDrive\. Restarting anyway." -ErrorRecord $_
    }
}

Write-Section "Restarting..."
Stop-WinDotsLog
Restart-Computer -Force

#endregion Complete
