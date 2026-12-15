#region Web

function Save-WebFile {
    <#
    .SYNOPSIS
        Downloads a file or fetches a URL with retry logic.

    .DESCRIPTION
        Wraps Invoke-WebRequest with a timeout and retries. 4xx responses
        fail immediately; transient failures retry up to MaxAttempts.
        Returns the saved file path when a DownloadDirectory is given,
        otherwise returns the web response. -Quiet returns nothing on
        failure without showing an error, for probes that are expected to
        fail.

    .EXAMPLE
        Save-WebFile -Uri $Url -DownloadDirectory "C:\Temp"
    #>
    param (
        [Parameter(Mandatory)]
        [uri]$Uri,
        [hashtable]$Headers,
        [string]$DownloadDirectory,
        [int]$TimeoutSec = 300,
        [int]$MaxAttempts = 5,
        [switch]$Quiet
    )

    $FileName = [uri]::UnescapeDataString([System.IO.Path]::GetFileName($Uri.AbsolutePath))

    $IWRParams = @{
        Uri             = $Uri
        UseBasicParsing = $true
        TimeoutSec      = $TimeoutSec
        ErrorAction     = "Stop"
    }

    if ($Headers) { $IWRParams.Headers = $Headers }

    if ($DownloadDirectory) {
        New-Folder -Path $DownloadDirectory | Out-Null

        $FilePath = Join-Path $DownloadDirectory $FileName
        $IWRParams.OutFile = $FilePath
    }

    # Download file
    for ($DownloadAttempt = 1; $DownloadAttempt -le $MaxAttempts; $DownloadAttempt++) {
        try {
            $Response = & {
                $ProgressPreference = "SilentlyContinue"
                Invoke-WebRequest @IWRParams
            }

            if ($DownloadDirectory) { return $FilePath }

            return $Response
        }
        catch {
            # Try to pull the HTTP status code off the response, if there was one
            $StatusCode = $null
            if ($_.Exception.Response) {
                $StatusCode = [int]$_.Exception.Response.StatusCode
            }

            # 4xx = client error (404, 403, 401, etc.), fail immediately
            if ($StatusCode -ge 400 -and $StatusCode -lt 500) {
                if (-not $Quiet) { Show-Error "Failed to download $FileName from $Uri (HTTP $StatusCode)." }
                return
            }

            # Everything else (timeouts, 5xx, DNS failures, connection resets), retry
            if ($DownloadAttempt -ge $MaxAttempts) {
                if (-not $Quiet) { Show-Error "Failed to download $FileName from $Uri after $MaxAttempts attempts." }
                return
            }

            Start-Sleep -Seconds 1
        }
    }
}

function Test-InternetConnectivity {
    <#
    .SYNOPSIS
        Tests for Internet connectivity and returns $true or $false.

    .DESCRIPTION
        Makes a single lightweight request to a known reachability endpoint
        with a short timeout and no retries. Returns $true when a response
        comes back, otherwise $false.

    .EXAMPLE
        if (Test-InternetConnectivity) { "Online" }
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [uri]$Uri = "http://www.msftconnecttest.com/connecttest.txt",
        [int]$TimeoutSec = 5
    )

    [bool](Save-WebFile -Uri $Uri -TimeoutSec $TimeoutSec -MaxAttempts 1 -Quiet)
}

function Wait-InternetConnectivity {
    <#
    .SYNOPSIS
        Polls Test-InternetConnectivity until it succeeds or the timeout passes.

    .DESCRIPTION
        A NIC whose driver was just installed can take a while to get a DHCP
        lease, so a single probe often fails on a machine that is about to
        come online. Returns $true as soon as a probe succeeds, $false at
        the timeout.

    .EXAMPLE
        while (-not (Wait-InternetConnectivity)) { Wait-Host }
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [ValidateRange(1, 600)]
        [int]$TimeoutSec = 60
    )

    if (Test-InternetConnectivity) { return $true }

    Write-Step "Waiting up to $TimeoutSec seconds for an Internet connection..."

    $Deadline = (Get-Date).AddSeconds($TimeoutSec)

    while ((Get-Date) -lt $Deadline) {
        Start-Sleep -Seconds 3
        if (Test-InternetConnectivity) { return $true }
    }

    return $false
}

#endregion Web

#region GitHub

function Get-GitHubFileUri {
    <#
    .SYNOPSIS
        Builds the raw.githubusercontent.com URL of a repo file on main.

    .EXAMPLE
        Get-GitHubFileUri -File "postinstall/Start-Phase2.ps1"
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param (
        [Parameter(Mandatory)]
        [string]$File
    )

    "https://raw.githubusercontent.com/taylorstools/windots/main/$File"
}

function Save-GitHubFile {
    <#
    .SYNOPSIS
        Downloads one or more files from the WinDots GitHub repo.

    .DESCRIPTION
        Downloads repo-relative files from main to the given directory via
        Save-WebFile and
        returns the saved paths.

    .EXAMPLE
        Save-GitHubFile -Files "iso/startnet.cmd" -DownloadDirectory "C:\Temp"
    #>
    param (
        # Can pass an array to download multiple files at once
        [Parameter(Mandatory)]
        [string[]]$Files,

        # Specify the folder where the files will be downloaded
        [Parameter(Mandatory)]
        [string]$DownloadDirectory
    )

    foreach ($File in $Files) {
        Save-WebFile -Uri (Get-GitHubFileUri -File $File) -DownloadDirectory $DownloadDirectory -TimeoutSec 30
    }
}

function Invoke-GitHubScript {
    <#
    .SYNOPSIS
        Downloads a .ps1 script from the repo and runs it in the caller's scope.

    .DESCRIPTION
        Fetches the script from main, builds a scriptblock from
        its content and runs it, optionally with $ArgumentList (a hashtable
        for named parameters or an array for positional ones). The script
        inherits the caller's functions and variables; variables it declares
        do not flow back. Returns $false when the script cannot be downloaded,
        $true after it has run.

    .EXAMPLE
        Invoke-GitHubScript -File "postinstall/Start-Phase1.ps1"
    #>
    param (
        [Parameter(Mandatory)]
        [string]$File,

        [object]$ArgumentList
    )

    $Response = Save-WebFile -Uri (Get-GitHubFileUri -File $File) -TimeoutSec 30

    if (-not $Response) { return $false }

    $ScriptBlock = [scriptblock]::Create($Response.Content)

    # Out-Default sends the script's output to the console as it runs, rather
    # than into this function's return value
    if ($ArgumentList) {
        & $ScriptBlock @ArgumentList | Out-Default
    }
    else {
        & $ScriptBlock | Out-Default
    }

    return $true
}

function Update-GitHubFile {
    <#
    .SYNOPSIS
        Replaces a local file with the repo copy when the two differ.

    .DESCRIPTION
        Downloads the repo file to a temp folder and compares SHA256 hashes
        with the local file. When they differ (or the local file is missing),
        the local file is overwritten. Returns $true when the file was
        replaced, otherwise $false.

    .EXAMPLE
        Update-GitHubFile -RepoFile "WinDots.psm1" -LocalPath "C:\ProgramData\WinDots\WinDots.psm1"
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$RepoFile,

        [Parameter(Mandatory)]
        [string]$LocalPath
    )

    $TempDir = Join-Path ([System.IO.Path]::GetTempPath()) "WinDotsUpdate-$([Guid]::NewGuid())"

    try {
        $DownloadedPath = @(Save-GitHubFile -Files $RepoFile -DownloadDirectory $TempDir)[0]

        if (-not $DownloadedPath -or -not (Test-Path -LiteralPath $DownloadedPath -PathType Leaf)) {
            Show-Error "Could not download $RepoFile from GitHub, keeping the local file."
            return $false
        }

        $RemoteHash = (Get-FileHash -LiteralPath $DownloadedPath -Algorithm SHA256).Hash
        $LocalHash  = if (Test-Path -LiteralPath $LocalPath -PathType Leaf) {
            (Get-FileHash -LiteralPath $LocalPath -Algorithm SHA256).Hash
        }

        if ($LocalHash -eq $RemoteHash) {
            return $false
        }

        New-Folder -Path (Split-Path -Path $LocalPath -Parent) | Out-Null
        Copy-Item -LiteralPath $DownloadedPath -Destination $LocalPath -Force -ErrorAction Stop

        return $true
    }
    catch {
        Show-Error "Failed to overwrite $LocalPath." -ErrorRecord $_
        return $false
    }
    finally {
        Remove-Path -Path $TempDir
    }
}

