<#
.SYNOPSIS
    Sets rEFInd's next boot to NixOS and restarts.

.DESCRIPTION
    Windows-side twin of the NixOS logout-screen "Windows" button. rEFInd remembers the
    last chosen entry in the EFI variable PreviousBoot (GUID
    36d08fa7-cf0b-42f5-8f14-68df73ed3740) and pre-selects it, so writing the entry name
    there and rebooting boots NixOS (any substring of the entry title matches).

    Run by the \WinDots\Boot to NixOS task (elevated, no UAC prompt) from the Boot to NixOS
    shortcut. Needs SeSystemEnvironmentPrivilege, which administrators hold but have
    disabled by default, so it is enabled first. Only works while rEFInd keeps
    PreviousBoot in NVRAM (use_nvram true).

    -NoRestart only sets the next boot: Start-Phase1.ps1 uses it to have rEFInd start
    Windows (-EntryName Windows) at the reboot into Phase 2.

.EXAMPLE
    & "$env:ProgramData\WinDots\Scripts\Restart-ToNixOS.ps1"

.EXAMPLE
    & "$env:ProgramData\WinDots\Scripts\Restart-ToNixOS.ps1" -EntryName "Windows" -NoRestart

.NOTES
    Author      : taylorstools
    Created     : 2026-12-03
    Last Updated: 2026-12-20

    What rEFInd itself writes, read back on a dual-boot PC (Dec 2026) after picking Windows:
    the entry's title in UTF-16LE and a NUL, "Boot Windows from disk-main-ESP" (titles are
    "Boot <menuentry> from <ESP label>"). $Data is the same, with the entry name alone.
#>
param(
    [string]$EntryName = "NixOS",
    [switch]$NoRestart
)

Add-Type -TypeDefinition @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class FirmwareVar {
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    struct TokenPrivileges { public uint Count; public long Luid; public uint Attributes; }

    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool OpenProcessToken(IntPtr Process, uint Access, out IntPtr Token);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool LookupPrivilegeValue(string System, string Name, out long Luid);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool AdjustTokenPrivileges(IntPtr Token, bool DisableAll, ref TokenPrivileges NewState, uint Length, IntPtr Previous, IntPtr ReturnLength);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern bool SetFirmwareEnvironmentVariableEx(string Name, string Guid, byte[] Value, uint Size, uint Attributes);

    public static void EnablePrivilege(string Name) {
        IntPtr Token;
        if (!OpenProcessToken(GetCurrentProcess(), 0x28, out Token)) throw new Win32Exception();
        TokenPrivileges Tp = new TokenPrivileges { Count = 1, Attributes = 2 };
        if (!LookupPrivilegeValue(null, Name, out Tp.Luid)) throw new Win32Exception();
        if (!AdjustTokenPrivileges(Token, false, ref Tp, 0, IntPtr.Zero, IntPtr.Zero) || Marshal.GetLastWin32Error() != 0) throw new Win32Exception();
    }
}
"@

try {
    [FirmwareVar]::EnablePrivilege("SeSystemEnvironmentPrivilege")

    # UTF-16LE entry name + NUL, as rEFInd writes a title
    $Data = [System.Text.Encoding]::Unicode.GetBytes($EntryName + [char]0)

    # Attributes 7 = non-volatile | boot service | runtime access
    if (-not [FirmwareVar]::SetFirmwareEnvironmentVariableEx("PreviousBoot", "{36d08fa7-cf0b-42f5-8f14-68df73ed3740}", $Data, $Data.Length, 7)) {
        throw [System.ComponentModel.Win32Exception]::new()
    }
}
catch {
    throw "Couldn't set rEFInd's PreviousBoot variable: $($_.Exception.Message)"
}

if (-not $NoRestart) {
    Restart-Computer -Force
}
