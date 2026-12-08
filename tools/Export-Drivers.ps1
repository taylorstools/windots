<#
.SYNOPSIS
    Exports this PC's third-party drivers to <DriverRoot>\<Model> for WinDots installs.

.DESCRIPTION
    Run on a machine that has every driver installed (via HPIA, a normal Windows install
    with Windows Update, or the OEM's support page). Each third-party driver package is
    exported with pnputil into a folder per device class. Point the driver prompt at the
    model's folder at the first logon of a WinDots install.

    NVIDIA is skipped (NVCleanstall handles it). Review the SoftwareComponent folder
    before keeping it: those INFs install OEM services and pull companion apps. Keep only
    what a device needs to work.

    Outputs one object per driver with pnputil's exit code, then a summary line.

.EXAMPLE
    .\Export-Drivers.ps1 -DriverRoot "\\tower.lan\TaylorNAS\Drivers"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-07

    Requires an elevated Windows PowerShell 5.1: Get-WindowsDriver -Online refuses to run
    otherwise.
#>
#Requires -RunAsAdministrator
param(
    [Parameter(Mandatory)]
    [string]$DriverRoot
)

$ErrorActionPreference = "Stop"

# The model name becomes a folder name, so anything a path can't hold is replaced
$Model = (Get-CimInstance -ClassName Win32_ComputerSystem).Model.Trim()
$InvalidChars = [RegEx]::Escape(-join [System.IO.Path]::GetInvalidFileNameChars())
$Destination = Join-Path -Path $DriverRoot -ChildPath ($Model -replace "[$InvalidChars]", "-")

Write-Host "Exporting third-party drivers to $Destination..."

$Results = @(
    Get-WindowsDriver -Online |
        Where-Object { $_.ProviderName -notmatch "NVIDIA" } |
        ForEach-Object {
            $Target = Join-Path -Path $Destination -ChildPath "$($_.ClassName)\$(Split-Path -Path $_.OriginalFileName -Leaf)"

            # pnputil exports nothing (exit code 3, path not found) into a folder that doesn't exist
            New-Item -Path $Target -ItemType Directory -Force | Out-Null
            & pnputil.exe /export-driver $_.Driver $Target | Out-Null

            [pscustomobject]@{
                Driver   = $_.Driver
                Class    = $_.ClassName
                Provider = $_.ProviderName
                Version  = $_.Version
                ExitCode = $LASTEXITCODE
            }
        }
)

$Results

$Failed = @($Results | Where-Object ExitCode -ne 0)
$Color  = if ($Failed) { "Yellow" } else { "Green" }
Write-Host "Exported $($Results.Count - $Failed.Count) of $($Results.Count) driver(s) to $Destination." -ForegroundColor $Color