function Update-WinDotsModule {
    <#
    .SYNOPSIS
        Self-updates the local WinDots module from GitHub and re-imports it.

    .DESCRIPTION
        The copy in ProgramData\WinDots is whatever was on main when the
        ISO was built. Once the PC is online, post-install calls this so the
        rest of the run uses the module as it is on main now.

    .EXAMPLE
        Update-WinDotsModule
    #>
    [CmdletBinding()]
    param(
        [string]$ModulePath = (Join-Path (Get-WinDotsRoot) "WinDots.psm1")
    )

    if (Update-GitHubFile -RepoFile "WinDots.psm1" -LocalPath $ModulePath) {
        # Called from inside the module, Import-Module loads into this module's
        # session state rather than the caller's unless -Global is given
        Import-Module -Name $ModulePath -Force -Global
        Write-Step "Updated the WinDots module from GitHub."
    }
}

function Save-WinDotsTaskScript {
    <#
    .SYNOPSIS
        Downloads a scheduled task's script to ProgramData\WinDots\Scripts and returns its path.

    .DESCRIPTION
        Every WinDots scheduled task that runs PowerShell runs a script from
        postinstall/Scripts with -File, so what a task does can be read on the
        PC. Some run elevated, so the folder is limited to SYSTEM and
        Administrators (full control) and Users (read). A copy already there
        is deleted first. Throws when the script cannot be downloaded.

    .EXAMPLE
        $Script = Save-WinDotsTaskScript -Name "Mount-NasDrive.ps1"
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param (
        # The script's file name in postinstall/Scripts
        [Parameter(Mandatory)]
        [string]$Name
    )

    $Folder = New-Folder -Path (Join-Path (Get-WinDotsRoot) "Scripts")
    Protect-WinDotsFolder -Path $Folder

    Remove-Path -Path (Join-Path $Folder $Name)

    $Script = @(Save-GitHubFile -Files "postinstall/Scripts/$Name" -DownloadDirectory $Folder)[0]

    if (-not $Script -or -not (Test-Path -LiteralPath $Script -PathType Leaf)) {
        throw "Could not download $Name from GitHub."
    }

    $Script
}

#endregion GitHub

#region Console text

function Write-Banner {
    <#
    .SYNOPSIS
        Writes WINDOTS in block letters, three rows high.

    .EXAMPLE
        Write-Banner
    #>
    [CmdletBinding()]
    param()

    # Placeholders keep this file ASCII: # full block, ^ upper half block, _ lower half block
    $Rows = @(
        "#   # # #_ # #^^_ _^^_ ^#^ _^^^"
        "# _ # # # ^# #  # #  #  #   ^^_"
        "^^ ^^ ^ ^  ^ ^^^   ^^   ^  ^^^"
    )

    Write-Host ""
    foreach ($Row in $Rows) {
        $Row = $Row.Replace([char]"#", [char]0x2588).Replace([char]"^", [char]0x2580).Replace([char]"_", [char]0x2584)
        Write-Host $Row -ForegroundColor DarkGray
    }
}

function Write-Heading {
    <#
    .SYNOPSIS
        Writes a message inside a rounded Unicode box border.

    .DESCRIPTION
        Renders one or more lines of text inside a rounded border sized to
        the longest line, with configurable text color, border color, and
        inner padding. Bold is applied only when the host supports virtual
        terminal sequences.

    .EXAMPLE
        Write-Heading "Starting Phase 1" -BorderColor Cyan
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline)]
        [string[]]$Message,

        [Parameter()]
        [ConsoleColor]$TextColor = [ConsoleColor]::White,

        [Parameter()]
        [ConsoleColor]$BorderColor = [ConsoleColor]::Gray,

        [Parameter()]
        [int]$Padding = 2
    )

    # Legacy conhost on 5.1 has no VT processing, so bold codes would print literally
    $SupportsVT = $false
    try {
        $SupportsVT = [bool]$Host.UI.SupportsVirtualTerminal
    }
    catch {
        $SupportsVT = $false
    }

    $ESC     = [char]27
    $BoldOn  = if ($SupportsVT) { "$ESC[1m" } else { "" }
    $BoldOff = if ($SupportsVT) { "$ESC[0m" } else { "" }

    $TopLeft     = [char]0x256D
    $TopRight    = [char]0x256E
    $BottomLeft  = [char]0x2570
    $BottomRight = [char]0x256F
    $Horizontal  = [char]0x2500
    $Vertical    = [char]0x2502

    # Flatten any embedded newlines into individual lines
    $Lines = $Message -split "`r?`n"

    # Size the box to the longest line
    $MaxLength = ($Lines | Measure-Object -Property Length -Maximum).Maximum
    $Width = $MaxLength + ($Padding * 2)

    $TopBorder    = "$TopLeft" + ("$Horizontal" * $Width) + "$TopRight"
    $BottomBorder = "$BottomLeft" + ("$Horizontal" * $Width) + "$BottomRight"

    Write-Host ""
    Write-Host "$BoldOn$TopBorder$BoldOff" -ForegroundColor $BorderColor
    foreach ($Line in $Lines) {
        $RightPad  = $MaxLength - $Line.Length
        $InnerText = (" " * $Padding) + $Line + (" " * $RightPad) + (" " * $Padding)

        Write-Host "$BoldOn$Vertical$BoldOff"    -ForegroundColor $BorderColor -NoNewline
        Write-Host "$BoldOn$InnerText$BoldOff"   -ForegroundColor $TextColor   -NoNewline
        Write-Host "$BoldOn$Vertical$BoldOff"    -ForegroundColor $BorderColor
    }
    Write-Host "$BoldOn$BottomBorder$BoldOff" -ForegroundColor $BorderColor
}

function Write-Section {
    <#
    .SYNOPSIS
        Writes a message preceded by a blank line.

    .DESCRIPTION
        Emits a leading blank line then the message, to visually separate
        sections of console output. Supports optional foreground and
        background colors.

    .EXAMPLE
        Write-Section "Downloading drivers..."
    #>
    param(
        [Parameter(Mandatory)][string]$Message,
        [System.ConsoleColor]$TextColor = [System.ConsoleColor]::Gray,
        [System.ConsoleColor]$BackgroundColor,
        [switch]$NoNewline
    )
    $Params = @{ ForegroundColor = $TextColor }
    if ($PSBoundParameters.ContainsKey("BackgroundColor")) {
        $Params.BackgroundColor = $BackgroundColor
    }
    if ($NoNewline) {
        $Params.NoNewline = $true
    }

    Write-Host ""
    Write-Host @Params "$Message"
}

function Write-Step {
    <#
    .SYNOPSIS
        Writes a single line of colored console text.

    .DESCRIPTION
        A thin Write-Host wrapper for emitting an individual step message
        with optional foreground and background colors.

    .EXAMPLE
        Write-Step "Copied install.wim" -TextColor Green
    #>
    param(
        [Parameter(Mandatory)][string]$Message,
        [System.ConsoleColor]$TextColor = [System.ConsoleColor]::Gray,
        [System.ConsoleColor]$BackgroundColor,
        [switch]$NoNewline
    )
    $Params = @{ ForegroundColor = $TextColor }
    if ($PSBoundParameters.ContainsKey("BackgroundColor")) {
        $Params.BackgroundColor = $BackgroundColor
    }
    if ($NoNewline) {
        $Params.NoNewline = $true
    }

    Write-Host @Params "$Message"
}

