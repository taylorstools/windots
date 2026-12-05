<#
.SYNOPSIS
    Opens Windows Terminal as administrator in a folder, without a UAC prompt.

.DESCRIPTION
    Run by Explorer's "Open in Terminal (Admin)" folder background menu entry, which
    Start-Phase1.ps1 adds. That runs unelevated, so it starts the \WinDots\Terminal (Admin)
    Here task with the folder as the task's argument; the task runs with highest privileges
    and calls this script again with -Elevated, which opens Terminal in the folder.

    A scheduled task can't be given arguments with schtasks.exe /run, so the task is
    started through the Task Scheduler COM API, whose Run() fills in the action's $(Arg0).
    Terminal gets the folder as its working directory and "-d .", not as text on its
    command line, where wt.exe would read any ";" in a folder name as a new command.

.PARAMETER Path
    The folder to open in. Explorer passes "%V\.", so a drive root such as "C:\" doesn't
    end in a backslash that would escape the closing quote.

.PARAMETER Elevated
    Set by the task: open Terminal here instead of starting the task.

.EXAMPLE
    & "$env:ProgramData\WinDots\Scripts\Open-TerminalAdmin.ps1" -Path "C:\Users"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-05
    Last Updated: 2026-12-05
#>

param(
    [Parameter(Mandatory)]
    [string]$Path,

    [switch]$Elevated
)

$ErrorActionPreference = "Stop"

if (-not $Elevated) {
    $Service = New-Object -ComObject Schedule.Service
    $Service.Connect()
    $Service.GetFolder("\WinDots").GetTask("Terminal (Admin) Here").Run($Path) | Out-Null
    exit 0
}

if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
    $Path = $env:USERPROFILE
}

# Process.Start takes the folder as it is; Start-Process -WorkingDirectory reads [ and ] as wildcards
$StartInfo = New-Object System.Diagnostics.ProcessStartInfo
$StartInfo.FileName         = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\wt.exe"
$StartInfo.Arguments        = "-d ."
$StartInfo.WorkingDirectory = $Path
$StartInfo.UseShellExecute  = $false

[System.Diagnostics.Process]::Start($StartInfo) | Out-Null
exit 0
