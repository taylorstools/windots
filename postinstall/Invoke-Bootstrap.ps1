<#
.SYNOPSIS
    First post-install step. Installs drivers, connects Wi-Fi and waits for the network,
    then hands off to Start-Phase1.ps1 from GitHub.

.DESCRIPTION
    The one post-install script that is baked into the image: New-WinDotsISO.ps1 downloads
    it with WinDots.psm1 into ProgramData\WinDots, because it runs before there is a
    network. The first-logon command in autounattend.xml registers and starts the
    \WinDots\WinDots Post-Install logon task, which opens this in Windows Terminal once the
    desktop is up.

    In order, it:
    - locks ProgramData\WinDots down to SYSTEM and Administrators,
    - encrypts the account password startnet.cmd staged in plain text and deletes it,
    - offers to install drivers from a folder (pnputil), so Wi-Fi and Ethernet work,
    - adds the Wi-Fi profile from the credentials startnet.cmd staged, then deletes them,
    - waits for an Internet connection,
    - updates WinDots.psm1 from GitHub and runs postinstall/Start-Phase1.ps1 in this scope.

    Keep it small and stable: changing it means rebuilding the ISO. Everything that can
    wait for the network belongs in Start-Phase1.ps1.

.EXAMPLE
    Run automatically by the WinDots Post-Install logon task. To run it again by hand
    from an elevated Windows PowerShell:

    & "$env:ProgramData\WinDots\Invoke-Bootstrap.ps1"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-04

    Logs to ProgramData\WinDots\Logs\Phase1 <time>.log. Requires Windows PowerShell 5.1,
    run elevated.
#>

$ErrorActionPreference = "Stop"
$Host.UI.RawUI.WindowTitle = "WinDots - Phase 1"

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

# Start-Phase1.ps1 runs in this scope, so this log and this trap cover it as well
Start-WinDotsLog -Name "Phase1"

trap {
    if (Get-Command -Name Exit-WinDots -ErrorAction SilentlyContinue) {
        Exit-WinDots -ErrorRecord $_
    }

    break
}

#endregion Logging

#region Functions

function Install-DriverFolder {
    <#
    .SYNOPSIS
        Asks for a folder of INF drivers and installs every one that matches this PC.

    .DESCRIPTION
        On a PC with an NVIDIA GPU, Phase 2 installs its driver with NVCleanstall, so the
        folder's NVIDIA drivers (Test-NvidiaDriverInf) are skipped and the rest are added
        one INF at a time. Otherwise one pnputil call adds the whole folder.
    #>
    [CmdletBinding()]
    param()

    Write-Section "Windows Update is removed, so drivers come from a folder you pick: this model's"
    Write-Step "harvested driver folder (on a USB stick, or the NAS if Ethernet already works)."

    if (-not (Read-YesNo "Install drivers from a folder?" -Default Yes)) {
        return
    }

    $Folder = Get-FolderPicker -Description "Select the folder containing this PC's drivers"

    if (-not $Folder) {
        Write-Step "No folder selected; skipping drivers." -TextColor Yellow
        return
    }

    $Infs   = @(Get-ChildItem -LiteralPath $Folder -Filter "*.inf" -File -Recurse -ErrorAction SilentlyContinue)
    $Nvidia = @()

    if (Get-NvidiaGpu) {
        $Nvidia = @($Infs | Where-Object { Test-NvidiaDriverInf -Path $_.FullName })
    }

    if (-not $Nvidia) {
        Write-Section "Installing drivers from $Folder..."

        & pnputil.exe /add-driver (Join-Path $Folder "*.inf") /subdirs /install
        $ExitCodes = @($LASTEXITCODE)
    }
    else {
        Write-Step "NVIDIA GPU found: Phase 2 installs its driver with NVCleanstall, so these are skipped:" -TextColor Yellow
        $Nvidia | ForEach-Object { Write-Step "- $($_.FullName.Substring($Folder.Length).TrimStart('\'))" -TextColor Yellow }

        $Infs = @($Infs | Where-Object { $_.FullName -notin $Nvidia.FullName })

        Write-Section "Installing $($Infs.Count) drivers from $Folder..."

        $ExitCodes = @(
            foreach ($Inf in $Infs) {
                & pnputil.exe /add-driver $Inf.FullName /install
                $LASTEXITCODE
            }
        )
    }

    # pnputil: 0 installed, 3010 installed but needs a reboot, 259 nothing matched this PC
    $Failed = @($ExitCodes | Where-Object { $_ -notin 0, 3010, 259 })

    if ($Failed) {
        Write-Step "pnputil reported errors ($(($Failed | Select-Object -Unique) -join ', ')); check the output above." -TextColor Yellow
    }
    elseif ($ExitCodes -contains 3010) {
        Write-Step "Drivers installed; some finish at the reboot at the end of this phase." -TextColor Green
    }
    elseif ($ExitCodes -contains 0) {
        Write-Step "Drivers installed." -TextColor Green
    }
    else {
        Write-Step "No driver in that folder matched this PC's hardware." -TextColor Yellow
    }
}