function Read-YesNo {
    <#
    .SYNOPSIS
        Prompts the user for a yes/no answer and returns a boolean.

    .DESCRIPTION
        Repeatedly prompts until a valid y/yes/n/no response is given and
        returns $true or $false. An optional default (Yes or No) is applied
        when the user presses Enter with no input.

    .EXAMPLE
        if (Read-YesNo "Continue?" -Default Yes) { }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Prompt,

        [ValidateSet("Yes", "No", "None")]
        [string]$Default = "None"
    )

    $Suffix = switch ($Default) {
        "Yes"  { " [Y/n]" }
        "No"   { " [y/N]" }
        "None" { " [y/n]" }
    }

    while ($true) {
        $Response = (Read-Host -Prompt ("`n" + $Prompt + $Suffix)).Trim().ToLowerInvariant()

        if ([string]::IsNullOrEmpty($Response)) {
            if ($Default -eq "Yes") { return $true }
            if ($Default -eq "No")  { return $false }

            Write-Host "Please answer Y or N." -ForegroundColor Yellow
            continue
        }

        if ($Response -in @("y", "yes")) { return $true }
        if ($Response -in @("n", "no"))  { return $false }

        Write-Host "Invalid response `"$Response`". Please answer Y or N." -ForegroundColor Yellow
    }
}

function Wait-Host {
    <#
    .SYNOPSIS
        Waits for a key press before continuing.

    .EXAMPLE
        Wait-Host "Press any key to reboot..."
    #>
    [CmdletBinding()]
    param(
        [string]$Message = "Press any key to continue..."
    )

    Write-Section $Message -TextColor Black -BackgroundColor Yellow

    try {
        $Host.UI.RawUI.FlushInputBuffer()
        $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
    }
    catch {
        # Hosts without a raw console (ISE) fall back to Enter
        $null = Read-Host
    }
}

function Show-Error {
    <#
    .SYNOPSIS
        Writes a formatted error message to the console.

    .DESCRIPTION
        Prints the message in red with an error glyph and, when an
        ErrorRecord is supplied, an additional DETAILS line containing the
        exception message.

    .EXAMPLE
        Show-Error "Download failed." -ErrorRecord $_
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Message,

        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    Write-Host "`n$([char]0x274C) ERROR! $Message" -ForegroundColor Red

    if ($ErrorRecord -and $ErrorRecord.Exception) {
        Write-Host "$([char]0x274C) DETAILS: $($ErrorRecord.Exception.Message)" -ForegroundColor Red
    }
}

#endregion Console text

#region Logging

function Get-WinDotsRoot {
    <#
    .SYNOPSIS
        Returns the WinDots folder on the installed OS (ProgramData\WinDots).

    .EXAMPLE
        Join-Path (Get-WinDotsRoot) "Logs"
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Join-Path $env:ProgramData "WinDots"
}

function Start-WinDotsLog {
    <#
    .SYNOPSIS
        Starts a transcript for a post-install phase in ProgramData\WinDots\Logs.

    .EXAMPLE
        Start-WinDotsLog -Name "Phase1"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    $LogFolder = New-Folder -Path (Join-Path (Get-WinDotsRoot) "Logs")
    $LogPath   = Join-Path $LogFolder "$Name $(Get-Date -Format "yyyy-MM-dd HHmmss").log"

    try {
        Start-Transcript -Path $LogPath -Append -ErrorAction Stop | Out-Null
    }
    catch {
        Write-Step "Could not start the log at ${LogPath}: $($_.Exception.Message)" -TextColor Yellow
    }
}

function Stop-WinDotsLog {
    <#
    .SYNOPSIS
        Stops the running transcript, if there is one.

    .EXAMPLE
        Stop-WinDotsLog
    #>
    [CmdletBinding()]
    param()

    try {
        Stop-Transcript -ErrorAction Stop | Out-Null
    }
    catch {
        # No transcript running
    }
}

function Exit-WinDots {
    <#
    .SYNOPSIS
        Ends a post-install phase after a fatal error.

    .DESCRIPTION
        Shows the error, stops the log, and leaves the window open until a
        key is pressed. The phase logon task stays registered, so signing
        out and back in (or rebooting) runs the same phase again.

    .EXAMPLE
        Exit-WinDots -Message "Could not stage Phase 2." -ErrorRecord $_
    #>
    [CmdletBinding()]
    param(
        [string]$Message = "Post-install stopped.",

        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    Show-Error $Message -ErrorRecord $ErrorRecord
    Write-Section "Logs are in $(Join-Path (Get-WinDotsRoot) "Logs"). Sign out and back in to run this phase again."
    Stop-WinDotsLog
    Wait-Host "Press any key to close..."
    exit 1
}

#endregion Logging

#region Files and folders

function New-Folder {
    <#
    .SYNOPSIS
        Creates a folder if it does not already exist.

    .DESCRIPTION
        Returns the full path of the directory, creating it (including any
        missing parents) when it is not already present. Throws on failure
        so callers never receive an empty path.

    .EXAMPLE
        New-Folder -Path "C:\WinDots"
    #>
    param (
        [Parameter(Mandatory)]
        [string]$Path
    )

    try {
        $Folder = if (Test-Path -LiteralPath $Path -PathType Container) {
            Get-Item -LiteralPath $Path
        }
        else {
            New-Item -Path $Path -ItemType Directory -Force -ErrorAction Stop
        }

        $Folder.FullName
    }
    catch {
        throw "Failed to create folder ${Path}: $($_.Exception.Message)"
    }
}

function Remove-Path {
    <#
    .SYNOPSIS
        Deletes a path (recursively) if it exists.

    .DESCRIPTION
        Accepts one or more paths, including from the pipeline, and
        recursively and forcefully removes each one that exists. Missing
        paths are silently skipped.

    .EXAMPLE
        "C:\Temp\old" | Remove-Path
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias("FullName", "PSPath")]
        [string[]]$Path
    )

    process {
        foreach ($Item in $Path) {
            if (Test-Path -LiteralPath $Item) {
                Remove-Item -LiteralPath $Item -Recurse -Force -ErrorAction Stop
            }
        }
    }
}

function Remove-SystemDrivePath {
    <#
    .SYNOPSIS
        Removes non-essential top-level folders from a Windows drive root.

    .DESCRIPTION
        Deletes every visible top-level directory on the given drive except
        a whitelist of protected folders (Windows, Users, Program Files,
        etc.), leaving hidden folders untouched. Drive is mandatory so this
        can never silently target the live system drive.

    .EXAMPLE
        Remove-SystemDrivePath -Drive "C:\ScratchDir\Workspace"
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Drive,

        [string[]]$KeepFolder = @(
            "Program Files",
            "Program Files (Arm)",
            "Program Files (x86)",
            "ProgramData",
            "Users",
            "Windows"
        )
    )

    $Root = Join-Path -Path $Drive -ChildPath "\"

    Get-ChildItem -Path $Root -Directory |
        Where-Object {
            -not $_.Attributes.HasFlag([System.IO.FileAttributes]::Hidden) -and
            $_.Name -notin $KeepFolder
        } |
        Remove-Path
}

function Protect-WinDotsFolder {
    <#
    .SYNOPSIS
        Limits a folder to SYSTEM and Administrators (full control) and Users (read).

    .DESCRIPTION
        ProgramData lets any user create files below it. WinDots runs scripts
        from ProgramData\WinDots elevated, so its folders are closed to
        changes by anyone but SYSTEM and Administrators. Inherited entries are
        replaced, and the new ones propagate to everything already inside.

    .EXAMPLE
        Protect-WinDotsFolder -Path (Get-WinDotsRoot)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    # icacls reports failures on stderr, which 5.1 raises as a terminating error
    # under Stop before the exit code can be checked, so the call runs at Continue
    $Output = & {
        $ErrorActionPreference = "Continue"
        & icacls.exe $Path /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "*S-1-5-32-545:(OI)(CI)RX" /Q 2>&1
    }

    if ($LASTEXITCODE -ne 0) {
        throw "icacls could not lock down $Path (exit code $LASTEXITCODE). $($Output -join ' ')"
    }
}

function New-Shortcut {
    <#
    .SYNOPSIS
        Creates a .lnk shortcut.

    .DESCRIPTION
        Uses the WScript.Shell COM object (which still works with Windows
        Script Host disabled). Overwrites an existing shortcut at Path.

    .EXAMPLE
        New-Shortcut -Path "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Foo.lnk" -TargetPath "C:\Foo\foo.exe"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$TargetPath,

        [string]$Arguments,
        [string]$IconLocation,
        [string]$WorkingDirectory,
        [string]$Description,

        # 1 = normal, 3 = maximized, 7 = minimized
        [ValidateSet(1, 3, 7)]
        [int]$WindowStyle = 1
    )

    New-Folder -Path (Split-Path -Path $Path -Parent) | Out-Null

    $Shell = New-Object -ComObject WScript.Shell

    try {
        $Shortcut = $Shell.CreateShortcut($Path)
        $Shortcut.TargetPath  = $TargetPath
        $Shortcut.WindowStyle = $WindowStyle

        if ($Arguments)        { $Shortcut.Arguments        = $Arguments }
        if ($IconLocation)     { $Shortcut.IconLocation     = $IconLocation }
        if ($WorkingDirectory) { $Shortcut.WorkingDirectory = $WorkingDirectory }
        if ($Description)      { $Shortcut.Description      = $Description }

        $Shortcut.Save()
    }
    finally {
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($Shell)
    }
}

#endregion Files and folders

#region Registry

