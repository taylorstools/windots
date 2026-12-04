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

    Outputs one object per driver with pnputil's exit code.

.EXAMPLE
    .\Export-Drivers.ps1 -DriverRoot "\\tower.local\TaylorNAS\Drivers"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-03

    Requires an elevated Windows PowerShell 5.1.
#>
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

        [pscustomobject]@{
            Driver   = $_.Driver
            Class    = $_.ClassName
            Provider = $_.ProviderName
            Version  = $_.Version
            ExitCode = $LASTEXITCODE
        }
    }