function Connect-StagedWiFi {
    <#
    .SYNOPSIS
        Adds a Wi-Fi profile from the credentials startnet.cmd staged, then deletes them.

    .DESCRIPTION
        The files sit on the disk before BitLocker is on, so they are deleted whether or
        not the connection works, and straight away when there is no Wi-Fi adapter. The
        profile is for all users and connects automatically. WPA2-Personal is tried
        first, then WPA3-Personal for networks that only offer WPA3.
    #>
    [CmdletBinding()]
    param()

    $Folder = Join-Path (Get-WinDotsRoot) "WiFi"

    if (-not (Test-Path -LiteralPath (Join-Path $Folder "SSID.txt") -PathType Leaf)) {
        return
    }

    try {
        # Written by cmd in WinPE in the OEM code page, with a trailing line break
        $OemEncoding = [System.Text.Encoding]::GetEncoding(437)
        $Ssid = [System.IO.File]::ReadAllText((Join-Path $Folder "SSID.txt"), $OemEncoding).TrimEnd("`r", "`n")
        $Key  = [System.IO.File]::ReadAllText((Join-Path $Folder "Password.txt"), $OemEncoding).TrimEnd("`r", "`n")

        $Adapter = Get-NetAdapter -ErrorAction SilentlyContinue |
            Where-Object PhysicalMediaType -eq "Native 802.11" |
            Select-Object -First 1

        if (-not $Adapter) {
            Write-Section "No Wi-Fi adapter found (no driver?). Deleting the staged Wi-Fi credentials." -TextColor Yellow
            return
        }

        $ProfilePath = Join-Path $Folder "Profile.xml"
        $SsidXml     = [System.Security.SecurityElement]::Escape($Ssid)
        $KeyXml      = [System.Security.SecurityElement]::Escape($Key)

        foreach ($Authentication in "WPA2PSK", "WPA3SAE") {
            Write-Section "Connecting to Wi-Fi network `"$Ssid`" ($Authentication)..."

            @"
<?xml version="1.0"?>
<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1">
    <name>$SsidXml</name>
    <SSIDConfig>
        <SSID>
            <name>$SsidXml</name>
        </SSID>
    </SSIDConfig>
    <connectionType>ESS</connectionType>
    <connectionMode>auto</connectionMode>
    <MSM>
        <security>
            <authEncryption>
                <authentication>$Authentication</authentication>
                <encryption>AES</encryption>
                <useOneX>false</useOneX>
            </authEncryption>
            <sharedKey>
                <keyType>passPhrase</keyType>
                <protected>false</protected>
                <keyMaterial>$KeyXml</keyMaterial>
            </sharedKey>
        </security>
    </MSM>
</WLANProfile>
"@ | Set-Content -LiteralPath $ProfilePath -Encoding UTF8

            & netsh.exe wlan add profile "filename=$ProfilePath" user=all | Out-Null

            if ($LASTEXITCODE -ne 0) {
                Write-Step "netsh could not add the Wi-Fi profile (exit code $LASTEXITCODE)." -TextColor Yellow
                continue
            }

            # The profile connects by itself when the network is in range; this just hurries it
            & netsh.exe wlan connect "name=$Ssid" | Out-Null

            if (Wait-InternetConnectivity -TimeoutSec 30) {
                Write-Step "Connected to `"$Ssid`"." -TextColor Green
                return
            }
        }

        Write-Step "Could not get online through `"$Ssid`". The profile stays, in case the network is just out of range." -TextColor Yellow
    }
    finally {
        $Key = $null
        Remove-Path -Path $Folder
    }
}

#endregion Functions

#region Prerequisites

Write-Banner
Write-Heading "WinDots Post-Install - Phase 1"

Confirm-Admin

# WinDots runs scripts from here elevated, so only SYSTEM and Administrators may change them
Protect-WinDotsFolder -Path (Get-WinDotsRoot)

# The answer file's one-time auto sign-in is used up; Start-Phase1.ps1 re-arms it before rebooting
Disable-AutoLogon

if (-not (Protect-WinDotsAccountPassword)) {
    Write-Section "No account password was staged from WinPE. Phase 2 will ask for it at the end." -TextColor Yellow
}

#endregion Prerequisites

#region Drivers

Write-Heading "Drivers"
Install-DriverFolder

#endregion Drivers

#region Network

Write-Heading "Network"

Connect-StagedWiFi

Write-Section "Checking the Internet connection..."

while (-not (Wait-InternetConnectivity -TimeoutSec 60)) {
    Write-Step "No Internet connection. Plug in Ethernet or pick a Wi-Fi network from the taskbar." -TextColor Yellow
    Wait-Host "Press any key to check again..."
}

Write-Step "Online." -TextColor Green

# The hardware clock is read as UTC from now on (RealTimeIsUniversal), so it can be hours
# out until Windows Time syncs; HTTPS downloads need it close
& {
    $ErrorActionPreference = "Continue"
    Start-Service -Name "W32Time" -ErrorAction SilentlyContinue
    & w32tm.exe /resync /force 2>&1 | Out-Null
}

#endregion Network

#region Start Phase 1

Update-WinDotsModule

if (-not (Invoke-GitHubScript -File "postinstall/Start-Phase1.ps1")) {
    Exit-WinDots -Message "Could not download Start-Phase1.ps1 from GitHub."
}

#endregion Start Phase 1