function Set-RegValue {
    <#
    .SYNOPSIS
        Creates a registry key and optionally sets a value on it.

    .DESCRIPTION
        Ensures the key path exists, creating any missing parent keys, and
        when a Name, Value, and Type are supplied, creates or overwrites
        that value.

    .EXAMPLE
        Set-RegValue -Path "HKLM:\SOFTWARE\Test" -Name "Test" -Value 1 -Type DWord
    #>
    [CmdletBinding(DefaultParameterSetName = "KeyOnly")]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory, ParameterSetName = "Value")]
        [string]$Name,

        [Parameter(Mandatory, ParameterSetName = "Value")]
        [AllowEmptyString()]
        [object]$Value,

        [Parameter(Mandatory, ParameterSetName = "Value")]
        [ValidateSet("String", "ExpandString", "Binary", "DWord", "MultiString", "QWord")]
        [string]$Type
    )

    # New-Item with -Force creates every missing parent key in the path.
    if (-not (Test-Path -Path $Path)) {
        New-Item -Path $Path -Force | Out-Null
    }

    # Only touch a value when we're in the 'Value' parameter set.
    if ($PSCmdlet.ParameterSetName -eq "Value") {
        New-ItemProperty -Path $Path -Name $Name -Value $Value `
            -PropertyType $Type -Force | Out-Null
    }
}

function Remove-RegValue {
    <#
    .SYNOPSIS
        Removes a registry value, or an entire key when no name is given.

    .DESCRIPTION
        When -Name is supplied, removes just that value if it exists;
        otherwise removes the whole key recursively.

    .EXAMPLE
        Remove-RegValue -Path "HKLM:\SOFTWARE\Test" -Name "Test"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [string]$Name
    )

    if (-not (Test-Path -Path $Path)) {
        return
    }

    if ($PSBoundParameters.ContainsKey("Name")) {
        # -Name was passed: remove just that value.
        $Exists = Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
        if ($Exists) {
            Remove-ItemProperty -Path $Path -Name $Name -Force
        }
    }
    else {
        # No -Name: remove the entire key and everything under it.
        Remove-Item -Path $Path -Recurse -Force
    }
}

function Mount-RegistryHive {
    <#
    .SYNOPSIS
        Loads an offline registry hive file under HKLM.

    .DESCRIPTION
        Wraps "reg load" and throws on a non-zero exit code. Returns the
        provider path (HKLM:\<Name>) of the mounted hive.

    .EXAMPLE
        $Hive = Mount-RegistryHive -Name "OFFLINE-SOFTWARE" -FilePath "$Workspace\Windows\System32\Config\SOFTWARE"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string]$FilePath
    )

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        throw "Registry hive file not found: $FilePath"
    }

    # reg.exe reports failures on stderr, which 5.1 turns into a terminating error
    # under Stop before the exit code can be checked, so the call runs at Continue
    $Output = @(& {
        $ErrorActionPreference = "Continue"
        & reg.exe load "HKLM\$Name" $FilePath 2>&1
    })

    if ($LASTEXITCODE -ne 0) {
        throw "Failed to load offline hive HKLM\$Name from ${FilePath} (exit code $LASTEXITCODE). $($Output -join ' ')".Trim()
    }

    "HKLM:\$Name"
}

function Dismount-RegistryHive {
    <#
    .SYNOPSIS
        Unloads an offline registry hive previously loaded under HKLM.

    .DESCRIPTION
        A .NET handle left open against the hive keeps it mounted, which
        then blocks the image dismount, so this forces a garbage collection
        and retries the unload before giving up. Throws when every attempt
        fails, unless -NoFail is specified.

    .EXAMPLE
        Dismount-RegistryHive -Name "OFFLINE-SOFTWARE" -NoFail
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [ValidateRange(1, 10)]
        [int]$Attempts = 3,

        # Warn instead of throwing when the hive will not unload
        [switch]$NoFail
    )

    foreach ($Attempt in 1..$Attempts) {
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()

        & {
            $ErrorActionPreference = "Continue"
            & reg.exe unload "HKLM\$Name" 2>&1 | Out-Null
        }

        if ($LASTEXITCODE -eq 0) { return }

        if ($Attempt -lt $Attempts) {
            Start-Sleep -Seconds 2
        }
    }

    $Message = "Failed to unload offline hive HKLM\$Name after $Attempts attempts (exit code $LASTEXITCODE)."

    if ($NoFail) {
        Write-Step $Message -TextColor Yellow
    }
    else {
        throw $Message
    }
}

function ConvertFrom-RegFile {
    <#
    .SYNOPSIS
        Reads a .reg file into one object for each key line and each value line.

    .DESCRIPTION
        Each object has Key (as the file writes it), Name ($null for a key line, an empty
        string for the default value @), Data (the text after "=", $null for a key line)
        and Delete ($true for [-Key] and "Name"=-). Comments and blank lines are skipped,
        a value continued over several lines with trailing backslashes is read as one, and
        value names are unescaped (\\ and \").

    .EXAMPLE
        ConvertFrom-RegFile -Path ".\WinDots.reg" | Where-Object Name -eq "AllowTelemetry"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $Key     = $null
    $Pending = ""

    foreach ($Line in Get-Content -LiteralPath $Path) {
        if ($Pending) {
            $Line    = $Pending + $Line.TrimStart()
            $Pending = ""
        }

        if ($Line -match '\\\s*$' -and $Line -notmatch '^\s*[\[;]') {
            $Pending = $Line -replace '\\\s*$', ""
            continue
        }

        if ($Line -match '^\[(-?)(.+)\]\s*$') {
            $Delete = $Matches[1] -eq "-"
            $Key    = $Matches[2].Trim()

            [pscustomobject]@{
                Key    = $Key
                Name   = $null
                Data   = $null
                Delete = $Delete
            }
        }
        elseif ($Key -and $Line -match '^\s*(?:@|"((?:[^"\\]|\\.)*)")\s*=\s*(.*)$') {
            $Data = $Matches[2].Trim()

            # @ leaves the name group empty: the default value
            $Name = if ($null -eq $Matches[1]) { "" } else { $Matches[1] -replace '\\(.)', '$1' }

            [pscustomobject]@{
                Key    = $Key
                Name   = $Name
                Data   = $Data
                Delete = $Data -eq "-"
            }
        }
    }
}

#endregion Registry

#region Dialogs

function Get-FilePicker {
    <#
    .SYNOPSIS
        Opens a Windows file-open dialog and returns the selected path(s).

    .DESCRIPTION
        Shows a WinForms OpenFileDialog using the given directory, filter,
        and title. Returns the selected file path, an array of paths when
        -Multiselect is used, or $null if the dialog is cancelled.

    .EXAMPLE
        Get-FilePicker -Filter "ISO Files (*.iso)|*.iso"
    #>
    [CmdletBinding()]
    param(
        [string]$Directory = "$env:USERPROFILE\Downloads",
        [string]$Filter    = "All Files (*.*)|*.*",
        [string]$Title     = "Select a file",
        [switch]$Multiselect
    )

    Add-Type -AssemblyName System.Windows.Forms

    $OpenFileDialog = New-Object System.Windows.Forms.OpenFileDialog -Property @{
        InitialDirectory = $Directory
        Filter           = $Filter
        Title            = $Title
        Multiselect      = $Multiselect.IsPresent
    }

    if ($OpenFileDialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
        return $null
    }

    if ($Multiselect.IsPresent) {
        return $OpenFileDialog.FileNames
    }
    return $OpenFileDialog.FileName
}

function Get-FolderPicker {
    <#
    .SYNOPSIS
        Opens a folder browser dialog and returns the selected path.

    .DESCRIPTION
        Shows a WinForms FolderBrowserDialog owned by a hidden topmost form,
        so it opens in front of the console. Returns $null if cancelled.
        Needs an STA thread, which powershell.exe 5.1 uses by default.

    .EXAMPLE
        Get-FolderPicker -Description "Select the folder containing this PC's drivers"
    #>
    [CmdletBinding()]
    param(
        [string]$Description = "Select a folder"
    )

    Add-Type -AssemblyName System.Windows.Forms

    $Owner  = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true }
    $Dialog = New-Object System.Windows.Forms.FolderBrowserDialog -Property @{
        Description         = $Description
        ShowNewFolderButton = $false
    }

    try {
        if ($Dialog.ShowDialog($Owner) -eq [System.Windows.Forms.DialogResult]::OK) {
            return $Dialog.SelectedPath
        }

        return $null
    }
    finally {
        $Dialog.Dispose()
        $Owner.Dispose()
    }
}

#endregion Dialogs

#region Post-install

function Confirm-Admin {
    <#
    .SYNOPSIS
        Ensures the session is running as administrator.

    .DESCRIPTION
        Checks whether the current identity is in the Administrator role
        and, if not, shows an error and exits with code 1.

    .EXAMPLE
        Confirm-Admin
    #>
    $IsAdmin = [Security.Principal.WindowsPrincipal]::new(
        [Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

    if (-not $IsAdmin) {
        Show-Error "Not running as admin. Relaunch this script as an administrator."
        exit 1
    }
}

function Protect-WinDotsAccountPassword {
    <#
    .SYNOPSIS
        Encrypts the account password staged by startnet.cmd and deletes the plain-text copy.

    .DESCRIPTION
        startnet.cmd writes the password typed in WinPE to
        ProgramData\WinDots\Account\Password.txt, in plain text, because
        batch has nothing else. The first post-install step calls this to
        encrypt it into Password.dat (Save-WinDotsAccountPassword) and delete
        Password.txt. Get-WinDotsAccountPassword reads it back: the end of
        Phase 1 sets it as the account password, and Phase 2 uses it as the
        BitLocker PIN and for auto sign-in, then deletes it.

        Returns $true when an encrypted password is stored (now or already),
        $false when none was staged.

    .EXAMPLE
        Protect-WinDotsAccountPassword
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $Folder    = Join-Path (Get-WinDotsRoot) "Account"
    $PlainPath = Join-Path $Folder "Password.txt"
    $SecurePath = Join-Path $Folder "Password.dat"

    if (Test-Path -LiteralPath $PlainPath -PathType Leaf) {
        try {
            # Written by cmd in WinPE in the OEM code page, followed by a line break that is
            # not part of the password. Leading and trailing spaces are.
            $Plain = [System.IO.File]::ReadAllText($PlainPath, [System.Text.Encoding]::GetEncoding(437)).TrimEnd("`r", "`n")

            if ($Plain) {
                Save-WinDotsAccountPassword -Password (ConvertTo-SecureString -String $Plain -AsPlainText -Force)
            }
        }
        finally {
            $Plain = $null
            Remove-Path -Path $PlainPath
        }
    }

    Test-Path -LiteralPath $SecurePath -PathType Leaf
}

function Get-WinDotsAccountPassword {
    <#
    .SYNOPSIS
        Returns the stored account password as a SecureString, or $null.

    .DESCRIPTION
        Reads ProgramData\WinDots\Account\Password.dat, written by
        Save-WinDotsAccountPassword for this PC, so it can be read before and
        after the password is set. An older ISO's bootstrap encrypted it for
        the signed-in user instead, which can only be read before the password
        is set (DPAPI's user key changes with it); Phase 1 reads it then and
        stores it again for the PC.

    .EXAMPLE
        $Password = Get-WinDotsAccountPassword
    #>
    [CmdletBinding()]
    [OutputType([securestring])]
    param()

    $SecurePath = Join-Path (Get-WinDotsRoot) "Account\Password.dat"

    if (-not (Test-Path -LiteralPath $SecurePath -PathType Leaf)) {
        return $null
    }

    try {
        $Stored = (Get-Content -LiteralPath $SecurePath -Raw -ErrorAction Stop).Trim()

        if ($Stored.StartsWith("machine:")) {
            Add-Type -AssemblyName System.Security
            $Bytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
                [Convert]::FromBase64String($Stored.Substring(8)), $null,
                [System.Security.Cryptography.DataProtectionScope]::LocalMachine)

            try {
                ConvertTo-SecureString -String ([System.Text.Encoding]::UTF8.GetString($Bytes)) -AsPlainText -Force
            }
            finally {
                [Array]::Clear($Bytes, 0, $Bytes.Length)
            }
        }
        else {
            ConvertTo-SecureString -String $Stored -ErrorAction Stop
        }
    }
    catch {
        Show-Error "Could not read the stored account password." -ErrorRecord $_
        return $null
    }
}

function Save-WinDotsAccountPassword {
    <#
    .SYNOPSIS
        Stores the account password, encrypted, in ProgramData\WinDots\Account\Password.dat.

    .DESCRIPTION
        Encrypted with DPAPI for this PC, not for the user: the user's DPAPI
        key changes when the password is set at the end of Phase 1, and Phase 2
        still needs the password for the BitLocker PIN and auto sign-in. Any
        administrator on this PC could decrypt it, but the folder only lets
        SYSTEM and Administrators in, and Phase 2 deletes it at the end.

    .EXAMPLE
        Save-WinDotsAccountPassword -Password $Password
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [securestring]$Password
    )

    Add-Type -AssemblyName System.Security

    $Folder = New-Folder -Path (Join-Path (Get-WinDotsRoot) "Account")
    $BSTR   = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
    $Bytes  = $null

    try {
        $Bytes     = [System.Text.Encoding]::UTF8.GetBytes([Runtime.InteropServices.Marshal]::PtrToStringBSTR($BSTR))
        $Protected = [System.Security.Cryptography.ProtectedData]::Protect($Bytes, $null,
            [System.Security.Cryptography.DataProtectionScope]::LocalMachine)

        Set-Content -LiteralPath (Join-Path $Folder "Password.dat") -Value ("machine:" + [Convert]::ToBase64String($Protected)) `
            -Encoding ASCII -ErrorAction Stop
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($BSTR)

        if ($Bytes) {
            [Array]::Clear($Bytes, 0, $Bytes.Length)
        }
    }
}

