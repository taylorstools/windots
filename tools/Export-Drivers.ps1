<#
.SYNOPSIS
    Exports this PC's third-party drivers to <DriverRoot>\<Model> for WinDots installs.

.DESCRIPTION
    Run on a machine that has every driver installed (via HPIA, a normal Windows install
    with Windows Update, or the OEM's support page). Every third-party driver package is
    exported with pnputil into <Class>\<INF name>, NVIDIA's and the vendors' software
    components included: the folder holds everything the model might need, and WinDots
    decides what to install from it. Export to the USB you install from (any folder on it,
    e.g. V:\Drivers on a Ventoy USB) and Phase 1 finds the model's folder by itself; it
    only asks for a folder when it finds none.

    - Invoke-Bootstrap.ps1 installs the drivers and extensions (not NVIDIA's on a PC with an
      NVIDIA GPU: Phase 2 installs that driver; Phase 1 installs NVIDIA's from the folder
      only when the GPU has no driver at all, for Phase 2 to update).
    - Start-Phase1.ps1 installs only the software components on its allowlist.
    - tools/Install-DriverSoftware.ps1 installs any other package from the folder by hand.

    Drivers.csv in the model's folder lists every package: INF, class, provider, version,
    the devices it was installed for and the services it runs, for Install-DriverSoftware.ps1.

    Outputs one object per driver with pnputil's exit code, then a summary line.

.EXAMPLE
    .\Export-Drivers.ps1 -DriverRoot "V:\Drivers"

    .\Export-Drivers.ps1 -DriverRoot "\\tower.lan\TaylorNAS\Drivers"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-18

    Requires an elevated Windows PowerShell 5.1: Get-WindowsDriver -Online refuses to run
    otherwise.
#>
#Requires -RunAsAdministrator
param(
    [Parameter(Mandatory)]
    [string]$DriverRoot
)

$ErrorActionPreference = "Stop"

# The model name becomes a folder name, so anything a path can't hold is replaced. Must match
# Find-DriverFolder in Invoke-Bootstrap.ps1, which looks for this folder at install time.
$Model = (Get-CimInstance -ClassName Win32_ComputerSystem).Model.Trim()
$InvalidChars = [RegEx]::Escape(-join [System.IO.Path]::GetInvalidFileNameChars())
$Destination = Join-Path -Path $DriverRoot -ChildPath ($Model -replace "[$InvalidChars]", "-")

Write-Host "Exporting third-party drivers to $Destination..."

# For Drivers.csv: the devices each package (oemNN.inf) is installed for, and every service,
# matched to a package by the driver store folder it runs from (<inf name>_amd64_<hash>)
$Devices = Get-CimInstance -ClassName Win32_PnPSignedDriver |
    Where-Object { $_.InfName -like "oem*.inf" -and $_.DeviceName } |
    Group-Object -Property InfName -AsHashTable -AsString
$Services = @(Get-CimInstance -ClassName Win32_Service | Where-Object PathName)

$Results = @(
    Get-WindowsDriver -Online |
        ForEach-Object {
            $Inf = Split-Path -Path $_.OriginalFileName -Leaf
            $Folder = "$($_.ClassName)\$Inf"
            $Target = Join-Path -Path $Destination -ChildPath $Folder

            # pnputil exports nothing (exit code 3, path not found) into a folder that doesn't exist
            New-Item -Path $Target -ItemType Directory -Force | Out-Null
            & pnputil.exe /export-driver $_.Driver $Target | Out-Null
            $ExitCode = $LASTEXITCODE

            $DeviceNames = if ($Devices -and $Devices.ContainsKey($_.Driver)) {
                @($Devices[$_.Driver].DeviceName | Sort-Object -Unique)
            }
            $ServiceNames = @($Services | Where-Object { $_.PathName -like "*\$($Inf)_*" } | Select-Object -ExpandProperty Name)

            [pscustomobject]@{
                Inf      = $Inf
                Class    = $_.ClassName
                Provider = $_.ProviderName
                Version  = $_.Version
                Devices  = $DeviceNames -join "; "
                Services = $ServiceNames -join "; "
                Folder   = $Folder
                Driver   = $_.Driver
                ExitCode = $ExitCode
            }
        }
)

$Results | Select-Object -Property Inf, Class, Provider, Version, Devices, Services, Folder |
    Sort-Object -Property Class, Inf |
    Export-Csv -Path (Join-Path -Path $Destination -ChildPath "Drivers.csv") -NoTypeInformation -Encoding UTF8

$Results | Select-Object -Property Driver, Inf, Class, Provider, Version, ExitCode

$Failed = @($Results | Where-Object ExitCode -ne 0)
$Color  = if ($Failed) { "Yellow" } else { "Green" }
Write-Host "Exported $($Results.Count - $Failed.Count) of $($Results.Count) driver(s) to $Destination, listed in Drivers.csv." -ForegroundColor $Color
