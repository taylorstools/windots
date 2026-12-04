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
    (cmdkey /add:tower.local /user:<name> /pass) and this picks them up.

.EXAMPLE
    & "$env:ProgramData\WinDots\Scripts\Mount-NasDrive.ps1" -DriveLetter "T:"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-03
#>
param(
    [string]$Server = "tower.local",
    [string]$RemotePath = "\\tower.local\TaylorNAS",
    [string]$DriveLetter = "T:",
    [int]$IntervalSeconds = 30,
    [int]$TimeoutMs = 1000
)

function Test-SmbPort {
    param(
        [string]$ComputerName,
        [int]$TimeoutMs
    )

    $Client = New-Object System.Net.Sockets.TcpClient
    try {
        $Client.ConnectAsync($ComputerName, 445).Wait($TimeoutMs) -and $Client.Connected
    }
    catch {
        $false
    }
    finally {
        $Client.Dispose()
    }
}

while ($true) {
    $Online  = Test-SmbPort -ComputerName $Server -TimeoutMs $TimeoutMs
    $Mapping = Get-SmbMapping -LocalPath $DriveLetter -ErrorAction SilentlyContinue

    if ($Online -and $Mapping -and $Mapping.Status -ne "OK") {
        # Stale mapping left over from an outage: drop it so it's recreated cleanly
        Remove-SmbMapping -LocalPath $DriveLetter -Force -ErrorAction SilentlyContinue
        $Mapping = $null
    }

    if ($Online -and -not $Mapping) {
        New-SmbMapping -LocalPath $DriveLetter -RemotePath $RemotePath -Persistent $false -ErrorAction SilentlyContinue | Out-Null
    }
    elseif (-not $Online -and $Mapping) {
        Remove-SmbMapping -LocalPath $DriveLetter -Force -ErrorAction SilentlyContinue
    }

    Start-Sleep -Seconds $IntervalSeconds
}