function Read-WinDotsAccountPassword {
    <#
    .SYNOPSIS
        Asks for the account password (and BitLocker PIN), typed twice, when none was staged.

    .EXAMPLE
        $Password = Read-WinDotsAccountPassword
    #>
    [CmdletBinding()]
    [OutputType([securestring])]
    param()

    while ($true) {
        $First  = Read-Host -Prompt "Password for $env:USERNAME (also the BitLocker PIN, 4-20 characters)" -AsSecureString
        $Second = Read-Host -Prompt "Type it again" -AsSecureString

        $FirstPlain  = [System.Net.NetworkCredential]::new("", $First).Password
        $SecondPlain = [System.Net.NetworkCredential]::new("", $Second).Password

        try {
            if ($FirstPlain -ne $SecondPlain) {
                Write-Step "The passwords do not match." -TextColor Yellow
            }
            elseif ($FirstPlain.Length -lt 4 -or $FirstPlain.Length -gt 20) {
                Write-Step "4-20 characters." -TextColor Yellow
            }
            else {
                return $First
            }
        }
        finally {
            $FirstPlain  = $null
            $SecondPlain = $null
        }
    }
}

function Remove-WinDotsAccountPassword {
    <#
    .SYNOPSIS
        Deletes every stored copy of the account password.

    .EXAMPLE
        Remove-WinDotsAccountPassword
    #>
    [CmdletBinding()]
    param()

    Remove-Path -Path (Join-Path (Get-WinDotsRoot) "Account")
}

function Add-LsaSecretType {
    <#
    .SYNOPSIS
        Loads the WinDots.LsaSecret type used to write LSA secrets.

    .DESCRIPTION
        There is no cmdlet for LSA secrets, so this compiles a small P/Invoke
        wrapper around LsaStorePrivateData. Only loads once per session.

    .EXAMPLE
        Add-LsaSecretType
    #>
    if ("WinDots.LsaSecret" -as [type]) { return }

    Add-Type -TypeDefinition @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace WinDots
{
    public static class LsaSecret
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct LsaUnicodeString
        {
            public ushort Length;
            public ushort MaximumLength;
            public IntPtr Buffer;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct LsaObjectAttributes
        {
            public int Length;
            public IntPtr RootDirectory;
            public IntPtr ObjectName;
            public uint Attributes;
            public IntPtr SecurityDescriptor;
            public IntPtr SecurityQualityOfService;
        }

        private const uint PolicyAllAccess = 0x000F0FFF;
        private const uint StatusObjectNameNotFound = 0xC0000034;

        [DllImport("advapi32.dll")]
        private static extern uint LsaOpenPolicy(IntPtr systemName, ref LsaObjectAttributes attributes, uint access, out IntPtr policy);

        [DllImport("advapi32.dll")]
        private static extern uint LsaStorePrivateData(IntPtr policy, ref LsaUnicodeString keyName, IntPtr privateData);

        [DllImport("advapi32.dll")]
        private static extern uint LsaNtStatusToWinError(uint status);

        [DllImport("advapi32.dll")]
        private static extern uint LsaClose(IntPtr policy);

        public static void Set(string name, string value) { Store(name, value); }

        public static void Remove(string name) { Store(name, null); }

        private static void Store(string name, string value)
        {
            LsaObjectAttributes attributes = new LsaObjectAttributes();
            attributes.Length = Marshal.SizeOf(typeof(LsaObjectAttributes));

            IntPtr policy;
            uint status = LsaOpenPolicy(IntPtr.Zero, ref attributes, PolicyAllAccess, out policy);
            if (status != 0) { throw new Win32Exception((int)LsaNtStatusToWinError(status)); }

            LsaUnicodeString key = ToLsaString(name);
            LsaUnicodeString data = new LsaUnicodeString();
            IntPtr dataPtr = IntPtr.Zero;

            try
            {
                if (value != null)
                {
                    data = ToLsaString(value);
                    dataPtr = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(LsaUnicodeString)));
                    Marshal.StructureToPtr(data, dataPtr, false);
                }

                // A null pointer deletes the secret; one that is already gone counts as done
                status = LsaStorePrivateData(policy, ref key, dataPtr);
                if (status != 0 && !(value == null && status == StatusObjectNameNotFound))
                {
                    throw new Win32Exception((int)LsaNtStatusToWinError(status));
                }
            }
            finally
            {
                Marshal.FreeHGlobal(key.Buffer);
                if (data.Buffer != IntPtr.Zero) { Marshal.ZeroFreeGlobalAllocUnicode(data.Buffer); }
                if (dataPtr != IntPtr.Zero) { Marshal.FreeHGlobal(dataPtr); }
                LsaClose(policy);
            }
        }

        private static LsaUnicodeString ToLsaString(string value)
        {
            LsaUnicodeString result = new LsaUnicodeString();
            result.Buffer = Marshal.StringToHGlobalUni(value);
            result.Length = (ushort)(value.Length * 2);
            result.MaximumLength = (ushort)(result.Length + 2);
            return result;
        }
    }
}
"@
}

