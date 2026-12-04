<#
.SYNOPSIS
    Deletes older versions of third-party driver packages, keeping the newest of each.

.DESCRIPTION
    On-demand maintenance (e.g. after GPU driver updates; old NVIDIA packages are ~1 GB
    each), not part of post-install. Groups third-party packages by original INF name and
    provider, keeps the newest version in each group and deletes only the older ones. No
    /force, so a package still in use is skipped. Never touches inbox drivers:
    Get-WindowsDriver -Online without -All returns only oem*.inf packages.

    Supports -WhatIf to list what would be removed.

.EXAMPLE
    .\Remove-SupersededDrivers.ps1 -WhatIf

.EXAMPLE
    .\Remove-SupersededDrivers.ps1

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-03

    Requires an elevated Windows PowerShell 5.1. Replaces Cleanup_DriverStore_Folder.bat,
    which deleted every unused third-party driver.
#>
[CmdletBinding(SupportsShouldProcess)]
param()

$OldDrivers = Get-WindowsDriver -Online |
    Group-Object -Property { Split-Path -Path $_.OriginalFileName -Leaf }, ProviderName |
    Where-Object { $_.Count -gt 1 } |
    ForEach-Object {
        $_.Group |
            Sort-Object -Property { [version]$_.Version } -Descending |
            Select-Object -Skip 1
    }

foreach ($Driver in $OldDrivers) {
    $Label = "$($Driver.Driver) ($($Driver.ProviderName) $($Driver.Version), $(Split-Path -Path $Driver.OriginalFileName -Leaf))"

    if (-not $PSCmdlet.ShouldProcess($Label, "Delete driver package")) {
        continue
    }

    & pnputil.exe /delete-driver $Driver.Driver | Out-Null

    [pscustomobject]@{
        Driver   = $Driver.Driver
        Provider = $Driver.ProviderName
        Version  = $Driver.Version
        Removed  = $LASTEXITCODE -eq 0
        ExitCode = $LASTEXITCODE
    }
}
