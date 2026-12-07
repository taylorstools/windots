<#
.SYNOPSIS
    Sets the desktop background to a slideshow of a folder: shuffled, every 10 minutes, Fill.

.DESCRIPTION
    Uses Windows' IDesktopWallpaper COM interface, the one Settings uses. Explorer hosts it,
    and an elevated process can't reach a non-elevated Explorer's COM classes, so
    Start-Phase1.ps1 runs this from HKCU's RunOnce at the next sign-in, not elevated.

    It retries for up to 2 minutes while Explorer starts. When the folder has no images yet
    (the first download failed) or the slideshow can't be set, it adds itself to RunOnce
    again to retry at the next sign-in. Settings offers 1, 10 and 30 minutes, 1 and 6 hours
    and 1 day; any other IntervalMinutes works but shows blank there.

    Logs to %LOCALAPPDATA%\WinDots\Logs\Set-WallpaperSlideshow.log.

.EXAMPLE
    & "$env:ProgramData\WinDots\Scripts\Set-WallpaperSlideshow.ps1" -IntervalMinutes 30 -InOrder

.NOTES
    Author      : taylorstools
    Created     : 2026-12-04
    Last Updated: 2026-12-06
#>
param(
    # The wallpapers folder of the repo Sync-Wallpapers.ps1 mirrors
    [string]$Folder = (Join-Path $env:ProgramData "WinDots\Wallpapers\wallpapers"),
    [ValidateRange(1, 1440)]
    [int]$IntervalMinutes = 10,
    # Show the images in name order instead of shuffled
    [switch]$InOrder
)

$ErrorActionPreference = "Stop"

$LogFile = Join-Path $env:LOCALAPPDATA "WinDots\Logs\Set-WallpaperSlideshow.log"
New-Item -Path (Split-Path -Path $LogFile) -ItemType Directory -Force | Out-Null

#region Functions

function Write-Log {
    param([string]$Message)

    $Line = "{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $Message
    Write-Host $Line
    Add-Content -LiteralPath $LogFile -Value $Line
}

function Register-Retry {
    <#
    .SYNOPSIS
        Runs this script again, hidden and not elevated, at the next sign-in.
    #>
    # WinDotsLauncher.exe /hidden, as New-WinDotsHiddenTaskAction in WinDots.psm1 does
    $Launcher = Join-Path $env:ProgramData "WinDots\Scripts\WinDotsLauncher.exe"

    Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce" -Name "WinDots Wallpaper Slideshow" `
        -Value "`"$Launcher`" /hidden powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""

    Write-Log "Will try again at the next sign-in."
}

#endregion Functions

#region Desktop wallpaper interop

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace WinDotsWallpaper
{
    // shobjidl_core.h; the methods must stay in this order
    [ComImport, Guid("B92B56A9-8B55-4E14-9A89-0199BBB6F93B"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IDesktopWallpaper
    {
        void SetWallpaper([MarshalAs(UnmanagedType.LPWStr)] string monitorId, [MarshalAs(UnmanagedType.LPWStr)] string wallpaper);
        [return: MarshalAs(UnmanagedType.LPWStr)] string GetWallpaper([MarshalAs(UnmanagedType.LPWStr)] string monitorId);
        [return: MarshalAs(UnmanagedType.LPWStr)] string GetMonitorDevicePathAt(uint monitorIndex);
        uint GetMonitorDevicePathCount();
        void GetMonitorRECT([MarshalAs(UnmanagedType.LPWStr)] string monitorId, out Rect displayRect);
        void SetBackgroundColor(uint color);
        uint GetBackgroundColor();
        void SetPosition(int position);
        int GetPosition();
        void SetSlideshow(IntPtr items);
        IntPtr GetSlideshow();
        void SetSlideshowOptions(int options, uint slideshowTick);
        void GetSlideshowOptions(out int options, out uint slideshowTick);
        void AdvanceSlideshow([MarshalAs(UnmanagedType.LPWStr)] string monitorId, int direction);
        int GetStatus();
        void Enable([MarshalAs(UnmanagedType.Bool)] bool enable);
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct Rect
    {
        public int Left, Top, Right, Bottom;
    }

    public static class Slideshow
    {
        const int PositionFill = 4;
        const int OptionShuffle = 1;

        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        static extern void SHCreateItemFromParsingName(string path, IntPtr bindContext, ref Guid riid, out IntPtr item);

        [DllImport("shell32.dll", PreserveSig = false)]
        static extern void SHCreateShellItemArrayFromShellItem(IntPtr item, ref Guid riid, out IntPtr array);

        public static void Set(string folder, bool shuffle, uint intervalMs)
        {
            Guid shellItem      = new Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE");
            Guid shellItemArray = new Guid("B63EA76D-1F85-456F-A19C-48159EFA858B");
            IntPtr item  = IntPtr.Zero;
            IntPtr array = IntPtr.Zero;

            // The DesktopWallpaper class, which Explorer registers
            Type type = Type.GetTypeFromCLSID(new Guid("C2CF3110-460E-4fc1-B9D0-8A1C0C9CC4BD"));
            IDesktopWallpaper wallpaper = (IDesktopWallpaper)Activator.CreateInstance(type);

            try
            {
                SHCreateItemFromParsingName(folder, IntPtr.Zero, ref shellItem, out item);
                SHCreateShellItemArrayFromShellItem(item, ref shellItemArray, out array);

                wallpaper.SetPosition(PositionFill);
                wallpaper.SetSlideshowOptions(shuffle ? OptionShuffle : 0, intervalMs);
                wallpaper.SetSlideshow(array);
            }
            finally
            {
                if (array != IntPtr.Zero) { Marshal.Release(array); }
                if (item != IntPtr.Zero) { Marshal.Release(item); }
                Marshal.ReleaseComObject(wallpaper);
            }
        }
    }
}
"@

#endregion Desktop wallpaper interop

#region Set the slideshow

$Images = @(
    Get-ChildItem -LiteralPath $Folder -File -ErrorAction SilentlyContinue |
        Where-Object Extension -in ".jpg", ".jpeg", ".png", ".bmp"
)

if (-not $Images) {
    Write-Log "No wallpapers in $Folder yet."
    Register-Retry
    exit 1
}

# At sign-in, RunOnce can start this before Explorer has registered the class, so it retries
$Deadline = (Get-Date).AddMinutes(2)

while ($true) {
    try {
        [WinDotsWallpaper.Slideshow]::Set($Folder, -not $InOrder, [uint32]($IntervalMinutes * 60000))
        break
    }
    catch {
        if ((Get-Date) -gt $Deadline) {
            Write-Log "Could not set the slideshow: $($_.Exception.Message)"
            Register-Retry
            exit 1
        }

        Start-Sleep -Seconds 5
    }
}

Write-Log ("Desktop background: slideshow of {0} images in {1}, {2}, every {3} minutes." -f
    $Images.Count, $Folder, $(if ($InOrder) { "in order" } else { "shuffled" }), $IntervalMinutes)

#endregion Set the slideshow