function Enable-KeepAwake {
    <#
    .SYNOPSIS
        Keeps the PC awake and the screen on until this PowerShell process exits.

    .DESCRIPTION
        Creates a power request for the system and the display, so the power
        plan's timeouts never sleep the PC or turn the screen off while a
        post-install phase runs, whatever the phase sets them to. It is listed
        in powercfg /requests as "WinDots post-install in progress".

        A power request doesn't stop the inactivity lock (WinDots.reg's
        InactivityTimeoutSecs), which goes by the last input. So while nobody
        touches the PC, a mouse move of 0 pixels every 30 seconds resets that;
        it doesn't move the pointer. Both run outside PowerShell, so they keep
        going during a long command such as a winget install.

        Windows ends both when the process exits, so there is nothing to undo
        and a phase that crashes can't leave the PC stuck awake. Calling this
        again in the same process doesn't start a second one. A failure is only a
        warning.

    .EXAMPLE
        Enable-KeepAwake
    #>
    [CmdletBinding()]
    param()

    try {
        if (-not ("WinDots.KeepAwake" -as [type])) {
            Add-Type -ErrorAction Stop -TypeDefinition @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Threading;

namespace WinDots
{
    public static class KeepAwake
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct ReasonContext
        {
            public uint Version;
            public uint Flags;
            [MarshalAs(UnmanagedType.LPWStr)]
            public string SimpleReasonString;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct LastInputInfo
        {
            public uint Size;
            public uint Time;
        }

        private const uint SimpleStringFlag = 1;
        private const int DisplayRequired = 0;
        private const int SystemRequired = 1;
        private const uint MouseMove = 1;
        private const int IdleMs = 30000;

        // Held for the life of the process; Windows ends the request when it exits. The
        // timer is kept here too, as one nothing refers to gets garbage collected.
        private static IntPtr request = IntPtr.Zero;
        private static Timer nudge;

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr PowerCreateRequest(ref ReasonContext context);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool PowerSetRequest(IntPtr powerRequest, int requestType);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool CloseHandle(IntPtr handle);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetLastInputInfo(ref LastInputInfo info);

        [DllImport("user32.dll")]
        private static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extraInfo);

        public static void Enable(string reason)
        {
            if (request != IntPtr.Zero) { return; }

            ReasonContext context = new ReasonContext();
            context.Flags = SimpleStringFlag;
            context.SimpleReasonString = reason;

            IntPtr handle = PowerCreateRequest(ref context);
            if (handle == IntPtr.Zero || handle == new IntPtr(-1))
            {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }

            if (!PowerSetRequest(handle, SystemRequired) || !PowerSetRequest(handle, DisplayRequired))
            {
                int error = Marshal.GetLastWin32Error();
                CloseHandle(handle);
                throw new Win32Exception(error);
            }

            request = handle;
            nudge = new Timer(NudgeIdleTime, null, IdleMs, IdleMs);
        }

        // Only when nobody has touched the PC for 30 seconds, so it never gets in the way
        private static void NudgeIdleTime(object state)
        {
            LastInputInfo info = new LastInputInfo();
            info.Size = (uint)Marshal.SizeOf(typeof(LastInputInfo));

            if (GetLastInputInfo(ref info) && unchecked((uint)Environment.TickCount - info.Time) >= IdleMs)
            {
                mouse_event(MouseMove, 0, 0, 0, UIntPtr.Zero);
            }
        }
    }
}
"@
        }

        [WinDots.KeepAwake]::Enable("WinDots post-install in progress")
    }
    catch {
        Write-Step "Could not keep the PC awake, so the screen may turn off or lock: $($_.Exception.Message)" -TextColor Yellow
    }
}

function Enable-AutoLogon {
    <#
    .SYNOPSIS
        Signs a local account in automatically at boot.

    .DESCRIPTION
        Writes the Winlogon auto sign-in values. With a password, it is
        stored as the DefaultPassword LSA secret (SYSTEM-only, what
        Sysinternals Autologon does), never in plain text in the registry.
        Without one (the account has no password yet), an empty
        DefaultPassword registry value is written instead, which Winlogon
        needs to sign a blank-password account in.

        LogonCount 0 (the default) signs in at every boot. A higher count is
        decremented on every boot that reaches the sign-in screen, including
        an extra boot that finishes updates, and auto sign-in turns off at the
        boot after it reaches 0.

    .EXAMPLE
        Enable-AutoLogon -LogonCount 3

    .EXAMPLE
        Enable-AutoLogon -Password (Get-WinDotsAccountPassword)
    #>
    [CmdletBinding()]
    param(
        [string]$UserName = $env:USERNAME,

        [securestring]$Password,

        # The computer name for a local account
        [string]$Domain = $env:COMPUTERNAME,

        [ValidateRange(0, 99)]
        [int]$LogonCount = 0
    )

    Add-LsaSecretType

    $WinlogonKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon"

    if ($Password -and $Password.Length -gt 0) {
        $BSTR = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)

        try {
            [WinDots.LsaSecret]::Set("DefaultPassword", [Runtime.InteropServices.Marshal]::PtrToStringBSTR($BSTR))
        }
        finally {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($BSTR)
        }

        # Make sure no plain-text copy is left behind in the registry
        Remove-RegValue -Path $WinlogonKey -Name "DefaultPassword"
    }
    else {
        [WinDots.LsaSecret]::Remove("DefaultPassword")
        Set-RegValue -Path $WinlogonKey -Name "DefaultPassword" -Value "" -Type String
    }

    Set-RegValue -Path $WinlogonKey -Name "AutoAdminLogon"    -Value "1"       -Type String
    Set-RegValue -Path $WinlogonKey -Name "DefaultUserName"   -Value $UserName -Type String
    Set-RegValue -Path $WinlogonKey -Name "DefaultDomainName" -Value $Domain   -Type String

    if ($LogonCount -gt 0) {
        Set-RegValue -Path $WinlogonKey -Name "AutoLogonCount" -Value $LogonCount -Type DWord
    }
    else {
        Remove-RegValue -Path $WinlogonKey -Name "AutoLogonCount"
    }
}

function Disable-AutoLogon {
    <#
    .SYNOPSIS
        Turns off automatic sign-in and deletes the stored password.

    .EXAMPLE
        Disable-AutoLogon
    #>
    [CmdletBinding()]
    param()

    Add-LsaSecretType

    $WinlogonKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon"

    [WinDots.LsaSecret]::Remove("DefaultPassword")
    Set-RegValue -Path $WinlogonKey -Name "AutoAdminLogon" -Value "0" -Type String
    "AutoLogonCount", "DefaultPassword" | ForEach-Object { Remove-RegValue -Path $WinlogonKey -Name $_ }
}

