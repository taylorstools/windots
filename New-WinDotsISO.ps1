<#
.SYNOPSIS
    Creates a new WinDots Windows 11 ISO file.

.DESCRIPTION
    Asks user to select their NTLite Windows 11 ISO (Pro or IoT Enterprise LTSC). From
    there, performs modifications to the image to convert it to a WinDots ISO:

    - install.wim: default app associations, the offline registry settings in
      iso/WinDots.reg (SOFTWARE, SYSTEM and Default user hives) with a record of what it
      replaced (ProgramData\WinDots\RegBaseline.xml), the taskbar layout, the
      Start pins (iso/start2.bin), and
      the first-logon bootstrap (WinDots.psm1 and postinstall/Invoke-Bootstrap.ps1 in
      ProgramData\WinDots), which runs before there is a network.
    - boot.wim: setup.exe renamed to setup-windots.exe, startnet.cmd swapped in.
    - ISO: the answer file template as \WinDots\autounattend.xml, with the LTSC product
      key removed for any other edition and the generic Pro key added for Pro.

    Once complete, exports a new ISO to user's Desktop.

.EXAMPLE
    Script is meant to be called like:

    iwr -useb https://raw.githubusercontent.com/taylorstools/windots/main/New-WinDotsISO.ps1 |
        iex

.NOTES
    Author      : taylorstools
    Created     : 2025-11-11
    Last Updated: 2026-12-14
#>

$ErrorActionPreference = "Stop"

#region Import WinDots Module

