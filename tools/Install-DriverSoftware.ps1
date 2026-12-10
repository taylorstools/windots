<#
.SYNOPSIS
    Installs packages this PC doesn't have yet from a WinDots driver folder, picked from a
    numbered list.

.DESCRIPTION
    A WinDots install takes a model's drivers and extensions from its driver folder, but of
    the vendors' software components (services and apps) only the few on Start-Phase1.ps1's
    allowlist. This lists every package in the folder that isn't in this PC's driver store,
    software components first, with its class, provider, version and what it was installed
    for on the PC it was exported from. That comes from the folder's Drivers.csv
    (tools/Export-Drivers.ps1); for a folder without one, the class and provider are read
    from each INF.

    Each package picked is added with pnputil /add-driver /install. A package with no
    matching device here is still added to the driver store, which is harmless.

    -DriverFolder defaults to the folder picked during the install
    (ProgramData\WinDots\DriverFolder.txt).

.EXAMPLE
    .\Install-DriverSoftware.ps1

.EXAMPLE
    .\Install-DriverSoftware.ps1 -DriverFolder "\\tower.lan\TaylorNAS\Drivers\HP EliteBook 840 G8"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-09
    Last Updated: 2026-12-09

    Requires an elevated Windows PowerShell 5.1.
#>
#Requires -RunAsAdministrator
param(
    [string]$DriverFolder
)

$ErrorActionPreference = "Stop"

#region Functions

function Get-InfValue {
    # A [Version] value such as Class or Provider; a %Token% value is looked up in [Strings]
    param([string]$Text, [string]$Name)

    if ($Text -notmatch "(?im)^[ \t]*$Name[ \t]*=[ \t]*([^;\r\n]+)") {
        return ""
    }

    $Value = $Matches[1].Trim().Trim('"')

    if ($Value -match '^%(.+)%$') {
        $Token = [regex]::Escape($Matches[1])

        if ($Text -match "(?im)^[ \t]*$Token[ \t]*=[ \t]*`"?([^`";\r\n]*)") {
            $Value = $Matches[1]
        }
    }

    $Value.Trim()
}

function ConvertFrom-Selection {
    # "1,3,5-7" -> 1, 3, 5, 6, 7 (numbers outside 1..Count are dropped)
    param([string]$Text, [int]$Count)

    $Text -split "[,\s]+" | Where-Object { $_ } | ForEach-Object {
        if ($_ -match '^(\d+)-(\d+)$') { [int]$Matches[1]..[int]$Matches[2] }
        elseif ($_ -match '^\d+$') { [int]$_ }
        else { Write-Host "Ignoring '$_'." -ForegroundColor Yellow }
    } | Where-Object { $_ -ge 1 -and $_ -le $Count } | Sort-Object -Unique
}

#endregion Functions

#region Driver folder

if (-not $DriverFolder) {
    $Saved = Join-Path $env:ProgramData "WinDots\DriverFolder.txt"

    if (Test-Path -LiteralPath $Saved) {
        $DriverFolder = (Get-Content -LiteralPath $Saved -TotalCount 1).Trim()
    }
}

if (-not $DriverFolder) {
    throw "No driver folder given, and none was saved during the install. Use -DriverFolder."
}

if (-not (Test-Path -LiteralPath $DriverFolder)) {
    throw "The driver folder $DriverFolder isn't reachable."
}

Write-Host "Driver folder: $DriverFolder"

#endregion Driver folder

#region Packages not installed

$Installed = @(Get-WindowsDriver -Online | ForEach-Object { Split-Path -Path $_.OriginalFileName -Leaf })

$Csv = Join-Path $DriverFolder "Drivers.csv"
$Listed = if (Test-Path -LiteralPath $Csv) {
    Import-Csv -LiteralPath $Csv | Group-Object -Property Inf -AsHashTable -AsString
}

$Packages = @(
    Get-ChildItem -LiteralPath $DriverFolder -Filter "*.inf" -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notin $Installed } |
        ForEach-Object {
            $Entry = if ($Listed -and $Listed.ContainsKey($_.Name)) { @($Listed[$_.Name])[0] }

            if ($Entry) {
                $Class = $Entry.Class; $Provider = $Entry.Provider; $Version = $Entry.Version
                $For = (@($Entry.Devices, $Entry.Services) | Where-Object { $_ }) -join "; "
            }
            else {
                $Text = [System.IO.File]::ReadAllText($_.FullName)
                $Class = Get-InfValue -Text $Text -Name "Class"
                $Provider = Get-InfValue -Text $Text -Name "Provider"
                $Version = ((Get-InfValue -Text $Text -Name "DriverVer") -split ",")[-1].Trim()
                $For = ""
            }

            [pscustomobject]@{
                Inf      = $_.Name
                Class    = $Class
                Provider = $Provider
                Version  = $Version
                For      = $For
                Path     = $_.FullName
            }
        } |
        Sort-Object -Property @{ Expression = { $_.Class -ne "SoftwareComponent" } }, Class, Provider, Inf
)

if (-not $Packages) {
    Write-Host "Every package in the folder is already installed." -ForegroundColor Green
    return
}

$Number = 0
$Packages | ForEach-Object {
    $Number++
    $_ | Select-Object -Property @{ Name = "#"; Expression = { $Number } }, Inf, Class, Provider, Version, For
} | Format-Table -AutoSize -Wrap | Out-Host

#endregion Packages not installed

#region Install

$Picked = @(ConvertFrom-Selection -Text (Read-Host "Numbers to install (for example 1,3,5-7; Enter for none)") -Count $Packages.Count)

if (-not $Picked) {
    Write-Host "Nothing installed."
    return
}

foreach ($Index in $Picked) {
    $Package = $Packages[$Index - 1]
    & pnputil.exe /add-driver $Package.Path /install | Out-Null

    # pnputil: 0 installed, 3010 installed but needs a reboot, 259 no matching device
    switch ($LASTEXITCODE) {
        0       { Write-Host "$($Package.Inf): installed." -ForegroundColor Green }
        3010    { Write-Host "$($Package.Inf): installed; finishes after a restart." -ForegroundColor Green }
        259     { Write-Host "$($Package.Inf): added to the driver store; no device here uses it." }
        default { Write-Host "$($Package.Inf): pnputil exit code $LASTEXITCODE." -ForegroundColor Yellow }
    }
}

#endregion Install