function Register-WinDotsPhase {
    <#
    .SYNOPSIS
        Points the WinDots post-install logon task at a phase script.

    .DESCRIPTION
        One task, \WinDots\WinDots Post-Install, runs whichever phase comes
        next, so two phases can never start at the same sign-in. It runs in
        UserName's own session on its elevated token (Interactive + Highest):
        the window is visible, no password is stored with the task and there
        is no UAC prompt. It runs at every sign-in by UserName until
        Unregister-WinDotsPhase removes it.

        Phase 1 is Invoke-Bootstrap.ps1, which New-WinDotsISO.ps1 baked into
        ProgramData\WinDots because it runs before there is a network.
        Later phases are downloaded from postinstall/Start-Phase<N>.ps1 on main
        when they are registered, so the task always has a
        script to run even if the network is slow after sign-in.

        -StartNow also starts the task immediately; the first-logon command in
        autounattend.xml uses it, since that sign-in has already happened.

        Throws when the script cannot be staged or the task cannot be
        registered. Returns the registered task.

    .EXAMPLE
        Register-WinDotsPhase -Phase 2
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateRange(1, 9)]
        [int]$Phase,

        [string]$UserName = $env:USERNAME,

        [switch]$StartNow
    )

    $Root = New-Folder -Path (Get-WinDotsRoot)

    if ($Phase -eq 1) {
        $ScriptPath = Join-Path $Root "Invoke-Bootstrap.ps1"

        if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
            throw "$ScriptPath is missing. It is copied into the image by New-WinDotsISO.ps1."
        }
    }
    else {
        $ScriptName = "Start-Phase$Phase.ps1"
        Remove-Path -Path (Join-Path $Root $ScriptName)

        $ScriptPath = @(Save-GitHubFile -Files "postinstall/$ScriptName" -DownloadDirectory $Root)[0]

        if (-not $ScriptPath -or -not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
            throw "Could not stage $ScriptName from GitHub."
        }
    }

    $ModulePath = Join-Path $Root "WinDots.psm1"
    $Launcher   = "Import-Module '$($ModulePath.Replace("'", "''"))'; Start-WinDotsPhase -Path '$($ScriptPath.Replace("'", "''"))'"

    $TaskParams = @{
        TaskName    = "WinDots Post-Install"
        TaskPath    = "\WinDots\"
        Description = "Runs $(Split-Path -Path $ScriptPath -Leaf) when $UserName signs in."
        Action      = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoLogo -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command $Launcher"
        Trigger     = New-ScheduledTaskTrigger -AtLogOn -User "$env:COMPUTERNAME\$UserName"
        Principal   = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$UserName" -LogonType Interactive -RunLevel Highest
        # Tasks otherwise default to below-normal priority and a 72 hour limit
        Settings    = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -Priority 4
    }

    $Task = Register-ScheduledTask @TaskParams -Force -ErrorAction Stop

    if ($StartNow) {
        Start-ScheduledTask -TaskPath "\WinDots\" -TaskName "WinDots Post-Install" -ErrorAction Stop
    }

    $Task
}

function Unregister-WinDotsPhase {
    <#
    .SYNOPSIS
        Removes the WinDots post-install logon task so no further phase runs.

    .EXAMPLE
        Unregister-WinDotsPhase
    #>
    [CmdletBinding()]
    param()

    Get-ScheduledTask -TaskPath "\WinDots\" -TaskName "WinDots Post-Install" -ErrorAction SilentlyContinue |
        Unregister-ScheduledTask -Confirm:$false -ErrorAction Stop
}

function Start-WinDotsPhase {
    <#
    .SYNOPSIS
        Opens a phase script in Windows Terminal, or a console window when Terminal is unavailable.

    .DESCRIPTION
        The post-install logon task runs this from a hidden PowerShell window.
        It waits for the desktop (Wait-UserDesktop), then up to
        TimeoutSeconds for the user's wt.exe alias, which Windows registers
        during the first sign-in, before falling back to a maximized console.
        The command is passed as -EncodedCommand because wt.exe reads any ";"
        on its command line as the start of another tab. The new window
        inherits this process's elevated token, so there is no UAC prompt.

    .EXAMPLE
        Start-WinDotsPhase -Path "C:\ProgramData\WinDots\Start-Phase2.ps1"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [ValidateRange(0, 600)]
        [int]$TimeoutSeconds = 120
    )

    $Launcher       = "`$Host.UI.RawUI.BackgroundColor = 'Black'; Clear-Host; & '$($Path.Replace("'", "''"))'"
    $EncodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Launcher))
    $PowerShellArgs = "-NoLogo -NoProfile -ExecutionPolicy Bypass -EncodedCommand $EncodedCommand"

    $null = Wait-UserDesktop

    $Terminal = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\wt.exe"
    $Deadline = (Get-Date).AddSeconds($TimeoutSeconds)

    while (-not (Test-Path -LiteralPath $Terminal) -and (Get-Date) -lt $Deadline) {
        Start-Sleep -Seconds 2
    }

    if (Test-Path -LiteralPath $Terminal) {
        try {
            Start-Process -FilePath $Terminal -ArgumentList "--window new --maximized new-tab powershell.exe $PowerShellArgs" -ErrorAction Stop
            return
        }
        catch {
            # Terminal is registered but would not start, so the console window below takes over
        }
    }

    Start-Process -FilePath "powershell.exe" -ArgumentList "-WindowStyle Maximized $PowerShellArgs"
}

function Wait-UserDesktop {
    <#
    .SYNOPSIS
        Waits until the signed-in user's desktop has finished loading.

    .DESCRIPTION
        A logon task starts as soon as the user signs in. On a new profile
        that is while the "Hi" screen (FirstLogonAnim.exe) still covers the
        desktop. This waits until that has closed in this session and
        Explorer's taskbar exists, then SettleSeconds more. Returns $true
        when ready, $false after TimeoutSeconds.

    .EXAMPLE
        Wait-UserDesktop | Out-Null
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [ValidateRange(0, 3600)]
        [int]$TimeoutSeconds = 600,

        [ValidateRange(0, 120)]
        [int]$SettleSeconds = 5
    )

    if (-not ("WinDots.ShellWindow" -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace WinDots
{
    public static class ShellWindow
    {
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr FindWindow(string className, string windowName);

        public static bool TaskbarExists()
        {
            return FindWindow("Shell_TrayWnd", null) != IntPtr.Zero;
        }
    }
}
"@
    }

    $SessionId = (Get-Process -Id $PID).SessionId
    $Deadline  = (Get-Date).AddSeconds($TimeoutSeconds)

    $IsReady = {
        $Animation = Get-Process -Name "FirstLogonAnim" -ErrorAction SilentlyContinue | Where-Object SessionId -eq $SessionId
        $Explorer  = Get-Process -Name "explorer" -ErrorAction SilentlyContinue | Where-Object SessionId -eq $SessionId

        -not $Animation -and $Explorer -and [WinDots.ShellWindow]::TaskbarExists()
    }

    while (-not (& $IsReady)) {
        if ((Get-Date) -gt $Deadline) { return $false }
        Start-Sleep -Seconds 2
    }

    Start-Sleep -Seconds $SettleSeconds
    $true
}

function Get-NvidiaGpu {
    <#
    .SYNOPSIS
        Returns this PC's NVIDIA GPU (a Win32_PnPEntity), or nothing when there is none.

    .DESCRIPTION
        Works before any driver is installed: without one the GPU shows as "Microsoft
        Basic Display Adapter", so it is found by PCI vendor ID (VEN_10DE) and display
        class code (CC_03xx), which also leaves out NVIDIA HDMI audio. Phase 2 installs
        the NVIDIA driver when this finds one, so Phase 1 skips NVIDIA's drivers in a
        driver folder.

    .EXAMPLE
        if (Get-NvidiaGpu) { "Phase 2 will install the NVIDIA driver" }
    #>
    [CmdletBinding()]
    param()

    @(
        Get-CimInstance -ClassName Win32_PnPEntity |
            Where-Object {
                $_.PNPDeviceID -like "PCI\VEN_10DE*" -and
                (@($_.HardwareID) + @($_.CompatibleID)) -match '^PCI\\VEN_10DE&CC_03'
            }
    )[0]
}

