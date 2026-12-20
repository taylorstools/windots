<#
.SYNOPSIS
    Phase 1, online part. System settings that need the running OS, scheduled tasks and
    shortcuts, then stages Phase 2 and reboots.

.DESCRIPTION
    Downloaded from GitHub and run by Invoke-Bootstrap.ps1, in its scope, once the PC is
    online and WinDots.psm1 has been updated. It inherits the module, the Phase 1 log and
    its trap.

    Settings that can be made offline are in iso/WinDots.reg, which New-WinDotsISO.ps1
    imports into the image. This script imports main's current copy again into the
    running system, so a change pushed after the ISO was built still applies. Anything
    the image's copy set that main's copy has dropped since goes back to what the image
    had before (RegBaseline.xml, recorded by the builder). Then it does what needs the
    running OS or the signed-in user's real profile:

    - Windows activation (falling back to the firmware's key),
    - the allowlisted vendor software components from the driver folder (HP hotkeys, AMD
      OpenCL and support components, Intel's processor power-management package), the
      folder's NVIDIA drivers when the NVIDIA GPU has no driver at all (so Phase 2's
      TinyNvidiaUpdateChecker can find it and update them), and driver services nothing
      needs turned off
      (MyASUS's helpers, AMD and HP telemetry, and the like), with ASUS's update check task,
    - the recovery partition Setup adds (and any WinRE leftovers), with C:\ taking its space,
    - C:\ labelled "Windows",
    - services, scheduled tasks and power settings (telemetry tasks off, reserved storage
      and hibernation off, the Balanced plan with the Best performance power mode plugged
      in and Balanced on battery, no network in Modern Standby on battery, the screen
      dimming at 6:45 and turning off at 7 minutes, and after 2 minutes on the lock screen),
    - per-user values that live in UsrClass.dat (no automatic folder type discovery),
    - PowerShell remoting, with RDP and WinRM firewall rules scoped to the local subnet,
    - the administrative shares (C$) reachable from the local subnet (SMB-In firewall rule,
      full admin rights for local accounts over the network),
    - the Terminal (Admin) and PowerShell ISE (Admin) tasks and shortcuts, Boot to NixOS
      on rEFInd dual-boot PCs (all started through WinDotsLauncher.exe, built here), and
      the NAS auto-mount logon task,
    - on those PCs, rEFInd first in the boot order and set to start Windows next, so Phase 2
      boots through it and BitLocker records that boot path (no recovery key prompt at the
      first boot through rEFInd),
    - the wallpapers repo (wallpapers and account picture), the account picture, a daily
      task that keeps both current, the desktop slideshow (set at the next sign-in) and a
      logon task that keeps the lock screen picture the same as the wallpaper.

    Then it sets the account password (the one typed in WinPE, or asked for here when none
    was staged), so Phase 2's sign-in already has it and the NAS task can sign in with it,
    registers Phase 2 as the logon task, arms auto sign-in with the password and reboots.

.EXAMPLE
    Run automatically by Invoke-Bootstrap.ps1:

    Invoke-GitHubScript -File "postinstall/Start-Phase1.ps1"

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-20

    Requires Windows PowerShell 5.1, run elevated, with WinDots.psm1 imported.
#>

#region Functions

function Disable-WinDotsScheduledTask {
    <#
    .SYNOPSIS
        Disables scheduled tasks by full path, skipping any the image doesn't have.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string[]]$Task
    )

    foreach ($FullName in $Task) {
        $TaskPath = ($FullName.Substring(0, $FullName.LastIndexOf("\") + 1))
        $TaskName = $FullName.Substring($FullName.LastIndexOf("\") + 1)

        $Found = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue

        if ($Found) {
            $Found | Disable-ScheduledTask | Out-Null
            Write-Step "Disabled $FullName"
        }
    }
}

function Open-RegistryKey {
    <#
    .SYNOPSIS
        Opens a key written as a .reg file writes it, for writing; $null when it doesn't
        exist, unless -Create.
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Win32.RegistryKey])]
    param(
        [Parameter(Mandatory)]
        [string]$Key,

        [switch]$Create
    )

    if ($Key -notmatch '^(HKEY_LOCAL_MACHINE|HKEY_CURRENT_USER)\\(.+)$') {
        throw "Not under HKEY_LOCAL_MACHINE or HKEY_CURRENT_USER: $Key"
    }

    $SubKey = $Matches[2]
    $Root   = if ($Matches[1] -eq "HKEY_LOCAL_MACHINE") {
        [Microsoft.Win32.Registry]::LocalMachine
    }
    else {
        [Microsoft.Win32.Registry]::CurrentUser
    }

    if ($Create) {
        $Root.CreateSubKey($SubKey)
    }
    else {
        $Root.OpenSubKey($SubKey, $true)
    }
}

function Restore-WinDotsRegBaseline {
    <#
    .SYNOPSIS
        Undoes what the image's copy of WinDots.reg set and main's copy no longer has.

    .DESCRIPTION
        New-WinDotsISO.ps1 records in RegBaseline.xml what the image had before its copy
        of WinDots.reg went in: each value's data (or that it had none), each key a [-Key]
        line deleted, and each key the import created. For whatever main's copy has
        dropped since the build, this puts back what the image had: the original data, no
        value where there was none, the deleted key. Keys the build created that are then
        empty are deleted. HKCU entries apply to the signed-in user, whose profile came
        from the Default user's; the Default user's hive keeps its values. An ISO built
        before the record existed has none, and nothing is undone. Safe to run again.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$RegFile,

        [Parameter(Mandatory)]
        [string]$WorkDirectory
    )

    $BaselineFile = Join-Path (Get-WinDotsRoot) "RegBaseline.xml"

    if (-not (Test-Path -LiteralPath $BaselineFile -PathType Leaf)) {
        Write-Step "This ISO has no RegBaseline.xml; values main's WinDots.reg has dropped since the build stay." -TextColor Yellow
        return
    }

    $Baseline = Import-Clixml -LiteralPath $BaselineFile
    $Comparer = [StringComparer]::OrdinalIgnoreCase

    # What main's copy still has; a key also keeps its parents
    $MainValues  = [System.Collections.Generic.HashSet[string]]::new($Comparer)
    $MainKeys    = [System.Collections.Generic.HashSet[string]]::new($Comparer)
    $MainDeleted = [System.Collections.Generic.HashSet[string]]::new($Comparer)

    foreach ($Entry in ConvertFrom-RegFile -Path $RegFile) {
        if ($null -ne $Entry.Name) {
            # Value names can hold a backslash; a line break can't be in either
            [void]$MainValues.Add("$($Entry.Key)`n$($Entry.Name)")
        }
        elseif ($Entry.Delete) {
            [void]$MainDeleted.Add($Entry.Key)
        }
        else {
            $Key = $Entry.Key

            while ($Key.Contains("\")) {
                [void]$MainKeys.Add($Key)
                $Key = $Key.Substring(0, $Key.LastIndexOf("\"))
            }
        }
    }

    foreach ($Value in @($Baseline.Values)) {
        if ($MainValues.Contains("$($Value.Key)`n$($Value.Name)")) {
            continue
        }

        $Label = if ($Value.Name) { "$($Value.Key)\$($Value.Name)" } else { "$($Value.Key)\(Default)" }

        try {
            if ($Value.Existed) {
                # Assigned inside the switch so an array isn't unrolled
                switch ($Value.Kind) {
                    "DWord"       { $Data = [int]$Value.Data }
                    "QWord"       { $Data = [long]$Value.Data }
                    "MultiString" { $Data = [string[]]@($Value.Data) }
                    "Binary"      { $Data = [byte[]]@($Value.Data) }
                    "None"        { $Data = [byte[]]@($Value.Data) }
                    default       { $Data = [string]$Value.Data }
                }

                $Kind   = [Microsoft.Win32.RegistryValueKind]$Value.Kind
                $Handle = Open-RegistryKey -Key $Value.Key -Create

                try {
                    $Current = $Handle.GetValue($Value.Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)

                    # Joined, so arrays compare by content; a rerun finds it already done
                    $Same = $null -ne $Current -and
                        $Handle.GetValueKind($Value.Name) -eq $Kind -and
                        (@($Current) -join "`n") -ceq (@($Data) -join "`n")

                    if (-not $Same) {
                        $Handle.SetValue($Value.Name, $Data, $Kind)
                        Write-Step "Restored $Label"
                    }
                }
                finally {
                    $Handle.Dispose()
                }
            }
            else {
                $Handle = Open-RegistryKey -Key $Value.Key

                if ($Handle) {
                    try {
                        if ($Handle.GetValueNames() -contains $Value.Name) {
                            $Handle.DeleteValue($Value.Name)
                            Write-Step "Removed $Label"
                        }
                    }
                    finally {
                        $Handle.Dispose()
                    }
                }
            }
        }
        catch {
            Write-Step "Could not undo ${Label}: $($_.Exception.Message)" -TextColor Yellow
        }
    }

    $Index = 0

    foreach ($Deleted in @($Baseline.DeletedKeys)) {
        # Export is empty when the image didn't have the key either
        if ($MainDeleted.Contains($Deleted.Key) -or -not $Deleted.Export) {
            continue
        }

        # Already back (a rerun, or Windows made it again)
        if (Test-Path -LiteralPath "Registry::$($Deleted.Key)") {
            continue
        }

        $Index++
        $ExportFile = Join-Path $WorkDirectory "Baseline-$Index.reg"

        # reg import reads UTF-16 LE with a BOM, which is what -Encoding Unicode writes
        @($Deleted.Export) | Set-Content -LiteralPath $ExportFile -Encoding Unicode

        & {
            $ErrorActionPreference = "Continue"
            & reg.exe import $ExportFile 2>&1 | Out-Null
        }

        if ($LASTEXITCODE -eq 0) {
            Write-Step "Restored $($Deleted.Key)"
        }
        else {
            Write-Step "Could not restore $($Deleted.Key) (reg import exit code $LASTEXITCODE)." -TextColor Yellow
        }
    }

    # Deepest first, so a parent the build created is empty once its children are gone
    $CreatedKeys = @($Baseline.CreatedKeys) |
        Where-Object { -not $MainKeys.Contains($_) } |
        Sort-Object -Property { $_.Split("\").Count } -Descending

    foreach ($Key in $CreatedKeys) {
        try {
            $Handle = Open-RegistryKey -Key $Key

            if (-not $Handle) {
                continue
            }

            try {
                $Empty = $Handle.SubKeyCount -eq 0 -and $Handle.ValueCount -eq 0
            }
            finally {
                $Handle.Dispose()
            }

            if (-not $Empty) {
                continue
            }

            $Parent = Open-RegistryKey -Key $Key.Substring(0, $Key.LastIndexOf("\"))

            try {
                $Parent.DeleteSubKey($Key.Substring($Key.LastIndexOf("\") + 1), $false)
            }
            finally {
                $Parent.Dispose()
            }

            Write-Step "Removed $Key"
        }
        catch {
            Write-Step "Could not remove ${Key}: $($_.Exception.Message)" -TextColor Yellow
        }
    }
}

function Import-WinDotsRegFile {
    <#
    .SYNOPSIS
        Imports main's iso/WinDots.reg into the running system, one key at a time.

    .DESCRIPTION
        The file New-WinDotsISO.ps1 imports offline, fetched again now. Its roots work as
        they are on a running system, with HKCU as the signed-in user. First, what the
        image's copy set and main's no longer has goes back to what the image had
        (Restore-WinDotsRegBaseline). Each key is imported on its own, so one Windows
        refuses (a protected key) doesn't stop the rest. Returns the keys that failed.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $WorkDirectory = Join-Path $env:TEMP "WinDotsReg-$([Guid]::NewGuid())"

    try {
        $RegFile = @(Save-GitHubFile -Files "iso/WinDots.reg" -DownloadDirectory $WorkDirectory)[0]

        if (-not $RegFile) {
            Write-Step "Could not download WinDots.reg; keeping the values the image has." -TextColor Yellow
            return
        }

        Restore-WinDotsRegBaseline -RegFile $RegFile -WorkDirectory $WorkDirectory

        # One list of lines per [key]; comments and blank lines are left out
        $Sections = [System.Collections.Generic.List[object]]::new()
        $Section  = $null

        foreach ($Line in Get-Content -LiteralPath $RegFile) {
            if ($Line -match '^\[') {
                $Section = [System.Collections.Generic.List[string]]::new()
                $Section.Add($Line)
                $Sections.Add($Section)
            }
            elseif ($Section -and $Line -notmatch '^\s*(;|$)') {
                $Section.Add($Line)
            }
        }

        $Index = 0

        foreach ($Section in $Sections) {
            $Index++
            $SectionFile = Join-Path $WorkDirectory "$Index.reg"

            # reg import reads UTF-16 LE with a BOM, which is what -Encoding Unicode writes
            @("Windows Registry Editor Version 5.00", "") + $Section |
                Set-Content -LiteralPath $SectionFile -Encoding Unicode

            # reg.exe writes even its success message to stderr
            & {
                $ErrorActionPreference = "Continue"
                & reg.exe import $SectionFile 2>&1 | Out-Null
            }

            if ($LASTEXITCODE -ne 0) {
                $Section[0].Trim("[", "]")
            }
        }
    }
    finally {
        Remove-Path -Path $WorkDirectory
    }
}

function Invoke-WindowsActivation {
    <#
    .SYNOPSIS
        Activates Windows when it isn't yet; returns $true once it is.

    .DESCRIPTION
        Asks the Windows licence that has a key installed to activate. If that doesn't
        work and the firmware holds an OEM key other than the one installed, installs
        that key and tries once more. A firmware key for another edition (Home on a Pro
        install) is refused, which is reported. The generic Pro key only activates on
        a PC with a digital licence for Pro, so a VM is expected to fail here.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    # Only Windows licences with a key installed; leaves out Office and the other editions
    $Filter  = "ApplicationID = '55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL"
    $License = Get-CimInstance -ClassName SoftwareLicensingProduct -Filter $Filter | Select-Object -First 1

    if ($License.LicenseStatus -eq 1) {
        Write-Step "Windows is already activated."
        return $true
    }

    if ($License) {
        Write-Step "Windows is not activated. Attempting activation..."

        try {
            Invoke-CimMethod -InputObject $License -MethodName Activate -ErrorAction Stop | Out-Null
        }
        catch {
            Write-Step "Activation failed: $($_.Exception.Message)" -TextColor Yellow
        }

        # Read the status back instead of trusting that Activate worked
        $License = Get-CimInstance -InputObject $License

        if ($License.LicenseStatus -eq 1) {
            Write-Step "Windows activated." -TextColor Green
            return $true
        }
    }
    else {
        Write-Step "No Windows product key is installed." -TextColor Yellow
    }

    $Service     = Get-CimInstance -ClassName SoftwareLicensingService
    $FirmwareKey = $Service.OA3xOriginalProductKey

    # PartialProductKey is the last five characters of the installed key
    if ($FirmwareKey -and -not ($License -and $FirmwareKey.EndsWith($License.PartialProductKey))) {
        Write-Step "Trying the key in the firmware ($($Service.OA3xOriginalProductKeyDescription))..."

        try {
            Invoke-CimMethod -InputObject $Service -MethodName InstallProductKey `
                -Arguments @{ ProductKey = $FirmwareKey } -ErrorAction Stop | Out-Null
            Invoke-CimMethod -InputObject $Service -MethodName RefreshLicenseStatus -ErrorAction Stop | Out-Null

            $License = Get-CimInstance -ClassName SoftwareLicensingProduct -Filter $Filter | Select-Object -First 1
            Invoke-CimMethod -InputObject $License -MethodName Activate -ErrorAction Stop | Out-Null
            $License = Get-CimInstance -InputObject $License
        }
        catch {
            Write-Step "The firmware key didn't work: $($_.Exception.Message)" -TextColor Yellow
        }
        finally {
            $FirmwareKey = $null
        }

        if ($License.LicenseStatus -eq 1) {
            Write-Step "Windows activated with the firmware key." -TextColor Green
            return $true
        }
    }

    Show-Error "Windows is not activated. The generic Pro key needs a digital licence for Pro (a VM has none); enter a key in Settings > System > Activation."
    $false
}

function Export-ExeIcon {
    <#
    .SYNOPSIS
        Saves an executable's first icon, every size, as an .ico file.

    .DESCRIPTION
        For a shortcut that runs something else (the launcher starting a task) but should look
        like the app. Store apps move to a new folder at every update, which would leave a
        shortcut pointing into one without an icon; a copy in ProgramData\WinDots\Icons
        stays put. The file is loaded as data only, so none of its code runs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Destination
    )

    if (-not ("WinDotsIconExport" -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;

public static class WinDotsIconExport {
    delegate bool EnumResNameProc(IntPtr Module, IntPtr Type, IntPtr Name, IntPtr Param);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern IntPtr LoadLibraryEx(string FileName, IntPtr File, uint Flags);
    [DllImport("kernel32.dll")] static extern bool FreeLibrary(IntPtr Module);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern bool EnumResourceNames(IntPtr Module, IntPtr Type, EnumResNameProc Callback, IntPtr Param);
    [DllImport("kernel32.dll")] static extern IntPtr FindResource(IntPtr Module, IntPtr Name, IntPtr Type);
    [DllImport("kernel32.dll")] static extern IntPtr LoadResource(IntPtr Module, IntPtr Resource);
    [DllImport("kernel32.dll")] static extern IntPtr LockResource(IntPtr Data);
    [DllImport("kernel32.dll")] static extern uint SizeofResource(IntPtr Module, IntPtr Resource);

    static byte[] ReadResource(IntPtr Module, IntPtr Name, IntPtr Type) {
        IntPtr Resource = FindResource(Module, Name, Type);
        if (Resource == IntPtr.Zero) return null;
        byte[] Bytes = new byte[SizeofResource(Module, Resource)];
        Marshal.Copy(LockResource(LoadResource(Module, Resource)), Bytes, 0, Bytes.Length);
        return Bytes;
    }

    public static void Save(string ExePath, string IcoPath) {
        // LOAD_LIBRARY_AS_DATAFILE | LOAD_LIBRARY_AS_IMAGE_RESOURCE
        IntPtr Module = LoadLibraryEx(ExePath, IntPtr.Zero, 0x22);
        if (Module == IntPtr.Zero) throw new Win32Exception();

        try {
            // RT_GROUP_ICON (14): the first group is the file's own icon
            byte[] Group = null;
            EnumResourceNames(Module, (IntPtr)14, (M, T, N, P) => { Group = ReadResource(M, N, T); return false; }, IntPtr.Zero);
            if (Group == null) throw new InvalidOperationException("No icon in " + ExePath);

            int Count = BitConverter.ToUInt16(Group, 4);
            byte[][] Images = new byte[Count][];

            for (int i = 0; i < Count; i++) {
                // RT_ICON (3), by the ID at the end of each 14-byte group entry
                Images[i] = ReadResource(Module, (IntPtr)BitConverter.ToUInt16(Group, 6 + i * 14 + 12), (IntPtr)3);
                if (Images[i] == null) throw new InvalidOperationException("An icon image is missing in " + ExePath);
            }

            using (BinaryWriter Writer = new BinaryWriter(File.Create(IcoPath))) {
                Writer.Write((ushort)0); Writer.Write((ushort)1); Writer.Write((ushort)Count);
                int Offset = 6 + 16 * Count;

                for (int i = 0; i < Count; i++) {
                    // Same first 8 bytes as the group entry, then the size and the offset
                    Writer.Write(Group, 6 + i * 14, 8);
                    Writer.Write(Images[i].Length);
                    Writer.Write(Offset);
                    Offset += Images[i].Length;
                }

                foreach (byte[] Image in Images) Writer.Write(Image);
            }
        }
        finally {
            FreeLibrary(Module);
        }
    }
}
"@
    }

    [WinDotsIconExport]::Save($Path, $Destination)
}

function Set-NotepadNewSession {
    <#
    .SYNOPSIS
        Sets Notepad's "When Notepad starts" to "Start new session and discard unsaved changes".

    .DESCRIPTION
        Notepad keeps its settings in its package's Settings\settings.dat, a registry hive of
        its own: LocalState\GhostFile is 1 to continue the previous session, 0 to start a new
        one. RegLoadAppKey opens that file for this user without loading it into the
        registry, and needs Notepad closed. The value has Notepad's own type for a boolean
        (0x5F5E10B): one byte, then the 8-byte FILETIME it was set at.
    #>
    [CmdletBinding()]
    param(
        [string]$Path = (Join-Path $env:LOCALAPPDATA "Packages\Microsoft.WindowsNotepad_8wekyb3d8bbwe\Settings\settings.dat")
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Notepad's settings file is missing: $Path"
    }

    if (-not ("WinDotsAppHive" -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class WinDotsAppHive {
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegLoadAppKey(string File, out IntPtr Key, int Access, int Options, int Reserved);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegCreateKeyEx(IntPtr Key, string SubKey, int Reserved, string Class, int Options,
        int Access, IntPtr Security, out IntPtr Result, out int Disposition);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    static extern int RegSetValueEx(IntPtr Key, string Name, int Reserved, int Type, byte[] Data, int Size);
    [DllImport("advapi32.dll")] static extern int RegCloseKey(IntPtr Key);

    public static void SetValue(string File, string SubKey, string Name, int Type, byte[] Data) {
        IntPtr Hive, Key;
        int Disposition;

        // KEY_ALL_ACCESS; the hive unloads when its last handle closes
        int Result = RegLoadAppKey(File, out Hive, 0xF003F, 0, 0);
        if (Result != 0) throw new Win32Exception(Result);

        try {
            Result = RegCreateKeyEx(Hive, SubKey, 0, null, 0, 0xF003F, IntPtr.Zero, out Key, out Disposition);
            if (Result != 0) throw new Win32Exception(Result);

            try {
                Result = RegSetValueEx(Key, Name, 0, Type, Data, Data.Length);
                if (Result != 0) throw new Win32Exception(Result);
            }
            finally {
                RegCloseKey(Key);
            }
        }
        finally {
            RegCloseKey(Hive);
        }
    }
}
"@
    }

    # 0 = start a new session, then the time it was set
    $Data = [byte[]](@([byte]0) + [BitConverter]::GetBytes([DateTime]::UtcNow.ToFileTimeUtc()))

    [WinDotsAppHive]::SetValue($Path, "LocalState", "GhostFile", 0x5F5E10B, $Data)
}

function Get-FirmwareBootEntry {
    <#
    .SYNOPSIS
        The firmware's boot entries (bcdedit /enum firmware), one object each.

    .DESCRIPTION
        bcdedit writes one block per entry, separated by blank lines: a title, a dashed
        line, then "name   value" lines (identifier, device, path, description...). Only
        the first line of a value is kept: the ones that go on over more lines
        (displayorder) aren't needed here.
    #>
    [CmdletBinding()]
    param()

    $Output = & {
        $ErrorActionPreference = "Continue"
        & bcdedit.exe /enum firmware 2>$null
    }

    if ($LASTEXITCODE -ne 0) { return }

    ($Output -join "`n") -split "`n\s*`n" | ForEach-Object {
        $Entry = [ordered]@{}

        $_ -split "`n" | Select-Object -Skip 2 | ForEach-Object {
            if ($_ -match '^(\w+)\s+(.+)$') { $Entry[$Matches[1]] = $Matches[2].Trim() }
        }

        if ($Entry.Contains("identifier")) { [pscustomobject]$Entry }
    }
}

#endregion Functions

#region Registry settings

Write-Heading "System Settings"

Write-Section "Applying the current WinDots.reg..."

# The image has the copy from when the ISO was built; this brings it up to date
$FailedKeys = @(Import-WinDotsRegFile)

if ($FailedKeys) {
    Write-Step "These keys could not be imported (the image's values stay):" -TextColor Yellow
    $FailedKeys | ForEach-Object { Write-Step "- $_" -TextColor Yellow }
}

#endregion Registry settings

#region Windows activation

Write-Section "Checking Windows activation..."
Invoke-WindowsActivation | Out-Null

#endregion Windows activation

#region Driver software

# Invoke-Bootstrap.ps1 installs drivers and extensions only. Of the vendors' software
# components it leaves in the driver folder, only these are installed: HP's hotkey service
# (Fn keys, airplane mode switching), AMD's OpenCL and support components (parts of the
# graphics driver) and Intel's PPM Provisioning Package (ipfppm_sw.inf: no service, only
# the processor power-management and scheduling tuning for its CPU family, as a .ppkg in
# Windows\Provisioning\Packages). tools/Install-DriverSoftware.ps1 adds any other by hand.
$DriverSoftware = @("hpqkbsoftwarecompnent.inf", "amdocl*.inf", "amdwin*.inf", "ipfppm_sw.inf")

$DriverFolderFile = Join-Path (Get-WinDotsRoot) "DriverFolder.txt"
$DriverFolder = if (Test-Path -LiteralPath $DriverFolderFile) {
    (Get-Content -LiteralPath $DriverFolderFile -TotalCount 1).Trim()
}

if ($DriverFolder -and (Test-Path -LiteralPath $DriverFolder)) {
    Write-Section "Installing the allowlisted vendor software from the driver folder..."

    $Wanted = @(
        Get-ChildItem -LiteralPath $DriverFolder -Filter "*.inf" -File -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $Name = $_.Name; @($DriverSoftware | Where-Object { $Name -like $_ }).Count -gt 0 }
    )

    if (-not $Wanted) {
        Write-Step "None of the allowlisted components are in the folder."
    }

    foreach ($Inf in $Wanted) {
        & pnputil.exe /add-driver $Inf.FullName /install | Out-Null

        # pnputil: 0 installed, 3010 installed but needs a reboot, 259 no matching device
        switch ($LASTEXITCODE) {
            { $_ -in 0, 3010 } { Write-Step "$($Inf.Name): installed." -TextColor Green }
            259                { Write-Step "$($Inf.Name): no matching device." }
            default            { Write-Step "$($Inf.Name): pnputil exit code $LASTEXITCODE." -TextColor Yellow }
        }
    }

    # Invoke-Bootstrap.ps1 skips the folder's NVIDIA drivers on a PC with an NVIDIA GPU, for
    # Phase 2's TinyNvidiaUpdateChecker. That finds the GPU only among display adapters, and
    # a GPU no driver matched at all (not even Microsoft Basic Display Adapter: a 3D
    # controller in a hybrid laptop, like the HP ZBook 8 G1i's) isn't one. So such a GPU
    # gets the folder's NVIDIA drivers now, and TinyNvidiaUpdateChecker updates them.
    $NvidiaGpu = Get-NvidiaGpu

    if ($NvidiaGpu -and -not (Get-CimInstance -ClassName Win32_VideoController | Where-Object PNPDeviceID -eq $NvidiaGpu.PNPDeviceID)) {
        Write-Section "Installing NVIDIA's drivers from the driver folder (the GPU has no driver at all)..."

        $NvidiaInfs = @(
            Get-ChildItem -LiteralPath $DriverFolder -Filter "*.inf" -File -Recurse -ErrorAction SilentlyContinue |
                Where-Object { (Get-InfClass -Path $_.FullName) -ne "SoftwareComponent" -and (Test-NvidiaDriverInf -Path $_.FullName) }
        )

        if (-not $NvidiaInfs) {
            Write-Step "The folder has no NVIDIA drivers; Phase 2 can't install the driver either." -TextColor Yellow
        }

        foreach ($Inf in $NvidiaInfs) {
            & pnputil.exe /add-driver $Inf.FullName /install | Out-Null

            # pnputil: 0 installed, 3010 installed but needs a reboot, 259 no matching device
            switch ($LASTEXITCODE) {
                { $_ -in 0, 3010 } { Write-Step "$($Inf.Name): installed." -TextColor Green }
                259                { Write-Step "$($Inf.Name): no matching device." }
                default            { Write-Step "$($Inf.Name): pnputil exit code $LASTEXITCODE." -TextColor Yellow }
            }
        }
    }
}
elseif ($DriverFolder) {
    Write-Step "The driver folder ($DriverFolder) isn't reachable; no vendor software installed." -TextColor Yellow
}

# Phase 2 runs this again, for the ones that only appear after the reboot
Write-Section "Turning off driver services nothing here needs..."
Disable-WinDotsDriverService

# From ASUS's System Control Interface driver: runs ASUS Software Manager's update check at
# every sign-in, which fails (1722) with that service off
Disable-WinDotsScheduledTask -Task "\ASUS Update Checker 2.0"

#endregion Driver software

#region Services and scheduled tasks

Write-Section "Disabling telemetry scheduled tasks..."

Disable-WinDotsScheduledTask -Task @(
    "\Microsoft\Windows\Flighting\FeatureConfig\UsageDataReporting",
    "\Microsoft\Windows\Application Experience\PcaPatchDbTask",
    "\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser",
    "\Microsoft\Windows\Application Experience\ProgramDataUpdater",
    "\Microsoft\Windows\Customer Experience Improvement Program\Consolidator",
    "\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip",
    "\Microsoft\Windows\Autochk\Proxy",
    "\Microsoft\Windows\Feedback\Siuf\DmClient",
    "\Microsoft\Windows\Feedback\Siuf\DmClientOnScenarioDownload",
    "\Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector"
)

# Experimental agentic features: enforce the default off, only if the service survived the preset
$IsoEnvBroker = "HKLM:\SYSTEM\CurrentControlSet\Services\IsoEnvBroker"

if (Test-Path -Path $IsoEnvBroker) {
    Set-RegValue -Path $IsoEnvBroker -Name "Enabled" -Value 0 -Type DWord
}

#endregion Services and scheduled tasks

#region Storage and power

Write-Section "Removing the recovery partition..."

# Setup adds a recovery partition after C:\ by itself, even with WinRE removed from the
# image. Nothing here uses it: BitLocker's recovery screen comes from the boot manager, and
# Reset this PC and Startup Repair are gone. Done before Phase 2 encrypts C:\, so C:\ can
# take the space. Only Windows' own disk is touched.
try {
    $ReAgentC = Join-Path $env:SystemRoot "System32\ReAgentc.exe"

    if (Test-Path -LiteralPath $ReAgentC -PathType Leaf) {
        # Fails harmlessly when WinRE is already off or missing
        & {
            $ErrorActionPreference = "Continue"
            & $ReAgentC /disable 2>&1 | Out-Null
        }
    }

    $RecoveryFolder = Join-Path $env:SystemDrive "Recovery"

    if (Test-Path -LiteralPath $RecoveryFolder) {
        # Hidden and limited to SYSTEM, so take it over first
        & {
            $ErrorActionPreference = "Continue"
            & takeown.exe /f $RecoveryFolder /r /d y 2>&1 | Out-Null
            & icacls.exe $RecoveryFolder /grant "*S-1-5-32-544:F" /t /c /q 2>&1 | Out-Null
        }

        Remove-Path -Path $RecoveryFolder
    }

    Remove-Path -Path (Join-Path $env:SystemRoot "System32\Recovery\Winre.wim")

    $SystemPartition    = Get-Partition -DriveLetter $env:SystemDrive.TrimEnd(":")
    $RecoveryPartitions = @(Get-Partition -DiskNumber $SystemPartition.DiskNumber |
        Where-Object { $_.GptType -eq "{de94bba4-06d1-4d40-a16a-bfd50179d6ac}" -or $_.MbrType -eq 0x27 })

    if ($RecoveryPartitions) {
        $RecoveryPartitions | ForEach-Object {
            Write-Step "Removing partition $($_.PartitionNumber) ($([math]::Round($_.Size / 1MB)) MB)."
            $_ | Remove-Partition -Confirm:$false
        }

        # Only grows C:\ when the recovery partition was right after it (Setup's layout)
        $SizeMax = ($SystemPartition | Get-PartitionSupportedSize).SizeMax

        if ($SizeMax -gt $SystemPartition.Size) {
            $SystemPartition | Resize-Partition -Size $SizeMax
            Write-Step "$env:SystemDrive\ grown by $([math]::Round(($SizeMax - $SystemPartition.Size) / 1MB)) MB." -TextColor Green
        }
        else {
            Write-Step "The freed space isn't next to $env:SystemDrive\, so it stays unallocated." -TextColor Yellow
        }
    }
    else {
        Write-Step "No recovery partition on the same disk as $env:SystemDrive\."
    }
}
catch {
    Write-Step "Could not remove the recovery partition: $($_.Exception.Message)" -TextColor Yellow
}

Write-Section "Naming $env:SystemDrive\ Windows..."

try {
    Set-Volume -DriveLetter $env:SystemDrive.TrimEnd(":") -NewFileSystemLabel "Windows" -ErrorAction Stop
}
catch {
    Write-Step "Could not name $env:SystemDrive\ Windows: $($_.Exception.Message)" -TextColor Yellow
}

Write-Section "Turning off reserved storage and hibernation..."

# Fallback for the offline ShippedWithReserves value; fails harmlessly while updates are pending
try {
    Set-WindowsReservedStorageState -State Disabled -ErrorAction Stop | Out-Null
}
catch {
    Write-Step "Could not turn off reserved storage: $($_.Exception.Message)" -TextColor Yellow
}

# Hibernation is off offline already; this also deletes hiberfil.sys if one exists
& powercfg.exe /hibernate off

if ($LASTEXITCODE -ne 0) {
    Write-Step "powercfg /hibernate off exited with $LASTEXITCODE." -TextColor Yellow
}

# Power modes only exist under the Balanced plan, which a new install uses already; the
# settings below go into whichever plan is active
& powercfg.exe /setactive SCHEME_BALANCED

if ($LASTEXITCODE -ne 0) {
    Write-Step "powercfg /setactive SCHEME_BALANCED exited with $LASTEXITCODE." -TextColor Yellow
}

# No network connection in Modern Standby on battery (sleep wake-ups and drain). A no-op on
# PCs without Modern Standby; the AC value is left alone.
& {
    # powercfg reports a missing setting on stderr, which 5.1 raises under Stop
    $ErrorActionPreference = "Continue"
    & powercfg.exe /setdcvalueindex SCHEME_CURRENT SUB_NONE CONNECTIVITYINSTANDBY 0 2>&1 | Out-Null
}

if ($LASTEXITCODE -eq 0) {
    & powercfg.exe /setactive SCHEME_CURRENT
}

Write-Section "Setting the screen timeouts..."

# With WinDots.reg's InactivityTimeoutSecs, which locks after 7 minutes without input: the
# screen dims 15 seconds before it turns off at 7 minutes, and on the lock or sign-in screen
# it turns off after 2 minutes. Plugged in and on battery alike. Dimming only shows on
# screens whose brightness Windows controls, such as laptop panels. VIDEODIM and
# VIDEOCONLOCK are hidden settings: powercfg sets them, Settings doesn't show them.
$ScreenTimeouts = [ordered]@{ VIDEOIDLE = 420; VIDEODIM = 405; VIDEOCONLOCK = 120 }

foreach ($Setting in $ScreenTimeouts.Keys) {
    foreach ($Switch in "/setacvalueindex", "/setdcvalueindex") {
        & powercfg.exe $Switch SCHEME_CURRENT SUB_VIDEO $Setting $ScreenTimeouts[$Setting]

        if ($LASTEXITCODE -ne 0) {
            Write-Step "powercfg $Switch $Setting exited with $LASTEXITCODE." -TextColor Yellow
        }
    }
}

& powercfg.exe /setactive SCHEME_CURRENT

Write-Section "Setting the power modes..."

# Settings > System > Power > Power mode: Best performance plugged in, Balanced on battery.
# powercfg can't set these and only SYSTEM may write the values, so a one-time task writes
# them. They take effect at the reboot that ends this phase.
$PowerSchemesKey = "HKLM\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes"
$PowerModes = [ordered]@{
    ActiveOverlayAcPowerScheme = "ded574b5-45a0-4f42-8737-46345c09c238"  # Best performance
    ActiveOverlayDcPowerScheme = "00000000-0000-0000-0000-000000000000"  # Balanced
}

try {
    $PowerModeTask = @{
        TaskPath  = "\WinDots\"
        TaskName  = "Set Power Modes"
        Action    = $PowerModes.Keys | ForEach-Object {
                        New-ScheduledTaskAction -Execute "reg.exe" `
                                                -Argument "add `"$PowerSchemesKey`" /v $_ /t REG_SZ /d $($PowerModes[$_]) /f"
                    }
        Principal = New-ScheduledTaskPrincipal -UserId "NT AUTHORITY\SYSTEM" -LogonType ServiceAccount -RunLevel Highest
        Settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    }
    Register-ScheduledTask @PowerModeTask -Force | Out-Null
    Start-ScheduledTask -TaskPath "\WinDots\" -TaskName "Set Power Modes"

    # Wait for the values rather than the task state, which can still read Ready at first
    $Deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $Current = Get-ItemProperty -Path "Registry::$PowerSchemesKey"
        $Missed = @($PowerModes.Keys | Where-Object { $Current.$_ -ne $PowerModes[$_] })
    } while ($Missed -and (Get-Date) -lt $Deadline)

    if ($Missed) {
        Write-Step "Could not set $($Missed -join ', ')." -TextColor Yellow
    }
}
catch {
    Write-Step "Could not set the power modes: $($_.Exception.Message)" -TextColor Yellow
}
finally {
    Unregister-ScheduledTask -TaskPath "\WinDots\" -TaskName "Set Power Modes" -Confirm:$false -ErrorAction SilentlyContinue
}

#endregion Storage and power

#region Per-user settings

Write-Section "Applying per-user settings..."

# Lives in UsrClass.dat, which doesn't exist in the offline image: no automatic folder type
# discovery, so Explorer doesn't re-sniff large folders
Set-RegValue -Path "HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\Bags\AllFolders\Shell" `
    -Name "FolderType" -Value "NotSpecified" -Type String

# Notepad: "When Notepad starts" > "Start new session and discard unsaved changes"
try {
    Set-NotepadNewSession
}
catch {
    Write-Step "Could not set Notepad to start a new session: $($_.Exception.Message)" -TextColor Yellow
}

#endregion Per-user settings

#region Remote access

Write-Section "Enabling PowerShell remoting..."

# Listener, WinRM service (automatic) and firewall rule; -SkipNetworkProfileCheck so a NIC on
# a Public profile doesn't make it fail (Public only allows the local subnet)
Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null

# Hosts this PC may connect to without Kerberos (workgroup); scoped to home names, not "*"
Set-Item -Path "WSMan:\localhost\Client\TrustedHosts" -Value "*.lan,*.local" -Force

Write-Section "Scoping Remote Desktop and WinRM firewall rules to the local subnet..."

$RemoteRules = Get-NetFirewallRule -DisplayGroup "Remote Desktop", "Windows Remote Management" -ErrorAction SilentlyContinue

if ($RemoteRules) {
    $RemoteRules | Set-NetFirewallRule -RemoteAddress LocalSubnet
}
else {
    Write-Step "No Remote Desktop or Windows Remote Management firewall rules found." -TextColor Yellow
}

Write-Section "Opening the administrative shares (C$) to the local subnet..."

# The Server service creates C$ and ADMIN$ unless AutoShareWks is 0
Set-RegValue -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name "AutoShareWks" -Value 1 -Type DWord
Set-Service -Name "LanmanServer" -StartupType Automatic

# A local account connecting over the network gets its full administrator rights; without this,
# C$ answers "Access is denied". Enable-PSRemoting above sets it too.
Set-RegValue -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" -Name "LocalAccountTokenFilterPolicy" -Value 1 -Type DWord

# File and Printer Sharing (SMB-In), TCP 445: off by default. The Private/Public rule and the
# Domain one, both scoped to the local subnet like the rules above.
$SmbRules = Get-NetFirewallRule -Name "FPS-SMB-In-TCP", "FPS-SMB-In-TCP-NoScope" -ErrorAction SilentlyContinue

if ($SmbRules) {
    $SmbRules | Set-NetFirewallRule -Enabled True -RemoteAddress LocalSubnet
}
else {
    Write-Step "No File and Printer Sharing (SMB-In) firewall rules found." -TextColor Yellow
}

#endregion Remote access

#region Shortcuts and tasks

$StartMenu  = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs"
$IconFolder = New-Folder -Path (Join-Path (Get-WinDotsRoot) "Icons")

Write-Section "Building the WinDots launcher..."

# The shortcuts and the folder menu below start their elevated tasks through this small
# windowless program, not conhost --headless schtasks.exe: after a restart, a headless
# conhost started from Explorer ran nothing until a console had been opened once. The
# background tasks run their scripts through it too (New-WinDotsHiddenTaskAction).
$LauncherSource = Save-WinDotsTaskScript -Name "WinDotsLauncher.cs"
$Launcher       = Join-Path (Split-Path -Path $LauncherSource) "WinDotsLauncher.exe"

Remove-Path -Path $Launcher
Add-Type -Path $LauncherSource -OutputAssembly $Launcher -OutputType WindowsApplication `
    -ReferencedAssemblies System.Windows.Forms

Write-Section "Creating Terminal (Admin)..."

# Runs elevated without a UAC prompt. Phase 2 pins this shortcut, and WinDots.ahk's Win+T
# runs the same task. wt.exe is Terminal's app execution alias, in this user's WindowsApps
# folder.
Register-WinDotsElevatedTask -TaskName "Terminal (Admin)" `
    -Execute (Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\wt.exe") `
    -Description "Windows Terminal as administrator, without a UAC prompt."

$TerminalIcon    = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe,0"
$TerminalPackage = Get-AppxPackage -Name "Microsoft.WindowsTerminal" |
    Sort-Object -Property Version -Descending |
    Select-Object -First 1

if ($TerminalPackage) {
    $TerminalIconFile = Join-Path $IconFolder "Terminal.ico"

    try {
        Export-ExeIcon -Path (Join-Path $TerminalPackage.InstallLocation "WindowsTerminal.exe") -Destination $TerminalIconFile
        $TerminalIcon = "$TerminalIconFile,0"
    }
    catch {
        Write-Step "Could not copy Terminal's icon, so the shortcut uses PowerShell's: $($_.Exception.Message)" -TextColor Yellow
    }
}

New-Shortcut -Path (Join-Path $StartMenu "Terminal (Admin).lnk") `
    -TargetPath $Launcher `
    -Arguments "/task `"\WinDots\Terminal (Admin)`"" `
    -IconLocation $TerminalIcon `
    -Description "Windows Terminal as administrator"

Write-Section "Adding Open in Terminal (Admin) to the folder background menu..."

# Here rather than in WinDots.reg: it needs the launcher's path and the task below. The
# menu entry starts the task unelevated with the folder as $(Arg0); the task runs the
# launcher again, elevated, to open Terminal there.
Register-WinDotsElevatedTask -TaskName "Terminal (Admin) Here" `
    -Execute $Launcher `
    -Argument "/terminal `"`$(Arg0)`"" `
    -Description "Windows Terminal as administrator in a folder, without a UAC prompt. Started by the folder menu's Open in Terminal (Admin)."

$TerminalHereKey = "HKLM:\SOFTWARE\Classes\Directory\Background\shell\WinDotsTerminalAdmin"

Set-RegValue -Path $TerminalHereKey -Name "MUIVerb" -Value "Open in Terminal (Admin)" -Type String
Set-RegValue -Path $TerminalHereKey -Name "HasLUAShield" -Value "" -Type String

# %V\. keeps a drive root from ending in a backslash, which would escape the closing quote
Set-RegValue -Path "$TerminalHereKey\command" -Name "(default)" -Type String `
    -Value "`"$Launcher`" /task `"\WinDots\Terminal (Admin) Here`" `"%V\.`""

Write-Section "Creating PowerShell ISE (Admin)..."

$Ise = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\PowerShell_ISE.exe"

if (Test-Path -LiteralPath $Ise -PathType Leaf) {
    Register-WinDotsElevatedTask -TaskName "PowerShell ISE (Admin)" -Execute $Ise `
        -Description "Windows PowerShell ISE as administrator, without a UAC prompt."

    New-Shortcut -Path (Join-Path $StartMenu "PowerShell ISE (Admin).lnk") `
        -TargetPath $Launcher `
        -Arguments "/task `"\WinDots\PowerShell ISE (Admin)`"" `
        -IconLocation "$Ise,0" `
        -Description "Windows PowerShell ISE as administrator"
}
else {
    Write-Step "PowerShell ISE is not in this image (check the preset keeps it)." -TextColor Yellow
}

# No 32-bit ISE in Start, whether or not the preset's removal left its program behind
# ("Windows PowerShell ISE 5.1 (x86).lnk", in the all users or this user's Start menu)
Get-ChildItem -LiteralPath $StartMenu, (Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs") `
    -Filter "*ISE*(x86)*.lnk" -File -Recurse -ErrorAction SilentlyContinue |
    Remove-Path

# Only on dual-boot PCs whose firmware boots rEFInd
$Refind = Get-FirmwareBootEntry |
    Where-Object { $_.description -match "rEFInd" -or $_.path -match "\\refind\\" } |
    Select-Object -First 1

if ($Refind) {
    Write-Section "rEFInd found. Creating Boot to NixOS..."

    $RestartScript = Save-WinDotsTaskScript -Name "Restart-ToNixOS.ps1"

    # Through the launcher's /hidden: powershell.exe on its own flashes a console window
    # before -WindowStyle Hidden takes effect
    Register-WinDotsElevatedTask -TaskName "Boot to NixOS" -Execute $Launcher `
        -Argument "/hidden powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$RestartScript`"" `
        -Description "Sets rEFInd's next boot to NixOS and restarts."

    $NixIcon = @(Save-GitHubFile -Files "postinstall/Icons/NixOS.ico" -DownloadDirectory $IconFolder)[0]

    $NixIconLocation = if ($NixIcon) { "$NixIcon,0" } else { "$env:SystemRoot\System32\shell32.dll,27" }

    New-Shortcut -Path (Join-Path $StartMenu "Boot to NixOS.lnk") `
        -TargetPath $Launcher `
        -Arguments "/task `"\WinDots\Boot to NixOS`"" `
        -IconLocation $NixIconLocation `
        -Description "Restart into NixOS"

    # rEFInd first in the boot order, so Phase 2 starts through it and BitLocker, turned on
    # there, records that boot path. Otherwise it records Windows Boot Manager's, and the
    # first boot through rEFInd afterwards asks for the recovery key ("Secure Boot policy
    # has unexpectedly changed": rEFInd is signed by another certificate, which PCR 7
    # records). Not when its partition is gone (bcdedit then shows no partition=): a
    # reinstall can wipe the partition rEFInd was on and leave its entry behind.
    if ($Refind.device -like "partition=*") {
        Write-Section "Putting rEFInd first in the boot order, so BitLocker records booting through it..."

        & bcdedit.exe /set "{fwbootmgr}" displayorder $Refind.identifier /addfirst | Out-Null

        if ($LASTEXITCODE -eq 0) {
            Write-Step "rEFInd ($($Refind.description)) is first." -TextColor Green

            # rEFInd preselects the last entry booted, which may be NixOS: the reboot into
            # Phase 2 has to start Windows. NixOS's refind.conf has a manual menuentry
            # "Windows", which rEFInd titles "Boot Windows from <ESP label>", and any part of
            # a title matches. (An entry rEFInd finds by scanning would be "Microsoft EFI
            # boot from ...", which this doesn't match.)
            try {
                & $RestartScript -EntryName "Windows" -NoRestart
                Write-Step "rEFInd starts Windows on the next boot." -TextColor Green
            }
            catch {
                Write-Step "Could not set rEFInd's next boot ($($_.Exception.Message)); pick Windows in rEFInd after the reboot." -TextColor Yellow
            }
        }
        else {
            Write-Step "bcdedit couldn't change the boot order (exit code $LASTEXITCODE); BitLocker will record Windows Boot Manager's boot path." -TextColor Yellow
        }
    }
    else {
        Write-Step "rEFInd's boot entry points at a partition that isn't there; the boot order is left alone." -TextColor Yellow
    }
}

Write-Section "Registering the NAS auto-mount task..."

# Not elevated on purpose: a drive mapped from an elevated token doesn't show in Explorer.
# It signs in to the NAS with your Windows name and password, which are the NAS's too.
$NasScript = Save-WinDotsTaskScript -Name "Mount-NasDrive.ps1"

$NasTask = @{
    TaskName    = "Mount NAS Drive"
    TaskPath    = "\WinDots\"
    Description = "Maps the NAS drive while the NAS answers and removes it while it doesn't, so Explorer never hangs on it."
    Action      = New-WinDotsHiddenTaskAction -Script $NasScript
    Trigger     = New-ScheduledTaskTrigger -AtLogOn -User "$env:COMPUTERNAME\$env:USERNAME"
    Principal   = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    Settings    = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                      -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew `
                      -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
}

Register-ScheduledTask @NasTask -Force | Out-Null

#endregion Shortcuts and tasks

#region Wallpapers

Write-Section "Downloading wallpapers and the account picture..."

# The wallpapers repo (wallpapers\ and pfp\), mirrored to ProgramData\WinDots\Wallpapers
$WallpaperScript = Save-WinDotsTaskScript -Name "Sync-Wallpapers.ps1"
$PictureScript   = Save-WinDotsTaskScript -Name "Set-AccountPicture.ps1"
$UserSid         = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value

try {
    & $WallpaperScript

    if ($LASTEXITCODE -ne 0) {
        Write-Step "Not every file downloaded; the daily task tries again." -TextColor Yellow
    }
}
catch {
    Write-Step "Could not download the wallpapers: $($_.Exception.Message). The daily task tries again." -TextColor Yellow
}

try {
    & $PictureScript -UserSid $UserSid

    if ($LASTEXITCODE -ne 0) {
        Write-Step "The account picture isn't set; the daily task tries again." -TextColor Yellow
    }
}
catch {
    Write-Step "Could not set the account picture: $($_.Exception.Message). The daily task tries again." -TextColor Yellow
}

$PowerShellArgs = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File"

# SYSTEM: the folder is limited to SYSTEM and Administrators, and it needs no one signed in.
# The actions run in order: the picture is set from the pfp.png just synced
$WallpaperTask = @{
    TaskName    = "Sync Wallpapers"
    TaskPath    = "\WinDots\"
    Description = "Mirrors the wallpapers repo to ProgramData\WinDots\Wallpapers, then sets the account picture from its pfp.png when it changed, daily."
    Action      = @(
                      New-ScheduledTaskAction -Execute "powershell.exe" -Argument "$PowerShellArgs `"$WallpaperScript`""
                      New-ScheduledTaskAction -Execute "powershell.exe" -Argument "$PowerShellArgs `"$PictureScript`" -UserSid $UserSid"
                  )
    Trigger     = New-ScheduledTaskTrigger -Daily -At "12:00"
    Principal   = New-ScheduledTaskPrincipal -UserId "NT AUTHORITY\SYSTEM" -LogonType ServiceAccount -RunLevel Highest
    Settings    = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
                      -RunOnlyIfNetworkAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 1)
}

Register-ScheduledTask @WallpaperTask -Force | Out-Null

# Explorer hosts the desktop wallpaper interface, and COM doesn't connect this elevated
# session to it, so the slideshow is set from RunOnce at the next sign-in, not elevated
$SlideshowScript = Save-WinDotsTaskScript -Name "Set-WallpaperSlideshow.ps1"

Set-RegValue -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce" -Name "WinDots Wallpaper Slideshow" `
    -Value (Get-WinDotsHiddenCommand -Script $SlideshowScript) -Type String

# Keeps running from sign-in, as this user and not elevated, for the same reason
$LockScreenScript = Save-WinDotsTaskScript -Name "Sync-LockScreen.ps1"

$LockScreenTask = @{
    TaskName    = "Sync Lock Screen"
    TaskPath    = "\WinDots\"
    Description = "Keeps the lock screen picture the same as the desktop wallpaper, from sign-in."
    Action      = New-WinDotsHiddenTaskAction -Script $LockScreenScript
    Trigger     = New-ScheduledTaskTrigger -AtLogOn -User "$env:COMPUTERNAME\$env:USERNAME"
    Principal   = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    Settings    = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                      -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew `
                      -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
}

Register-ScheduledTask @LockScreenTask -Force | Out-Null

Write-Step "Wallpapers and the account picture sync daily; the slideshow (shuffled, every 10 minutes), the picture and the matching lock screen show from the next sign-in." -TextColor Green

#endregion Wallpapers

#region Account password

Write-Heading "Account"

# Read before the password is set: an older ISO's bootstrap encrypted it for this user, and
# the user's DPAPI key changes with the password
$Password = Get-WinDotsAccountPassword

if (-not $Password) {
    Write-Section "No account password was staged from WinPE."
    $Password = Read-WinDotsAccountPassword
}

# Stored for this PC, not the user, so Phase 2 can still read it for the BitLocker PIN
Save-WinDotsAccountPassword -Password $Password

Write-Section "Setting the password for $env:USERNAME..."
Set-LocalUser -Name $env:USERNAME -Password $Password
Write-Step "Password set." -TextColor Green

#endregion Account password

#region Stage Phase 2

Write-Heading "Phase 1 Complete"

try {
    Register-WinDotsPhase -Phase 2 | Out-Null
}
catch {
    Exit-WinDots -Message "Could not stage Phase 2." -ErrorRecord $_
}

# With the password just set. A count above 1 covers a boot that only finishes driver
# installs; Phase 2 turns it off when it starts and sets the permanent one at the end.
Enable-AutoLogon -Password $Password -LogonCount 3
$Password = $null

Write-Section "Rebooting into Phase 2 in 10 seconds..."
Stop-WinDotsLog
Start-Sleep -Seconds 10
Restart-Computer -Force

#endregion Stage Phase 2
