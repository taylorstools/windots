<#
.SYNOPSIS
    Upgrades every winget app, then runs topgrade, and logs the run.

.DESCRIPTION
    Run at sign-in and daily by the \WinDots\Topgrade task, as the signed-in user with
    highest privileges, in a headless console: nothing may wait for input, because nobody
    sees it. So winget runs here with every agreement accepted and interactivity off
    (topgrade's own winget step passes neither, and stops at the first agreement prompt),
    and topgrade's config (%APPDATA%\topgrade.toml, from postinstall/topgrade.toml) skips
    its winget and Windows Update steps and answers yes to its prompts. Logs to
    ProgramData\WinDots\Logs\Topgrade\<date>.log, one file a day; logs older than 30 days
    are deleted.

    When winget or topgrade fails, shows a Windows notification saying so. It is sent under
    the WinDots app ID, which WinDots.ahk registers as "System" with the Windows logo;
    topgrade's own notification is off (notify_end in topgrade.toml).

.EXAMPLE
    & "$env:ProgramData\WinDots\Scripts\Invoke-Topgrade.ps1"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-07
#>

function Show-FailureNotification {
    param([string[]]$Failures)

    try {
        $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        $null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]

        $Text = [Security.SecurityElement]::Escape("$($Failures -join " ") The log is in $LogFolder.")
        $Xml  = New-Object Windows.Data.Xml.Dom.XmlDocument
        $Xml.LoadXml("<toast><visual><binding template=`"ToastGeneric`"><text>Updates failed</text><text>$Text</text></binding></visual></toast>")

        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier("WinDots").Show(
            (New-Object Windows.UI.Notifications.ToastNotification $Xml))
    }
    catch {
        Write-Warning "Could not show the failure notification: $($_.Exception.Message)"
    }
}

$LogFolder = Join-Path $env:ProgramData "WinDots\Logs\Topgrade"
$Failures  = New-Object System.Collections.Generic.List[string]
$null = New-Item -Path $LogFolder -ItemType Directory -Force

Get-ChildItem -Path $LogFolder -Filter "*.log" -File |
    Where-Object LastWriteTime -lt (Get-Date).AddDays(-30) |
    Remove-Item -Force

Start-Transcript -Path (Join-Path $LogFolder "$(Get-Date -Format "yyyy-MM-dd").log") -Append | Out-Null

try {
    if (Get-Command -Name "winget.exe" -ErrorAction SilentlyContinue) {
        Write-Host "== winget upgrade --all"

        # Piped so its output reaches the transcript
        & winget.exe upgrade --all --silent --accept-package-agreements --accept-source-agreements `
            --disable-interactivity 2>&1 | Out-Host

        # 0x8A15002B: an upgrade not applicable to this PC, which isn't a failure
        if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189) {
            Write-Warning "winget upgrade exited with $LASTEXITCODE."
            $Failures.Add("winget upgrade exited with $LASTEXITCODE.")
        }
    }
    else {
        Write-Warning "winget.exe not found; skipping app upgrades."
    }

    Write-Host "== topgrade"

    # winget --scope machine puts the portable package's link here, on the machine PATH
    $Topgrade = Get-Command -Name "topgrade.exe" -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty Source -First 1

    if (-not $Topgrade) {
        $Topgrade = Join-Path $env:ProgramFiles "WinGet\Links\topgrade.exe"
    }

    if (-not (Test-Path -LiteralPath $Topgrade -PathType Leaf)) {
        Write-Error "topgrade.exe not found. Install it with: winget install --id topgrade-rs.topgrade --exact --scope machine"
        $Failures.Add("topgrade.exe not found.")
        return
    }

    # Piped so its output reaches the transcript
    & $Topgrade 2>&1 | Out-Host

    if ($LASTEXITCODE -ne 0) {
        Write-Warning "topgrade exited with $LASTEXITCODE."
        $Failures.Add("topgrade exited with $LASTEXITCODE.")
    }
}
finally {
    # Updates put back the desktop shortcuts that task removes
    Start-ScheduledTask -TaskPath "\WinDots\" -TaskName "Remove Desktop App Shortcuts" -ErrorAction SilentlyContinue

    if ($Failures.Count) {
        Show-FailureNotification -Failures $Failures
    }

    Stop-Transcript | Out-Null
}
