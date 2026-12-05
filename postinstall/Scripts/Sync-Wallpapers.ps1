<#
.SYNOPSIS
    Mirrors the wallpapers repo (wallpapers\ and pfp\) into ProgramData\WinDots\Wallpapers.

.DESCRIPTION
    Run once by Start-Phase1.ps1, then daily by the \WinDots\Sync Wallpapers task as
    SYSTEM (followed by Set-AccountPicture.ps1). There is no Git on the PC at Phase 1, so
    instead of a clone it lists the repo's files with one unauthenticated GitHub API call
    (the limit is 60 an hour) and downloads each file that is missing or differs: same
    size and same Git blob hash means unchanged. A file deleted from the repo is deleted
    here too, as are folders left empty; nothing is deleted when the listing fails or
    comes back empty or truncated.

    Each download goes to <name>.download first and is renamed when complete, so the
    slideshow never shows half a file; leftovers of an interrupted run are deleted.
    Changes, failures and a summary line per run are written to the console and to
    ProgramData\WinDots\Logs\Sync-Wallpapers.log, which starts over past 1 MB. Exits 1
    when anything failed, 0 otherwise.

.EXAMPLE
    & "$env:ProgramData\WinDots\Scripts\Sync-Wallpapers.ps1"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-04
    Last Updated: 2026-12-04
#>
param(
    # owner/name of a public repository
    [string]$Repository = "taylorstools/wallpapers",
    [string]$Branch = "main",
    [string]$Destination = (Join-Path $env:ProgramData "WinDots\Wallpapers")
)

$ErrorActionPreference = "Stop"
# Invoke-WebRequest's progress bar slows 5.1's downloads to a crawl
$ProgressPreference = "SilentlyContinue"

$LogFile = Join-Path $env:ProgramData "WinDots\Logs\Sync-Wallpapers.log"

New-Item -Path (Split-Path -Path $LogFile), $Destination -ItemType Directory -Force | Out-Null

if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 1MB) {
    Remove-Item -LiteralPath $LogFile -Force
}

#region Functions

function Write-Log {
    param([string]$Message)

    $Line = "{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $Message
    Write-Host $Line
    Add-Content -LiteralPath $LogFile -Value $Line
}

function Get-GitBlobHash {
    <#
    .SYNOPSIS
        Returns a file's Git blob hash (SHA-1 of "blob <size>\0" and the content), as the API lists it.
    #>
    param([string]$Path)

    $Bytes  = [System.IO.File]::ReadAllBytes($Path)
    $Header = [System.Text.Encoding]::ASCII.GetBytes("blob $($Bytes.Length)`0")
    $Sha1   = [System.Security.Cryptography.SHA1]::Create()

    try {
        [void]$Sha1.TransformBlock($Header, 0, $Header.Length, $null, 0)
        [void]$Sha1.TransformFinalBlock($Bytes, 0, $Bytes.Length)
        ($Sha1.Hash | ForEach-Object { $_.ToString("x2") }) -join ""
    }
    finally {
        $Sha1.Dispose()
    }
}

#endregion Functions

#region List the repository

try {
    $Tree   = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repository/git/trees/$($Branch)?recursive=1" -UseBasicParsing
    # 5.1 passes a JSON array down the pipeline as one object; a variable unrolls it
    $Entries = $Tree.tree
    $Remote  = @($Entries | Where-Object type -eq "blob")
}
catch {
    Write-Log "Could not list ${Repository}: $($_.Exception.Message)"
    exit 1
}

#endregion List the repository

#region Download new and changed files

Get-ChildItem -LiteralPath $Destination -Filter "*.download" -File -Recurse | Remove-Item -Force

$Missing = @(
    $Remote | Where-Object {
        $Local = Join-Path $Destination ($_.path -replace "/", "\")
        $Item  = Get-Item -LiteralPath $Local -ErrorAction SilentlyContinue

        -not $Item -or $Item.Length -ne $_.size -or (Get-GitBlobHash -Path $Local) -ne $_.sha
    }
)

if ($Missing) {
    Write-Log ("Downloading {0} file(s), {1:N0} MB, from {2}..." -f $Missing.Count, (($Missing | Measure-Object -Property size -Sum).Sum / 1MB), $Repository)
}

$Results = @(
    $Missing | ForEach-Object {
        $Target  = Join-Path $Destination ($_.path -replace "/", "\")
        $Partial = "$Target.download"
        $Url     = "https://raw.githubusercontent.com/$Repository/$Branch/" +
                   (($_.path -split "/" | ForEach-Object { [System.Uri]::EscapeDataString($_) }) -join "/")

        try {
            New-Item -Path (Split-Path -Path $Target) -ItemType Directory -Force | Out-Null
            Invoke-WebRequest -Uri $Url -OutFile $Partial -UseBasicParsing
            Move-Item -LiteralPath $Partial -Destination $Target -Force
            Write-Log "Downloaded $($_.path)."
            $true
        }
        catch {
            Remove-Item -LiteralPath $Partial -Force -ErrorAction SilentlyContinue
            Write-Log "Could not download $($_.path): $($_.Exception.Message)"
            $false
        }
    }
)

#endregion Download new and changed files

#region Delete files no longer in the repository

$Removed = @(
    if ($Remote -and -not $Tree.truncated) {
        $RemotePaths = @($Remote | ForEach-Object { $_.path -replace "/", "\" })

        Get-ChildItem -LiteralPath $Destination -File -Recurse |
            Where-Object { $_.FullName.Substring($Destination.TrimEnd("\").Length + 1) -notin $RemotePaths } |
            ForEach-Object {
                Remove-Item -LiteralPath $_.FullName -Force
                Write-Log "Deleted $($_.FullName): no longer in $Repository."
                $_
            }

        # Deepest first, so a folder whose subfolders were all empty goes too
        Get-ChildItem -LiteralPath $Destination -Directory -Recurse |
            Sort-Object -Property { $_.FullName.Length } -Descending |
            Where-Object { -not (Get-ChildItem -LiteralPath $_.FullName -Force) } |
            Remove-Item -Force
    }
)

#endregion Delete files no longer in the repository

$Failed = @($Results | Where-Object { -not $_ }).Count

Write-Log ("Checked {0}: {1} file(s), {2} downloaded, {3} deleted, {4} failed." -f
    $Repository, $Remote.Count, ($Results.Count - $Failed), $Removed.Count, $Failed)

# Always set, so a caller's $LASTEXITCODE is this run's
exit ([int]($Failed -gt 0))