function Import-GitHubModule {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string[]]$Files
    )

    $BaseUrl = "https://raw.githubusercontent.com/taylorstools/windots/main"

    foreach ($File in $Files) {
        $ModuleName = [System.IO.Path]::GetFileNameWithoutExtension($File)
        $Uri        = "$BaseUrl/$File"

        try {
            $Content = (Invoke-WebRequest -Uri $Uri `
                                          -UseBasicParsing).Content
        }
        catch {
            throw "Failed to download ${File}: $($_.Exception.Message)"
        }

        New-Module -Name $ModuleName -ScriptBlock ([ScriptBlock]::Create($Content)) |
            Import-Module -Force -Global
    }
}

Import-GitHubModule -Files @("WinDots.psm1")

#endregion Import WinDots Module

#region Get WinDots Commit

# The main commit this build starts from, for the end of the ISO name. Left off when
# GitHub's API can't be reached; without signing in it allows 60 requests an hour.
try {
    $Commit = (Invoke-RestMethod -Uri "https://api.github.com/repos/taylorstools/windots/git/ref/heads/main" `
                                 -UseBasicParsing).object.sha.Substring(0, 7)
}
catch {
    $Commit = $null
    Write-Step "Could not get the WinDots commit from GitHub; the ISO name will go without it." -TextColor Yellow
}

#endregion Get WinDots Commit

#region Functions

function Import-OfflineRegistry {
    <#
    .SYNOPSIS
        Imports iso/WinDots.reg into a mounted image's SOFTWARE, SYSTEM and Default user hives.

    .DESCRIPTION
        Loads the three offline hives, rewrites every key in the .reg file to point at them
        (HKLM\SOFTWARE, HKLM\SYSTEM\CurrentControlSet and HKCU), and runs reg import on the
        rewritten copy. Any other root stops the build, so nothing lands in the build host's
        own registry.

        First it records what the image had, to BaselinePath (Export-Clixml): each value
        the file sets or deletes (its type and data, or that it had none), each key a
        [-Key] line deletes (exported with reg export) and each key the import creates.
        Keys are recorded as the file writes them. Phase 1 uses the record to put back
        whatever main's copy of WinDots.reg has dropped since the build.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ImageRoot,

        [Parameter(Mandatory)]
        [string]$RegFile,

        [Parameter(Mandatory)]
        [string]$WorkDirectory,

        [Parameter(Mandatory)]
        [string]$BaselinePath
    )

    $Suffix       = [Guid]::NewGuid()
    $SoftwareHive = "WINDOTS-SOFTWARE-$Suffix"
    $SystemHive   = "WINDOTS-SYSTEM-$Suffix"
    $UserHive     = "WINDOTS-DEFAULTUSER-$Suffix"
    $Mounted      = [System.Collections.Generic.List[string]]::new()

    try {
        Mount-RegistryHive -Name $SoftwareHive -FilePath "$ImageRoot\Windows\System32\Config\SOFTWARE" | Out-Null
        $Mounted.Add($SoftwareHive)

        Mount-RegistryHive -Name $SystemHive -FilePath "$ImageRoot\Windows\System32\Config\SYSTEM" | Out-Null
        $Mounted.Add($SystemHive)

        Mount-RegistryHive -Name $UserHive -FilePath "$ImageRoot\Users\Default\NTUSER.DAT" | Out-Null
        $Mounted.Add($UserHive)

        # CurrentControlSet only exists on a running system
        $Current    = (Get-ItemProperty -Path "HKLM:\$SystemHive\Select" -Name "Current").Current
        $ControlSet = "ControlSet{0:D3}" -f $Current

        # A key as the .reg file writes it, as the mounted hives have it
        $ToOfflineKey = {
            param([string]$Key)

            switch -Regex ($Key) {
                '^HKEY_LOCAL_MACHINE\\SOFTWARE(\\.+)?$'                  { "HKEY_LOCAL_MACHINE\$SoftwareHive$($Matches[1])"; break }
                '^HKEY_LOCAL_MACHINE\\SYSTEM\\CurrentControlSet(\\.+)?$' { "HKEY_LOCAL_MACHINE\$SystemHive\$ControlSet$($Matches[1])"; break }
                '^HKEY_CURRENT_USER(\\.+)?$'                             { "HKEY_LOCAL_MACHINE\$UserHive$($Matches[1])"; break }
                default { throw "WinDots.reg key [$Key] is not under HKLM\SOFTWARE, HKLM\SYSTEM\CurrentControlSet or HKCU." }
            }
        }

        # Read-only; $null when the image doesn't have the key
        $OpenOfflineKey = {
            param([string]$Key)

            [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(((& $ToOfflineKey $Key) -replace '^HKEY_LOCAL_MACHINE\\', ""))
        }

        #region Record what the image has

        $Entries = @(ConvertFrom-RegFile -Path $RegFile)
        $Seen    = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

        $Values = foreach ($Entry in $Entries) {
            # Value names can hold a backslash; a line break can't be in either
            if ($null -eq $Entry.Name -or -not $Seen.Add("$($Entry.Key)`n$($Entry.Name)")) {
                continue
            }

            $Existed = $false
            $Kind    = $null
            $Data    = $null
            $Handle  = & $OpenOfflineKey $Entry.Key

            if ($Handle) {
                try {
                    if ($Handle.GetValueNames() -contains $Entry.Name) {
                        $Existed = $true
                        $Kind    = $Handle.GetValueKind($Entry.Name).ToString()
                        $Data    = $Handle.GetValue($Entry.Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                    }
                }
                finally {
                    $Handle.Dispose()
                }
            }

            [pscustomobject]@{
                Key     = $Entry.Key
                Name    = $Entry.Name
                Existed = $Existed
                Kind    = $Kind
                Data    = $Data
            }
        }

        # Each key the import creates, parents included
        $CreatedKeys = $Entries |
            Where-Object { $null -eq $_.Name -and -not $_.Delete } |
            ForEach-Object {
                $Key = $_.Key

                while ($Key.Contains("\")) {
                    $Handle = & $OpenOfflineKey $Key

                    if ($Handle) {
                        $Handle.Dispose()
                        break
                    }

                    $Key
                    $Key = $Key.Substring(0, $Key.LastIndexOf("\"))
                }
            } |
            Sort-Object -Unique

        $DeletedKeys = $Entries |
            Where-Object { $null -eq $_.Name -and $_.Delete } |
            ForEach-Object {
                $Key        = $_.Key
                $OfflineKey = & $ToOfflineKey $Key
                $Export     = $null
                $Handle     = & $OpenOfflineKey $Key

                if ($Handle) {
                    $Handle.Dispose()
                    $ExportFile = Join-Path $WorkDirectory "WinDots-baseline-export.reg"

                    $Output = & {
                        $ErrorActionPreference = "Continue"
                        & reg.exe export $OfflineKey $ExportFile /y 2>&1
                    }

                    if ($LASTEXITCODE -ne 0) {
                        throw "reg export of [$Key] failed (exit code $LASTEXITCODE). $($Output -join ' ')"
                    }

                    # Back to the key as the .reg file writes it
                    $Export = [string[]](Get-Content -LiteralPath $ExportFile | ForEach-Object {
                        if ($_.StartsWith("[$OfflineKey", [StringComparison]::OrdinalIgnoreCase)) {
                            "[$Key" + $_.Substring($OfflineKey.Length + 1)
                        }
                        else {
                            $_
                        }
                    })
                }

                [pscustomobject]@{
                    Key    = $Key
                    Export = $Export
                }
            }

        $Baseline = [pscustomobject]@{
            Values      = @($Values)
            CreatedKeys = @($CreatedKeys)
            DeletedKeys = @($DeletedKeys)
        }

        #endregion Record what the image has

        $Rewritten = Get-Content -LiteralPath $RegFile | ForEach-Object {
            if ($_ -match '^\[(-?)(.+)\]\s*$') {
                $Delete = $Matches[1]
                $NewKey = & $ToOfflineKey $Matches[2]

                "[$Delete$NewKey]"
            }
            else {
                $_
            }
        }

        # reg import reads UTF-16 LE with a BOM, which is what -Encoding Unicode writes
        $ImportFile = Join-Path $WorkDirectory "WinDots-offline.reg"
        $Rewritten | Set-Content -LiteralPath $ImportFile -Encoding Unicode

        # reg.exe writes even its success message to stderr, so the call runs at Continue
        $Output = & {
            $ErrorActionPreference = "Continue"
            & reg.exe import $ImportFile 2>&1
        }

        if ($LASTEXITCODE -ne 0) {
            throw "reg import of WinDots.reg failed (exit code $LASTEXITCODE). $($Output -join ' ')"
        }

        # Depth 5 keeps multi-string data and the exported lines as arrays
        $Baseline | Export-Clixml -LiteralPath $BaselinePath -Depth 5
    }
    finally {
        # -NoFail so a stuck hive does not replace the in-flight exception; the image
        # dismount that follows reports it if one is really stuck
        foreach ($Hive in $Mounted) {
            Dismount-RegistryHive -Name $Hive -NoFail
        }
    }
}

#endregion Functions

#region Requirements

Clear-Host
$Host.UI.RawUI.WindowTitle = "WinDots ISO Creation"
Write-Banner
Write-Heading "ISO Creation"

Write-Section "Checking requirements..."

# Check running as admin
Confirm-Admin

$SevenZipPath = $null
$SevenZipCandidates = @(
    "$env:ProgramFiles\7-Zip\7z.exe",
    "${env:ProgramFiles(x86)}\7-Zip\7z.exe"
)

foreach ($Path in $SevenZipCandidates) {
    if (Test-Path -Path $Path -PathType Leaf) {
        $SevenZipPath = $Path
        break
    }
}

# Extracted ISO + exported wim + mounted image + output ISO all live on the system drive
$RequiredFreeGB = 30
$FreeGB = [math]::Round(
    (Get-PSDrive -Name $env:SystemDrive.TrimEnd(":")).Free / 1GB, 1
)

$Requirements = @(
    @{
        Name   = "7-Zip"
        Met    = [bool]$SevenZipPath
        Detail = "Install 7-Zip from https://www.7-zip.org and re-run."
    },
    @{
        Name   = "Free disk space on $env:SystemDrive\"
        Met    = $FreeGB -ge $RequiredFreeGB
        Detail = "Need roughly $RequiredFreeGB GB; only $FreeGB GB available."
    }
)

$Missing = $Requirements | Where-Object { -not $_.Met }

if ($Missing) {
    Show-Error "Your PC does not meet the requirements to build a WinDots ISO:"
    $Missing | ForEach-Object {
        Write-Step "- $($_.Name): $($_.Detail)"
    }

    exit 1
}

#endregion Requirements

#region User Input

Write-Section "Select your NTLite Windows 11 .ISO file..." -TextColor Black -BackgroundColor Yellow
Start-Sleep 2

$WindowsISO = $null
do {
    $WindowsISO = Get-FilePicker -Filter "ISO Files (*.iso)|*.iso"

    if ($WindowsISO) {
        Write-Step "Selected Windows 11 ISO file: $WindowsISO"
    }
    else {
        $ISOProceed = Read-YesNo -Prompt "No file selected. Do you want to try again?" -Default "Yes"

        if (-not $ISOProceed) {
            Show-Error "No Windows 11 ISO file selected."
            exit 1
        }
    }
} while (-not $WindowsISO)

#endregion User Input

#region Workspace Setup

Write-Section "Cleaning up any stale mounted images..."

Get-WindowsImage -Mounted |
    Where-Object { $_.Path -like "$env:SystemDrive\ScratchDir-*" } |
    ForEach-Object {
        Write-Step "Discarding stale mount at $($_.Path)..." -TextColor Yellow
        Dismount-WindowsImage -Path $_.Path -Discard -ErrorAction SilentlyContinue | Out-Null
    }

Clear-WindowsCorruptMountPoint | Out-Null

# Remove leftover scratch directories from previous failed runs
Get-ChildItem -Path "$env:SystemDrive\" -Directory -Filter "ScratchDir-*" `
    -ErrorAction SilentlyContinue |
        ForEach-Object {
            $StalePath = $_.FullName

            try {
                Remove-Path -Path $StalePath
            }
            catch {
                # Usually a file still locked by a previous run; not fatal, so warn and move on
                Write-Step "Could not remove stale scratch directory ${StalePath}: $($_.Exception.Message)" `
                    -TextColor Yellow
            }
        }

Write-Section "Creating scratch directories..."

$ScratchDir = "$env:SystemDrive\ScratchDir-$([Guid]::NewGuid())"
New-Folder -Path $ScratchDir | Out-Null

# For extracted Windows .iso file
$ExtractedISO = New-Folder -Path "$ScratchDir\Extracted"

# For mounted Windows install.wim
$Workspace = New-Folder -Path "$ScratchDir\Workspace"

# For mounted Windows boot.wim
$BootWorkspace = New-Folder -Path "$ScratchDir\BootWorkspace"

Write-Section "Extracting Windows ISO to scratch directory..."

& {
    $ErrorActionPreference = "Continue"
    & $SevenZipPath x $WindowsISO "-o$ExtractedISO" -y 2>&1 | Out-Null
}

if ($LASTEXITCODE -ne 0) {
    Show-Error "7-Zip failed to extract the ISO (exit code $LASTEXITCODE)."
    exit 1
}

#endregion Workspace Setup

#region Check Install.wim Indexes

if (Test-Path -Path "$ExtractedISO\sources\install.wim") {
    $Wim = "install.wim"
}
elseif (Test-Path -Path "$ExtractedISO\sources\install.esd") {
    $Wim = "install.esd"
}
else {
    Show-Error "No install.wim or install.esd found in `"sources`" folder in extracted ISO."
    exit 1
}

$ImagePath = "$ExtractedISO\sources\$Wim"
$Images = @(Get-WindowsImage -ImagePath $ImagePath)

# NTLite's "trim editions" leaves one index, which is used whatever its name. Only an
# untrimmed image is filtered, to the editions WinDots supports.
$Edition = if ($Images.Count -eq 1) {
    $Images[0]
}
else {
    $Images |
        Where-Object { $_.ImageName -match '^Windows 11 (Pro|IoT Enterprise LTSC)$' } |
        Select-Object -First 1
}

if (-not $Edition) {
    Show-Error "Windows 11 ISO has no Windows 11 Pro or IoT Enterprise LTSC index."
    $Images | ForEach-Object { Write-Step "- Index $($_.ImageIndex): $($_.ImageName)" }
    exit 1
}

$Index       = $Edition.ImageIndex
$EditionName = $Edition.ImageName

Write-Section "Using index ${Index}: $EditionName"

# ESDs cannot be mounted
if ($Images.Count -gt 1 -or $Wim -eq "install.esd") {
    Write-Section "Exporting the $EditionName index to a mountable install.wim..."

    $TempPath = "$ExtractedISO\sources\export.wim"
    $NewPath  = "$ExtractedISO\sources\install.wim"

    try {
        Remove-Path -Path $TempPath

        Export-WindowsImage -SourceImagePath $ImagePath `
                            -SourceIndex $Index `
                            -DestinationImagePath $TempPath `
                            -CompressionType Max `
                            -CheckIntegrity

        Remove-Path -Path $ImagePath
        Move-Item -Path $TempPath -Destination $NewPath -Force

        $ImagePath = $NewPath
    }
    catch {
        Show-Error "Failed to export the $EditionName edition: $($_.Exception.Message)"
        exit 1
    }
}

# Get build info for naming resulting ISO
$OS = Get-WindowsImage -ImagePath $ImagePath -Index 1
$OSBuild = "$($OS.ImageName) $($OS.Version)"

# Only IoT Enterprise LTSC gets the product key in autounattend.xml
$IsLTSC = $OS.ImageName -match "LTSC"

#endregion Check Install.wim Indexes

#region Mount Install.wim and Make Changes

Write-Section "Mounting the Windows wim..."
Mount-WindowsImage -ImagePath $ImagePath -Index 1 -Path $Workspace | Out-Null

# Track commit state so the finally block only discards a still-mounted image
$InstallCommitted = $false
$InstallError     = $null

try {
    Write-Section "Applying default app associations..."

    # Copy default apps XML
    $AppAssociationsXml = Save-GitHubFile -Files @("iso/AppAssociations.xml") `
        -DownloadDirectory $ScratchDir

    if (-not $AppAssociationsXml) {
        throw "Failed to download AppAssociations.xml."
    }

    # DISM fails on an empty file, so an empty repo copy just skips this step
    if ((Get-Item -LiteralPath $AppAssociationsXml).Length -gt 0) {
        & dism.exe "/Image:$Workspace" "/Import-DefaultAppAssociations:$AppAssociationsXml"

        if ($LASTEXITCODE -ne 0) {
            throw "Failed to import default app associations (exit code $LASTEXITCODE)."
        }
    }
    else {
        Write-Step "iso/AppAssociations.xml is empty; no default app associations imported." -TextColor Yellow
    }

    Write-Section "Importing offline registry settings..."

    $WinDotsReg = Save-GitHubFile -Files @("iso/WinDots.reg") -DownloadDirectory $ScratchDir

    if (-not $WinDotsReg) {
        throw "Failed to download WinDots.reg."
    }

    # The record of what the import replaced goes with the bootstrap; Phase 1 reads it
    $WinDotsFolder = New-Folder -Path "$Workspace\ProgramData\WinDots"

    Import-OfflineRegistry -ImageRoot $Workspace -RegFile $WinDotsReg -WorkDirectory $ScratchDir `
        -BaselinePath (Join-Path $WinDotsFolder "RegBaseline.xml")

    Write-Section "Applying the taskbar layout to the default user profile..."

    $ShellFolder = New-Folder -Path "$Workspace\Users\Default\AppData\Local\Microsoft\Windows\Shell"
    $TaskbarLayout = Save-GitHubFile -Files @("iso/TaskbarLayout.xml") -DownloadDirectory $ScratchDir

    if (-not $TaskbarLayout) {
        throw "Failed to download TaskbarLayout.xml."
    }

    Copy-Item -LiteralPath $TaskbarLayout -Destination (Join-Path $ShellFolder "LayoutModification.xml") -Force

    # Start reads its pins from start2.bin in the profile's StartMenuExperienceHost package
    # folder; a new profile starts with the Default profile's copy. There's no way to write
    # one: it's copied from a PC whose Start is pinned the way it should be.
    Write-Section "Applying the Start pins to the default user profile..."

    $StartFolder = New-Folder -Path "$Workspace\Users\Default\AppData\Local\Packages\Microsoft.Windows.StartMenuExperienceHost_cw5n1h2txyewy\LocalState"
    $StartPins   = Save-GitHubFile -Files @("iso/start2.bin") -DownloadDirectory $StartFolder

    if (-not $StartPins) {
        Write-Step "Could not download iso/start2.bin; Start keeps Microsoft's default pins." -TextColor Yellow
    }

    # The one part of post-install that is baked in: it runs at first logon, before there
    # is a network, then updates the module and fetches everything else from GitHub
    Write-Section "Adding the WinDots post-install bootstrap..."

    $Bootstrap = Save-GitHubFile -Files @("WinDots.psm1", "postinstall/Invoke-Bootstrap.ps1") `
        -DownloadDirectory $WinDotsFolder

    if (@($Bootstrap).Count -ne 2) {
        throw "Failed to download WinDots.psm1 and Invoke-Bootstrap.ps1."
    }

    Write-Section "Cleaning up miscellaneous C:\ folders on wim..."
    Remove-SystemDrivePath -Drive $Workspace

    Write-Section "Saving changes and unmounting Windows wim..."
    Dismount-WindowsImage -Path $Workspace -Save | Out-Null
    $InstallCommitted = $true
}
catch {
    $InstallError = $_
}
finally {
    if (-not $InstallCommitted) {
        Write-Step "Discarding changes and unmounting install.wim..." -TextColor Yellow
        Dismount-WindowsImage -Path $Workspace -Discard -ErrorAction SilentlyContinue | Out-Null
    }
}

if ($InstallError) {
    Show-Error "Failed while modifying install.wim." -ErrorRecord $InstallError
    exit 1
}

Remove-Path $Workspace

#endregion Mount Install.wim and Make Changes

#region Check Boot.wim Indexes

$BootPath = "$ExtractedISO\sources\boot.wim"

if (-not (Test-Path -Path $BootPath -PathType Leaf)) {
    Show-Error "No boot.wim found in `"sources`" folder in extracted ISO."
    exit 1
}

$BootImages = @(Get-WindowsImage -ImagePath $BootPath)

$BootIndex = $BootImages |
    Where-Object { $_.ImageName -like "*Microsoft Windows Setup*" } |
    Select-Object -ExpandProperty ImageIndex -First 1

if (-not $BootIndex) {
    Show-Error "Windows ISO boot.wim does not contain a Windows Setup index."
    exit 1
}

# Trim the WinPE index so only the bootable Setup index remains
if ($BootImages.Count -gt 1) {
    Write-Section "Exporting the Windows Setup index to a new boot.wim..."

    $BootTempPath = "$ExtractedISO\sources\bootexport.wim"

    try {
        Remove-Path -Path $BootTempPath

        Export-WindowsImage -SourceImagePath $BootPath `
                            -SourceIndex $BootIndex `
                            -DestinationImagePath $BootTempPath `
                            -CompressionType Max `
                            -CheckIntegrity `
                            -SetBootable

        Remove-Path -Path $BootPath
        Move-Item -Path $BootTempPath -Destination $BootPath -Force
    }
    catch {
        Show-Error "Failed to export the Windows Setup index: $($_.Exception.Message)"
        exit 1
    }
}

#endregion Check Boot.wim Indexes

#region Mount Boot.wim and Make Changes

Write-Section "Mounting boot.wim..."
Mount-WindowsImage -ImagePath $BootPath -Index 1 -Path $BootWorkspace | Out-Null

$BootCommitted = $false
$BootError     = $null

try {
    Write-Section "Renaming setup.exe within boot.wim..."

    $SetupExe = "$BootWorkspace\setup.exe"

    if (-not (Test-Path -LiteralPath $SetupExe -PathType Leaf)) {
        throw "boot.wim does not contain setup.exe at its root. Is this a Windows Setup image?"
    }

    Rename-Item -Path $SetupExe -NewName "setup-windots.exe"

    Write-Section "Downloading startnet.cmd script from repo to boot.wim..."
    Remove-Path "$BootWorkspace\Windows\System32\startnet.cmd"

    $StartNet = Save-GitHubFile -Files @("iso/startnet.cmd") `
        -DownloadDirectory "$BootWorkspace\Windows\System32"

    if (-not $StartNet) {
        throw "Failed to download startnet.cmd."
    }

    Write-Section "Saving changes and unmounting modified boot.wim..."
    Dismount-WindowsImage -Path $BootWorkspace -Save | Out-Null
    $BootCommitted = $true
}
catch {
    $BootError = $_
}
finally {
    if (-not $BootCommitted) {
        Write-Step "Discarding changes and unmounting boot.wim..." -TextColor Yellow
        Dismount-WindowsImage -Path $BootWorkspace -Discard -ErrorAction SilentlyContinue | Out-Null
    }
}

if ($BootError) {
    Show-Error "Failed while modifying boot.wim." -ErrorRecord $BootError
    exit 1
}

Remove-Path $BootWorkspace

#endregion Mount Boot.wim and Make Changes

#region Make ISO Changes

Write-Section "Adding the answer file template..."

# A root autounattend.xml would be picked up by Setup on its own; startnet.cmd passes the
# filled-in copy of \WinDots\autounattend.xml instead, so nothing may sit at the root
Remove-Path -Path "$ExtractedISO\autounattend.xml"

$AutounattendXml = Save-GitHubFile -Files @("iso/autounattend.xml") `
    -DownloadDirectory "$ExtractedISO\WinDots"

if (-not $AutounattendXml) {
    Show-Error "Failed to download autounattend.xml into extracted ISO."
    exit 1
}

if (-not $IsLTSC) {
    # The IoT Enterprise LTSC key would fail Setup on any other edition; Pro activates
    # from the PC's digital licence or firmware key instead
    $Content = [System.IO.File]::ReadAllText($AutounattendXml)
    $Content = $Content -replace '(?m)^[ \t]*<!-- IoT Enterprise LTSC key[^\r\n]*\r?\n', '' `
                        -replace '(?m)^[ \t]*<ProductKey>[A-Z0-9-]+</ProductKey>[ \t]*\r?\n', ''

    if ($OS.ImageName -eq "Windows 11 Pro") {
        # Microsoft's public generic Pro key: picks the edition, so a firmware Home key
        # can't stop Setup with "the product key does not match", and activates nothing
        # by itself
        $Content = $Content -replace '<Key></Key>', '<Key>VK7JG-NPHTM-C97JM-9MPGT-3V66T</Key>'
    }

    try {
        $null = [xml]$Content
    }
    catch {
        Show-Error "autounattend.xml no longer parses after changing the product keys." -ErrorRecord $_
        exit 1
    }

    # UTF-8 without BOM, as startnet.cmd reads it line by line
    [System.IO.File]::WriteAllText($AutounattendXml, $Content)
    Write-Step "Removed the LTSC product key for $($OS.ImageName)."

    if ($OS.ImageName -eq "Windows 11 Pro") {
        Write-Step "Added the generic Windows 11 Pro key for Setup."
    }
}

#endregion Make ISO Changes

#region Create ISO

$Oscdimg = Save-GitHubFile -Files @("iso/oscdimg.exe") -DownloadDirectory $ScratchDir

if (-not $Oscdimg) {
    Show-Error "Failed to download oscdimg.exe from GitHub repo."
    exit 1
}

$OutputDirectory = [Environment]::GetFolderPath("Desktop")
if (-not $OutputDirectory) {
    $OutputDirectory = "$env:USERPROFILE\Desktop"
}

$Date = Get-Date -Format "MM-dd-yy"

# ImageName comes from the wim metadata, so strip anything illegal in a file name
$InvalidChars = [RegEx]::Escape(-join [System.IO.Path]::GetInvalidFileNameChars())
$IsoName = (@("WinDots", $OSBuild, $Date, $Commit) | Where-Object { $_ }) -join " " -replace "[$InvalidChars]", "-"

$IsoPath = Join-Path $OutputDirectory "$IsoName.iso"
$Counter = 2

# Construct a different ISO path if file already exists
while (Test-Path -LiteralPath $IsoPath) {
    $IsoPath = Join-Path $OutputDirectory "$IsoName $Counter.iso"
    $Counter++
}

$BootFiles = @(
    "$ExtractedISO\boot\etfsboot.com",
    "$ExtractedISO\efi\microsoft\boot\efisys.bin"
)

$MissingBootFiles = $BootFiles | Where-Object { -not (Test-Path -Path $_ -PathType Leaf) }

if ($MissingBootFiles) {
    Show-Error "The extracted ISO is missing required boot files:"
    $MissingBootFiles | ForEach-Object { Write-Step "- $_" }
    exit 1
}

$BootData = "2#p0,e,b$($BootFiles[0])#pEF,e,b$($BootFiles[1])"

Write-Section "Creating ISO..."
& $Oscdimg -m -o -u2 -udfver102 "-bootdata:$BootData" "$ExtractedISO" "$IsoPath"

if ($LASTEXITCODE -ne 0) {
    Show-Error "oscdimg failed with exit code $LASTEXITCODE."
    exit 1
}

Write-Section "WinDots ISO successfully created at path:"
Write-Step "$IsoPath"

Write-Section "Cleaning up..."
Remove-Path $ScratchDir

Write-Heading -TextColor Green -BorderColor Green "DONE"

#endregion Create ISO