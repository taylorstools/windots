<#
.SYNOPSIS
    Keeps the lock screen picture the same as the desktop wallpaper.

.DESCRIPTION
    Started at sign-in by the \WinDots\Sync Lock Screen task, as the signed-in user, not
    elevated, and keeps running: every IntervalSeconds it reads the first monitor's
    current wallpaper and, when that changed, makes it the lock screen picture. With the
    lock screen off (NoLockScreen), the sign-in screen shows that picture behind the
    password box.

    The wallpaper comes from Windows' IDesktopWallpaper interface, which Explorer hosts,
    so it is read again on the next pass while Explorer starts. When that gives no file
    (some slideshow states), the copy Windows keeps of what it shows
    (%APPDATA%\Microsoft\Windows\Themes\TranscodedWallpaper) is used instead. The picture
    is set with the Windows.System.UserProfile.LockScreen API, as Settings does; it also
    switches the lock screen from Windows Spotlight to Picture.

    Changes and errors (each error once until it changes) are logged to
    %LOCALAPPDATA%\WinDots\Logs\Sync-LockScreen.log, which starts over past 1 MB.

.EXAMPLE
    & "$env:ProgramData\WinDots\Scripts\Sync-LockScreen.ps1" -IntervalSeconds 10

.NOTES
    Author      : taylorstools
    Created     : 2026-12-05
    Last Updated: 2026-12-05
#>
param(
    [ValidateRange(5, 3600)]
    [int]$IntervalSeconds = 30
)

$ErrorActionPreference = "Stop"

$LogFile        = Join-Path $env:LOCALAPPDATA "WinDots\Logs\Sync-LockScreen.log"
$Transcoded     = Join-Path $env:APPDATA "Microsoft\Windows\Themes\TranscodedWallpaper"
$TranscodedCopy = Join-Path $env:LOCALAPPDATA "WinDots\LockScreen.jpg"

New-Item -Path (Split-Path -Path $LogFile) -ItemType Directory -Force | Out-Null

#region Desktop wallpaper interop

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace WinDotsLockScreen
{
    // shobjidl_core.h: only the first methods, which must stay in this order
    [ComImport, Guid("B92B56A9-8B55-4E14-9A89-0199BBB6F93B"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IDesktopWallpaper
    {
        void SetWallpaper([MarshalAs(UnmanagedType.LPWStr)] string monitorId, [MarshalAs(UnmanagedType.LPWStr)] string wallpaper);
        [return: MarshalAs(UnmanagedType.LPWStr)] string GetWallpaper([MarshalAs(UnmanagedType.LPWStr)] string monitorId);
        [return: MarshalAs(UnmanagedType.LPWStr)] string GetMonitorDevicePathAt(uint monitorIndex);
        uint GetMonitorDevicePathCount();
    }

    public static class Wallpaper
    {
        // The first monitor's current wallpaper, or an empty string
        public static string Current()
        {
            Type type = Type.GetTypeFromCLSID(new Guid("C2CF3110-460E-4fc1-B9D0-8A1C0C9CC4BD"));
            IDesktopWallpaper wallpaper = (IDesktopWallpaper)Activator.CreateInstance(type);

            try
            {
                if (wallpaper.GetMonitorDevicePathCount() == 0) { return ""; }
                return wallpaper.GetWallpaper(wallpaper.GetMonitorDevicePathAt(0)) ?? "";
            }
            finally
            {
                Marshal.ReleaseComObject(wallpaper);
            }
        }
    }
}
"@

#endregion Desktop wallpaper interop

#region Windows Runtime

Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
$null = [Windows.System.UserProfile.LockScreen, Windows.System.UserProfile, ContentType = WindowsRuntime]

# PowerShell can't await; AsTask turns a Windows Runtime call into a Task to wait on
$AsTask = [System.WindowsRuntimeSystemExtensions].GetMethods() |
    Where-Object { $_.Name -eq "AsTask" -and $_.GetParameters().Count -eq 1 }
$AsTaskOperation = $AsTask | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' }
$AsTaskAction    = $AsTask | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq "IAsyncAction" }

#endregion Windows Runtime

#region Functions

function Write-Log {
    param([string]$Message)

    if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 1MB) {
        Remove-Item -LiteralPath $LogFile -Force
    }

    $Line = "{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $Message
    Write-Host $Line
    Add-Content -LiteralPath $LogFile -Value $Line
}

function Get-CurrentWallpaper {
    <#
    .SYNOPSIS
        Returns the current wallpaper's Path and a Key that changes when the picture does.
    #>
    $Path = [WinDotsLockScreen.Wallpaper]::Current()

    if ($Path -and (Test-Path -LiteralPath $Path -PathType Leaf)) {
        $File = Get-Item -LiteralPath $Path
        return [pscustomobject]@{ Path = $File.FullName; Key = "$($File.FullName)|$($File.LastWriteTimeUtc.Ticks)" }
    }

    if (-not (Test-Path -LiteralPath $Transcoded -PathType Leaf)) {
        throw "Windows reports no current wallpaper."
    }

    # The Runtime picks the decoder by extension; Windows keeps this copy as a JPEG
    $File = Get-Item -LiteralPath $Transcoded
    $Key  = "$Transcoded|$($File.LastWriteTimeUtc.Ticks)"

    if ($Key -ne $script:LastKey) {
        Copy-Item -LiteralPath $Transcoded -Destination $TranscodedCopy -Force
    }

    [pscustomobject]@{ Path = $TranscodedCopy; Key = $Key }
}

function Set-LockScreenImage {
    param([string]$Path)

    $Task = $AsTaskOperation.MakeGenericMethod([Windows.Storage.StorageFile]).Invoke($null,
        @([Windows.Storage.StorageFile]::GetFileFromPathAsync($Path)))
    $Task.Wait() | Out-Null

    $AsTaskAction.Invoke($null, @([Windows.System.UserProfile.LockScreen]::SetImageFileAsync($Task.Result))).Wait() | Out-Null
}

#endregion Functions

#region Sync

$LastKey   = $null
$LastError = $null

while ($true) {
    try {
        $Wallpaper = Get-CurrentWallpaper

        if ($Wallpaper.Key -ne $LastKey) {
            Set-LockScreenImage -Path $Wallpaper.Path
            Write-Log "Lock screen: $($Wallpaper.Path)"
            $LastKey = $Wallpaper.Key
        }

        $LastError = $null
    }
    catch {
        # A Task wraps the Runtime's error in an AggregateException
        $Message = $_.Exception.GetBaseException().Message

        if ($Message -ne $LastError) {
            Write-Log "Could not sync the lock screen: $Message"
            $LastError = $Message
        }
    }

    Start-Sleep -Seconds $IntervalSeconds
}

#endregion Sync
