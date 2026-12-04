<#
.SYNOPSIS
    Runs topgrade and logs the run.

.DESCRIPTION
    Run at sign-in and daily by the \WinDots\Topgrade task, as the signed-in user with
    highest privileges. Its config (%APPDATA%\topgrade.toml, from postinstall/topgrade.toml)
    skips the Windows Update step and answers yes to every prompt. Logs to
    ProgramData\WinDots\Logs\Topgrade\<date>.log, one file a day; logs older than 30 days
    are deleted.

.EXAMPLE
    & "$env:ProgramData\WinDots\Scripts\Invoke-Topgrade.ps1"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-03
#>

$LogFolder = Join-Path $env:ProgramData "WinDots\Logs\Topgrade"
$null = New-Item -Path $LogFolder -ItemType Directory -Force

Get-ChildItem -Path $LogFolder -Filter "*.log" -File |
    Where-Object LastWriteTime -lt (Get-Date).AddDays(-30) |
    Remove-Item -Force

Start-Transcript -Path (Join-Path $LogFolder "$(Get-Date -Format "yyyy-MM-dd").log") -Append | Out-Null

try {
    # winget --scope machine puts the portable package's link here, on the machine PATH
    $Topgrade = Get-Command -Name "topgrade.exe" -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty Source -First 1

    if (-not $Topgrade) {
        $Topgrade = Join-Path $env:ProgramFiles "WinGet\Links\topgrade.exe"
    }

    if (-not (Test-Path -LiteralPath $Topgrade -PathType Leaf)) {
        Write-Error "topgrade.exe not found. Install it with: winget install --id topgrade-rs.topgrade --exact --scope machine"
        return
    }

    # Piped so its output reaches the transcript
    & $Topgrade 2>&1 | Out-Host

    if ($LASTEXITCODE -ne 0) {
        Write-Warning "topgrade exited with $LASTEXITCODE."
    }
}
finally {
    Stop-Transcript | Out-Null
}