function Test-NvidiaDriverInf {
    <#
    .SYNOPSIS
        Tells whether a driver INF is NVIDIA's: its provider is NVIDIA, or it is for an
        NVIDIA device (VEN_10DE: the GPU, its HDMI audio, its USB-C controller).

    .DESCRIPTION
        The provider check matches tools/Export-Drivers.ps1, which leaves out the same
        drivers by ProviderName. A provider written as %Token% is looked up in the INF's
        [Strings]. ReadAllText reads both ANSI and UTF-16 INFs (by their byte order mark).

    .EXAMPLE
        Test-NvidiaDriverInf -Path "D:\Drivers\nv_dispig.inf_amd64_0123\nv_dispig.inf"
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $Text = [System.IO.File]::ReadAllText($Path)

    if ($Text -match 'VEN_10DE') {
        return $true
    }

    if ($Text -notmatch '(?im)^[ \t]*Provider[ \t]*=[ \t]*([^;\r\n]+)') {
        return $false
    }

    $Provider = $Matches[1].Trim().Trim('"')

    if ($Provider -match '^%(.+)%$') {
        $Token = [regex]::Escape($Matches[1])

        if ($Text -match "(?im)^[ \t]*$Token[ \t]*=[ \t]*`"?([^`";\r\n]*)") {
            $Provider = $Matches[1]
        }
    }

    $Provider -match 'NVIDIA'
}

function Get-InfClass {
    <#
    .SYNOPSIS
        Returns a driver INF's device class (Class= in [Version]), such as System, Display,
        Extension or SoftwareComponent; an empty string when it has none.

    .DESCRIPTION
        Driver packages come in three parts: the driver, an Extension with model-specific
        settings, and SoftwareComponents with the vendor's services and apps. Phase 1 installs
        SoftwareComponents only from an allowlist. A class written as %Token% is looked up in
        the INF's [Strings]. ReadAllText reads both ANSI and UTF-16 INFs.

    .EXAMPLE
        Get-InfClass -Path "D:\Drivers\SoftwareComponent\igcc_dch.inf\igcc_dch.inf"
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $Text = [System.IO.File]::ReadAllText($Path)

    # ClassGuid= doesn't match: "Class" has to be followed by the equals sign
    if ($Text -notmatch '(?im)^[ \t]*Class[ \t]*=[ \t]*([^;\r\n]+)') {
        return ""
    }

    $Class = $Matches[1].Trim().Trim('"')

    if ($Class -match '^%(.+)%$') {
        $Token = [regex]::Escape($Matches[1])

        if ($Text -match "(?im)^[ \t]*$Token[ \t]*=[ \t]*`"?([^`";\r\n]*)") {
            $Class = $Matches[1]
        }
    }

    $Class.Trim()
}

function Disable-WinDotsDriverService {
    <#
    .SYNOPSIS
        Turns off (Disabled, and stops) services that come with drivers but do nothing needed
        here. A service that isn't there is skipped.

    .DESCRIPTION
        Run in Phase 1 and again in Phase 2: some only appear after the reboot between them
        (HP's audio analytics, from the hotkey software component) or with the NVIDIA driver
        Phase 2 installs (NVWMI).

        - ASUS: the System Control Interface driver runs the Fn keys and keyboard backlight
          through ASUSOptimization (left on) and brings MyASUS's helpers with it. The DialPad
          service only matters on ProArt models with a DialPad.
        - AMD, Dolby, HP: crash reporting, telemetry and support for vendor apps.
        - Intel: RST's middleware service, for Intel's storage app.
        - NVIDIA: NVWMI, a WMI provider for managing workstation GPUs from scripts.

        Writes a line with what was turned off.

    .EXAMPLE
        Disable-WinDotsDriverService
    #>
    [CmdletBinding()]
    param(
        [string[]]$Name = @(
            "AsusAppService", "ASUSSoftwareManager", "ASUSSwitch", "ASUSSystemAnalysis", "ASUSSystemDiagnosis",
            "AsusDialPadService",
            "AMD Crash Defender Service", "AmdPpkgSvc", "AMD External Events Utility", "amdpmfservice",
            "DolbyDAXAPI",
            "HPAudioAnalytics",
            "RstMwService",
            "NVWMI"
        )
    )

    $TurnedOff = @(
        foreach ($ServiceName in $Name) {
            $Service = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue

            if (-not $Service -or ($Service.StartType -eq "Disabled" -and $Service.Status -eq "Stopped")) {
                continue
            }

            try {
                Set-Service -Name $ServiceName -StartupType Disabled -ErrorAction Stop
                Stop-Service -Name $ServiceName -Force -ErrorAction SilentlyContinue
                $Service.DisplayName
            }
            catch {
                Write-Step "Could not turn off $($Service.DisplayName): $($_.Exception.Message)" -TextColor Yellow
            }
        }
    )

    if ($TurnedOff) {
        Write-Step "Turned off: $($TurnedOff -join ', ')."
    }
    else {
        Write-Step "None to turn off."
    }
}

function Get-WinDotsHiddenCommand {
    <#
    .SYNOPSIS
        The command line that runs a PowerShell script with no window, for RunOnce.

    .DESCRIPTION
        See New-WinDotsHiddenTaskAction.

    .EXAMPLE
        Get-WinDotsHiddenCommand -Script "C:\ProgramData\WinDots\Scripts\Set-WallpaperSlideshow.ps1"
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Script
    )

    $Action = New-WinDotsHiddenTaskAction -Script $Script
    "`"$($Action.Execute)`" $($Action.Arguments)"
}

function New-WinDotsHiddenTaskAction {
    <#
    .SYNOPSIS
        A scheduled task action that runs a PowerShell script with no window.

    .DESCRIPTION
        Runs powershell.exe -File through WinDotsLauncher.exe /hidden, which
        Start-Phase1.ps1 builds in ProgramData\WinDots\Scripts: no console window
        at all, and the task's result is the script's exit code. Not
        conhost.exe --headless: started at sign-in, before a console had been
        opened in the session, that failed with "The system cannot find the
        path specified" (0x80070003) and ran nothing.

        Throws when the launcher hasn't been built.

    .EXAMPLE
        New-WinDotsHiddenTaskAction -Script (Save-WinDotsTaskScript -Name "Mount-NasDrive.ps1")
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Script,

        # Added after the script path, as typed
        [string]$Arguments
    )

    $Launcher = Join-Path (Get-WinDotsRoot) "Scripts\WinDotsLauncher.exe"

    if (-not (Test-Path -LiteralPath $Launcher -PathType Leaf)) {
        throw "$Launcher is missing. Start-Phase1.ps1 builds it."
    }

    $Argument = "/hidden powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$Script`""

    if ($Arguments) {
        $Argument += " $Arguments"
    }

    New-ScheduledTaskAction -Execute $Launcher -Argument $Argument
}

function Register-WinDotsElevatedTask {
    <#
    .SYNOPSIS
        Registers an on-demand task that runs a command elevated for the signed-in user.

    .DESCRIPTION
        "Run with highest privileges" starts elevated without a UAC prompt; a
        shortcut then just starts the task (WinDotsLauncher.exe or schtasks.exe),
        from the user's normal, unelevated token. The task's access list comes from
        the elevated session that registers it, which gives it to Administrators,
        and an unelevated token only has Administrators as deny-only: starting the
        task gets "Access is denied". So the task gets an extra entry letting this
        user (post-install's account, also its principal) read and run it.
        No time limit, and several instances can run at once.

    .EXAMPLE
        Register-WinDotsElevatedTask -TaskName "PowerShell ISE (Admin)" -Execute "PowerShell_ISE.exe"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$TaskName,

        [Parameter(Mandatory)]
        [string]$Execute,

        [string]$Argument,

        [string]$Description
    )

    $ActionParams = @{ Execute = $Execute }
    if ($Argument) { $ActionParams.Argument = $Argument }

    $TaskParams = @{
        TaskName  = $TaskName
        TaskPath  = "\WinDots\"
        Action    = New-ScheduledTaskAction @ActionParams
        Principal = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$env:USERNAME" `
                        -LogonType Interactive -RunLevel Highest
        Settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                        -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances Parallel
    }

    if ($Description) { $TaskParams.Description = $Description }

    Register-ScheduledTask @TaskParams -Force -ErrorAction Stop | Out-Null

    # Let this user read (GR) and run (GX) the task without elevating. GetSecurityDescriptor(4)
    # returns just the access list, so the new entry is appended to it. The principal already
    # gets read-only (FR), which is not enough to run it; Windows stores GRGX as 0x1200a9.
    $UserSid  = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $Service  = New-Object -ComObject Schedule.Service
    $Service.Connect()
    $Task     = $Service.GetFolder("\WinDots").GetTask($TaskName)
    $Sddl     = $Task.GetSecurityDescriptor(4)

    if ($Sddl -notmatch [regex]::Escape("(A;;0x1200a9;;;$UserSid)")) {
        $Task.SetSecurityDescriptor("$Sddl(A;;GRGX;;;$UserSid)", 0)
    }
}

#endregion Post-install
