<#
.SYNOPSIS
    Sets a local account's picture from an image, when it isn't already that image.

.DESCRIPTION
    Run by Start-Phase1.ps1 after the first wallpaper sync, then daily by the
    \WinDots\Sync Wallpapers task as SYSTEM, after Sync-Wallpapers.ps1.

    Windows keeps a local account's picture as a set of sizes in
    C:\Users\Public\AccountPictures\<SID>, listed in
    HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AccountPicture\Users\<SID> (Image32 to
    Image1080). This writes those sizes from the image, cropped to a centered square, as
    JPEGs named WinDots-<hash>-Image<size>.jpg, <hash> coming from the image's content. The
    picture is current when Image1080 already names this image's file, so a new pfp.png
    in the repo, or a different picture chosen in Settings, gets it set again. Older
    WinDots files are deleted.

    Windows shows the new picture from the next sign-in. Logs each change and failure to
    the console and to ProgramData\WinDots\Logs\Set-AccountPicture.log (started over past
    1 MB). Exits 1 on failure.

.EXAMPLE
    & "$env:ProgramData\WinDots\Scripts\Set-AccountPicture.ps1"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-04
    Last Updated: 2026-12-04
#>
param(
    [string]$Path = (Join-Path $env:ProgramData "WinDots\Wallpapers\pfp\pfp.png"),
    # Whose picture. Defaults to the account running this; the task runs as SYSTEM, so it passes one
    [string]$UserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
)

$ErrorActionPreference = "Stop"

# The sizes Windows itself writes
$Sizes   = 32, 40, 48, 64, 96, 192, 208, 240, 424, 448, 1080
$LogFile = Join-Path $env:ProgramData "WinDots\Logs\Set-AccountPicture.log"

New-Item -Path (Split-Path -Path $LogFile) -ItemType Directory -Force | Out-Null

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

function Save-SquareJpeg {
    <#
    .SYNOPSIS
        Saves the centered square of an image, resized to Size x Size, as a JPEG.
    #>
    param(
        [System.Drawing.Image]$Image,
        [int]$Size,
        [string]$Destination
    )

    $Side = [Math]::Min($Image.Width, $Image.Height)
    $Left = [int](($Image.Width - $Side) / 2)
    $Top  = [int](($Image.Height - $Side) / 2)

    $Bitmap     = New-Object System.Drawing.Bitmap -ArgumentList $Size, $Size
    $Graphics   = [System.Drawing.Graphics]::FromImage($Bitmap)
    $Attributes = New-Object System.Drawing.Imaging.ImageAttributes

    try {
        $Graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $Graphics.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        # JPEG has no transparency
        $Graphics.Clear([System.Drawing.Color]::White)
        # Without it, the resize blends a faint border in from outside the image
        $Attributes.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)

        $Graphics.DrawImage($Image, (New-Object System.Drawing.Rectangle -ArgumentList 0, 0, $Size, $Size),
            $Left, $Top, $Side, $Side, [System.Drawing.GraphicsUnit]::Pixel, $Attributes)

        $Jpeg    = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object MimeType -eq "image/jpeg"
        $Quality = New-Object System.Drawing.Imaging.EncoderParameters -ArgumentList 1
        $Quality.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter -ArgumentList ([System.Drawing.Imaging.Encoder]::Quality), ([long]95)

        $Bitmap.Save($Destination, $Jpeg, $Quality)
    }
    finally {
        $Attributes.Dispose()
        $Graphics.Dispose()
        $Bitmap.Dispose()
    }
}

#endregion Functions

#region Check the current picture

if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    Write-Log "No picture at $Path."
    exit 1
}

$Hash   = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.Substring(0, 16).ToLower()
$Folder = Join-Path $env:PUBLIC "AccountPictures\$UserSid"
$Key    = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AccountPicture\Users\$UserSid"

$Expected = Join-Path $Folder "WinDots-$Hash-Image1080.jpg"
$Current  = (Get-ItemProperty -LiteralPath $Key -Name "Image1080" -ErrorAction SilentlyContinue).Image1080

if ($Current -eq $Expected -and (Test-Path -LiteralPath $Expected -PathType Leaf)) {
    exit 0
}

#endregion Check the current picture

#region Set it

try {
    Add-Type -AssemblyName System.Drawing
    New-Item -Path $Folder -ItemType Directory -Force | Out-Null

    $Image = [System.Drawing.Image]::FromFile($Path)

    try {
        $Sizes | ForEach-Object {
            Save-SquareJpeg -Image $Image -Size $_ -Destination (Join-Path $Folder "WinDots-$Hash-Image$_.jpg")
        }
    }
    finally {
        $Image.Dispose()
    }

    # New-Item -Force would empty an existing key
    if (-not (Test-Path -LiteralPath $Key)) {
        New-Item -Path $Key -Force | Out-Null
    }

    $Sizes | ForEach-Object {
        Set-ItemProperty -LiteralPath $Key -Name "Image$_" -Value (Join-Path $Folder "WinDots-$Hash-Image$_.jpg")
    }

    Get-ChildItem -LiteralPath $Folder -Filter "WinDots-*" -File |
        Where-Object Name -notlike "WinDots-$Hash-*" |
        Remove-Item -Force

    # Windows' cached tile of the old picture, rebuilt from the new one
    $UserName = ([System.Security.Principal.SecurityIdentifier]$UserSid).Translate([System.Security.Principal.NTAccount]).Value.Split("\")[-1]
    Remove-Item -LiteralPath (Join-Path $env:ProgramData "Microsoft\User Account Pictures\$UserName.dat") -Force -ErrorAction SilentlyContinue

    Write-Log "Account picture of $UserName set from $Path ($Hash); it shows from the next sign-in."
}
catch {
    Write-Log "Could not set the account picture from ${Path}: $($_.Exception.Message)"
    exit 1
}

#endregion Set it

# Always set, so a caller's $LASTEXITCODE is this run's
exit 0
