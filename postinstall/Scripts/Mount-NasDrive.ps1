<#
.SYNOPSIS
    Keeps the NAS drive mapped only while the NAS answers, so Explorer never hangs on it.

.DESCRIPTION
    Run at sign-in by the \WinDots\Mount NAS Drive task, as the signed-in user and not
    elevated (a drive mapped from an elevated token doesn't show in Explorer;
    EnableLinkedConnections, set offline, makes it visible to elevated windows too).

    Every IntervalSeconds it checks whether the NAS answers on SMB (TCP 445): online and
    not mapped, it maps the drive; offline and mapped, it removes it. The mapping is not
    persistent on purpose, since a persistent one makes Explorer try to reconnect it at
    every browse, which is the hang this avoids. No credentials are stored: Windows signs
    in to the NAS with your Windows username and password, so the NAS account must use
    the same ones. If they ever differ, save the NAS's in Credential Manager
    (cmdkey /add:tower.lan /user:<name> /pass) and this picks them up.

    The drive is mapped and removed with WNetAddConnection2 and WNetCancelConnection2,
    what Explorer's Map network drive and net use call, which tell Explorer about the
    change. New-SmbMapping's drive worked from PowerShell but never showed in Explorer.

    The NAS is reached by its name in the router's DNS (tower.lan), not tower.local:
    .local names resolve by multicast (mDNS), which the EnableMulticast policy in
    WinDots.reg turns off along with LLMNR.

    Each change (NAS found or lost, drive mapped or removed, a mapping error) is written
    to the console and to %LOCALAPPDATA%\WinDots\Logs\Mount-NasDrive.log; the same
    error isn't repeated every check. The log starts over when it passes 1 MB.

.EXAMPLE
    & "$env:ProgramData\WinDots\Scripts\Mount-NasDrive.ps1" -DriveLetter "T:"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-06
#>
param(
    [string]$Server = "tower.lan",
    [string]$Share = "TaylorNAS",
    [string]$DriveLetter = "T:",
    [int]$IntervalSeconds = 30,
    [int]$TimeoutMs = 1000
)

$RemotePath = "\\$Server\$Share"
$LogFile    = Join-Path $env:LOCALAPPDATA "WinDots\Logs\Mount-NasDrive.log"

New-Item -Path (Split-Path -Path $LogFile) -ItemType Directory -Force | Out-Null

if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 1MB) {
    Remove-Item -LiteralPath $LogFile -Force
}

function Write-Log {
    param([string]$Message)

    $Line = "{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $Message
    Write-Host $Line
    Add-Content -LiteralPath $LogFile -Value $Line
}

Add-Type -TypeDefinition @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace WinDotsNas
{
    public static class NetDrive
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private class NETRESOURCE
        {
            public int Scope;
            public int Type;
            public int DisplayType;
            public int Usage;
            public string LocalName;
            public string RemoteName;
            public string Comment;
            public string Provider;
        }

        [DllImport("mpr.dll", CharSet = CharSet.Unicode)]
        private static extern int WNetAddConnection2(NETRESOURCE resource, string password, string userName, int flags);

        [DllImport("mpr.dll", CharSet = CharSet.Unicode)]
        private static extern int WNetCancelConnection2(string name, int flags, bool force);

        // For this sign-in only: no CONNECT_UPDATE_PROFILE, so it isn't remembered
        public static void Map(string localName, string remoteName)
        {
            NETRESOURCE resource = new NETRESOURCE();
            resource.Type = 1; // RESOURCETYPE_DISK
            resource.LocalName = localName;
            resource.RemoteName = remoteName;

            int result = WNetAddConnection2(resource, null, null, 0);
            if (result != 0) { throw new Win32Exception(result); }
        }

        public static void Unmap(string localName)
        {
            int result = WNetCancelConnection2(localName, 0, true);
            if (result != 0) { throw new Win32Exception(result); }
        }
    }
}
"@

function Remove-NasDrive {
    try {
        [WinDotsNas.NetDrive]::Unmap($DriveLetter)
    }
    catch {
        # A mapping made some other way (New-SmbMapping) may not be known to WNet
        Remove-SmbMapping -LocalPath $DriveLetter -Force -ErrorAction SilentlyContinue
    }
}

function Get-NasState {
    <#
    .SYNOPSIS
        Returns "online", "offline" (no answer on TCP 445) or "not found" (name doesn't resolve).
    #>
    try {
        $Address = [System.Net.Dns]::GetHostAddresses($Server) |
            Where-Object AddressFamily -eq "InterNetwork"
    }
    catch {
        return "not found"
    }

    if (-not $Address) {
        return "not found"
    }

    $Client = New-Object System.Net.Sockets.TcpClient
    try {
        if ($Client.ConnectAsync(@($Address)[0], 445).Wait($TimeoutMs) -and $Client.Connected) { "online" } else { "offline" }
    }
    catch {
        "offline"
    }
    finally {
        $Client.Dispose()
    }
}

Write-Log "Watching $RemotePath for $DriveLetter, every $IntervalSeconds seconds."

$LastState = $null
$LastError = $null

while ($true) {
    $State   = Get-NasState
    $Mapping = Get-SmbMapping -LocalPath $DriveLetter -ErrorAction SilentlyContinue

    if ($State -ne $LastState) {
        Write-Log "NAS $Server is $State."
        $LastState = $State
    }

    if ($State -eq "online") {
        if ($Mapping -and $Mapping.Status -ne "OK") {
            # Stale mapping left over from an outage: drop it so it's recreated cleanly
            Remove-NasDrive
            Write-Log "Removed the stale $DriveLetter mapping (status $($Mapping.Status))."
            $Mapping = $null
        }

        if (-not $Mapping) {
            try {
                [WinDotsNas.NetDrive]::Map($DriveLetter, $RemotePath)
                Write-Log "Mapped $DriveLetter to $RemotePath."
                $LastError = $null
            }
            catch {
                # The method call wraps the Win32 error
                $Message = $_.Exception.GetBaseException().Message

                if ($Message -ne $LastError) {
                    Write-Log "Could not map $DriveLetter to ${RemotePath}: $Message"
                    $LastError = $Message
                }
            }
        }
    }
    elseif ($Mapping) {
        Remove-NasDrive
        Write-Log "Removed $DriveLetter while the NAS is $State."
    }

    Start-Sleep -Seconds $IntervalSeconds
}
