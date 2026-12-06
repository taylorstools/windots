<#
.SYNOPSIS
    First post-install step. Installs drivers, makes sure the PC is online, then hands
    off to Start-Phase1.ps1 from GitHub.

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
    - checks for an Internet connection and, if there is none, asks for one (Ethernet or
      Wi-Fi from the taskbar) and carries on by itself once the PC is online,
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
    Last Updated: 2026-12-06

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

Write-Section "Checking the Internet connection..."

# A NIC whose driver was just installed can take a few seconds to get a DHCP lease
if (-not (Wait-InternetConnectivity -TimeoutSec 20)) {
    Write-Section "No Internet connection. Connect this PC to the Internet: plug in Ethernet, or pick a" -TextColor Yellow
    Write-Step "Wi-Fi network from the network icon on the taskbar. Setup carries on by itself once it's online." -TextColor Yellow

    while (-not (Test-InternetConnectivity)) {
        Start-Sleep -Seconds 3
    }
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
