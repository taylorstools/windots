<#
.SYNOPSIS
    Phase 2, the last phase. Installs software, then sets the account password, turns on
    BitLocker with the same value as its PIN and permanent auto sign-in, waits for the
    drive to finish encrypting and reboots by itself.

.DESCRIPTION
    Downloaded to ProgramData\WinDots by Register-WinDotsPhase at the end of Phase 1 and
    run by the WinDots Post-Install logon task at the next sign-in.

    Software:
    - winget itself first, to the newest stable release when the image's is older
      (Update-Winget),
    - the Microsoft Store when the image has none (IoT Enterprise LTSC): wsreset -i, waited
      for up to 15 minutes (Install-MicrosoftStore; a note at the end if it fails),
    - the winget apps in $Apps, machine-wide wherever the package offers it,
    - Claude's tray icon off, so closing its window quits it (Disable-ClaudeTrayIcon),
    - AutoHotkey's startup script (postinstall/WinDots.ahk) and its Startup shortcut,
    - topgrade's config (postinstall/topgrade.toml) and its logon + daily task,
    - a task that keeps removing the desktop shortcuts installers add (logon + every 30 min),
    - Quick access pins: Music above Pictures, then C:\, the NAS drive (T:\) and T:\jellyfin
      (Add-QuickAccessPin; the NAS ones only when T: is mapped),
    - when an NVIDIA GPU is present, a trimmed NVIDIA driver, unattended with
      TinyNvidiaUpdateChecker (an error at the end if it fails, saying why when it's a GPU
      with no driver or a low battery; no other way is tried),
    - Phase 1's driver services turned off again, for those that only appear after its
      reboot or with the NVIDIA driver (Disable-WinDotsDriverService),
    - the NVIDIA Control Panel from the Store, when the driver's own request for it hasn't
      installed it (Install-NvidiaControlPanel; a note at the end if it fails),
    - Store apps the drivers pulled in removed (HP System Information, Synaptics' HP
      touchpad app),
    - desktop apps the drivers installed by themselves uninstalled, with their tasks (AMD
      Install Manager, from AMD's graphics driver),
    - the component store cleaned up, superseded versions removed too (DISM
      /StartComponentCleanup /ResetBase), then Disk Cleanup with VRRM Imaging's handlers
      (cleanmgr /sagerun:1), with no time limit (end either in Task Manager if needed),
    - updates to the Microsoft Store's apps started, to finish in the background
      (Start-StoreAppUpdate).

    A winget package whose download no longer matches its manifest's hash (Chrome, between a
    release and the manifest update) is installed anyway, from its manifest with the new hash
    (Install-WingetAppIgnoringHash).

    Then, at the very end, with the account password Phase 1 set (asked for here, and set
    again, only when its stored copy is gone):
    - BitLocker on the system drive: XTS-AES 256, full drive, TPM+PIN with the password as
      the PIN, plus a recovery password, which is shown on screen once and stays there,
      and a Save As dialog, starting in the NAS share, to save it as a text file wherever
      you pick. Encryption starts at once (no hardware test reboot),
    - permanent auto sign-in with the password (BitLocker's PIN is the real gate),
    - the post-install task, the stored password and the phase scripts are removed,
    - once the drive is fully encrypted (or straight away without BitLocker), it suspends
      BitLocker for one restart, so the PC comes up to the desktop without the PIN, and
      reboots with no key press.

.EXAMPLE
    Run automatically by the WinDots Post-Install logon task. To run it again by hand from
    an elevated Windows PowerShell:

    & "$env:ProgramData\WinDots\Start-Phase2.ps1"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-20

    Logs to ProgramData\WinDots\Logs\Phase2 <time>.log. The recovery password is written
    straight to the console (and to its own file, if saved), so it is not in the log.
    Requires Windows PowerShell 5.1, run elevated, as the account post-install set up
    (winget is per-user, not for SYSTEM).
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

function Update-Winget {
    <#
    .SYNOPSIS
        Updates winget (App Installer) to the newest stable release when the installed one
        is older.

    .DESCRIPTION
        The image's App Installer is as old as the ISO, and Store updates aren't waited for.
        winget before 1.29 quits with "internal error" (0x8A150001) and nothing in its log
        whenever it installs from a local manifest, as Install-WingetAppIgnoringHash does:
        removing the download's Internet mark fails (winget-cli PR 6127). Installs the
        release's msixbundle and its dependencies from GitHub for this user. A failure only
        warns, so the apps still install with the winget there is.
    #>
    [CmdletBinding()]
    param()

    $Installed = [version]((& winget.exe --version | Out-String).Trim() -replace '^v', '')
    $Response  = Save-WebFile -Uri "https://api.github.com/repos/microsoft/winget-cli/releases/latest" -Quiet

    if (-not $Response) {
        Write-Step "Could not check for a newer winget; keeping $Installed." -TextColor Yellow
        return
    }

    $Release = $Response.Content | ConvertFrom-Json
    $Latest  = [version]($Release.tag_name -replace '^v', '')

    if ($Installed -ge $Latest) {
        Write-Step "winget $Installed is the newest."
        return
    }

    Write-Step "Updating winget from $Installed to $Latest..."

    # Expand-Archive's and Add-AppxPackage's progress bars stay at the top of the window
    # after they finish, for the rest of the phase; the steps say what is happening
    $ProgressPreference = "SilentlyContinue"

    $Work = Join-Path $env:TEMP "WinDots-Winget"
    Remove-Path -Path $Work

    try {
        $BundleUrl     = ($Release.assets | Where-Object name -like "*.msixbundle" | Select-Object -First 1).browser_download_url
        $DependencyUrl = ($Release.assets | Where-Object name -eq "DesktopAppInstaller_Dependencies.zip").browser_download_url

        $Bundle = if ($BundleUrl) { Save-WebFile -Uri $BundleUrl -DownloadDirectory $Work }
        $Zip    = if ($DependencyUrl) { Save-WebFile -Uri $DependencyUrl -DownloadDirectory $Work }

        if (-not $Bundle -or -not $Zip) {
            throw "The release's files did not download."
        }

        # The zip holds arm64, x64 and x86 folders of VCLibs and the Windows App Runtime
        $Architecture = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" }
        $Expanded     = Join-Path $Work "Dependencies"
        Expand-Archive -LiteralPath $Zip -DestinationPath $Expanded -Force

        $Dependencies = @(Get-ChildItem -LiteralPath (Join-Path $Expanded $Architecture) -Filter "*.appx" -File |
            Select-Object -ExpandProperty FullName)

        Add-AppxPackage -Path $Bundle -DependencyPath $Dependencies -ForceApplicationShutdown -ErrorAction Stop

        Write-Step "winget is now $((& winget.exe --version | Out-String).Trim())."
    }
    catch {
        Write-Step "Could not update winget ($($_.Exception.Message)); keeping $Installed." -TextColor Yellow
    }
    finally {
        Remove-Path -Path $Work
    }
}

function Install-MicrosoftStore {
    <#
    .SYNOPSIS
        Installs the Microsoft Store when the image has none (IoT Enterprise LTSC).

    .DESCRIPTION
        wsreset -i downloads the current Store from Microsoft and installs it in the
        background. Microsoft doesn't document the switch; massgrave gives it as the way to
        add the Store to LTSC 2024. wsreset returns before the install is done, so this
        waits for the Store's package to appear: it may install App Installer too, which
        winget runs from, so it should be done before winget installs anything.

        Returns why the Store wasn't installed, or nothing.
    #>
    [CmdletBinding()]
    param(
        [int]$TimeoutMinutes = 15
    )

    if (Get-AppxPackage -Name "Microsoft.WindowsStore") {
        Write-Step "The Microsoft Store is already installed."
        return
    }

    try {
        Start-Process -FilePath "$env:SystemRoot\System32\wsreset.exe" -ArgumentList "-i" -ErrorAction Stop
    }
    catch {
        return "wsreset -i did not start: $($_.Exception.Message)"
    }

    Write-Step "wsreset -i started; waiting for the Store to install (up to $TimeoutMinutes minutes)..."
    $Deadline = (Get-Date).AddMinutes($TimeoutMinutes)

    while (-not (Get-AppxPackage -Name "Microsoft.WindowsStore")) {
        if ((Get-Date) -gt $Deadline) {
            return "it still wasn't installed after $TimeoutMinutes minutes."
        }
        Start-Sleep -Seconds 10
    }

    Write-Step "The Microsoft Store is installed." -TextColor Green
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

function Remove-UnwantedVendorApp {
    <#
    .SYNOPSIS
        Uninstalls desktop apps that drivers install by themselves, and their scheduled
        tasks.

    .DESCRIPTION
        - AMD Install Manager: AMD's graphics driver (u0206168.inf on the ASUS ProArt PX13)
          installs it while the driver installs, with a daily "Check For Updates" task. It
          only downloads AMD Software; the drivers here come from the driver folder.
    #>
    [CmdletBinding()]
    param(
        # Uninstall DisplayNames of MSI products
        [string[]]$Name = @("AMD Install Manager"),

        # Left behind by an uninstaller, or there without the app
        [string[]]$Task = @("\AMD Install Manager - Check For Updates")
    )

    $UninstallKeys = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*"
    )

    $Removed = @(
        # An MSI product's uninstall key is its product code
        Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -in $Name -and $_.PSChildName -match '^\{[0-9A-Fa-f-]{36}\}$' } |
            ForEach-Object {
                # Started and waited for: msiexec is a GUI program, which & doesn't wait for.
                # 0 removed, 3010 removed but needs a reboot, 1605 already gone
                $Process = Start-Process -FilePath "msiexec.exe" -ArgumentList "/x", $_.PSChildName, "/qn", "/norestart" -Wait -PassThru

                if ($Process.ExitCode -in 0, 3010, 1605) {
                    $_.DisplayName
                }
                else {
                    Write-Step "Could not uninstall $($_.DisplayName): msiexec exit code $($Process.ExitCode)." -TextColor Yellow
                }
            }
    )

    foreach ($FullName in $Task) {
        $TaskPath = $FullName.Substring(0, $FullName.LastIndexOf("\") + 1)
        $TaskName = $FullName.Substring($FullName.LastIndexOf("\") + 1)

        Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue |
            Unregister-ScheduledTask -Confirm:$false
    }

    if ($Removed) {
        Write-Step "Removed: $($Removed -join ', ')."
    }
    else {
        Write-Step "None installed."
    }
}

function Install-NvidiaControlPanel {
    <#
    .SYNOPSIS
        Installs the NVIDIA Control Panel from the Microsoft Store when the driver hasn't
        brought it. Returns why it failed, or nothing.

    .DESCRIPTION
        NVIDIA's driver doesn't install it: its INF asks Windows' device setup to get the
        Store app (NVIDIACorp.NVIDIAControlPanel), which worked on the HP ZBook and never
        happened on the ASUS ProArt PX13 (Dec 2026). Run after Install-NvidiaDriver.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string]$StoreId = "9NF8H0H7WMLT"
    )

    if (Get-AppxPackage -AllUsers -Name "NVIDIACorp.NVIDIAControlPanel" -ErrorAction SilentlyContinue) {
        Write-Step "The NVIDIA Control Panel is already installed."
        return
    }

    & winget.exe install --id $StoreId --exact --source msstore --silent `
        --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Null

    if (Get-AppxPackage -Name "NVIDIACorp.NVIDIAControlPanel" -ErrorAction SilentlyContinue) {
        Write-Step "NVIDIA Control Panel installed." -TextColor Green
        return
    }

    "winget couldn't install it from the Store (exit code $LASTEXITCODE)."
}

function Start-StoreAppUpdate {
    <#
    .SYNOPSIS
        Has the Microsoft Store look for updates to its apps and start them.

    .DESCRIPTION
        Uses the Store's own install manager (AppInstallManager.SearchForAllUpdatesAsync),
        which starts every update it finds; the Store downloads and installs them in the
        background while the rest of the phase runs, Windows Terminal's included (its window
        stays open). VRRM Imaging's MDM bridge (UpdateScanMethod) would need a SYSTEM task;
        this runs as the signed-in user. A failure only warns.
    #>
    [CmdletBinding()]
    param(
        [int]$TimeoutSeconds = 180
    )

    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $null    = [Windows.ApplicationModel.Store.Preview.InstallControl.AppInstallManager, Windows.ApplicationModel.Store.Preview, ContentType = WindowsRuntime]
        $Manager = New-Object -TypeName Windows.ApplicationModel.Store.Preview.InstallControl.AppInstallManager

        # 5.1 can't await a WinRT operation; AsTask turns it into a .NET task
        $AsTask = [System.WindowsRuntimeSystemExtensions].GetMethods() |
            Where-Object { $_.Name -eq "AsTask" -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } |
            Select-Object -First 1

        $ItemType = [System.Collections.Generic.IReadOnlyList[Windows.ApplicationModel.Store.Preview.InstallControl.AppInstallItem]]
        $Search   = $AsTask.MakeGenericMethod($ItemType).Invoke($null, @($Manager.SearchForAllUpdatesAsync()))

        if (-not $Search.Wait($TimeoutSeconds * 1000)) {
            Write-Step "The Store didn't finish looking for updates within $TimeoutSeconds seconds." -TextColor Yellow
            return
        }

        $Started = @($Search.Result)

        if ($Started) {
            Write-Step "The Store is updating $($Started.Count) apps in the background."
        }
        else {
            Write-Step "The Store's apps are up to date."
        }
    }
    catch {
        Write-Step "The Store could not look for updates: $($_.Exception.Message)" -TextColor Yellow
    }
}

function Invoke-ComponentStoreCleanup {
    <#
    .SYNOPSIS
        Cleans up the component store and removes superseded component versions.

    .DESCRIPTION
        DISM /StartComponentCleanup /ResetBase, as VRRM Imaging runs it plus /ResetBase:
        installed updates can't be uninstalled afterwards, which costs nothing without
        Windows Update. No time limit: DISM can be ended in Task Manager, which shows here
        as a non-zero exit code.
    #>
    [CmdletBinding()]
    param()

    # -NoNewWindow shows DISM's progress live in this window
    $Cleanup = Start-Process -FilePath "$env:SystemRoot\System32\dism.exe" `
        -ArgumentList "/Online", "/Cleanup-Image", "/StartComponentCleanup", "/ResetBase" `
        -NoNewWindow -Wait -PassThru

    if ($Cleanup.ExitCode -ne 0) {
        Write-Step "DISM exited with code $($Cleanup.ExitCode)." -TextColor Yellow
    }
    else {
        Write-Step "Component store cleaned up." -TextColor Green
    }
}

function Invoke-DiskCleanup {
    <#
    .SYNOPSIS
        Runs Disk Cleanup with VRRM Imaging's handlers.

    .DESCRIPTION
        cleanmgr /sagerun:1 runs each handler whose StateFlags0001 is 2. Only the handlers
        this build of Windows has get the value, so no empty keys are created for the rest.
        No time limit: cleanmgr can be ended in Task Manager.
    #>
    [CmdletBinding()]
    param()

    $VolumeCaches = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches"

    $Handlers = @(
        "Active Setup Temp Folders"
        "BranchCache"
        "D3D Shader Cache"
        "Delivery Optimization Files"
        "Device Driver Packages"
        "Diagnostic Data Viewer database files"
        "Downloaded Program Files"
        "Internet Cache Files"
        "Language Pack"
        "Memory Dump Files"
        "Old ChkDsk Files"
        "Previous Installations"
        "Recycle Bin"
        "RetailDemo Offline Content"
        "Service Pack Cleanup"
        "Setup Log Files"
        "System error memory dump files"
        "System error minidump files"
        "Temporary Files"
        "Temporary Setup Files"
        "Thumbnail Cache"
        "Update Cleanup"
        "Upgrade Discarded Files"
        "User file versions"
        "Windows Defender"
        "Windows Error Reporting Archive Files"
        "Windows Error Reporting Files"
        "Windows Error Reporting Queue Files"
        "Windows Error Reporting System Archive Files"
        "Windows Error Reporting System Queue Files"
    )

    $Handlers |
        ForEach-Object { Join-Path $VolumeCaches $_ } |
        Where-Object { Test-Path -LiteralPath $_ } |
        ForEach-Object { Set-RegValue -Path $_ -Name "StateFlags0001" -Value 2 -Type DWord }

    $Cleanup = Start-Process -FilePath "$env:SystemRoot\System32\cleanmgr.exe" -ArgumentList "/sagerun:1" -Wait -PassThru

    if ($Cleanup.ExitCode -ne 0) {
        Write-Step "Disk Cleanup exited with code $($Cleanup.ExitCode)." -TextColor Yellow
    }
    else {
        Write-Step "Disk Cleanup finished." -TextColor Green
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

function Disable-ClaudeTrayIcon {
    <#
    .SYNOPSIS
        Turns off the Claude desktop app's tray icon, so closing its window quits it.

    .DESCRIPTION
        Sets the app's menuBarEnabled preference (its Settings, on by default) to false in
        %APPDATA%\Claude\claude_desktop_config.json, where the per-user install winget
        makes keeps its settings. With it off, the app makes no tray icon and quits when
        its main window is closed (read from the app's code, 19.x; not documented). The app
        carries this preference over when it moves its data to a newer install.

        A Claude its installer started is closed first, so it can't save its own copy of
        the file over this one. An existing file is merged into, not replaced.
    #>
    [CmdletBinding()]
    param()

    Get-Process -Name "claude" -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -like "$env:LOCALAPPDATA\AnthropicClaude\*" } |
        Stop-Process -Force -ErrorAction SilentlyContinue

    $Folder = Join-Path $env:APPDATA "Claude"
    $File = Join-Path $Folder "claude_desktop_config.json"
    New-Folder -Path $Folder | Out-Null

    $Json = if (Test-Path -LiteralPath $File -PathType Leaf) { Get-Content -LiteralPath $File -Raw }
    $Config = [pscustomobject]@{}

    if ($Json -and $Json.Trim()) {
        try {
            $Config = $Json | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            Write-Step "Could not read $File ($($_.Exception.Message)); Claude's tray icon stays on." -TextColor Yellow
            return
        }
    }

    if (-not $Config.preferences) {
        $Config | Add-Member -NotePropertyName "preferences" -NotePropertyValue ([pscustomobject]@{}) -Force
    }

    $Config.preferences | Add-Member -NotePropertyName "menuBarEnabled" -NotePropertyValue $false -Force

    [System.IO.File]::WriteAllText($File, ($Config | ConvertTo-Json -Depth 32), (New-Object System.Text.UTF8Encoding($false)))
    Write-Step "Claude's tray icon is off; closing its window quits it."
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

function Add-QuickAccessPin {
    <#
    .SYNOPSIS
        Pins folders to Quick access (Home), in order, below the default pins.

    .DESCRIPTION
        Uses the shell's own Pin to Quick access and Unpin verbs (pintohome,
        unpinfromhome); a new pin goes at the end. Music goes above Pictures first: when
        Pictures comes before it, Pictures and Videos are unpinned and pinned again. A folder
        already pinned is left where it is, and one that isn't there (T: while the NAS can't be
        reached) is skipped with a warning, so the phase stays safe to rerun.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Path
    )

    $Shell = New-Object -ComObject Shell.Application
    $QuickAccess = "shell:::{679f85cb-0220-4080-b29b-5540cc05aab6}"

    function Get-QuickAccessPin {
        @($Shell.Namespace($QuickAccess).Items() | Where-Object { $_.ExtendedProperty("System.Home.IsPinned") })
    }

    function Get-PinnedPath {
        @(Get-QuickAccessPin | ForEach-Object { $_.Path.TrimEnd("\").ToLowerInvariant() })
    }

    $Music = [Environment]::GetFolderPath("MyMusic")
    $Pictures = [Environment]::GetFolderPath("MyPictures")
    $Videos = [Environment]::GetFolderPath("MyVideos")

    $Pinned = Get-PinnedPath
    $PicturesIndex = [array]::IndexOf($Pinned, $Pictures.ToLowerInvariant())

    if ($PicturesIndex -ge 0 -and $PicturesIndex -lt [array]::IndexOf($Pinned, $Music.ToLowerInvariant())) {
        Get-QuickAccessPin | Where-Object { $_.Path -in $Pictures, $Videos } |
            ForEach-Object { $_.InvokeVerb("unpinfromhome") }
        $Pictures, $Videos | ForEach-Object { $Shell.Namespace($_).Self.InvokeVerb("pintohome") }
        Write-Step "Music moved above Pictures."
    }

    foreach ($Folder in $Path) {
        if ((Get-PinnedPath) -contains $Folder.TrimEnd("\").ToLowerInvariant()) {
            Write-Step "$Folder is already pinned."
        }
        elseif (-not (Test-Path -LiteralPath $Folder -PathType Container)) {
            Write-Step "$Folder isn't there; not pinned. Pin it from Explorer later." -TextColor Yellow
        }
        else {
            $Shell.Namespace($Folder).Self.InvokeVerb("pintohome")
            Write-Step "Pinned $Folder."
        }
    }

    Write-Step "Quick access: $((Get-QuickAccessPin | ForEach-Object { $_.Name }) -join ', ')" -TextColor Green
}

function Install-NvidiaDriver {
    <#
    .SYNOPSIS
        Installs the newest NVIDIA driver, trimmed, with TinyNvidiaUpdateChecker and no
        interaction, when an NVIDIA GPU is present. Returns why it failed, or nothing.

    .DESCRIPTION
        Get-NvidiaGpu finds the GPU even without a driver; Phase 1 skipped NVIDIA's drivers
        in the driver folder for this.

        TinyNvidiaUpdateChecker (GPL-3.0, winget Hawaii_Beach.TinyNvidiaUpdateChecker) finds
        the newest driver for the GPU (desktop or notebook), unpacks it with 7-Zip, keeps
        only the components in its config, takes the EULA, telemetry and advertising out
        of NVIDIA's installer and runs it with /s /noreboot. The components match the
        NVCleanstall choices it replaces: the driver, the legacy Control Panel,
        HDMI/DisplayPort audio and PhysX; on notebooks it adds NV Platform Controllers
        (power management) and the USB-C controller driver itself.

        Its config, written here, has every setting it reads: a missing one opens a dialog
        even with --quiet. The GPU's PCI device ID answers its GPU picker, which v1.29.0
        shows even unattended when there are two NVIDIA GPUs.

        It needs 7-Zip, checked first: without it, it quietly runs NVIDIA's full installer,
        NVIDIA App and telemetry included. Its .NET Desktop Runtime is the dependency in
        the package's manifest, checked before it runs (a missing runtime opens a dialog
        that never closes); when this installed the runtime, it uninstalls it afterwards.

        Its exit code isn't trusted either way (NVIDIA's installer can report a restart as a
        failure), so success is an NVIDIA driver on the GPU afterwards.

        With --quiet it prints nothing, its errors included, and every failure is exit code
        1. So the causes known from its source are checked here first: it finds the GPU only
        among display adapters, which a GPU no driver matched at all isn't (Phase 1 installs
        the driver folder's NVIDIA drivers for one), and on battery it won't install at 15%
        or less.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [ValidateSet("grd", "sd")]
        [string]$DriverType = "grd",

        [string]$Components = "Display.Driver, NvCpl, HDAudio, PhysX",

        [int]$TimeoutMinutes = 45,

        # How long the driver must be on the GPU with no installer running before
        # TinyNvidiaUpdateChecker counts as done
        [int]$IdleSeconds = 60
    )

    $NvidiaGpu = Get-NvidiaGpu

    if (-not $NvidiaGpu) {
        Write-Step "No NVIDIA GPU found."
        return
    }

    Write-Step "NVIDIA GPU found: $($NvidiaGpu.Name)"

    if (-not (Get-CimInstance -ClassName Win32_VideoController | Where-Object PNPDeviceID -eq $NvidiaGpu.PNPDeviceID)) {
        return "The GPU has no driver at all, so TinyNvidiaUpdateChecker can't find it, and Phase 1 found no NVIDIA driver for it in the driver folder."
    }

    # BatteryStatus 1: discharging
    $Battery = Get-CimInstance -ClassName Win32_Battery | Where-Object BatteryStatus -eq 1 | Select-Object -First 1

    if ($Battery -and $Battery.EstimatedChargeRemaining -le 15) {
        return "The PC is on battery at $($Battery.EstimatedChargeRemaining)%, and TinyNvidiaUpdateChecker won't install a driver at 15% or less."
    }

    # The places TinyNvidiaUpdateChecker looks for 7-Zip
    $SevenZip = @(
        (Get-ItemProperty -Path "HKLM:\SOFTWARE\7-Zip" -Name "Path" -ErrorAction SilentlyContinue).Path
        Join-Path $env:ProgramFiles "7-Zip"
    ) | Where-Object { $_ -and (Test-Path -LiteralPath (Join-Path $_ "7z.exe") -PathType Leaf) }

    if (-not $SevenZip) {
        return "7-Zip isn't installed, which TinyNvidiaUpdateChecker needs to trim the driver."
    }

    $Work = Join-Path $env:TEMP "WinDots-TinyNvidiaUpdateChecker"
    Remove-Path -Path $Work

    # The package's installer is the app itself (portable); its manifest is saved beside it
    & winget.exe download --id Hawaii_Beach.TinyNvidiaUpdateChecker --exact --source winget --skip-dependencies `
        --download-directory $Work --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Null

    $Exe = Get-ChildItem -LiteralPath $Work -Filter "TinyNvidiaUpdateChecker*.exe" -File -ErrorAction SilentlyContinue |
        Select-Object -First 1

    if ($LASTEXITCODE -ne 0 -or -not $Exe) {
        $Failure = "Could not download TinyNvidiaUpdateChecker (winget exit code $LASTEXITCODE)."
        Remove-Path -Path $Work
        return $Failure
    }

    $Runtime = Get-ChildItem -LiteralPath $Work -Filter "*.yaml" -File |
        Select-String -Pattern 'Microsoft\.DotNet\.DesktopRuntime\.(\d+)' |
        Select-Object -First 1

    $RuntimeAdded = $false

    if ($Runtime) {
        $RuntimeId = $Runtime.Matches[0].Value
        $RuntimeMajor = $Runtime.Matches[0].Groups[1].Value
        $RuntimeDir = Join-Path $env:ProgramFiles "dotnet\shared\Microsoft.WindowsDesktop.App"
        $RuntimeFilter = "$RuntimeMajor.*"

        if (-not (Get-ChildItem -LiteralPath $RuntimeDir -Directory -Filter $RuntimeFilter -ErrorAction SilentlyContinue)) {
            Write-Step "Installing the .NET $RuntimeMajor Desktop Runtime for now (TinyNvidiaUpdateChecker runs on it)..."

            & winget.exe install --id $RuntimeId --exact --source winget --silent `
                --accept-package-agreements --accept-source-agreements --disable-interactivity | Out-Null

            if (-not (Get-ChildItem -LiteralPath $RuntimeDir -Directory -Filter $RuntimeFilter -ErrorAction SilentlyContinue)) {
                $Failure = "Could not install the .NET $RuntimeMajor Desktop Runtime (winget exit code $LASTEXITCODE)."
                Remove-Path -Path $Work
                return $Failure
            }

            $RuntimeAdded = $true
        }
    }

    $GpuDeviceId = [regex]::Match($NvidiaGpu.PNPDeviceID, "DEV_([0-9A-Fa-f]{4})").Groups[1].Value
    $GpuSetting = if ($GpuDeviceId) { "`r`n    <add key=`"GPU ID`" value=`"$GpuDeviceId`" />" } else { "" }

    $Config = Join-Path $Work "app.config"
    $ConfigXml = @"
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <appSettings>
    <add key="Check for Updates" value="false" />
    <add key="Minimal install" value="true" />
    <add key="Minimal install components" value="$Components" />
    <add key="Driver type" value="$DriverType" />
    <add key="Use Experimental Metadata" value="false" />$GpuSetting
  </appSettings>
</configuration>
"@
    [System.IO.File]::WriteAllText($Config, $ConfigXml, (New-Object System.Text.UTF8Encoding($false)))

    # With its driver, the GPU's video controller is named NVIDIA ...; without, "Microsoft
    # Basic Display Adapter". Nothing when there's no NVIDIA driver.
    $GetDriverVersion = {
        Get-CimInstance -ClassName Win32_VideoController |
            Where-Object { $_.PNPDeviceID -like "PCI\VEN_10DE*" -and $_.Name -like "NVIDIA*" } |
            Select-Object -First 1 -ExpandProperty DriverVersion
    }

    $VersionBefore = & $GetDriverVersion

    Write-Step "Downloading and installing the driver with TinyNvidiaUpdateChecker (no window; a few minutes)..."

    $Process = Start-Process -FilePath $Exe.FullName -PassThru `
        -ArgumentList "--quiet", "--confirm-dl", "--noprompt", "`"--config-override=$Config`""

    # Read once so 5.1 keeps the exit code after the process ends
    $null = $Process.Handle

    # v1.29.0 can stay running after NVIDIA's installer has finished, with nothing left to do
    # (HP ZBook, Dec 2026: driver on the GPU, no child process, still running after 20
    # minutes). So once a new driver version is on the GPU and it has started nothing for
    # IdleSeconds, it is stopped. A new version, not just a driver: the GPU can already have
    # the driver folder's (Phase 1), and downloading an update to it looks the same.
    $Deadline  = (Get-Date).AddMinutes($TimeoutMinutes)
    $IdleSince = $null

    while (-not $Process.WaitForExit(5000)) {
        if ((Get-Date) -ge $Deadline) {
            Write-Step "TinyNvidiaUpdateChecker still hadn't finished after $TimeoutMinutes minutes; stopping it." -TextColor Yellow
            Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue
            $Process.WaitForExit(30000) | Out-Null
            break
        }

        $Installing = Get-CimInstance -ClassName Win32_Process -Filter "ParentProcessId = $($Process.Id) AND Name <> 'conhost.exe'"
        $Version    = & $GetDriverVersion

        if ($Installing -or -not $Version -or $Version -eq $VersionBefore) {
            $IdleSince = $null
        }
        elseif (-not $IdleSince) {
            $IdleSince = Get-Date
        }
        elseif (((Get-Date) - $IdleSince).TotalSeconds -ge $IdleSeconds) {
            Write-Step "The driver is installed, but TinyNvidiaUpdateChecker didn't exit; stopping it."
            Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue
            $Process.WaitForExit(30000) | Out-Null
            break
        }
    }

    $ExitCode = $Process.ExitCode
    Remove-Path -Path $Work

    if ($RuntimeAdded) {
        Write-Step "Uninstalling the .NET $RuntimeMajor Desktop Runtime again..."

        & winget.exe uninstall --id $RuntimeId --exact --source winget --silent `
            --accept-source-agreements --disable-interactivity | Out-Null

        if ($LASTEXITCODE -ne 0) {
            Write-Step "Could not uninstall the .NET $RuntimeMajor Desktop Runtime (winget exit code $LASTEXITCODE)." -TextColor Yellow
        }
    }

    # With its driver, the GPU's video controller is named NVIDIA ...; without, "Microsoft
    # Basic Display Adapter"
    $Driver = Get-CimInstance -ClassName Win32_VideoController |
        Where-Object { $_.PNPDeviceID -like "PCI\VEN_10DE*" -and $_.Name -like "NVIDIA*" } |
        Select-Object -First 1

    if (-not $Driver) {
        return "TinyNvidiaUpdateChecker didn't install a driver (exit code $ExitCode)."
    }

    # The same version as before: usually the one Phase 1 installed from the driver folder
    if ($Driver.DriverVersion -ne $VersionBefore) {
        Write-Step "NVIDIA driver $($Driver.DriverVersion) installed." -TextColor Green
    }
    elseif ($ExitCode -eq 0) {
        Write-Step "NVIDIA driver $($Driver.DriverVersion) is already the newest." -TextColor Green
    }
    else {
        Write-Step "TinyNvidiaUpdateChecker didn't update NVIDIA driver $($Driver.DriverVersion) (exit code $ExitCode); it stays." -TextColor Yellow
    }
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

function Save-RecoveryPasswordFile {
    <#
    .SYNOPSIS
        Asks where to save the BitLocker recovery key, in a Save As dialog, and saves it
        there as a text file.

    .DESCRIPTION
        The dialog opens in InitialFolder (the NAS share) when it can be reached, otherwise
        in Documents, with the file name "<PC name> BitLocker Recovery Key <key ID>
        <MM-dd-yyyy>.txt" (the key ID without its braces, the date it's saved, and the PC
        name as Setup set it, TaylorPC, not the upper-case COMPUTERNAME). The file holds the
        computer name, model, serial and each key with its ID. Windows signs in to the NAS
        with this account's password, as the NAS task does. If the file can't be written,
        the dialog opens again. Returns the path it saved to, or nothing when the dialog was
        cancelled. Needs an STA thread, which powershell.exe 5.1 uses by default.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [object[]]$Protector,

        [string]$InitialFolder = "\\tower.lan\TaylorNAS"
    )

    Add-Type -AssemblyName System.Windows.Forms

    $Model  = (Get-CimInstance -ClassName Win32_ComputerSystem).Model
    $Serial = (Get-CimInstance -ClassName Win32_BIOS).SerialNumber

    # The host name keeps the case Setup was given (TaylorPC); COMPUTERNAME is upper case
    $ComputerName = (Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters" -Name "Hostname" -ErrorAction SilentlyContinue).Hostname

    if (-not $ComputerName) { $ComputerName = $env:COMPUTERNAME }

    $Keys = $Protector | ForEach-Object {
        "Key ID:       $($_.KeyProtectorId)`r`nRecovery key: $($_.RecoveryPassword)"
    }

    $Text = @"
BitLocker recovery key

Computer:     $ComputerName
Model:        $Model
Serial:       $Serial
Drive:        $env:SystemDrive
Saved:        $(Get-Date -Format "yyyy-MM-dd HH:mm")

$($Keys -join "`r`n`r`n")

The BitLocker recovery screen shows the start of the key ID: use the key whose ID matches.
"@

    $StartFolder = if (Test-Path -LiteralPath $InitialFolder) { $InitialFolder } else { [Environment]::GetFolderPath("MyDocuments") }

    $Owner  = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true }
    $Dialog = New-Object System.Windows.Forms.SaveFileDialog -Property @{
        Title            = "Save the BitLocker recovery key"
        InitialDirectory = $StartFolder
        FileName         = "$ComputerName BitLocker Recovery Key $($Protector[0].KeyProtectorId.Trim('{}')) $(Get-Date -Format 'MM-dd-yyyy').txt" -replace '[\\/:*?"<>|]', ""
        Filter           = "Text files (*.txt)|*.txt"
        DefaultExt       = "txt"
    }

    try {
        while ($Dialog.ShowDialog($Owner) -eq [System.Windows.Forms.DialogResult]::OK) {
            try {
                [System.IO.File]::WriteAllText($Dialog.FileName, ($Text -replace "\r?\n", "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
                return $Dialog.FileName
            }
            catch {
                Write-Step "Could not save $($Dialog.FileName): $($_.Exception.Message)" -TextColor Yellow
            }
        }
    }
    finally {
        $Dialog.Dispose()
        $Owner.Dispose()
    }
}

function Show-RecoveryPassword {
    <#
    .SYNOPSIS
        Shows the BitLocker recovery password, then a Save As dialog for it.

    .DESCRIPTION
        Writes straight to the console, which the transcript does not capture, so the key
        never lands in the log. Then opens a Save As dialog (Save-RecoveryPasswordFile),
        starting in the NAS share, to save it as a text file wherever you pick. When it's
        cancelled, it waits for Enter so the key can be written down. The key stays on
        screen while the drive encrypts.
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
    Write-Step "Pick where to save it as a text file, or cancel to write it down instead."

    $Saved = Save-RecoveryPasswordFile -Protector $Protector

    if ($Saved) {
        Write-Step "Saved: $Saved" -TextColor Green
        return
    }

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

    # [Console]::Write encodes with the code page this PowerShell started with; a tool that
    # switched the console to another one since (UTF-8) turns the blocks into "?" boxes.
    # Setting the encoding sets the console's code page to match. Only the bar's look
    # depends on it, so a failure doesn't stop the wait.
    try {
        [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    }
    catch {
        Write-Step "Could not set the console to UTF-8; the progress bar may show ? boxes." -TextColor Yellow
    }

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

Update-Winget

Write-Section "Microsoft Store..."
$StoreFailure = Install-MicrosoftStore

if ($StoreFailure) {
    Write-Step "The Microsoft Store was not installed: $StoreFailure" -TextColor Yellow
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

Write-Section "Claude: no tray icon, closing its window quits it..."
Disable-ClaudeTrayIcon

Write-Section "AutoHotkey startup script..."
Install-AutoHotkeyScript

Write-Section "topgrade..."
Register-TopgradeTask

Write-Section "Desktop app shortcuts..."
Register-DesktopShortcutTask

# After the winget installs, so the NAS task (every 30 s from sign-in) has mapped T: if the
# NAS answers
Write-Section "Quick access pins..."
try {
    Add-QuickAccessPin -Path "C:\", "T:\", "T:\jellyfin"
}
catch {
    Write-Step "Could not pin to Quick access: $($_.Exception.Message)" -TextColor Yellow
}

Write-Section "NVIDIA driver..."
$NvidiaFailure = Install-NvidiaDriver

if ($NvidiaFailure) {
    Write-Step "The NVIDIA driver was not installed: $NvidiaFailure" -TextColor Red
}
elseif (Get-NvidiaGpu) {
    Write-Section "NVIDIA Control Panel..."
    $NvidiaPanelFailure = Install-NvidiaControlPanel

    if ($NvidiaPanelFailure) {
        Write-Step "The NVIDIA Control Panel was not installed: $NvidiaPanelFailure" -TextColor Yellow
    }
}

# Again after Phase 1's: some driver services only appear after the reboot (HP's audio
# analytics) or with the NVIDIA driver just installed (NVWMI)
Write-Section "Turning off driver services nothing here needs..."
Disable-WinDotsDriverService

Write-Section "Removing Store apps that came with the drivers..."
Remove-UnwantedStoreApp

Write-Section "Removing desktop apps that came with the drivers..."
Remove-UnwantedVendorApp

# Last of the software steps, but before the Store updates start: Disk Cleanup's Delivery
# Optimization handler would empty the cache their downloads use
Write-Section "Cleaning up the Windows component store..."
Invoke-ComponentStoreCleanup

Write-Section "Running Disk Cleanup..."
Invoke-DiskCleanup

# After winget's last use (the NVIDIA step): the Store updates App Installer too
Write-Section "Starting Microsoft Store app updates..."
Start-StoreAppUpdate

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

if ($NvidiaFailure) {
    Write-Section "The NVIDIA driver was not installed; install it by hand. $NvidiaFailure" -TextColor Red
}

if ($NvidiaPanelFailure) {
    Write-Section "The NVIDIA Control Panel was not installed: $NvidiaPanelFailure Get it from the Microsoft Store." -TextColor Yellow
}

if ($StoreFailure) {
    Write-Section "The Microsoft Store was not installed: $StoreFailure Run wsreset -i from an elevated PowerShell to try again." -TextColor Yellow
}

if ($Failed) {
    Write-Section "These apps failed to install; run winget again for them:" -TextColor Yellow
    $Failed | ForEach-Object { Write-Step "- $($_.Id) (exit code $($_.ExitCode))" -TextColor Yellow }
    Write-Step "winget's logs: $env:LOCALAPPDATA\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\DiagOutputDir" -TextColor Yellow
}

if ($RecoveryProtectors) {
    Write-Section "The restart after this one skips the BitLocker PIN; from then on the PIN (your password) is asked before Windows starts."
    Write-Section "Waiting for BitLocker to finish encrypting $env:SystemDrive\. The PC restarts by itself when it's done."

    try {
        Wait-SystemDriveEncryption
    }
    catch {
        Show-Error "Could not check BitLocker encryption on $env:SystemDrive\. Restarting anyway." -ErrorRecord $_
    }

    # So the PC comes up to the desktop by itself after this restart; Windows resumes
    # BitLocker once it has started. Out-Null: the volume it returns holds the recovery
    # password, which the log would keep.
    try {
        Suspend-BitLocker -MountPoint $env:SystemDrive -RebootCount 1 -ErrorAction Stop | Out-Null
        Write-Step "BitLocker suspended for this restart."
    }
    catch {
        Show-Error "Could not suspend BitLocker; the restart will ask for the PIN." -ErrorRecord $_
    }
}

Write-Section "Restarting..."
Stop-WinDotsLog
Restart-Computer -Force

#endregion Complete
