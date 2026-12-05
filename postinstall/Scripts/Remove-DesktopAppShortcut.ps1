<#
.SYNOPSIS
    Removes the shortcuts installers put on the desktop and keeps the ones you made.

.DESCRIPTION
    Run at sign-in, every 30 minutes and after each topgrade run by the
    \WinDots\Remove Desktop App Shortcuts task, as the signed-in user with highest
    privileges (the Public Desktop needs it). Installers, and app updates, put back a
    desktop shortcut you deleted, so this keeps removing them.

    A .lnk on the desktop's top level is an app shortcut, and removed, when it is:
    - on the Public Desktop: only installers and administrators write there, or
    - on your Desktop, and a Start menu shortcut (yours or all users') has the same
      target, or the same name unless it points to a folder. Installers that add a
      desktop shortcut add a Start menu one too; a shortcut you made to a folder, a file,
      a share or a portable program has none.

    A shortcut kept in a folder on the desktop is never touched, and nor are .url files.
    Each removal (name and target, to recreate it by hand) and each failure is written to
    the console and to ProgramData\WinDots\Logs\Remove-DesktopAppShortcut.log. The log
    starts over when it passes 1 MB.

.EXAMPLE
    & "$env:ProgramData\WinDots\Scripts\Remove-DesktopAppShortcut.ps1"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-04
    Last Updated: 2026-12-04
#>

$LogFile = Join-Path $env:ProgramData "WinDots\Logs\Remove-DesktopAppShortcut.log"

New-Item -Path (Split-Path -Path $LogFile) -ItemType Directory -Force | Out-Null

if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 1MB) {
    Remove-Item -LiteralPath $LogFile -Force
}

$Shell = New-Object -ComObject WScript.Shell

#region Functions

function Write-Log {
    param([string]$Message)

    $Line = "{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $Message
    Write-Host $Line
    Add-Content -LiteralPath $LogFile -Value $Line
}

function Get-ShortcutTarget {
    <#
    .SYNOPSIS
        Returns a .lnk's target path, or an empty string (Store apps, unreadable shortcuts).
    #>
    param([string]$Path)

    try {
        $Shell.CreateShortcut($Path).TargetPath
    }
    catch {
        ""
    }
}

#endregion Functions

#region Find app shortcuts

$StartMenuShortcuts = @(
    [Environment]::GetFolderPath("StartMenu"), [Environment]::GetFolderPath("CommonStartMenu") |
        ForEach-Object { Get-ChildItem -LiteralPath $_ -Filter "*.lnk" -File -Recurse -ErrorAction SilentlyContinue }
)

$StartMenuTargets = @($StartMenuShortcuts | ForEach-Object { Get-ShortcutTarget -Path $_.FullName } | Where-Object { $_ })
$StartMenuNames   = @($StartMenuShortcuts.BaseName)

$PublicShortcuts = Get-ChildItem -LiteralPath ([Environment]::GetFolderPath("CommonDesktopDirectory")) `
    -Filter "*.lnk" -File -ErrorAction SilentlyContinue

$UserShortcuts = Get-ChildItem -LiteralPath ([Environment]::GetFolderPath("Desktop")) `
    -Filter "*.lnk" -File -ErrorAction SilentlyContinue |
    Where-Object {
        $Target = Get-ShortcutTarget -Path $_.FullName

        ($Target -and $Target -in $StartMenuTargets) -or
        ($_.BaseName -in $StartMenuNames -and -not ($Target -and (Test-Path -LiteralPath $Target -PathType Container)))
    }

#endregion Find app shortcuts

#region Remove them

@($PublicShortcuts) + @($UserShortcuts) | Where-Object { $_ } | ForEach-Object {
    $Target = Get-ShortcutTarget -Path $_.FullName

    try {
        Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop
        Write-Log "Removed $($_.FullName) -> $Target"
    }
    catch {
        Write-Log "Could not remove $($_.FullName): $($_.Exception.Message)"
    }
}

#endregion Remove them
