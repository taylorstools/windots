@echo off
setlocal EnableExtensions DisableDelayedExpansion
wpeinit

:: Banner. Setup's console understands VT color codes; the ESC character comes from
:: the prompt's $E, so this file stays plain ASCII.
title WinDots
for /f "delims=#" %%e in ('"prompt #$E# & for %%e in (1) do rem"') do set "ESC=%%e"
cls
echo(
echo(%ESC%[90m  __        ___       ____        _
echo(  \ \      / (_)_ __ ^|  _ \  ___ ^| ^|_ ___
echo(   \ \ /\ / /^| ^| '_ \^| ^| ^| ^|/ _ \^| __/ __^|
echo(    \ V  V / ^| ^| ^| ^| ^| ^|_^| ^| (_) ^| ^|_\__ \
echo(     \_/\_/  ^|_^|_^| ^|_^|____/ \___/ \__^|___/%ESC%[0m
echo(
echo(

:: Delayed expansion stays off at the top level so "!" in typed passwords survives.
:: It is only turned on, in short setlocal blocks, to write typed values out: delayed
:: expansion never re-parses a value, so & < > | ^ % " in it are written as typed.

:: Find the WinDots USB by its answer file template (first match wins)
set "USBDRIVE="
for %%a in (C D E F G H I J K L M N O P Q R S T U V W X Y Z) do (
    if not defined USBDRIVE if exist "%%a:\WinDots\autounattend.xml" set "USBDRIVE=%%a"
)

if not defined USBDRIVE (
    echo No drive has \WinDots\autounattend.xml. Is this a WinDots USB?
    exit /b 1
)

:: set /p drops leading spaces from its prompt, so indented prompts start with a VT
:: "cursor forward 2" instead
set "Indent=%ESC%[2C"

:: Install target. Windows Setup refuses USB disks, so for one WinDots writes the image
:: itself after the prompts (diskpart, DISM, bcdboot) and leaves the answer file in the
:: new Windows's Panther folder, which its first boot reads like Setup's cached copy.
set "UsbDisk="
set "DiskScript=%SystemDrive%\Windows\Temp\WinDots-Disk.txt"
set "DiskInfo=%SystemDrive%\Windows\Temp\WinDots-DiskInfo.txt"

:AskTarget
set "Response="
set /p "Response=Install to an external USB drive instead of with Windows Setup? (Y/N): "
if /i "%Response%"=="N" goto WifiPrompt
if /i not "%Response%"=="Y" goto AskTarget
echo(
echo The WinDots USB is a USB disk too: check the size before you pick one.
> "%DiskScript%" echo list disk
diskpart /s "%DiskScript%"

echo(
:AskUsbDisk
set "UsbDisk="
set /p "UsbDisk=Number of the USB disk to install to: "
if not defined UsbDisk goto AskUsbDisk

:: Digits only (same check as the username's below)
setlocal EnableDelayedExpansion
set "Rest=!UsbDisk!"
for %%c in (0 1 2 3 4 5 6 7 8 9) do (
    if defined Rest set "Rest=!Rest:%%c=!"
)
if defined Rest (
    endlocal
    echo(    Type the disk's number from the list.
    goto AskUsbDisk
)
endlocal

(
    echo select disk %UsbDisk%
    echo detail disk
    echo list disk
) > "%DiskScript%"
diskpart /s "%DiskScript%" > "%DiskInfo%"

:: Only the disk's model and size go on screen. The model is the line after "Disk N is
:: now the selected disk."; the size is on the selected disk's row of list disk, which
:: diskpart marks with *.
set "DiskModel="
set "DiskSize="
set "ModelNext="
for /f "usebackq delims=" %%L in ("%DiskInfo%") do (
    if defined ModelNext if not defined DiskModel set "DiskModel=%%L"
    if "%%L"=="Disk %UsbDisk% is now the selected disk." set "ModelNext=1"
)
for /f "tokens=5,6" %%a in ('type "%DiskInfo%" ^| find "* Disk %UsbDisk% "') do set "DiskSize=%%a %%b"

if not defined DiskModel (
    echo(    There is no disk %UsbDisk%.
    goto AskUsbDisk
)

setlocal EnableDelayedExpansion
echo(
echo(  Disk %UsbDisk%: !DiskModel! (!DiskSize!)
endlocal

:: USB disks only: an internal disk goes through Windows Setup, which asks before it
:: erases anything
find /i ": USB" "%DiskInfo%" >nul 2>&1
if errorlevel 1 (
    echo(    Disk %UsbDisk% is not a USB disk.
    goto AskUsbDisk
)

echo(
:ConfirmErase
set "Response="
set /p "Response=Erase everything on disk %UsbDisk%? Type ERASE to go on, or N to pick another: "
if /i "%Response%"=="N" goto AskTarget
if not "%Response%"=="ERASE" goto ConfirmErase
echo(

:: Prompt for Wi-Fi. Post-install adds the network once drivers are in, then deletes the
:: staged name and password.
:WifiPrompt
set "WifiSsid="
set "WifiPassword="

:AskWifi
set "Response="
set /p "Response=Connect this PC to Wi-Fi automatically after Windows install? (Y/N): "
if /i "%Response%"=="N" goto AccountPrompt
if /i not "%Response%"=="Y" goto AskWifi
echo(

:GetSsid
set /p "WifiSsid=%Indent%Network name (SSID): "
if not defined WifiSsid goto GetSsid

:GetWifiPassword
set /p "WifiPassword=%Indent%Password: "
if not defined WifiPassword goto GetWifiPassword

:: Prompt for the Windows account
:AccountPrompt
echo(
echo Choose a username and password to login to this computer
echo (the password is also the BitLocker startup PIN):
echo(

:AskUserName
set "WinUser="
set /p "WinUser=%Indent%Username: "
if not defined WinUser goto AskUserName

:: 1-20 characters: letters, digits, dot, underscore, hyphen. Keeps the name safe to
:: substitute into the answer file below and valid as a Windows account name.
:: Setup's WinPE has no findstr, so every allowed character is removed from a copy of
:: the name (substitution ignores case); anything left over is not allowed.
setlocal EnableDelayedExpansion
set "Rest=!WinUser!"
for %%c in (a b c d e f g h i j k l m n o p q r s t u v w x y z 0 1 2 3 4 5 6 7 8 9 . _ -) do (
    if defined Rest set "Rest=!Rest:%%c=!"
)
if defined Rest (
    endlocal
    echo(    Use only letters, digits, dot, underscore and hyphen.
    goto AskUserName
)
endlocal

if not "%WinUser:~20,1%"=="" (
    echo(    20 characters at most.
    goto AskUserName
)

for %%n in (Administrator Guest DefaultAccount WDAGUtilityAccount) do (
    if /i "%WinUser%"=="%%n" (
        echo(    %%n is a built-in account name. Pick another.
        goto AskUserName
    )
)

:AskPassword
set "WinPassword="
set "WinPassword2="
set /p "WinPassword=%Indent%Password: "
if not defined WinPassword goto AskPassword
set /p "WinPassword2=%Indent%Type it again: "

setlocal EnableDelayedExpansion
set "PasswordProblem="
if not "!WinPassword!"=="!WinPassword2!" set "PasswordProblem=The passwords do not match."
if "!WinPassword:~3,1!"=="" set "PasswordProblem=4 characters at least."
if not "!WinPassword:~20,1!"=="" set "PasswordProblem=20 characters at most."
if defined PasswordProblem (
    echo(    !PasswordProblem!
    endlocal
    goto AskPassword
)
endlocal
set "WinPassword2="

:: Nothing typed stays on screen while Setup runs
cls

:: Write the answer file Setup uses: the USB template with the username and a run ID
:: filled in. The run ID finds the drive Setup installed to afterwards.
set "RunId=%RANDOM%%RANDOM%%RANDOM%"
set "Answer=%SystemDrive%\Windows\Temp\autounattend.xml"

(
    for /f "usebackq delims=" %%L in ("%USBDRIVE%:\WinDots\autounattend.xml") do (
        set "Line=%%L"
        setlocal EnableDelayedExpansion
        set "Line=!Line:__WINDOTS_USERNAME__=%WinUser%!"
        set "Line=!Line:__WINDOTS_RUNID__=%RunId%!"
        echo(!Line!
        endlocal
    )
) > "%Answer%"

if not defined UsbDisk goto RunSetup

:: Install to the USB disk: GPT with an EFI system partition, MSR and Windows, on two
:: free drive letters. No recovery partition: Phase 1 removes it from other installs.
set "SysLetter="
set "WinLetter="
for %%a in (S W T U V R Q P O N M L K J I H G) do (
    if not exist "%%a:\" (
        if not defined SysLetter (set "SysLetter=%%a") else if not defined WinLetter set "WinLetter=%%a"
    )
)

(
    echo select disk %UsbDisk%
    echo attributes disk clear readonly noerr
    echo online disk noerr
    echo clean
    echo convert gpt
    echo create partition efi size=300
    echo format quick fs=fat32 label="System"
    echo assign letter=%SysLetter%
    echo create partition msr size=16
    echo create partition primary
    echo format quick fs=ntfs label="Windows"
    echo assign letter=%WinLetter%
) > "%DiskScript%"
echo Erasing disk %UsbDisk% and creating its partitions...
diskpart /s "%DiskScript%" >nul
if errorlevel 1 (
    echo diskpart could not set up disk %UsbDisk%.
    pause
    exit /b 1
)

echo Applying Windows to %WinLetter%:...
dism /Apply-Image /ImageFile:"%USBDRIVE%:\sources\install.wim" /Index:1 /ApplyDir:%WinLetter%:\
if errorlevel 1 (
    echo DISM could not apply the image.
    pause
    exit /b 1
)

:: Boot files on the new EFI partition. bcdboot also puts the USB disk first in the
:: firmware's boot order, so post-install's reboots come back to it.
bcdboot %WinLetter%:\Windows /s %SysLetter%: /f UEFI
if errorlevel 1 (
    echo bcdboot could not make disk %UsbDisk% bootable.
    pause
    exit /b 1
)

md "%WinLetter%:\Windows\Panther" 2>nul
copy /y "%Answer%" "%WinLetter%:\Windows\Panther\unattend.xml" >nul
set "OSDRIVE=%WinLetter%"
goto Stage

:RunSetup
:: Launch Windows Setup
%SystemDrive%\setup-windots.exe /Unattend:"%Answer%" /NoReboot

:: Find the drive Windows was installed to: Setup caches the answer file, run ID and
:: all, in the new OS's Panther folder. Other disks with Windows on them never match.
:: find, not findstr: Setup's WinPE only has find. The brackets make the match exact, so
:: a run ID that merely starts with this one doesn't count.
set "OSDRIVE="
for %%a in (C D E F G H I J K L M N O P Q R S T U V W X Y Z) do (
    if not defined OSDRIVE if exist "%%a:\Windows\Panther\unattend.xml" (
        find "(WinDots run %RunId%)" "%%a:\Windows\Panther\unattend.xml" >nul 2>&1 && set "OSDRIVE=%%a"
    )
)

if not defined OSDRIVE (
    echo Could not find the drive Windows was installed to. Nothing was staged on it.
    echo Rebooting will still finish Setup, but post-install will find no password or Wi-Fi.
    pause
    goto Reboot
)

:Stage
:: Disable the creation of 8.3 file names on Windows volume
fsutil.exe 8dot3name set %OSDRIVE%: 1

:: Remove the existing 8.3 file names
fsutil.exe 8dot3name strip /s /f %OSDRIVE%:\

:: Stage the password and Wi-Fi network for post-install, which encrypts the password at
:: first logon and deletes the Wi-Fi files once the network is added
set "Staging=%OSDRIVE%:\ProgramData\WinDots"
md "%Staging%\Account" 2>nul

setlocal EnableDelayedExpansion
> "!Staging!\Account\Password.txt" echo(!WinPassword!

if defined WifiSsid (
    md "!Staging!\WiFi" 2>nul
    > "!Staging!\WiFi\SSID.txt" echo(!WifiSsid!
    > "!Staging!\WiFi\Password.txt" echo(!WifiPassword!
)
endlocal

set "WinPassword="
set "WifiPassword="
del "%Answer%" >nul 2>&1

echo(
echo WINDOWS INSTALLATION COMPLETE!
echo(
echo Rebooting in 5 seconds.

:Reboot
:: Timeout in WinPE
ping -n 6 127.0.0.1 >nul 2>&1

wpeutil reboot
