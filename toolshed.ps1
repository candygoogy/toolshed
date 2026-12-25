# Toolshed: repair, clean up and check a Windows PC from one window.
# This file is ASCII only on purpose, so it survives any download encoding.
& {
$app = {
try {
    $appName = 'Toolshed'
    $appVersion = '0.1.0'
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

    # Nothing here is compiled, so nothing is written to disk and no compiler has to work in the temp folder
    # (it fails there for account names outside the system code page). The three Windows calls the window needs
    # are declared through reflection. The objects the window binds to are ExpandoObjects: WPF reads their
    # members by name and they report changes by themselves.
    $native = $null
    try {
        $assembly = [AppDomain]::CurrentDomain.DefineDynamicAssembly((New-Object Reflection.AssemblyName 'ToolshedNative'), [Reflection.Emit.AssemblyBuilderAccess]::Run)
        $builder = $assembly.DefineDynamicModule('ToolshedNative').DefineType('ToolshedNative', 'Public, Class')
        foreach ($entry in @(
                @('DwmSetWindowAttribute', 'dwmapi.dll', [Type[]]@([IntPtr], [int], [int[]], [int])),
                @('DwmExtendFrameIntoClientArea', 'dwmapi.dll', [Type[]]@([IntPtr], [int[]])),
                @('SetCurrentProcessExplicitAppUserModelID', 'shell32.dll', [Type[]]@([string])))) {
            $method = $builder.DefinePInvokeMethod($entry[0], $entry[1], 'Public, Static, PinvokeImpl', 'Standard', [int], $entry[2], 'Winapi', 'Unicode')
            $method.SetImplementationFlags('PreserveSig')
        }
        $native = $builder.CreateType()
    } catch {}

    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $workDir = Join-Path $env:TEMP 'Toolshed'
    $statusDir = Join-Path $workDir 'status'
    # Tools with administrator rights answer here instead. This window can read it, but only they can write it.
    $adminStatusDir = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Toolshed\status'
    [void](New-Item -ItemType Directory -Force -Path $statusDir)
    $psExe = Join-Path $env:SystemRoot 'Sysnative\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $psExe)) { $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe' }
    $ellipsis = [string][char]0x2026

    # ---------------------------------------------------------------- tool runner
    # Every script tool runs in its own console window. The script travels on the command line
    # (-EncodedCommand), so no script file sits on disk between the click and the elevated run.
    $prelude = @'
# First of all: load PowerShell modules only from folders that need administrator rights to change. By default
# PowerShell looks in Documents first, where any program can put a module that replaces the checks below.
$env:PSModulePath = [Environment]::SystemDirectory + '\WindowsPowerShell\v1.0\Modules;' + [Environment]::GetFolderPath('ProgramFiles') + '\WindowsPowerShell\Modules'
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Host.UI.RawUI.WindowTitle = 'Toolshed - #TITLE#'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
$elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
# Elevated downloads go where only administrators can write, so nothing can swap a file after it was checked.
$cache = if ($elevated) { Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Toolshed' } else { Join-Path $env:TEMP 'Toolshed\downloads' }
$arch = $env:PROCESSOR_ARCHITECTURE
# Windows' own programs are started by full path, never by whatever a changed PATH would find first. The path
# comes from Windows itself, because a program can also change environment variables.
$sys = [Environment]::SystemDirectory
$ps = Join-Path $sys 'WindowsPowerShell\v1.0\powershell.exe'
function Get-Download([string]$Url, [string]$Name) {
    [void](New-Item -ItemType Directory -Force -Path $cache)
    $path = Join-Path $cache $Name
    $new = $path + '.new'
    Write-Host ('Downloading ' + $Url)
    $curl = Join-Path $sys 'curl.exe'
    if (-not (Test-Path -LiteralPath $curl)) { throw 'This tool downloads with curl.exe, which is part of Windows 10 version 1803 and later.' }
    # -q: ignore the user's curl settings file, which could send the download somewhere else.
    & $curl -q --fail --location --proto '=https' --proto-redir '=https' --progress-bar --output $new $Url
    if ($LASTEXITCODE) { throw ('Download failed (curl code ' + $LASTEXITCODE + ').') }
    try { Move-Item -LiteralPath $new -Destination $path -Force }
    catch {
        Remove-Item -LiteralPath $new -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path -LiteralPath $path)) { throw }
        Write-Host 'The earlier download is still in use, so that copy is checked and used instead.' -ForegroundColor Yellow
    }
    $script:saved = $path
    $path
}
function Assert-Signature([string]$Path, [string]$Publisher) {
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ($sig.Status -ne 'Valid') { throw ('The signature of ' + (Split-Path $Path -Leaf) + ' is not valid (' + $sig.Status + '). Nothing was started.') }
    $name = $sig.SignerCertificate.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
    if ($name -cne $Publisher) { throw ((Split-Path $Path -Leaf) + ' is signed by "' + $name + '", not by "' + $Publisher + '". Nothing was started.') }
    Write-Host ('Signature checked: ' + $name) -ForegroundColor Green
}
function Assert-Hash([string]$Path, [string]$Sha256) {
    $hash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
    if ($hash -ine $Sha256) { throw ((Split-Path $Path -Leaf) + ' does not match the pinned release (SHA-256 ' + $hash.ToLower() + '). Nothing was started.') }
    Write-Host 'Checksum matches the pinned release.' -ForegroundColor Green
}
# What the card in Toolshed shows afterwards: the text of a report, and where a file was put.
$mode = '#MODE#'
$lines = New-Object Text.StringBuilder
$saved = ''
$keep = $true
function Write-Report([string]$Text) { Write-Host $Text; [void]$script:lines.AppendLine($Text) }
$code = 0
try {
& {
#BODY#
}
} catch { $code = 1; Write-Host; Write-Host ('Failed: ' + $_.Exception.Message) -ForegroundColor Red; [void]$lines.AppendLine('Failed: ' + $_.Exception.Message) }
if (-not $code) { Write-Host; Write-Host 'Finished.' -ForegroundColor Green }
if ($elevated) {
    # The answer for the card goes where only administrators can write, so nothing can redirect this file.
    try {
        $folder = Split-Path '#STATUS#'
        [void](New-Item -ItemType Directory -Force -Path $folder)
        Get-ChildItem -LiteralPath $folder -File | Where-Object { $_.LastWriteTime -lt (Get-Date).AddMinutes(-10) } | Remove-Item -Force
    } catch {}
}
try { [IO.File]::WriteAllText('#STATUS#.json', (ConvertTo-Json @{ Text = $lines.ToString().TrimEnd(); Saved = [string]$saved; Keep = $keep })) } catch {}
try { [IO.File]::WriteAllText('#STATUS#', [string]$code) } catch {}
# A report has no window. A tool that opened its own window needs no console behind it, unless something failed.
if ($mode -ne 'report' -and ($mode -ne 'launch' -or $code)) { [void](Read-Host 'Press Enter to close this window') }
exit $code
'@

    $sysinternals = @'
$name = if ($arch -eq 'x86') { '#X86#' } else { '#X64#' }
$exe = Get-Download ('https://live.sysinternals.com/' + $name) $name
Assert-Signature $exe 'Microsoft Corporation'
Start-Process -FilePath $exe
'@

    # ---------------------------------------------------------------- tools
    $defs = @(
        @{ Id = 'restore-point'; Section = 'Before you start'; Group = 'repair'; Name = 'Create a restore point'; Icon = 0xE81C; Admin = $true
           Desc = 'Save the current system state so later changes can be undone.'
           Detail = 'Turns on System Protection for the system drive if it is off, then asks Windows for a restore point named "Toolshed". Windows makes at most one every 24 hours. To go back, open System Protection and choose System Restore.'
           Keywords = 'backup undo system restore checkpoint'
           Body = @'
Enable-ComputerRestore -Drive ($env:SystemDrive + '\')
$before = (Get-ComputerRestorePoint | Select-Object -Last 1).SequenceNumber
Checkpoint-Computer -Description 'Toolshed' -RestorePointType MODIFY_SETTINGS
$points = @(Get-ComputerRestorePoint)
$points | Select-Object -Last 3 SequenceNumber, Description, @{ n = 'Created'; e = { $_.ConvertToDateTime($_.CreationTime) } } | Format-Table -AutoSize | Out-Host
if (-not $points.Count -or $points[-1].SequenceNumber -eq $before) { throw 'Windows did not create a new restore point. It makes at most one every 24 hours; the newest one listed above is the one you would go back to.' }
'@ }
        @{ Id = 'sfc'; Mode = 'read'; Section = 'System files'; Group = 'repair'; Name = 'Repair system files'; Icon = 0xE90F; Admin = $true
           Desc = 'Check protected Windows files and replace damaged ones (SFC).'
           Detail = 'Takes 5 to 15 minutes. If it reports files it could not repair, run "Repair the Windows image" first and then this again. The full log is in C:\Windows\Logs\CBS\CBS.log.'
           Keywords = 'sfc scannow corrupt system file checker'
           Body = @'
& $sys\sfc.exe /scannow
Write-Host ('SFC ended with code ' + $LASTEXITCODE + '. Read its message above.')
'@ }
        @{ Id = 'dism'; Section = 'System files'; Group = 'repair'; Name = 'Repair the Windows image'; Icon = 0xE8F1; Admin = $true
           Desc = 'Repair the component store that SFC and Windows Update rely on (DISM).'
           Detail = 'Downloads replacement components from Windows Update when needed, so it needs a connection. Takes 10 to 30 minutes and can sit at one percentage for a while.'
           Keywords = 'dism restorehealth component store image corrupt'
           Body = @'
& $sys\Dism.exe /Online /Cleanup-Image /RestoreHealth
if ($LASTEXITCODE -and $LASTEXITCODE -ne 3010) { throw ('DISM could not repair the image (code ' + $LASTEXITCODE + '). See C:\Windows\Logs\DISM\dism.log.') }
Write-Host 'Run "Repair system files" next.'
'@ }
        @{ Id = 'chkdsk'; Section = 'System files'; Group = 'repair'; Name = 'Scan the system drive'; Icon = 0xEDA2; Admin = $true
           Desc = 'Look for file system errors while Windows keeps running (CHKDSK /scan).'
           Detail = 'An online scan: it fixes what it can while Windows keeps running and reports the rest. For those, Windows may ask to finish the repair at the next restart.'
           Keywords = 'chkdsk disk check file system errors ntfs'
           Body = @'
& $sys\chkdsk.exe $env:SystemDrive /scan
if ($LASTEXITCODE -gt 1) { throw ('CHKDSK found problems it could not fix online (code ' + $LASTEXITCODE + '). Run "chkdsk ' + $env:SystemDrive + ' /f" in an administrator terminal and restart.') }
'@ }
        @{ Id = 'wu-reset'; Section = 'Updates and network'; Group = 'repair'; Name = 'Reset Windows Update'; Icon = 0xE895; Admin = $true; Restart = $true
           Desc = 'Fix updates that are stuck or keep failing by rebuilding the update caches.'
           Detail = 'Stops the update services, renames the SoftwareDistribution and catroot2 folders (they are kept under a new name ending in .old and the time, not deleted) and starts the services again. Windows rebuilds both folders.'
           Confirm = 'The update history shown in Settings is cleared and pending downloads start over. Installed updates are not removed. Close any running installers first.'
           Keywords = 'windows update stuck failing softwaredistribution catroot2 cache'
           Body = @'
$names = 'wuauserv', 'bits', 'cryptsvc'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$stuck = @()
foreach ($relative in 'SoftwareDistribution', 'System32\catroot2') {
    $path = Join-Path ([Environment]::GetFolderPath('Windows')) $relative
    if (-not (Test-Path -LiteralPath $path)) { continue }
    $newName = (Split-Path $path -Leaf) + '.old-' + $stamp
    for ($try = 1; $try -le 5 -and (Test-Path -LiteralPath $path); $try++) {
        Stop-Service -Name $names -Force -ErrorAction SilentlyContinue
        try { Rename-Item -LiteralPath $path -NewName $newName } catch { Start-Sleep -Seconds 2 }
    }
    if (Test-Path -LiteralPath $path) { $stuck += $path } else { Write-Host ('Renamed ' + $path + ' to ' + $newName) }
}
Start-Service -Name $names -ErrorAction SilentlyContinue
Get-Service -Name $names | Format-Table Name, Status -AutoSize | Out-Host
if ($stuck) { throw ('Still in use: ' + ($stuck -join ', ') + '. Restart the PC and run this again.') }
Write-Host 'Restart the PC, then check for updates. Once updates work, the two folders renamed above can be deleted.'
'@ }
        @{ Id = 'net-reset'; Mode = 'read'; Section = 'Updates and network'; Group = 'repair'; Name = 'Reset the network stack'; Icon = 0xE774; Admin = $true; Restart = $true
           Desc = 'Clear the DNS cache and reset Winsock and TCP/IP to their defaults.'
           Detail = 'Helps when pages do not load although the connection is up. Saved Wi-Fi networks are kept.'
           Confirm = 'Static IP addresses and custom DNS servers may have to be entered again, and some VPN or security software has to be repaired or reinstalled afterwards. A restart is needed.'
           Keywords = 'network internet dns winsock tcp ip flush no connection'
           Body = @'
& $sys\ipconfig.exe /flushdns
& $sys\netsh.exe winsock reset
if ($LASTEXITCODE) { throw ('The Winsock reset failed (code ' + $LASTEXITCODE + ').') }
& $sys\netsh.exe int ip reset
Write-Host 'Restart the PC to finish the reset. One "Access is denied" line in the TCP/IP reset is a known Windows quirk and can be ignored.'
'@ }
        @{ Id = 'mdsched'; Section = 'Memory and startup'; Group = 'repair'; Name = 'Test the memory'; Icon = 0xE950; Restart = $true
           Desc = 'Open Windows Memory Diagnostic to test the RAM at the next restart.'
           Detail = 'Windows asks whether to restart now or later. The test runs before Windows starts and takes about 10 to 20 minutes.'
           Keywords = 'ram memory diagnostic mdsched crash blue screen'
           Launch = 'mdsched.exe' }
        @{ Id = 'advanced-startup'; Section = 'Memory and startup'; Group = 'repair'; Name = 'Restart into advanced startup'; Icon = 0xE7E8; Restart = $true
           Desc = 'Restart to the recovery menu: Safe Mode, Startup Repair, firmware settings.'
           Detail = 'The PC restarts 15 seconds after you confirm. To cancel in that time, run "shutdown /a".'
           Confirm = 'Windows restarts in 15 seconds. Save your work first.'
           Keywords = 'safe mode recovery uefi bios firmware boot winre'
           Body = @'
& $sys\shutdown.exe /r /o /t 15 /c 'Restarting into advanced startup'
if ($LASTEXITCODE) { throw ('Windows refused the restart (code ' + $LASTEXITCODE + ').') }
Write-Host 'Restarting in 15 seconds. Run "shutdown /a" to cancel.'
'@ }

        @{ Id = 'winutil'; Section = 'Debloat and privacy'; Group = 'cleanup'; Name = 'Chris Titus WinUtil'; Icon = 0xEC7A; Admin = $true; Download = '1.3 MB'
           Desc = 'Open WinUtil: tweaks, debloat, feature toggles and fixes in one window.'
           Detail = 'Third-party tool by Chris Titus Tech, pinned to release 26.12.13: the download has to match that release''s checksum, otherwise it is not started. It opens its own window; what changes is up to the buttons you press there.'
           Source = 'github.com/ChrisTitusTech/winutil'; Url = 'https://github.com/ChrisTitusTech/winutil'
           Keywords = 'debloat tweaks titus telemetry'
           Body = @'
$file = Get-Download 'https://github.com/ChrisTitusTech/winutil/releases/download/26.12.13/winutil.ps1' 'winutil-26.12.13.ps1'
Assert-Hash $file '3c79bce5c8ab8ee69594ca407173b8b402bba5f732ea354b11407a3fbde7e538'
& $ps -NoProfile -ExecutionPolicy Bypass -File $file
if ($LASTEXITCODE) { throw ('WinUtil ended with an error (code ' + $LASTEXITCODE + '). See the messages above.') }
'@ }
        @{ Id = 'win11debloat'; Section = 'Debloat and privacy'; Group = 'cleanup'; Name = 'Win11Debloat'; Icon = 0xEA99; Admin = $true; Download = '0.8 MB'
           Desc = 'Remove preinstalled apps, ads, telemetry and Copilot on Windows 10 and 11.'
           Detail = 'Third-party script by Raphire, pinned to release 2026.12.09: the download has to match that release''s checksum, otherwise it is not started. It opens its own menu where you choose what to change, and it keeps registry backups in %LOCALAPPDATA%\Win11Debloat\Backups.'
           Source = 'github.com/Raphire/Win11Debloat'; Url = 'https://github.com/Raphire/Win11Debloat'
           Keywords = 'debloat bloatware ads telemetry copilot remove apps'
           Body = @'
$zip = Get-Download 'https://github.com/Raphire/Win11Debloat/releases/download/2026.12.09/Win11Debloat.zip' 'Win11Debloat-2026.12.09.zip'
Assert-Hash $zip '6bf14f2dbb1a243ced370064f99a7f5505a5b31f05c7e9903611e475d0e2ed45'
Expand-Archive -LiteralPath $zip -DestinationPath $cache -Force
$script = Join-Path $cache 'Win11Debloat-2026.12.09\Win11Debloat.ps1'
if (-not (Test-Path -LiteralPath $script)) { throw 'Win11Debloat.ps1 is missing from the archive.' }
& $ps -NoProfile -ExecutionPolicy Bypass -File $script
if ($LASTEXITCODE) { throw ('Win11Debloat ended with an error (code ' + $LASTEXITCODE + '). See the messages above.') }
'@ }
        @{ Id = 'shutup10'; Mode = 'launch'; Section = 'Debloat and privacy'; Group = 'cleanup'; Name = 'O&O ShutUp10++'; Icon = 0xE72E; Admin = $true; Download = '72 MB'
           Desc = 'Switch individual privacy and telemetry settings on or off.'
           Detail = 'Free tool by O&O Software. The newest version is downloaded from the vendor and only started if it carries a valid signature from O&O Software GmbH. It can create a restore point before it changes anything.'
           Source = 'oo-software.com'; Url = 'https://www.oo-software.com/en/shutup10'
           Keywords = 'privacy telemetry oosu10 tracking'
           Body = @'
$exe = Get-Download 'https://dl5.oo-software.com/files/ooshutup10/OOSU10.exe' 'OOSU10.exe'
Assert-Signature $exe 'O&O Software GmbH'
Start-Process -FilePath $exe
'@ }
        @{ Id = 'cleanmgr'; Section = 'Disk space'; Group = 'cleanup'; Name = 'Disk Cleanup'; Icon = 0xE74D
           Desc = 'Choose which temporary and leftover files to delete.'
           Detail = 'The classic Windows cleanup tool. "Clean up system files" inside it also offers old Windows installations and update leftovers.'
           Keywords = 'temp files free space cleanmgr'
           Launch = 'cleanmgr.exe' }
        @{ Id = 'storage'; Section = 'Disk space'; Group = 'cleanup'; Name = 'Storage settings'; Icon = 0xEDA2
           Desc = 'See what uses the drive and set up automatic cleanup (Storage Sense).'
           Detail = 'Opens Settings > System > Storage.'
           Keywords = 'free space storage sense disk usage'
           Launch = 'ms-settings:storagesense' }

        @{ Id = 'winget-upgrade'; Section = 'Installed apps'; Group = 'apps'; Name = 'Update all installed apps'; Icon = 0xE777
           Desc = 'Upgrade every app that winget knows about to its newest version.'
           Detail = 'Uses winget, the Windows package manager, and accepts the apps'' licence terms for you. Installers that need administrator rights ask for them one by one.'
           Confirm = 'Every app that winget can upgrade is updated to its newest version, and the licence terms of those apps are accepted for you. Close the apps you are working in first.'
           Source = 'learn.microsoft.com/windows/package-manager'; Url = 'https://learn.microsoft.com/windows/package-manager/winget/upgrade'
           Keywords = 'winget upgrade update apps software'
           Body = @'
if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) { throw 'winget is not installed. Install "App Installer" from the Microsoft Store.' }
& winget.exe upgrade --all --accept-source-agreements --accept-package-agreements
if ($LASTEXITCODE) { throw ('Some upgrades did not complete (winget code ' + $LASTEXITCODE + '). See the list above.') }
'@ }
        @{ Id = 'installed-apps'; Section = 'Installed apps'; Group = 'apps'; Name = 'Installed apps'; Icon = 0xE71D
           Desc = 'Uninstall or change the apps on this PC.'
           Detail = 'Opens Settings > Apps > Installed apps.'
           Keywords = 'uninstall remove programs features'
           Launch = 'ms-settings:appsfeatures' }
        @{ Id = 'startup-apps'; Section = 'Installed apps'; Group = 'apps'; Name = 'Startup apps'; Icon = 0xE768
           Desc = 'Choose which apps start when you sign in.'
           Detail = 'Opens Settings > Apps > Startup. For everything else that starts with Windows, use Autoruns on the Diagnose page.'
           Keywords = 'autostart boot slow startup'
           Launch = 'ms-settings:startupapps' }

        @{ Id = 'drive-health'; Mode = 'report'; Section = 'Reports'; Group = 'diagnose'; Name = 'Drive health'; Icon = 0xE95E
           Desc = 'Show wear, temperature, power-on hours and error counts for every drive.'
           Detail = 'Asks each drive for the values it keeps about itself. Nothing is changed or installed. Drives behind a USB adapter or a RAID controller may not answer. The result appears in this card and is saved as a text file in Documents\Toolshed.'
           Keywords = 'ssd hdd smart wear temperature disk health'
           Body = @'
# The values come from the drives themselves: the health log of an NVMe drive, the device statistics of a SATA
# drive. Both are standard, and asking needs no administrator rights. Windows' own counters are not used: they
# answer 0% wear when they do not know.
$assembly = [AppDomain]::CurrentDomain.DefineDynamicAssembly((New-Object Reflection.AssemblyName 'ToolshedDrive'), 'Run')
$type = $assembly.DefineDynamicModule('ToolshedDrive').DefineType('ToolshedDrive', 'Public, Class')
foreach ($entry in @(
        @('CreateFile', [IntPtr], [Type[]]@([string], [uint32], [uint32], [IntPtr], [uint32], [uint32], [IntPtr])),
        @('DeviceIoControl', [bool], [Type[]]@([IntPtr], [uint32], [byte[]], [int], [byte[]], [int], [int[]], [IntPtr])),
        @('CloseHandle', [bool], [Type[]]@([IntPtr])))) {
    $method = $type.DefinePInvokeMethod($entry[0], 'kernel32.dll', 'Public, Static, PinvokeImpl', 'Standard', $entry[1], $entry[2], 'Winapi', 'Unicode')
    $method.SetImplementationFlags('PreserveSig')
}
$native = $type.CreateType()
# One 512-byte page: protocol 3 is NVMe, 2 is ATA; type 2 is "log page". Opened without read or write access.
function Read-DriveLog([string]$Number, [int]$Protocol, [int]$Log, [int]$Page) {
    $handle = $native::CreateFile('\\.\PhysicalDrive' + $Number, 0, 3, [IntPtr]::Zero, 3, 0, [IntPtr]::Zero)
    if ($handle -eq [IntPtr](-1)) { return }
    try {
        $data = New-Object byte[] 560
        $fields = @{ 0 = 50; 8 = $Protocol; 12 = 2; 16 = $Log; 20 = $Page; 24 = 40; 28 = 512 }
        foreach ($offset in $fields.Keys) { [BitConverter]::GetBytes([int]$fields[$offset]).CopyTo($data, $offset) }
        $read = [int[]]@(0)
        if ($native::DeviceIoControl($handle, 0x2D1400, $data, 560, $data, 560, $read, [IntPtr]::Zero) -and $read[0] -eq 560) { , [byte[]]$data[48..559] }
    } finally { [void]$native::CloseHandle($handle) }
}
# An ATA statistic is 8 bytes: the value, and a last byte that says whether the drive supports it and it is valid.
function Read-Statistic($Data, [int]$Page, [int]$Offset, [int]$Bytes) {
    if ($Data -and $Data[2] -eq $Page -and ($Data[$Offset + 7] -band 0xC0) -eq 0xC0) {
        $value = [long]0
        for ($i = $Bytes - 1; $i -ge 0; $i--) { $value = $value * 256 + $Data[$Offset + $i] }
        $value
    }
}
$drives = Get-PhysicalDisk | Sort-Object { $n = 0; [void][int]::TryParse([string]$_.DeviceId, [ref]$n); $n } | ForEach-Object {
    $used = $temp = $hours = $errors = $null
    $id = [string]$_.DeviceId
    $bus = [string]$_.BusType
    # Laptops often report their NVMe drive as RAID, so anything that is not plainly SATA is asked the NVMe way first.
    $log = if ($bus -notin 'SATA', 'ATA') { Read-DriveLog $id 3 2 0 }
    # A log without a temperature is an empty answer, as some virtual drives give.
    if ($log -and [BitConverter]::ToUInt16($log, 1)) {
        $used = [int]$log[5]
        $temp = [BitConverter]::ToUInt16($log, 1) - 273
        $hours = [BitConverter]::ToUInt64($log, 128)
        $errors = [BitConverter]::ToUInt64($log, 160)
    } elseif ($bus -ne 'NVMe') {
        $used = Read-Statistic (Read-DriveLog $id 2 4 7) 7 8 1
        $hours = Read-Statistic (Read-DriveLog $id 2 4 1) 1 16 4
        $temp = Read-Statistic (Read-DriveLog $id 2 4 5) 5 8 1
        $errors = Read-Statistic (Read-DriveLog $id 2 4 4) 4 8 4
        if ($temp -gt 127) { $temp -= 256 }
    }
    $name = ([string]$_.FriendlyName).Trim()
    if ($name.Length -gt 22) { $name = $name.Substring(0, 21) + '~' }
    New-Object psobject -Property ([ordered]@{
        Drive = $name; Type = (($bus + ' ' + $_.MediaType) -replace ' Unspecified$'); Size = '{0:N0} GB' -f ($_.Size / 1GB)
        Health = [string]$_.HealthStatus
        Wear = $(if ($null -ne $used) { [string]$used + '%' } else { '-' })
        Temp = $(if ($null -ne $temp -and $temp -gt -60) { [string]$temp + ' C' } else { '-' })
        Hours = $(if ($null -ne $hours) { '{0:N0}' -f $hours } else { '-' })
        Errors = $(if ($null -ne $errors) { '{0:N0}' -f $errors } else { '-' })
    })
}
if (-not $drives) { throw 'Windows reported no drives.' }
Write-Report (($drives | Format-Table -AutoSize | Out-String -Width 120).Trim())
Write-Report ''
Write-Report 'Wear: how much of the rated lifetime is used up, by the drive''s own count. 0% is new. Hours: total time powered on. Errors: data the drive could not read back. A dash means Toolshed got no answer. CrystalDiskInfo shows more, and can differ by a percent.'
'@ }
        @{ Id = 'crashes'; Mode = 'report'; Section = 'Reports'; Group = 'diagnose'; Name = 'Recent crashes'; Icon = 0xE7BA
           Desc = 'List blue screens and unexpected shutdowns from the last 30 days.'
           Detail = 'Reads the System event log. Nothing is changed. The result appears in this card and is saved as a text file in Documents\Toolshed.'
           Keywords = 'bsod blue screen bugcheck crash power loss event log'
           Body = @'
$labels = @{ 41 = 'Restarted without a clean shutdown'; 1001 = 'Blue screen'; 6008 = 'Unexpected shutdown' }
$log = 'System'
# Get-WinEvent also says "no events found" for a log it may not read. Opening the log first makes that an error.
$reader = New-Object Diagnostics.Eventing.Reader.EventLogReader $log
try { [void]$reader.ReadEvent() } finally { $reader.Dispose() }
$found = try { Get-WinEvent -FilterHashtable @{ LogName = $log; Id = 41, 1001, 6008; StartTime = (Get-Date).AddDays(-30) } }
catch { if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { throw } }
$events = @($found | Where-Object { ($_.Id -eq 41 -and $_.ProviderName -eq 'Microsoft-Windows-Kernel-Power') -or ($_.Id -eq 1001 -and $_.ProviderName -eq 'Microsoft-Windows-WER-SystemErrorReporting') -or ($_.Id -eq 6008 -and $_.ProviderName -eq 'EventLog') })
if (-not $events.Count) { Write-Report 'No crashes or unexpected shutdowns in the last 30 days.'; return }
$events | Sort-Object TimeCreated -Descending | ForEach-Object {
    $text = (([string]$_.Message) -split "`r?`n")[0]
    if ($text.Length -gt 160) { $text = $text.Substring(0, 160) + '...' }
    Write-Report ($_.TimeCreated.ToString('yyyy-MM-dd HH:mm') + '  ' + $labels[[int]$_.Id])
    Write-Report ('                  ' + $text)
}
Write-Report ''
Write-Report ([string]$events.Count + ' event(s). One crash often leaves two or three. Blue screen lines carry the stop code; dump files are in C:\Windows\Minidump.')
'@ }
        @{ Id = 'battery'; Mode = 'report'; Section = 'Reports'; Group = 'diagnose'; Name = 'Battery report'; Icon = 0xE83F
           Desc = 'Create a report of battery capacity, wear and recent use, and open it.'
           Detail = 'Uses the built-in powercfg report. The report is saved in Documents\Toolshed and opened in the browser.'
           Keywords = 'battery laptop capacity wear powercfg'
           Body = @'
if (-not (Get-CimInstance -ClassName Win32_Battery)) { $script:keep = $false; Write-Report 'This PC reports no battery, so there is nothing to show.'; return }
$name = 'Battery report ' + (Get-Date -Format 'yyyy-MM-dd HH.mm.ss') + '.html'
# Documents first, then the app's own data folder if Windows keeps programs out of Documents.
foreach ($base in [Environment]::GetFolderPath('MyDocuments'), $env:LOCALAPPDATA) {
    if (-not $base) { continue }
    $report = Join-Path $base ('Toolshed\' + $name)
    try { [void][IO.Directory]::CreateDirectory((Split-Path $report)) } catch { continue }
    & $sys\powercfg.exe /batteryreport /output $report
    if (-not $LASTEXITCODE -and (Test-Path -LiteralPath $report)) { break }
}
if (-not (Test-Path -LiteralPath $report)) { throw 'The battery report could not be saved.' }
if ($LASTEXITCODE) { throw ('powercfg could not create the report (code ' + $LASTEXITCODE + ').') }
$script:saved = $report
Start-Process -FilePath $report
'@ }
        @{ Id = 'reliability'; Section = 'Reports'; Group = 'diagnose'; Name = 'Reliability Monitor'; Icon = 0xE9D9
           Desc = 'A day-by-day timeline of app crashes, Windows failures and installs.'
           Detail = 'Built into Windows. Useful for finding what changed just before a problem started.'
           Keywords = 'history crashes failures timeline perfmon'
           Launch = 'perfmon.exe'; Arguments = '/rel' }
        @{ Id = 'autoruns'; Mode = 'launch'; Section = 'Portable tools'; Group = 'diagnose'; Name = 'Autoruns'; Icon = 0xE8FD; Admin = $true; Download = '2 MB'
           Desc = 'See and disable everything that starts with Windows.'
           Detail = 'Microsoft Sysinternals tool. Downloaded from live.sysinternals.com and only started if it carries a valid Microsoft signature.'
           Source = 'learn.microsoft.com/sysinternals'; Url = 'https://learn.microsoft.com/sysinternals/downloads/autoruns'
           Keywords = 'startup services drivers scheduled tasks sysinternals'
           Body = $sysinternals.Replace('#X86#', 'Autoruns.exe').Replace('#X64#', 'Autoruns64.exe') }
        @{ Id = 'procexp'; Mode = 'launch'; Section = 'Portable tools'; Group = 'diagnose'; Name = 'Process Explorer'; Icon = 0xE7C4; Admin = $true; Download = '3 MB'
           Desc = 'A deeper Task Manager: process tree, open handles, loaded DLLs.'
           Detail = 'Microsoft Sysinternals tool. Downloaded from live.sysinternals.com and only started if it carries a valid Microsoft signature.'
           Source = 'learn.microsoft.com/sysinternals'; Url = 'https://learn.microsoft.com/sysinternals/downloads/process-explorer'
           Keywords = 'task manager processes cpu handles sysinternals'
           Body = $sysinternals.Replace('#X86#', 'procexp.exe').Replace('#X64#', 'procexp64.exe') }
        @{ Id = 'tcpview'; Mode = 'launch'; Section = 'Portable tools'; Group = 'diagnose'; Name = 'TCPView'; Icon = 0xE968; Admin = $true; Download = '1 MB'
           Desc = 'See which programs have network connections open, and to where.'
           Detail = 'Microsoft Sysinternals tool. Downloaded from live.sysinternals.com and only started if it carries a valid Microsoft signature.'
           Source = 'learn.microsoft.com/sysinternals'; Url = 'https://learn.microsoft.com/sysinternals/downloads/tcpview'
           Keywords = 'network connections ports sysinternals'
           Body = $sysinternals.Replace('#X86#', 'tcpview.exe').Replace('#X64#', 'tcpview64.exe') }
        @{ Id = 'crystaldiskinfo'; Mode = 'launch'; Section = 'Portable tools'; Group = 'diagnose'; Name = 'CrystalDiskInfo'; Icon = 0xEDA2; Admin = $true; Download = '9 MB'
           Desc = 'Full SMART details and health rating for SSDs and hard drives.'
           Detail = 'Open-source tool by Crystal Dew World, pinned to version 9.9.5: the portable archive from its SourceForge project has to match that release''s checksum, and the program has to carry a valid signature from CrystalMark Inc. Otherwise nothing is started.'
           Source = 'crystalmark.info'; Url = 'https://crystalmark.info/en/software/crystaldiskinfo/'
           Keywords = 'ssd hdd smart disk health temperature'
           Body = @'
$zip = Get-Download 'https://sourceforge.net/projects/crystaldiskinfo/files/9.9.5/CrystalDiskInfo9_9_5.zip/download' 'CrystalDiskInfo-9.9.5.zip'
Assert-Hash $zip '1a4cb60b54f721acd878046fd248e911718662450ec843c717d2608a7b5ce4d7'
$folder = Join-Path $cache 'CrystalDiskInfo-9.9.5'
$name = switch ($arch) { 'ARM64' { 'DiskInfoA64.exe' } 'x86' { 'DiskInfo32.exe' } default { 'DiskInfo64.exe' } }
$exe = Join-Path $folder $name
if (-not (Test-Path -LiteralPath $exe)) {
    # Unpacked next to the final place and moved in one step, so a half-finished unpack is never used.
    $staging = $folder + '.new'
    if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force }
    Expand-Archive -LiteralPath $zip -DestinationPath $staging
    Move-Item -LiteralPath $staging -Destination $folder
}
Assert-Signature $exe 'CrystalMark Inc.'
$script:saved = $exe
Start-Process -FilePath $exe
'@ }

        @{ Id = 'devmgmt'; Section = 'Hardware'; Group = 'windows'; Name = 'Device Manager'; Icon = 0xE772
           Desc = 'Devices, drivers and hardware problems.'; Detail = 'Opens devmgmt.msc.'
           Keywords = 'drivers hardware devices'; Launch = 'devmgmt.msc' }
        @{ Id = 'diskmgmt'; Section = 'Hardware'; Group = 'windows'; Name = 'Disk Management'; Icon = 0xEDA2
           Desc = 'Partitions, drive letters and new disks.'; Detail = 'Opens diskmgmt.msc.'
           Keywords = 'partition volume format drive letter'; Launch = 'diskmgmt.msc' }
        @{ Id = 'services'; Section = 'System'; Group = 'windows'; Name = 'Services'; Icon = 0xE713
           Desc = 'Start, stop and configure Windows services.'; Detail = 'Opens services.msc.'
           Keywords = 'service startup type'; Launch = 'services.msc' }
        @{ Id = 'eventvwr'; Section = 'System'; Group = 'windows'; Name = 'Event Viewer'; Icon = 0xE8A5
           Desc = 'The Windows logs: errors, warnings and everything else.'; Detail = 'Opens eventvwr.msc.'
           Keywords = 'logs errors events'; Launch = 'eventvwr.msc' }
        @{ Id = 'windows-update'; Section = 'System'; Group = 'windows'; Name = 'Windows Update'; Icon = 0xE895
           Desc = 'Check for updates and see the update history.'; Detail = 'Opens Settings > Windows Update.'
           Keywords = 'updates patches'; Launch = 'ms-settings:windowsupdate' }
        @{ Id = 'system-protection'; Section = 'System'; Group = 'windows'; Name = 'System Protection'; Icon = 0xEA18
           Desc = 'Restore points: create one, go back to one, or set how much space they use.'; Detail = 'Opens the System Protection tab of System Properties.'
           Keywords = 'system restore restore point rollback'; Launch = 'SystemPropertiesProtection.exe' }
        @{ Id = 'ncpa'; Section = 'Network'; Group = 'windows'; Name = 'Network connections'; Icon = 0xE968
           Desc = 'Network adapters and their IP, DNS and sharing settings.'; Detail = 'Opens ncpa.cpl.'
           Keywords = 'adapter ethernet wifi ip dns'; Launch = 'control.exe'; Arguments = 'ncpa.cpl' }
    )

    $appCatalog = [ordered]@{
        'Browsers'      = @(@('Mozilla.Firefox', 'Firefox'), @('Brave.Brave', 'Brave'), @('Google.Chrome', 'Chrome'), @('Zen-Team.Zen-Browser', 'Zen Browser'))
        'Essentials'    = @(@('7zip.7zip', '7-Zip'), @('voidtools.Everything', 'Everything'), @('Microsoft.PowerToys', 'PowerToys'), @('Notepad++.Notepad++', 'Notepad++'), @('SumatraPDF.SumatraPDF', 'SumatraPDF'), @('ShareX.ShareX', 'ShareX'), @('Bitwarden.Bitwarden', 'Bitwarden'), @('KeePassXCTeam.KeePassXC', 'KeePassXC'), @('TheDocumentFoundation.LibreOffice', 'LibreOffice'), @('Obsidian.Obsidian', 'Obsidian'))
        'Media'         = @(@('VideoLAN.VLC', 'VLC'), @('Spotify.Spotify', 'Spotify'), @('OBSProject.OBSStudio', 'OBS Studio'), @('HandBrake.HandBrake', 'HandBrake'), @('Audacity.Audacity', 'Audacity'), @('IrfanSkiljan.IrfanView', 'IrfanView'), @('qBittorrent.qBittorrent', 'qBittorrent'))
        'Communication' = @(@('Discord.Discord', 'Discord'), @('Telegram.TelegramDesktop', 'Telegram'), @('OpenWhisperSystems.Signal', 'Signal'), @('Mozilla.Thunderbird', 'Thunderbird'))
        'Gaming'        = @(@('Valve.Steam', 'Steam'), @('Guru3D.Afterburner', 'MSI Afterburner'))
        'Development'   = @(@('Git.Git', 'Git'), @('Microsoft.VisualStudioCode', 'Visual Studio Code'), @('ZedIndustries.Zed', 'Zed'), @('Microsoft.WindowsTerminal', 'Windows Terminal'), @('Microsoft.PowerShell', 'PowerShell 7'), @('Python.Python.3.13', 'Python 3.13'), @('OpenJS.NodeJS.LTS', 'Node.js LTS'), @('WinSCP.WinSCP', 'WinSCP'), @('PuTTY.PuTTY', 'PuTTY'))
        'System tools'  = @(@('REALiX.HWiNFO', 'HWiNFO'), @('CPUID.CPU-Z', 'CPU-Z'), @('AntibodySoftware.WizTree', 'WizTree'), @('CrystalDewWorld.CrystalDiskInfo', 'CrystalDiskInfo'), @('Klocman.BulkCrapUninstaller', 'Bulk Crap Uninstaller'), @('Rufus.Rufus', 'Rufus'), @('Ventoy.Ventoy', 'Ventoy'), @('Wagnardsoft.DisplayDriverUninstaller', 'Display Driver Uninstaller'), @('Tailscale.Tailscale', 'Tailscale'), @('WireGuard.WireGuard', 'WireGuard'))
    }

    $installBody = @'
if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) { throw 'winget is not installed. Install "App Installer" from the Microsoft Store.' }
$failed = @()
foreach ($id in #IDS#) {
    Write-Host
    Write-Host ('== ' + $id) -ForegroundColor Cyan
    & winget.exe list --id $id --exact --source winget --accept-source-agreements | Out-Null
    if (-not $LASTEXITCODE) { Write-Host 'Already installed, skipped.'; continue }
    & winget.exe install --id $id --exact --source winget --accept-source-agreements --accept-package-agreements
    if ($LASTEXITCODE) { $failed += $id }
}
if ($failed) { throw ('Not installed: ' + ($failed -join ', ') + '. See the messages above.') }
'@

    $pages = @(
        @{ Id = 'overview'; Title = 'Home'; Note = '' }
        @{ Id = 'repair'; Title = 'Repair'; Note = 'Built-in Windows repairs. No third-party tools on this page.' }
        @{ Id = 'cleanup'; Title = 'Clean up'; Note = 'Debloat, privacy and disk space. A third-party tool only starts if it matches a pinned checksum or carries its publisher''s signature.' }
        @{ Id = 'apps'; Title = 'Apps'; Note = 'Install and update apps with winget, the Windows package manager.' }
        @{ Id = 'diagnose'; Title = 'Diagnose'; Note = 'Read-only reports and portable tools for finding what is wrong.' }
        @{ Id = 'windows'; Title = 'Windows tools'; Note = 'Shortcuts to the built-in consoles that are hard to find.' }
    )

    # ---------------------------------------------------------------- window
    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Toolshed" Width="1120" Height="760" MinWidth="900" MinHeight="560"
        WindowStartupLocation="CenterScreen" Background="{DynamicResource Bg}" Foreground="{DynamicResource Text}"
        FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="14"
        UseLayoutRounding="True" SnapsToDevicePixels="True">
  <Window.Resources>
    <BooleanToVisibilityConverter x:Key="B2V"/>
    <FontFamily x:Key="Icons">Segoe Fluent Icons, Segoe MDL2 Assets</FontFamily>
    <FontFamily x:Key="Mono">Cascadia Mono, Consolas</FontFamily>
    <FontFamily x:Key="Display">Segoe UI Variable Display, Segoe UI</FontFamily>

    <!-- WinUI focus visual: a 2px ring in the text colour, just outside the control. -->
    <Style x:Key="FocusRing">
      <Setter Property="Control.Template">
        <Setter.Value>
          <ControlTemplate>
            <Rectangle Margin="-3" RadiusX="6" RadiusY="6" Stroke="{DynamicResource Text}" StrokeThickness="2"/>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- The WinUI type ramp: Caption 12/16, Body 14/20, Body Strong, Subtitle 20/28, Title 28/36. -->
    <Style x:Key="Icon" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="{StaticResource Icons}"/>
      <Setter Property="FontSize" Value="16"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style x:Key="TitleText" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="{StaticResource Display}"/>
      <Setter Property="FontSize" Value="28"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="LineHeight" Value="36"/>
      <Setter Property="LineStackingStrategy" Value="BlockLineHeight"/>
    </Style>
    <Style x:Key="SubtitleText" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="{StaticResource Display}"/>
      <Setter Property="FontSize" Value="20"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="LineHeight" Value="28"/>
      <Setter Property="LineStackingStrategy" Value="BlockLineHeight"/>
    </Style>
    <Style x:Key="BodyStrong" TargetType="TextBlock">
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="LineHeight" Value="20"/>
      <Setter Property="LineStackingStrategy" Value="BlockLineHeight"/>
    </Style>
    <Style x:Key="Body" TargetType="TextBlock">
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
      <Setter Property="LineHeight" Value="20"/>
      <Setter Property="LineStackingStrategy" Value="BlockLineHeight"/>
    </Style>
    <Style x:Key="BodySecondary" TargetType="TextBlock" BasedOn="{StaticResource Body}">
      <Setter Property="Foreground" Value="{DynamicResource Text2}"/>
    </Style>
    <Style x:Key="Caption" TargetType="TextBlock">
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Foreground" Value="{DynamicResource Text2}"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
      <Setter Property="LineHeight" Value="16"/>
      <Setter Property="LineStackingStrategy" Value="BlockLineHeight"/>
    </Style>
    <Style x:Key="GroupHeader" TargetType="TextBlock" BasedOn="{StaticResource BodyStrong}">
      <Setter Property="Margin" Value="1,24,0,8"/>
    </Style>

    <Style x:Key="CardBox" TargetType="Border">
      <Setter Property="Background" Value="{DynamicResource Card}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource CardStroke}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="4"/>
    </Style>

    <!-- Standard button: control fill with the WinUI elevation border (a touch heavier along the bottom edge). -->
    <Style x:Key="Btn" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="Background" Value="{DynamicResource Control}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Elevation}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="11,0,11,1"/>
      <Setter Property="MinHeight" Value="32"/>
      <Setter Property="MinWidth" Value="72"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="4">
              <ContentPresenter x:Name="Cp" HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}" RecognizesAccessKey="False"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource ControlHover}"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource ControlPressed}"/>
                <Setter TargetName="Cp" Property="Opacity" Value="0.78"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Cp" Property="Opacity" Value="0.68"/>
                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource ControlPressed}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="AccentBtn" TargetType="Button" BasedOn="{StaticResource Btn}">
      <Setter Property="Foreground" Value="{DynamicResource OnAccent}"/>
      <Setter Property="Background" Value="{DynamicResource Accent}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource AccentElevation}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid>
              <Border x:Name="Fill" Background="{TemplateBinding Background}" CornerRadius="4"/>
              <Border x:Name="Edge" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="4">
                <ContentPresenter x:Name="Cp" HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}" RecognizesAccessKey="False"/>
              </Border>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Fill" Property="Opacity" Value="0.9"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Fill" Property="Opacity" Value="0.85"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Fill" Property="Background" Value="{DynamicResource ControlPressed}"/>
                <Setter TargetName="Edge" Property="BorderBrush" Value="{DynamicResource Elevation}"/>
                <Setter TargetName="Cp" Property="TextElement.Foreground" Value="{DynamicResource Text2}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <ControlTemplate x:Key="SubtleTemplate" TargetType="ButtonBase">
      <Border x:Name="Bd" Background="Transparent" CornerRadius="4" Padding="{TemplateBinding Padding}">
        <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center" RecognizesAccessKey="False"/>
      </Border>
      <ControlTemplate.Triggers>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter TargetName="Bd" Property="Background" Value="{DynamicResource Subtle}"/>
        </Trigger>
        <Trigger Property="IsPressed" Value="True">
          <Setter TargetName="Bd" Property="Background" Value="{DynamicResource SubtlePressed}"/>
        </Trigger>
      </ControlTemplate.Triggers>
    </ControlTemplate>
    <Style x:Key="SubtleBtn" TargetType="ButtonBase">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="Padding" Value="10,0"/>
      <Setter Property="MinHeight" Value="32"/>
      <Setter Property="HorizontalContentAlignment" Value="Center"/>
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Template" Value="{StaticResource SubtleTemplate}"/>
    </Style>

    <Style x:Key="LinkBtn" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Link}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="HorizontalAlignment" Value="Left"/>
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <TextBlock x:Name="T" Text="{Binding Content, RelativeSource={RelativeSource TemplatedParent}}" Background="Transparent"/>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="T" Property="TextDecorations" Value="Underline"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- NavigationView item: 36px row, subtle fill when hovered or selected, accent pill for the selection. -->
    <Style x:Key="NavItem" TargetType="ListBoxItem">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border x:Name="Bd" Background="Transparent" CornerRadius="4" Height="36" Margin="0,2">
              <Grid>
                <Rectangle x:Name="Mark" Width="3" Height="16" RadiusX="1.5" RadiusY="1.5" Fill="{DynamicResource Accent}" HorizontalAlignment="Left" Visibility="Collapsed"/>
                <StackPanel Orientation="Horizontal" Margin="16,0,8,0" VerticalAlignment="Center">
                  <TextBlock Style="{StaticResource Icon}" Width="16" Text="{Binding Tag, RelativeSource={RelativeSource TemplatedParent}}"/>
                  <ContentPresenter Margin="16,0,0,1" VerticalAlignment="Center"/>
                </StackPanel>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource Subtle}"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource Subtle}"/>
                <Setter TargetName="Mark" Property="Visibility" Value="Visible"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- AutoSuggestBox look: control fill, a stronger line along the bottom that turns into the accent on focus. -->
    <Style x:Key="SearchBox" TargetType="TextBox">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="CaretBrush" Value="{DynamicResource Text}"/>
      <Setter Property="SelectionBrush" Value="{DynamicResource Accent}"/>
      <Setter Property="Background" Value="{DynamicResource Control}"/>
      <Setter Property="Height" Value="32"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Grid>
              <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{DynamicResource Elevation}" BorderThickness="1" CornerRadius="4"/>
              <Border CornerRadius="4" ClipToBounds="True">
                <Rectangle x:Name="Line" Height="1" VerticalAlignment="Bottom" Fill="{DynamicResource StrongStroke}" Margin="1,0"/>
              </Border>
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock x:Name="Hint" Text="Find a tool" Margin="16,0,0,1" VerticalAlignment="Center" Foreground="{DynamicResource Text2}" IsHitTestVisible="False" Visibility="Collapsed"/>
                <ScrollViewer x:Name="PART_ContentHost" Margin="14,0,4,1" VerticalAlignment="Center"/>
                <TextBlock Grid.Column="1" Style="{StaticResource Icon}" FontSize="12" Text="&#xE721;" Margin="4,0,11,0" Foreground="{DynamicResource Text2}" IsHitTestVisible="False"/>
              </Grid>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="Text" Value="">
                <Setter TargetName="Hint" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource ControlHover}"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource InputActive}"/>
                <Setter TargetName="Line" Property="Fill" Value="{DynamicResource Accent}"/>
                <Setter TargetName="Line" Property="Height" Value="2"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="AppCheck" TargetType="CheckBox">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Border x:Name="Row" Background="Transparent" CornerRadius="4" Padding="8,0" Height="32">
              <Grid VerticalAlignment="Center">
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition/>
                </Grid.ColumnDefinitions>
                <Border x:Name="Box" Width="20" Height="20" CornerRadius="4" BorderThickness="1" BorderBrush="{DynamicResource StrongStroke}" Background="{DynamicResource Control}">
                  <TextBlock x:Name="Tick" Style="{StaticResource Icon}" FontSize="12" Text="&#xE73E;" HorizontalAlignment="Center" Foreground="{DynamicResource OnAccent}" Visibility="Collapsed"/>
                </Border>
                <TextBlock Grid.Column="1" Margin="8,0,0,1" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Text="{Binding Content, RelativeSource={RelativeSource TemplatedParent}}"/>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Box" Property="Background" Value="{DynamicResource ControlHover}"/>
                <Setter TargetName="Row" Property="Background" Value="{DynamicResource Subtle}"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Row" Property="Background" Value="{DynamicResource SubtlePressed}"/>
                <Setter TargetName="Box" Property="Background" Value="{DynamicResource ControlPressed}"/>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Box" Property="Background" Value="{DynamicResource Accent}"/>
                <Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource Accent}"/>
                <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ToolTip">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ToolTip">
            <Border Background="{DynamicResource Tip}" BorderBrush="{DynamicResource SurfaceStroke}" BorderThickness="1" CornerRadius="4" Padding="9,6,9,7" MaxWidth="340">
              <ContentPresenter>
                <ContentPresenter.Resources>
                  <Style TargetType="TextBlock">
                    <Setter Property="TextWrapping" Value="Wrap"/>
                  </Style>
                </ContentPresenter.Resources>
              </ContentPresenter>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="12"/>
      <Setter Property="MinWidth" Value="12"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False"/>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False"/>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb>
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Border x:Name="T" Background="{DynamicResource Scroll}" CornerRadius="3" Margin="4,2,2,2" MinHeight="24"/>
                        <ControlTemplate.Triggers>
                          <Trigger Property="IsMouseOver" Value="True">
                            <Setter TargetName="T" Property="Background" Value="{DynamicResource ScrollHover}"/>
                          </Trigger>
                          <Trigger Property="IsDragging" Value="True">
                            <Setter TargetName="T" Property="Background" Value="{DynamicResource ScrollHover}"/>
                          </Trigger>
                        </ControlTemplate.Triggers>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ProgressBar">
      <Setter Property="Foreground" Value="{DynamicResource Accent}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Grid Height="4">
              <Border x:Name="PART_Track" Background="{DynamicResource Track}" CornerRadius="2"/>
              <Border x:Name="PART_Indicator" Background="{TemplateBinding Foreground}" CornerRadius="2" HorizontalAlignment="Left"/>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="CardHeader" TargetType="ToggleButton">
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ToggleButton">
            <Border x:Name="Bd" Background="Transparent" CornerRadius="3"/>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource Subtle}"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource SubtlePressed}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- The scroll bar lies over the page margin, so cards keep their width whether or not a page scrolls. -->
    <Style x:Key="PageScroll" TargetType="ScrollViewer">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollViewer">
            <Grid>
              <ScrollContentPresenter CanContentScroll="{TemplateBinding CanContentScroll}"/>
              <ScrollBar x:Name="PART_VerticalScrollBar" HorizontalAlignment="Right" Maximum="{TemplateBinding ScrollableHeight}" ViewportSize="{TemplateBinding ViewportHeight}"
                         Value="{Binding VerticalOffset, RelativeSource={RelativeSource TemplatedParent}, Mode=OneWay}" Visibility="{TemplateBinding ComputedVerticalScrollBarVisibility}"/>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- A tool, laid out like a WinUI SettingsExpander: the whole header opens it; icon, title, description,
         action and chevron sit on top. -->
    <DataTemplate x:Key="ToolCard">
     <StackPanel>
      <TextBlock x:Name="Head" Style="{StaticResource GroupHeader}" Text="{Binding Header}"/>
      <Border Style="{StaticResource CardBox}" Margin="0,0,0,4">
        <StackPanel>
          <Grid MinHeight="68">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition/>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <ToggleButton Grid.ColumnSpan="5" Style="{StaticResource CardHeader}" IsChecked="{Binding Expanded, Mode=TwoWay}" ToolTip="What it does and what it runs"
                          AutomationProperties.AutomationId="{Binding MoreAid}" AutomationProperties.Name="{Binding MoreName}"/>
            <TextBlock Style="{StaticResource Icon}" FontSize="20" Text="{Binding Icon}" Margin="18,0,18,0" IsHitTestVisible="False"/>
            <StackPanel Grid.Column="1" Margin="0,13,16,14" VerticalAlignment="Center" IsHitTestVisible="False">
              <TextBlock Style="{StaticResource Body}" Text="{Binding Name}" TextWrapping="NoWrap" TextTrimming="CharacterEllipsis"/>
              <TextBlock Style="{StaticResource Caption}" Margin="0,1,0,0"><Run Text="{Binding Description, Mode=OneWay}"/><Run Text="{Binding Facts, Mode=OneWay}"/></TextBlock>
            </StackPanel>
            <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center" TextElement.FontSize="12" TextElement.Foreground="{DynamicResource Text2}" IsHitTestVisible="False">
              <TextBlock Text="{Binding Status}" VerticalAlignment="Center" Margin="0,0,14,1" FontWeight="SemiBold">
                <TextBlock.Style>
                  <Style TargetType="TextBlock">
                    <Setter Property="Foreground" Value="{DynamicResource Text2}"/>
                    <Style.Triggers>
                      <DataTrigger Binding="{Binding StatusKind}" Value="ok">
                        <Setter Property="Foreground" Value="{DynamicResource Success}"/>
                      </DataTrigger>
                      <DataTrigger Binding="{Binding StatusKind}" Value="fail">
                        <Setter Property="Foreground" Value="{DynamicResource Critical}"/>
                      </DataTrigger>
                    </Style.Triggers>
                  </Style>
                </TextBlock.Style>
              </TextBlock>
            </StackPanel>
            <Button Grid.Column="3" Style="{StaticResource Btn}" Tag="run" MinWidth="84" IsEnabled="{Binding Idle}" ToolTip="{Binding RunTip}"
                    AutomationProperties.AutomationId="{Binding RunAid}" AutomationProperties.Name="{Binding RunName}">
              <StackPanel Orientation="Horizontal">
                <TextBlock Style="{StaticResource Icon}" FontSize="13" Text="&#xEA18;" Margin="0,1,7,0" Visibility="{Binding Admin, Converter={StaticResource B2V}}"/>
                <TextBlock Text="{Binding ActionLabel}"/>
              </StackPanel>
            </Button>
            <TextBlock x:Name="Chevron" Grid.Column="4" FontSize="12" Text="&#xE70D;" Margin="18,0,20,0" RenderTransformOrigin="0.5,0.5" IsHitTestVisible="False"
                       Tag="{Binding Expanded, NotifyOnTargetUpdated=True}">
              <TextBlock.Style>
                <Style TargetType="TextBlock" BasedOn="{StaticResource Icon}">
                  <Style.Triggers>
                    <DataTrigger Binding="{Binding Expanded}" Value="True">
                      <Setter Property="RenderTransform">
                        <Setter.Value>
                          <RotateTransform Angle="180"/>
                        </Setter.Value>
                      </Setter>
                    </DataTrigger>
                  </Style.Triggers>
                </Style>
              </TextBlock.Style>
            </TextBlock>
          </Grid>
          <!-- What the last run left: its text, and where its file is. -->
          <Border x:Name="FoldResult" ClipToBounds="True" Tag="{Binding HasResult, NotifyOnTargetUpdated=True}">
            <Border.Style>
              <Style TargetType="Border">
                <Setter Property="Visibility" Value="Collapsed"/>
                <Style.Triggers>
                  <DataTrigger Binding="{Binding HasResult}" Value="True">
                    <Setter Property="Visibility" Value="Visible"/>
                  </DataTrigger>
                </Style.Triggers>
              </Style>
            </Border.Style>
          <Border BorderBrush="{DynamicResource Divider}" BorderThickness="0,1,0,0" Padding="56,14,18,14" VerticalAlignment="Top">
            <StackPanel>
              <Border Background="{DynamicResource Well}" BorderBrush="{DynamicResource CardStroke}" BorderThickness="1" CornerRadius="4" Padding="12,10" Margin="0,0,0,10" Visibility="{Binding HasResultText, Converter={StaticResource B2V}}">
                <TextBox Text="{Binding ResultText, Mode=OneWay}" IsReadOnly="True" BorderThickness="0" Background="Transparent" Foreground="{DynamicResource Text}"
                         SelectionBrush="{DynamicResource Accent}" FontFamily="{StaticResource Mono}" FontSize="12" TextWrapping="Wrap" Padding="0" FocusVisualStyle="{StaticResource FocusRing}"
                         AutomationProperties.AutomationId="{Binding ResultAid}" AutomationProperties.Name="{Binding Name, StringFormat='Result for {0}'}"/>
              </Border>
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition/>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock Style="{StaticResource BodySecondary}" Text="{Binding SavedText}" AutomationProperties.AutomationId="{Binding SavedAid}"/>
                <Button Grid.Column="1" Style="{StaticResource LinkBtn}" Content="Show in folder" Tag="folder" Margin="20,0,0,0" VerticalAlignment="Top"
                        AutomationProperties.Name="{Binding Name, StringFormat='Show in folder: {0}'}" Visibility="{Binding HasSaved, Converter={StaticResource B2V}}"/>
                <Button Grid.Column="2" Style="{StaticResource LinkBtn}" Content="Hide" Tag="hide" Margin="20,0,0,0" VerticalAlignment="Top"
                        AutomationProperties.Name="{Binding Name, StringFormat='Hide result for {0}'}" AutomationProperties.AutomationId="{Binding HideAid}"/>
              </Grid>
            </StackPanel>
          </Border>
          </Border>
          <Border x:Name="FoldDetails" ClipToBounds="True" Tag="{Binding Expanded, NotifyOnTargetUpdated=True}">
            <Border.Style>
              <Style TargetType="Border">
                <Setter Property="Visibility" Value="Collapsed"/>
                <Style.Triggers>
                  <DataTrigger Binding="{Binding Expanded}" Value="True">
                    <Setter Property="Visibility" Value="Visible"/>
                  </DataTrigger>
                </Style.Triggers>
              </Style>
            </Border.Style>
          <Border Background="{DynamicResource CardAlt}" BorderBrush="{DynamicResource Divider}" BorderThickness="0,1,0,0" Padding="56,14,18,18" VerticalAlignment="Top">
            <StackPanel>
              <TextBlock Style="{StaticResource BodySecondary}" Text="{Binding Detail}" MaxWidth="680" HorizontalAlignment="Left"/>
              <TextBlock Style="{StaticResource Caption}" Text="{Binding Notes}" MaxWidth="680" HorizontalAlignment="Left" Margin="0,8,0,0" Visibility="{Binding HasNotes, Converter={StaticResource B2V}}"/>
              <Button Style="{StaticResource LinkBtn}" Content="{Binding Source}" Tag="source" Margin="0,8,0,0" Visibility="{Binding HasSource, Converter={StaticResource B2V}}"/>
              <TextBlock Style="{StaticResource Caption}" Text="What runs" Margin="0,14,0,6"/>
              <Border Background="{DynamicResource Well}" BorderBrush="{DynamicResource CardStroke}" BorderThickness="1" CornerRadius="4" Padding="12,10">
                <TextBox Text="{Binding Command, Mode=OneWay}" IsReadOnly="True" BorderThickness="0" Background="Transparent" Foreground="{DynamicResource Text2}"
                         SelectionBrush="{DynamicResource Accent}" FontFamily="{StaticResource Mono}" FontSize="12" TextWrapping="Wrap" Padding="0" FocusVisualStyle="{StaticResource FocusRing}"
                         AutomationProperties.Name="{Binding Name, StringFormat='What runs for {0}'}"/>
              </Border>
            </StackPanel>
          </Border>
          </Border>
        </StackPanel>
      </Border>
     </StackPanel>
      <DataTemplate.Triggers>
        <DataTrigger Binding="{Binding Header}" Value="">
          <Setter TargetName="Head" Property="Visibility" Value="Collapsed"/>
        </DataTrigger>
      </DataTemplate.Triggers>
    </DataTemplate>

  </Window.Resources>

  <Grid x:Name="Root">
    <Grid x:Name="Shell">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="268"/>
        <ColumnDefinition/>
      </Grid.ColumnDefinitions>

      <!-- Navigation pane, straight on the window backdrop. -->
      <DockPanel Margin="0,4,0,8">
        <TextBox x:Name="Search" DockPanel.Dock="Top" Style="{StaticResource SearchBox}" Margin="4,4,0,10" TabIndex="1"
                 AutomationProperties.AutomationId="search" AutomationProperties.Name="Find a tool" ToolTip="Search every page (Ctrl+F)"/>
        <StackPanel DockPanel.Dock="Bottom" Margin="4,0,0,0">
          <Button x:Name="ThemeToggle" Style="{StaticResource SubtleBtn}" HorizontalContentAlignment="Left" Padding="16,0,8,0" MinHeight="36" Margin="0,2" TabIndex="3" AutomationProperties.AutomationId="theme-toggle">
            <StackPanel Orientation="Horizontal">
              <TextBlock x:Name="ThemeIcon" Style="{StaticResource Icon}" Width="16"/>
              <TextBlock x:Name="ThemeText" Margin="16,0,0,1"/>
            </StackPanel>
          </Button>
          <StackPanel x:Name="Privilege" Orientation="Horizontal" Margin="16,8,8,6" Background="Transparent">
            <TextBlock Style="{StaticResource Icon}" Width="16" TextAlignment="Center" FontSize="14" Text="&#xEA18;" Foreground="{DynamicResource Text2}"/>
            <TextBlock x:Name="PrivilegeText" Style="{StaticResource Caption}" Margin="16,0,0,1" VerticalAlignment="Center"/>
          </StackPanel>
        </StackPanel>
        <ListBox x:Name="Nav" Background="Transparent" BorderThickness="0" Padding="0" Margin="4,0,0,0" TabIndex="2" KeyboardNavigation.TabNavigation="Once" ItemContainerStyle="{StaticResource NavItem}"
                 AutomationProperties.Name="Pages">
          <ListBox.Template>
            <ControlTemplate TargetType="ListBox">
              <ItemsPresenter/>
            </ControlTemplate>
          </ListBox.Template>
          <ListBoxItem Content="Home" Tag="&#xE80F;" AutomationProperties.AutomationId="nav-overview"/>
          <ListBoxItem Content="Repair" Tag="&#xE90F;" AutomationProperties.AutomationId="nav-repair"/>
          <ListBoxItem Content="Clean up" Tag="&#xEA99;" AutomationProperties.AutomationId="nav-cleanup"/>
          <ListBoxItem Content="Apps" Tag="&#xE71D;" AutomationProperties.AutomationId="nav-apps"/>
          <ListBoxItem Content="Diagnose" Tag="&#xE9D9;" AutomationProperties.AutomationId="nav-diagnose"/>
          <ListBoxItem Content="Windows tools" Tag="&#xE770;" AutomationProperties.AutomationId="nav-windows"/>
        </ListBox>
      </DockPanel>

      <Grid Grid.Column="1">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Margin="28,10,40,0">
          <TextBlock x:Name="PageTitle" Style="{StaticResource TitleText}"/>
          <TextBlock x:Name="PageNote" Style="{StaticResource BodySecondary}" Margin="1,4,0,0" MaxWidth="640" HorizontalAlignment="Left"/>
        </StackPanel>

        <Grid x:Name="PageHost" Grid.Row="1" Margin="0,4,0,0">
          <Grid.RenderTransform>
            <TranslateTransform x:Name="PageShift" Y="0"/>
          </Grid.RenderTransform>

          <ScrollViewer x:Name="PageOverview" Style="{StaticResource PageScroll}" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Focusable="False">
            <Grid Margin="28,16,40,28">
              <Grid.ColumnDefinitions>
                <ColumnDefinition MaxWidth="1000"/>
              </Grid.ColumnDefinitions>
              <StackPanel>
                <Grid Margin="0,0,0,20">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition/>
                  </Grid.ColumnDefinitions>
                  <Border Width="72" Height="72" Style="{StaticResource CardBox}" CornerRadius="8">
                    <TextBlock Style="{StaticResource Icon}" FontSize="34" Text="&#xE977;" HorizontalAlignment="Center" Foreground="{DynamicResource Accent}"/>
                  </Border>
                  <StackPanel Grid.Column="1" Margin="20,0,0,2" VerticalAlignment="Center">
                    <TextBlock x:Name="HeroDevice" Style="{StaticResource SubtitleText}" TextWrapping="Wrap"/>
                    <TextBlock x:Name="HeroWindows" Style="{StaticResource BodySecondary}" Margin="0,2,0,0"/>
                  </StackPanel>
                </Grid>

                <!-- Findings, each as a WinUI InfoBar. -->
                <ItemsControl x:Name="Checks" Focusable="False">
                  <ItemsControl.ItemTemplate>
                    <DataTemplate>
                      <Border x:Name="Bar" Background="{DynamicResource InfoBg}" BorderBrush="{DynamicResource CardStroke}" BorderThickness="1" CornerRadius="4" Padding="16,13,16,14" Margin="0,0,0,4">
                        <Grid>
                          <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="32"/>
                            <ColumnDefinition/>
                            <ColumnDefinition Width="Auto"/>
                          </Grid.ColumnDefinitions>
                          <TextBlock x:Name="Glyph" Style="{StaticResource Icon}" FontSize="16" VerticalAlignment="Top" Margin="0,4,0,0" Text="&#xE946;" Foreground="{DynamicResource Text2}"/>
                          <TextBlock Grid.Column="1" Style="{StaticResource Body}" HorizontalAlignment="Left" VerticalAlignment="Center">
                            <Run FontWeight="SemiBold" Text="{Binding Title, Mode=OneWay}"/>
                            <Run Text=" "/>
                            <Run Text="{Binding Text, Mode=OneWay}"/>
                          </TextBlock>
                          <Button Grid.Column="2" Style="{StaticResource Btn}" Content="{Binding ActionLabel}" Tag="finding" Margin="16,-4,0,-5" Visibility="{Binding HasAction, Converter={StaticResource B2V}}"/>
                        </Grid>
                      </Border>
                      <DataTemplate.Triggers>
                        <DataTrigger Binding="{Binding Kind}" Value="ok">
                          <Setter TargetName="Bar" Property="Background" Value="{DynamicResource SuccessBg}"/>
                          <Setter TargetName="Glyph" Property="Text" Value="&#xEC61;"/>
                          <Setter TargetName="Glyph" Property="Foreground" Value="{DynamicResource Success}"/>
                        </DataTrigger>
                        <DataTrigger Binding="{Binding Kind}" Value="warn">
                          <Setter TargetName="Bar" Property="Background" Value="{DynamicResource CautionBg}"/>
                          <Setter TargetName="Glyph" Property="Text" Value="&#xE7BA;"/>
                          <Setter TargetName="Glyph" Property="Foreground" Value="{DynamicResource Caution}"/>
                        </DataTrigger>
                        <DataTrigger Binding="{Binding Kind}" Value="bad">
                          <Setter TargetName="Bar" Property="Background" Value="{DynamicResource CriticalBg}"/>
                          <Setter TargetName="Glyph" Property="Text" Value="&#xEB90;"/>
                          <Setter TargetName="Glyph" Property="Foreground" Value="{DynamicResource Critical}"/>
                        </DataTrigger>
                      </DataTemplate.Triggers>
                    </DataTemplate>
                  </ItemsControl.ItemTemplate>
                </ItemsControl>

                <!-- As on the About page of Settings: the actions sit on the header line of the card they belong to. -->
                <Grid Margin="1,16,0,8">
                  <TextBlock Style="{StaticResource BodyStrong}" Text="Device specifications" VerticalAlignment="Center" Margin="0,0,0,1"/>
                  <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                    <Button x:Name="CheckAgain" Style="{StaticResource Btn}" Margin="0,0,8,0" AutomationProperties.AutomationId="check-again" AutomationProperties.Name="Check again" ToolTip="Read everything on this page again">
                      <StackPanel Orientation="Horizontal">
                        <TextBlock Style="{StaticResource Icon}" FontSize="14" Text="&#xE72C;" Margin="0,1,8,0"/>
                        <TextBlock Text="Check again"/>
                      </StackPanel>
                    </Button>
                    <Button x:Name="CopyInfo" Style="{StaticResource Btn}" AutomationProperties.AutomationId="copy-summary" AutomationProperties.Name="Copy summary" ToolTip="Copy this page as text. It leaves out the computer and user name.">
                      <StackPanel Orientation="Horizontal">
                        <TextBlock x:Name="CopyIcon" Style="{StaticResource Icon}" FontSize="14" Text="&#xE8C8;" Margin="0,1,8,0"/>
                        <TextBlock x:Name="CopyText" Text="Copy summary"/>
                      </StackPanel>
                    </Button>
                  </StackPanel>
                </Grid>
                <Border Style="{StaticResource CardBox}">
                  <ItemsControl x:Name="Info" Focusable="False">
                    <ItemsControl.ItemTemplate>
                      <DataTemplate>
                        <Border x:Name="RowLine" BorderBrush="{DynamicResource Divider}" BorderThickness="0,1,0,0" Padding="18,11,18,12">
                          <Grid>
                            <Grid.ColumnDefinitions>
                              <ColumnDefinition Width="156"/>
                              <ColumnDefinition/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Style="{StaticResource BodySecondary}" Text="{Binding Label}"/>
                            <TextBlock Grid.Column="1" Style="{StaticResource Body}" Text="{Binding Value}" Typography.NumeralAlignment="Tabular"/>
                          </Grid>
                        </Border>
                        <DataTemplate.Triggers>
                          <DataTrigger Binding="{Binding RelativeSource={RelativeSource PreviousData}}" Value="{x:Null}">
                            <Setter TargetName="RowLine" Property="BorderThickness" Value="0"/>
                          </DataTrigger>
                        </DataTemplate.Triggers>
                      </DataTemplate>
                    </ItemsControl.ItemTemplate>
                  </ItemsControl>
                </Border>

                <TextBlock Style="{StaticResource GroupHeader}" Text="Storage"/>
                <Border Style="{StaticResource CardBox}" Padding="0,4">
                  <StackPanel>
                    <TextBlock x:Name="DrivesWait" Style="{StaticResource BodySecondary}" Margin="18,10,18,12"/>
                    <ItemsControl x:Name="Drives" Focusable="False">
                      <ItemsControl.ItemTemplate>
                        <DataTemplate>
                          <Grid Margin="18,9,18,10">
                            <Grid.ColumnDefinitions>
                              <ColumnDefinition Width="210"/>
                              <ColumnDefinition/>
                              <ColumnDefinition Width="Auto" MinWidth="178"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Style="{StaticResource Body}" Text="{Binding Name}" TextWrapping="NoWrap" TextTrimming="CharacterEllipsis" Margin="0,0,14,0" ToolTip="{Binding Name}"/>
                            <ProgressBar x:Name="Bar" Grid.Column="1" Value="{Binding Percent, Mode=OneWay}" Maximum="100" VerticalAlignment="Center" Margin="0,1,16,0"
                                         AutomationProperties.Name="{Binding Name}"/>
                            <TextBlock Grid.Column="2" Style="{StaticResource BodySecondary}" Text="{Binding Detail}" TextAlignment="Right" Typography.NumeralAlignment="Tabular"/>
                          </Grid>
                          <DataTemplate.Triggers>
                            <DataTrigger Binding="{Binding Kind}" Value="bad">
                              <Setter TargetName="Bar" Property="Foreground" Value="{DynamicResource Critical}"/>
                            </DataTrigger>
                          </DataTemplate.Triggers>
                        </DataTemplate>
                      </ItemsControl.ItemTemplate>
                    </ItemsControl>
                  </StackPanel>
                </Border>
              </StackPanel>
            </Grid>
          </ScrollViewer>

          <ScrollViewer x:Name="PageTools" Style="{StaticResource PageScroll}" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Focusable="False" Visibility="Collapsed">
            <Grid Margin="28,0,40,28">
              <Grid.ColumnDefinitions>
                <ColumnDefinition MaxWidth="1000"/>
              </Grid.ColumnDefinitions>
              <StackPanel>
                <Button x:Name="AppsHint" Style="{StaticResource LinkBtn}" HorizontalAlignment="Left" Margin="1,12,0,0" Visibility="Collapsed" AutomationProperties.AutomationId="apps-hint"/>
                <ItemsControl x:Name="Tools" ItemTemplate="{StaticResource ToolCard}" Focusable="False"/>
                <TextBlock x:Name="NoResults" Style="{StaticResource BodySecondary}" Margin="1,20,0,0" Visibility="Collapsed"/>
              </StackPanel>
            </Grid>
          </ScrollViewer>

          <ScrollViewer x:Name="PageApps" Style="{StaticResource PageScroll}" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Focusable="False" Visibility="Collapsed">
            <Grid Margin="28,0,40,28">
              <Grid.ColumnDefinitions>
                <ColumnDefinition MaxWidth="1000"/>
              </Grid.ColumnDefinitions>
              <StackPanel>
                <TextBlock Style="{StaticResource GroupHeader}" Text="Installed apps"/>
                <ItemsControl x:Name="AppTools" ItemTemplate="{StaticResource ToolCard}" Focusable="False"/>
                <TextBlock Style="{StaticResource GroupHeader}" Text="Install apps" Margin="1,24,0,2"/>
                <TextBlock Style="{StaticResource Caption}" Margin="1,0,0,10" Text="Tick what you want, then press Install selected. Apps that are already installed are skipped."/>
                <Border Style="{StaticResource CardBox}">
                  <ItemsControl x:Name="AppGroups" Focusable="False">
                    <ItemsControl.ItemTemplate>
                      <DataTemplate>
                        <Border x:Name="RowLine" BorderBrush="{DynamicResource Divider}" BorderThickness="0,1,0,0">
                          <Grid>
                            <Grid.ColumnDefinitions>
                              <ColumnDefinition Width="132"/>
                              <ColumnDefinition/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Style="{StaticResource BodySecondary}" Text="{Binding Name}" Margin="18,12,0,0"/>
                            <ItemsControl Grid.Column="1" ItemsSource="{Binding Apps}" Margin="0,8,8,8" Focusable="False">
                              <ItemsControl.ItemsPanel>
                                <ItemsPanelTemplate>
                                  <UniformGrid Columns="{DynamicResource AppColumns}" VerticalAlignment="Top"/>
                                </ItemsPanelTemplate>
                              </ItemsControl.ItemsPanel>
                              <ItemsControl.ItemTemplate>
                                <DataTemplate>
                                  <CheckBox Style="{StaticResource AppCheck}" Content="{Binding Name}" IsChecked="{Binding Selected, Mode=TwoWay}" ToolTip="{Binding Tip}"
                                            AutomationProperties.AutomationId="{Binding Aid}"/>
                                </DataTemplate>
                              </ItemsControl.ItemTemplate>
                            </ItemsControl>
                          </Grid>
                        </Border>
                        <DataTemplate.Triggers>
                          <DataTrigger Binding="{Binding RelativeSource={RelativeSource PreviousData}}" Value="{x:Null}">
                            <Setter TargetName="RowLine" Property="BorderThickness" Value="0"/>
                          </DataTrigger>
                        </DataTemplate.Triggers>
                      </DataTemplate>
                    </ItemsControl.ItemTemplate>
                  </ItemsControl>
                </Border>
              </StackPanel>
            </Grid>
          </ScrollViewer>
        </Grid>

        <Border x:Name="AppsBar" Grid.Row="2" Background="{DynamicResource Card}" BorderBrush="{DynamicResource CardStroke}" BorderThickness="0,1,0,0" Padding="28,14,40,14" Visibility="Collapsed">
         <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition MaxWidth="1000"/>
          </Grid.ColumnDefinitions>
          <Grid>
            <Grid.ColumnDefinitions>
              <ColumnDefinition/>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
              <TextBlock x:Name="AppsCount" VerticalAlignment="Center" Typography.NumeralAlignment="Tabular"/>
              <TextBlock x:Name="AppsStatus" Margin="16,0,0,0" VerticalAlignment="Center" FontWeight="SemiBold" FontSize="12"/>
            </StackPanel>
            <Button x:Name="AppsClear" Grid.Column="1" Style="{StaticResource Btn}" Content="Clear" MinWidth="96" Margin="0,0,8,0" AutomationProperties.AutomationId="apps-clear"/>
            <Button x:Name="AppsInstall" Grid.Column="2" Style="{StaticResource AccentBtn}" Content="Install selected" MinWidth="132" AutomationProperties.AutomationId="apps-install"/>
          </Grid>
         </Grid>
        </Border>
      </Grid>
    </Grid>

    <!-- Confirmation, shaped like a WinUI ContentDialog: smoke layer, text on a raised top, buttons on the base. -->
    <Grid x:Name="Overlay" Background="{DynamicResource Smoke}" Visibility="Collapsed"
          KeyboardNavigation.TabNavigation="Cycle" KeyboardNavigation.DirectionalNavigation="Cycle" KeyboardNavigation.ControlTabNavigation="Cycle">
      <Grid x:Name="Dialog" Width="460" HorizontalAlignment="Center" VerticalAlignment="Center" RenderTransformOrigin="0.5,0.5">
        <Grid.RenderTransform>
          <ScaleTransform x:Name="DialogScale" ScaleX="1" ScaleY="1"/>
        </Grid.RenderTransform>
        <!-- Keep the text out of the bitmap WPF makes for the shadow. -->
        <Border Background="{DynamicResource DialogBase}" CornerRadius="8">
          <Border.Effect>
            <DropShadowEffect BlurRadius="48" ShadowDepth="12" Direction="270" Opacity="0.32" Color="Black"/>
          </Border.Effect>
        </Border>
        <Border BorderBrush="{DynamicResource SurfaceStroke}" BorderThickness="1" CornerRadius="8"/>
        <StackPanel Margin="1">
          <Border Background="{DynamicResource DialogTop}" BorderBrush="{DynamicResource CardStroke}" BorderThickness="0,0,0,1" CornerRadius="7,7,0,0" Padding="24,24,24,24">
            <StackPanel>
              <TextBlock x:Name="ConfirmTitle" Style="{StaticResource SubtitleText}" TextWrapping="Wrap"/>
              <TextBlock x:Name="ConfirmText" Style="{StaticResource Body}" Margin="0,12,0,0"/>
            </StackPanel>
          </Border>
          <!-- Move the focus ring with the dialog as it scales into place. -->
          <AdornerDecorator>
            <Grid Margin="24">
              <Grid.ColumnDefinitions>
                <ColumnDefinition/>
                <ColumnDefinition Width="8"/>
                <ColumnDefinition/>
              </Grid.ColumnDefinitions>
              <Button x:Name="ConfirmOk" Style="{StaticResource AccentBtn}" Content="Continue" HorizontalAlignment="Stretch" AutomationProperties.AutomationId="confirm-ok"/>
              <Button x:Name="ConfirmCancel" Grid.Column="2" Style="{StaticResource Btn}" Content="Cancel" HorizontalAlignment="Stretch" AutomationProperties.AutomationId="confirm-cancel"/>
            </Grid>
          </AdornerDecorator>
        </StackPanel>
      </Grid>
    </Grid>
    <!-- The window as it looked before a theme change, fading out over the new colours. -->
    <Image x:Name="ThemeFade" Stretch="Fill" IsHitTestVisible="False" Visibility="Collapsed"/>
  </Grid>
</Window>
'@

    $window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
    $ui = @{}
    foreach ($node in $xaml.SelectNodes('//*[@*[local-name()="Name"]]')) {
        $name = $node.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
        $found = $window.FindName($name)
        if ($found) { $ui[$name] = $found }
    }
    $state = @{ Theme = 'dark'; Mica = $false; Page = 'overview'; Query = ''; Runs = @{}; Newest = @{}; Pending = $null; CopyUntil = $null; InfoDone = $false }

    # ---------------------------------------------------------------- theme
    # Colours are the WinUI 3 tokens (microsoft-ui-xaml, Common_themeresources_any.xaml), most of them translucent
    # so they sit on the Mica backdrop. The accent and the solid fallback background are the electric blue and
    # zinc of candygoogy.dev. A value with three entries is an elevation border: top edge, body, bottom edge.
    $themes = @{
        dark = @{
            Bg = '#18181B'; Card = '#0DFFFFFF'; CardAlt = '#14000000'; CardStroke = '#19000000'; Divider = '#15FFFFFF'
            Text = '#FFFFFF'; Text2 = '#C5FFFFFF'; StrongStroke = '#8BFFFFFF'
            Control = '#0FFFFFFF'; ControlHover = '#15FFFFFF'; ControlPressed = '#08FFFFFF'; InputActive = '#B31E1E1E'
            Subtle = '#0FFFFFFF'; SubtlePressed = '#0AFFFFFF'; Well = '#33000000'; Tip = '#2C2C2F'; Track = '#33FFFFFF'
            Accent = '#8EA2FF'; OnAccent = '#000000'
            Success = '#6CCB5F'; Caution = '#FCE100'; Critical = '#FF99A4'
            SuccessBg = '#393D1B'; CautionBg = '#433519'; CriticalBg = '#442726'; InfoBg = '#08FFFFFF'
            Scroll = '#8BFFFFFF'; ScrollHover = '#C5FFFFFF'; Smoke = '#4D000000'; SurfaceStroke = '#66757575'
            DialogBase = '#202023'; DialogTop = '#2B2B2F'
            Elevation = '#18FFFFFF', '#12FFFFFF', '#12FFFFFF'
            AccentElevation = '#14FFFFFF', '#23000000', '#23000000'
        }
        light = @{
            Bg = '#F4F4F5'; Card = '#B3FFFFFF'; CardAlt = '#05000000'; CardStroke = '#0F000000'; Divider = '#0F000000'
            Text = '#E4000000'; Text2 = '#9E000000'; StrongStroke = '#72000000'
            Control = '#B3FFFFFF'; ControlHover = '#80F9F9F9'; ControlPressed = '#4DF9F9F9'; InputActive = '#FFFFFF'
            Subtle = '#09000000'; SubtlePressed = '#06000000'; Well = '#08000000'; Tip = '#F9F9F9'; Track = '#2E000000'
            Accent = '#3651D4'; OnAccent = '#FFFFFF'
            Success = '#0F7B0F'; Caution = '#9D5D00'; Critical = '#C42B1C'
            SuccessBg = '#DFF6DD'; CautionBg = '#FFF4CE'; CriticalBg = '#FDE7E9'; InfoBg = '#80F6F6F6'
            Scroll = '#72000000'; ScrollHover = '#9E000000'; Smoke = '#4D000000'; SurfaceStroke = '#66757575'
            DialogBase = '#F4F4F5'; DialogTop = '#FFFFFF'
            Elevation = '#0F000000', '#0F000000', '#29000000'
            AccentElevation = '#14FFFFFF', '#14FFFFFF', '#66000000'
        }
    }
    function New-Brush([string]$Hex) {
        $brush = [Windows.Media.SolidColorBrush]::new([Windows.Media.Color][Windows.Media.ColorConverter]::ConvertFromString($Hex))
        $brush.Freeze()
        $brush
    }
    function New-Gradient([string[]]$Stops) {
        $brush = [Windows.Media.LinearGradientBrush]::new()
        $brush.StartPoint = [Windows.Point]::new(0, 0)
        $brush.EndPoint = [Windows.Point]::new(0, 1)
        foreach ($stop in @(@(0.0, $Stops[0]), @(0.08, $Stops[1]), @(0.92, $Stops[1]), @(1.0, $Stops[2]))) {
            $color = [Windows.Media.Color][Windows.Media.ColorConverter]::ConvertFromString($stop[1])
            $brush.GradientStops.Add([Windows.Media.GradientStop]::new($color, [double]$stop[0]))
        }
        $brush.Freeze()
        $brush
    }
    function Enable-Mica {
        # Windows 11 22H2 and later: the Mica material behind the whole window, title bar included, as WinUI apps
        # have it. Older Windows keeps the solid background.
        if ([Environment]::OSVersion.Version.Build -lt 22621) { return }
        $handle = (New-Object Windows.Interop.WindowInteropHelper $window).Handle
        if ($handle -eq [IntPtr]::Zero) { return }
        if (-not $native) { return }
        try {
            # Backdrop type 2 is Mica; the four -1 margins extend the window frame over the whole client area.
            if ($native::DwmSetWindowAttribute($handle, 38, [int[]]@(2), 4)) { return }
            if ($native::DwmExtendFrameIntoClientArea($handle, [int[]]@(-1, -1, -1, -1))) { return }
            [Windows.Interop.HwndSource]::FromHwnd($handle).CompositionTarget.BackgroundColor = [Windows.Media.Colors]::Transparent
            $state.Mica = $true
        } catch {}
    }
    function Set-WindowFrame {
        $handle = (New-Object Windows.Interop.WindowInteropHelper $window).Handle
        if ($handle -eq [IntPtr]::Zero) { return }
        if (-not $native) { return }
        try {
            $dark = [int]($state.Theme -eq 'dark')
            [void]$native::DwmSetWindowAttribute($handle, 20, [int[]]@($dark), 4)
            if (-not $state.Mica) {
                # Without Mica the title bar takes the window colour, so the two read as one surface.
                $c = [Windows.Media.ColorConverter]::ConvertFromString($themes[$state.Theme].Bg)
                $colorRef = [int]$c.B * 65536 + [int]$c.G * 256 + [int]$c.R
                [void]$native::DwmSetWindowAttribute($handle, 35, [int[]]@($colorRef), 4)
            }
        } catch {}
    }
    # The contrast theme in use, or nothing. It changes when one contrast theme is swapped for another as well.
    function Get-Contrast {
        if (-not [Windows.SystemParameters]::HighContrast) { return '' }
        ([Windows.SystemColors]::WindowColor, [Windows.SystemColors]::WindowTextColor, [Windows.SystemColors]::HighlightColor, [Windows.SystemColors]::HotTrackColor) -join ' '
    }
    function Set-Theme([string]$Name) {
        $state.Theme = $Name
        $dark = $Name -eq 'dark'
        $state.HighContrast = [Windows.SystemParameters]::HighContrast
        $state.Contrast = Get-Contrast
        $ui.ThemeToggle.Visibility = if ($state.HighContrast) { 'Collapsed' } else { 'Visible' }
        if ($state.HighContrast) {
            # Use the user's contrast colours, including an opaque surface over Mica.
            foreach ($key in $themes[$Name].Keys) {
                $brush = switch ($key) {
                    { $_ -in 'Bg','Card','CardAlt','Well','Tip','DialogBase','DialogTop','SuccessBg','CautionBg','CriticalBg','InfoBg',
                              'InputActive','Control','ControlHover','ControlPressed' } { [Windows.SystemColors]::WindowBrush }
                    { $_ -in 'Subtle','SubtlePressed','Smoke' } { [Windows.Media.Brushes]::Transparent }
                    'Accent' { [Windows.SystemColors]::HighlightBrush }
                    'OnAccent' { [Windows.SystemColors]::HighlightTextBrush }
                    'Track' { [Windows.SystemColors]::GrayTextBrush }
                    default { [Windows.SystemColors]::WindowTextBrush }
                }
                $window.Resources[$key] = [Windows.Media.Brush]$brush
            }
            $window.Resources['Link'] = [Windows.Media.Brush][Windows.SystemColors]::HotTrackBrush
            return
        }
        # The casts matter: without them PowerShell hands WPF its own wrapper object instead of the brush.
        foreach ($key in $themes[$Name].Keys) {
            $value = $themes[$Name][$key]
            if ($value -is [array]) { $window.Resources[$key] = [Windows.Media.Brush](New-Gradient $value) }
            else { $window.Resources[$key] = [Windows.Media.Brush](New-Brush $value) }
        }
        $window.Resources['Link'] = [Windows.Media.Brush]$window.Resources['Accent']
        if ($state.Mica) { $window.Resources['Bg'] = [Windows.Media.Brush][Windows.Media.Brushes]::Transparent }
        $ui.ThemeIcon.Text = if ($dark) { [string][char]0xE706 } else { [string][char]0xE708 }
        $ui.ThemeText.Text = if ($dark) { 'Light theme' } else { 'Dark theme' }
        [Windows.Automation.AutomationProperties]::SetName($ui.ThemeToggle, $ui.ThemeText.Text)
        Set-WindowFrame
    }
    function Get-SystemTheme {
        try { if ((Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction Stop).AppsUseLightTheme -eq 0) { 'dark' } else { 'light' } }
        catch { 'light' }
    }

    # ---------------------------------------------------------------- data
    $defById = @{}
    # Every value put on these objects is cast to its plain type first. Otherwise PowerShell may hand WPF its own
    # wrapper object, and a wrapped true or false no longer switches anything in the window.
    $toolItems = [System.Collections.ObjectModel.ObservableCollection[object]]::new()
    $appTools = [System.Collections.Generic.List[object]]::new()
    foreach ($d in $defs) {
        $defById[$d.Id] = $d
        $notes = @()
        if ($d.Admin -and $d.Download) { $notes += 'The download stays in the Toolshed folder under Program Files. Delete that folder to remove it.' }
        if ($d.Id -in 'winutil', 'win11debloat', 'shutup10') { $notes += 'If you approve the Windows prompt as a different administrator, per-user changes apply to that account, not yours.' }
        $action = 'Run'; $command = [string]$d.Body
        if ($d.Launch) { $action = 'Open'; $command = [string]((($d.Launch, $d.Arguments) -ne $null) -join ' ') }
        $t = [System.Dynamic.ExpandoObject]::new()
        $t.Id = [string]$d.Id; $t.Group = [string]$d.Group; $t.Section = [string]$d.Section
        $t.PageTitle = [string]($pages | Where-Object { $_.Id -eq $d.Group }).Title
        $t.Name = [string]$d.Name; $t.Icon = [string][char]$d.Icon
        $t.Description = [string]$d.Desc; $t.Detail = [string]$d.Detail
        $t.Notes = [string]($notes -join [Environment]::NewLine); $t.HasNotes = [bool]$notes.Count
        $t.Admin = [bool]$d.Admin
        # Facts about the run belong to the description line, so the right side of a card only ever holds its status.
        $gap = [string][char]0x00A0
        $t.Facts = ''
        if ($d.Download) { $t.Facts += ' Downloads' + $gap + $d.Download.Replace(' ', $gap) + '.' }
        if ($d.Restart) { $t.Facts += ' Needs' + $gap + 'a' + $gap + 'restart.' }
        $t.Source = [string]$d.Source; $t.SourceUrl = [string]$d.Url; $t.HasSource = [bool]$d.Url
        $t.ActionLabel = $action; $t.Command = $command.Trim()
        $t.RunTip = $null
        if ($d.Admin -and $isAdmin) { $t.RunTip = 'Runs with administrator rights' }
        elseif ($d.Admin) { $t.RunTip = 'Windows asks for administrator permission first' }
        $t.SearchText = [string]($d.Name, $d.Desc, $d.Keywords, $d.Group -join ' ').ToLowerInvariant()
        $t.RunAid = 'run-' + $d.Id; $t.MoreAid = 'more-' + $d.Id
        $t.RunName = $action + ' ' + $d.Name; $t.MoreName = 'Details for ' + $d.Name
        $t.Status = ''; $t.StatusKind = ''; $t.Expanded = $false; $t.Idle = $true; $t.Header = ''
        $t.HasResult = $false; $t.ResultText = ''; $t.HasResultText = $false; $t.SavedPath = ''; $t.SavedText = ''; $t.HasSaved = $false
        $t.ResultAid = 'result-' + $d.Id; $t.SavedAid = 'saved-' + $d.Id; $t.HideAid = 'hide-' + $d.Id
        $toolItems.Add($t)
        if ($d.Group -eq 'apps') { $appTools.Add($t) }
    }
    $toolsView = [Windows.Data.CollectionViewSource]::GetDefaultView($toolItems)
    $ui.Tools.ItemsSource = $toolsView
    $ui.AppTools.ItemsSource = $appTools

    # A list, not an array: adding an ExpandoObject to an array with += would add its members one by one.
    $appItems = [System.Collections.Generic.List[object]]::new()
    $appGroups = [System.Collections.Generic.List[object]]::new()
    foreach ($category in $appCatalog.Keys) {
        $apps = [System.Collections.Generic.List[object]]::new()
        foreach ($entry in $appCatalog[$category]) {
            $item = [System.Dynamic.ExpandoObject]::new()
            $item.Id = [string]$entry[0]; $item.Name = [string]$entry[1]; $item.Aid = 'app-' + $entry[0]; $item.Selected = $false
            $item.Tip = [string]$entry[1] + ' (winget: ' + $entry[0] + ')'
            $apps.Add($item)
            $appItems.Add($item)
        }
        $group = [System.Dynamic.ExpandoObject]::new()
        $group.Name = [string]$category; $group.Apps = $apps
        $appGroups.Add($group)
    }
    $ui.AppGroups.ItemsSource = $appGroups
    $installTool = [System.Dynamic.ExpandoObject]::new()
    $installTool.Id = 'install-apps'; $installTool.Name = 'Install apps'
    $installTool.Status = ''; $installTool.StatusKind = ''; $installTool.Idle = $true

    $infoLabels = [ordered]@{ Device = 'Device'; Windows = 'Windows'; Processor = 'Processor'; Graphics = 'Graphics'; Memory = 'Memory'; Uptime = 'Up for'; Security = 'Security'; Activation = 'Activation' }
    $infoRows = @{}
    $infoList = [System.Collections.Generic.List[object]]::new()
    foreach ($key in $infoLabels.Keys) {
        $row = [System.Dynamic.ExpandoObject]::new()
        $row.Label = [string]$infoLabels[$key]; $row.Value = 'Checking' + $ellipsis
        $infoRows[$key] = $row
        # The device and the Windows version are the headline of the page, the rest is the table under it.
        if ($key -notin 'Device', 'Windows') { $infoList.Add($row) }
    }
    $ui.Info.ItemsSource = $infoList
    # A finding on the Home page: what it is (Title), what it means (Text) and, where there is one, the next step
    # as a button. "page:<id>" opens that page of this app, "open:<target>" opens a Windows settings page.
    function New-Finding([string]$Kind, [string]$Title, [string]$Text, [string]$ActionLabel, [string]$Action) {
        $finding = [System.Dynamic.ExpandoObject]::new()
        $finding.Kind = $Kind; $finding.Title = $Title; $finding.Text = $Text
        $finding.ActionLabel = $ActionLabel; $finding.Action = $Action; $finding.HasAction = [bool]$Action
        # The comma keeps PowerShell from unrolling the object into its members on the way out.
        , $finding
    }
    $waitingList = [System.Collections.Generic.List[object]]::new()
    $waitingList.Add([System.Dynamic.ExpandoObject](New-Finding 'info' ('Checking this PC' + $ellipsis) '' '' ''))

    # The system facts are read on a second thread so the window opens at once.
    $infoScript = {
        param($sync)
        $ErrorActionPreference = 'Stop'
        $os = $null
        $read = [ordered]@{
            Windows = {
                $script:os = Get-CimInstance -ClassName Win32_OperatingSystem
                $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
                $release = if ($cv.DisplayVersion) { $cv.DisplayVersion } else { $cv.ReleaseId }
                '{0} {1} (build {2}.{3})' -f ($script:os.Caption -replace '^Microsoft\s+'), $release, $cv.CurrentBuild, $cv.UBR
            }
            Device = {
                $junk = '^(|System manufacturer|System Product Name|To Be Filled By O\.E\.M\.|Default string|Not Applicable|Not Specified|O\.E\.M\.)$'
                $cs = Get-CimInstance -ClassName Win32_ComputerSystem
                $maker, $model = $cs.Manufacturer, $cs.Model
                if ("$maker".Trim() -match $junk -or "$model".Trim() -match $junk) {
                    $board = Get-CimInstance -ClassName Win32_BaseBoard | Select-Object -First 1
                    $maker, $model = $board.Manufacturer, $board.Product
                }
                $maker = "$maker" -replace '(?i)\b(inc|corp|corporation|co\.,? ?ltd|ltd|computer|technology|international)\b\.?' -replace '[,.]\s*$'
                (("$maker $model") -replace '\s+', ' ').Trim()
            }
            Processor = {
                $cpu = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1
                '{0}, {1} cores, {2} threads' -f (($cpu.Name -replace '\((R|TM)\)' -replace '\s+', ' ').Trim()), $cpu.NumberOfCores, $cpu.NumberOfLogicalProcessors
            }
            Graphics = {
                $names = @(Get-CimInstance -ClassName Win32_VideoController | ForEach-Object { $_.Name -replace '\((R|TM)\)' })
                (@($names -notmatch 'Virtual|Remote|Basic') + @($names -match 'Virtual|Remote|Basic')) -join ', '
            }
            Memory = {
                $total = $script:os.TotalVisibleMemorySize * 1KB
                $used = 100 - [math]::Round(100 * $script:os.FreePhysicalMemory / $script:os.TotalVisibleMemorySize)
                '{0:N0} GB, {1}% in use' -f [math]::Ceiling($total / 1GB), $used
            }
            Uptime = {
                $up = (Get-Date) - $script:os.LastBootUpTime
                $sync.Flags.UptimeDays = [int][math]::Floor($up.TotalDays)
                if ($up.TotalDays -ge 1) { '{0} d {1} h' -f [int][math]::Floor($up.TotalDays), $up.Hours } else { '{0} h {1} min' -f $up.Hours, $up.Minutes }
            }
            Security = {
                $parts = @()
                if ($env:firmware_type) { $parts += ($env:firmware_type -replace '^Legacy$', 'Legacy BIOS') }
                $sb = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -ErrorAction SilentlyContinue
                if ($sb) {
                    $sync.Flags.SecureBoot = [bool]$sb.UEFISecureBootEnabled
                    $parts += $(if ($sb.UEFISecureBootEnabled) { 'Secure Boot on' } else { 'Secure Boot off' })
                }
                $tpm = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter "Service='TPM'")
                if ($tpm.Count) { $parts += $(if ("$($tpm[0].Name)" -match '(\d\.\d)') { 'TPM ' + $Matches[1] } else { 'TPM present' }) } else { $parts += 'no TPM found' }
                $parts -join ', '
            }
            Activation = {
                $licensed = Get-CimInstance -ClassName SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL" |
                    Where-Object { $_.LicenseStatus -eq 1 }
                $sync.Flags.Activated = [bool]$licensed
                if ($licensed) { 'Activated' } else { 'Not activated' }
            }
        }
        foreach ($key in $read.Keys) { $sync.Data[$key] = try { [string](& $read[$key]) } catch { '' } }
        try {
            $sync.Drives = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3' | Sort-Object DeviceID | ForEach-Object {
                @{ Letter = $_.DeviceID; Label = [string]$_.VolumeName; Size = [double]$_.Size; Free = [double]$_.FreeSpace }
            })
        } catch { $sync.Drives = @() }
        try {
            $sync.Flags.PendingRestart = (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
                (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
        } catch {}
        $sync.Done = $true
    }
    function Stop-Info {
        # Dispose waits until the read has ended, and a read can hang. Then it is only told to stop, and left behind.
        if (-not $state.Info) { return }
        try { if ($state.Info.Job.IsCompleted) { $state.Info.Shell.Dispose() } else { [void]$state.Info.Shell.BeginStop($null, $null) } } catch {}
    }
    function Start-Info {
        # Runs the reads above on a second thread. "Check again" starts a fresh run once the last one is done.
        Stop-Info
        $sync = [hashtable]::Synchronized(@{ Data = [hashtable]::Synchronized(@{}); Flags = [hashtable]::Synchronized(@{}); Drives = @(); Done = $false })
        $shell = [powershell]::Create().AddScript($infoScript.ToString()).AddArgument($sync)
        $state.Info = @{ Sync = $sync; Shell = $shell; Job = $shell.BeginInvoke(); Started = Get-Date }
        $state.InfoDone = $false
        foreach ($key in $infoLabels.Keys) { $infoRows[$key].Value = 'Checking' + $ellipsis }
        $ui.HeroDevice.Text = $infoRows['Device'].Value
        $ui.HeroWindows.Text = ''
        $ui.Checks.ItemsSource = $waitingList
        $ui.Drives.ItemsSource = $null
        $ui.DrivesWait.Text = 'Checking' + $ellipsis
        $ui.DrivesWait.Visibility = 'Visible'
        if ($state.CopyUntil) { $state.CopyUntil = Get-Date }
        $ui.CopyInfo.IsEnabled = $false
        $ui.CheckAgain.IsEnabled = $false
    }
    Start-Info

    function Format-Size([double]$Bytes) {
        if ($Bytes -ge 1TB) { '{0:N1} TB' -f ($Bytes / 1TB) } else { '{0:N0} GB' -f ($Bytes / 1GB) }
    }
    function Show-Info {
        $sync = $state.Info.Sync
        $rows = [System.Collections.Generic.List[object]]::new()
        $checks = [System.Collections.Generic.List[object]]::new()
        function Add-Check([string]$Kind, [string]$Title, [string]$Text, [string]$ActionLabel, [string]$Action) {
            $checks.Add([System.Dynamic.ExpandoObject](New-Finding $Kind $Title $Text $ActionLabel $Action))
        }
        foreach ($d in $sync.Drives) {
            if ($d.Size -le 0) { continue }
            $low = ($d.Free / $d.Size) -lt 0.1
            $kind = 'ok'
            if ($low) { $kind = 'bad' }
            $row = [System.Dynamic.ExpandoObject]::new()
            $row.Name = [string]((($d.Letter, $d.Label) -ne '') -join '  ')
            $row.Percent = [double][math]::Round(100 * ($d.Size - $d.Free) / $d.Size)
            $row.Detail = [string]('{0} free of {1}' -f (Format-Size $d.Free), (Format-Size $d.Size))
            $row.Kind = $kind
            $rows.Add($row)
            if ($low) { Add-Check 'bad' ('Drive {0} is almost full.' -f $d.Letter) $(
                    if ($d.Letter -eq $env:SystemDrive) { '{0} free. Windows needs free space for updates and gets slow without it.' -f (Format-Size $d.Free) }
                    else { '{0} free of {1}.' -f (Format-Size $d.Free), (Format-Size $d.Size) }) 'Free up space' 'page:cleanup' }
        }
        $flags = $sync.Flags
        if ($flags.PendingRestart) { Add-Check 'warn' 'A restart is pending.' 'Windows needs it to finish installing updates. Restart before you run repairs.' '' '' }
        if ($flags.UptimeDays -ge 10) { Add-Check 'warn' ('Windows has been running for {0} days.' -f $flags.UptimeDays) 'Use Restart, not Shut down: with Fast Startup on, shutting down does not give Windows a fresh start.' '' '' }
        if ($flags.ContainsKey('SecureBoot') -and -not $flags.SecureBoot) { Add-Check 'warn' 'Secure Boot is off.' 'It is switched on in the firmware settings, which "Restart into advanced startup" on the Repair page takes you to.' 'Open Repair' 'page:repair' }
        if ($flags.ContainsKey('Activated') -and -not $flags.Activated) { Add-Check 'warn' 'Windows is not activated.' 'Activation is in Settings.' 'Open Activation' 'open:ms-settings:activation' }
        if (-not $checks.Count) {
            # Only what was really read is listed as fine; a check that returned nothing is named as not checked.
            $fine = @(); $unknown = @()
            if ($flags.ContainsKey('PendingRestart')) { $fine += 'no restart is pending' } else { $unknown += 'pending restart' }
            if ($rows.Count) { $fine += 'every drive has free space' } else { $unknown += 'drive space' }
            if ($flags.ContainsKey('SecureBoot')) { $fine += 'Secure Boot is on' } else { $unknown += 'Secure Boot' }
            if ($flags.ContainsKey('Activated')) { $fine += 'Windows is activated' } else { $unknown += 'activation' }
            $text = ''
            if ($fine.Count) { $text = (($fine -join ', ') + '.'); $text = $text.Substring(0, 1).ToUpper() + $text.Substring(1) }
            if ($unknown.Count) { $text = ($text + ' Could not check: ' + ($unknown -join ', ') + '.').Trim() }
            if ($unknown.Count) { Add-Check 'info' 'Nothing found in what could be read.' $text '' '' }
            else { Add-Check 'ok' 'Nothing needs attention.' $text '' '' }
        }
        $ui.CheckAgain.IsEnabled = $true
        $ui.Drives.ItemsSource = $rows
        $ui.DrivesWait.Visibility = if ($rows.Count) { 'Collapsed' } else { 'Visible' }
        $ui.DrivesWait.Text = 'No fixed drives were reported.'
        $ui.Checks.ItemsSource = $checks
    }

    # ---------------------------------------------------------------- pages and search
    $toolsView.Filter = [Predicate[object]] {
        param($tool)
        if ($state.Query) {
            foreach ($word in ($state.Query -split '\s+')) { if ($word -and -not $tool.SearchText.Contains($word)) { return $false } }
            return $true
        }
        $tool.Group -eq $state.Page
    }
    function Update-View {
        $state.Query = $ui.Search.Text.Trim().ToLowerInvariant()
        $page = $pages | Where-Object { $_.Id -eq $state.Page }
        $show = if ($state.Query) { 'tools' } elseif ($state.Page -eq 'overview') { 'overview' } elseif ($state.Page -eq 'apps') { 'apps' } else { 'tools' }
        if ($show -eq 'tools') { $toolsView.Refresh() }
        # Section headers: a page lists its tools in sections, search results are grouped by the page they come
        # from. The header sits on the first card of each run. (WPF's own grouping hides the cards from UI Automation.)
        foreach ($tool in $toolItems) { $tool.Header = '' }
        if ($show -eq 'tools') {
            $last = $null
            foreach ($tool in $toolsView) {
                $group = if ($state.Query) { $tool.PageTitle } else { $tool.Section }
                if ($group -ne $last) { $tool.Header = $group; $last = $group }
            }
        }
        $ui.PageOverview.Visibility = if ($show -eq 'overview') { 'Visible' } else { 'Collapsed' }
        $ui.PageApps.Visibility = if ($show -eq 'apps') { 'Visible' } else { 'Collapsed' }
        $ui.AppsBar.Visibility = $ui.PageApps.Visibility
        $ui.PageTools.Visibility = if ($show -eq 'tools') { 'Visible' } else { 'Collapsed' }
        if ($state.Query) {
            $ui.PageTitle.Text = 'Search results'
            $count = @($toolsView).Count
            $ui.PageNote.Text = if ($count -eq 1) { '1 tool matches.' } else { [string]$count + ' tools match.' }
            $ui.NoResults.Text = 'Nothing matches "' + $ui.Search.Text.Trim() + '". Try a symptom, such as "slow" or "update", or the name of a tool.'
            # The apps to install are no tools, so a search for one of them leads to the Apps page.
            $apps = @($appItems | Where-Object { $_.Name.ToLowerInvariant().Contains($state.Query) } | ForEach-Object { $_.Name })
            $more = if ($apps.Count -gt 3) { ' and ' + ($apps.Count - 3) + ' more' } else { '' }
            $ui.AppsHint.Content = 'Install from the Apps page: ' + (($apps | Select-Object -First 3) -join ', ') + $more
            $ui.AppsHint.Visibility = if ($apps.Count) { 'Visible' } else { 'Collapsed' }
            $ui.NoResults.Visibility = if ($count -or $apps.Count) { 'Collapsed' } else { 'Visible' }
            if (-not $count) { $ui.PageNote.Text = '' }
        } else {
            $ui.PageTitle.Text = $page.Title
            $ui.PageNote.Text = $page.Note
            $ui.NoResults.Visibility = 'Collapsed'
            $ui.AppsHint.Visibility = 'Collapsed'
        }
        $ui.PageNote.Visibility = if ($ui.PageNote.Text) { 'Visible' } else { 'Collapsed' }
    }
    function New-Motion([double]$From, [double]$To, [int]$Milliseconds) {
        $motion = [Windows.Media.Animation.DoubleAnimation]::new($From, $To, [Windows.Duration]::new([TimeSpan]::FromMilliseconds($Milliseconds)))
        $ease = [Windows.Media.Animation.CubicEase]::new()
        $ease.EasingMode = [Windows.Media.Animation.EasingMode]::EaseOut
        $motion.EasingFunction = $ease
        $motion
    }
    # Wheel and Page keys glide instead of jumping. Each frame moves the page a share of the way that is left, by the
    # time that really passed, so it feels the same at 60 and at 240 Hz and further turns of the wheel just add up.
    $glide = @{ View = $null; At = 0.0; Goal = 0.0; Set = 0.0; Clock = [Diagnostics.Stopwatch]::new(); Frame = $null }
    function Stop-Glide {
        if (-not $glide.View) { return }
        [Windows.Media.CompositionTarget]::remove_Rendering($glide.Frame)
        $glide.View = $null
    }
    $glide.Frame = [EventHandler] {
        $view = $glide.View
        if (-not $view) { return }
        # Someone else moved the page meanwhile (the scroll bar, or keyboard focus): that wins.
        if ([math]::Abs($view.VerticalOffset - $glide.Set) -gt 2) { Stop-Glide; return }
        $passed = $glide.Clock.Elapsed.TotalMilliseconds
        $glide.Clock.Restart()
        $goal = [math]::Max(0.0, [math]::Min($glide.Goal, $view.ScrollableHeight))
        $left = $goal - $glide.At
        if ([math]::Abs($left) -lt 0.5) { $view.ScrollToVerticalOffset($goal); Stop-Glide; return }
        $glide.At += $left * (1 - [math]::Exp(-[math]::Min($passed, 50) / 95))
        $view.ScrollToVerticalOffset($glide.At)
        $glide.Set = $glide.At
    }
    function Move-Page($View, [double]$By) {
        $from = $View.VerticalOffset
        if (-not [Windows.SystemParameters]::ClientAreaAnimation) {
            Stop-Glide
            $View.ScrollToVerticalOffset($from + $By)
            # The page moves at the next layout. Without one here, a quick second turn would start from the old place.
            $View.UpdateLayout()
            return
        }
        if (-not [object]::ReferenceEquals($glide.View, $View)) {
            Stop-Glide
            if (($By -lt 0 -and $from -le 0) -or ($By -gt 0 -and $from -ge $View.ScrollableHeight)) { return }
            $glide.View = $View; $glide.At = $from; $glide.Set = $from; $glide.Goal = $from
            $glide.Clock.Restart()
            [Windows.Media.CompositionTarget]::add_Rendering($glide.Frame)
        }
        $glide.Goal = [math]::Max(0.0, [math]::Min($glide.Goal + $By, $View.ScrollableHeight))
    }
    # Shows a hidden element for a moment, then lets it fall back to what its style says.
    function Show-Briefly($Element, [int]$Milliseconds) {
        $shown = [Windows.Media.Animation.ObjectAnimationUsingKeyFrames]::new()
        $shown.Duration = [Windows.Duration]::new([TimeSpan]::FromMilliseconds($Milliseconds))
        $shown.FillBehavior = [Windows.Media.Animation.FillBehavior]::Stop
        [void]$shown.KeyFrames.Add([Windows.Media.Animation.DiscreteObjectKeyFrame]::new([Windows.Visibility]::Visible, [Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::Zero)))
        $Element.BeginAnimation([Windows.UIElement]::VisibilityProperty, $shown)
    }
    # A card's details and result slide open and closed and push the cards below along, with the timing of the
    # folding sections on candygoogy.dev. The style already shows the end state; every animation here only plays
    # on top of it and lets go when it is over, so nothing can get stuck half open.
    function Start-Fold($Fold, [bool]$Open) {
        # Half way through an earlier slide the opacity is below 1; then this one starts from where that one is.
        $moving = $Fold.Opacity -lt 1
        $from = 0.0; $to = 0.0
        if ($Open) {
            if ($moving) { $from = $Fold.Height }
            $width = [Windows.Media.VisualTreeHelper]::GetParent($Fold).ActualWidth
            $Fold.Child.Measure([Windows.Size]::new($width, [double]::PositiveInfinity))
            $to = $Fold.Child.DesiredSize.Height
            $Fold.BeginAnimation([Windows.UIElement]::VisibilityProperty, $null)
        } else {
            # The style has hidden it already, and a hidden element reports no height. Its content still knows.
            $from = $(if ($moving) { $Fold.Height } else { $Fold.Child.ActualHeight })
            Show-Briefly $Fold 240
        }
        $slide = New-Motion $from $to 240
        $slide.FillBehavior = [Windows.Media.Animation.FillBehavior]::Stop
        $Fold.BeginAnimation([Windows.FrameworkElement]::HeightProperty, $slide)
        $fade = New-Motion $(if ($moving) { $Fold.Opacity } elseif ($Open) { 0 } else { 1 }) $(if ($Open) { 1 } else { 0 }) $(if ($Open) { 180 } else { 240 })
        $fade.FillBehavior = [Windows.Media.Animation.FillBehavior]::Stop
        $Fold.BeginAnimation([Windows.UIElement]::OpacityProperty, $fade)
    }
    function Start-Turn($Chevron, [bool]$Open) {
        $angle = $(if ($Open) { 180.0 } else { 0.0 })
        $from = 180.0 - $angle
        if ($Chevron.RenderTransform -is [Windows.Media.RotateTransform] -and $Chevron.RenderTransform.HasAnimatedProperties) { $from = $Chevron.RenderTransform.Angle }
        $turn = [Windows.Media.RotateTransform]::new($angle)
        $Chevron.RenderTransform = $turn
        if (-not [Windows.SystemParameters]::ClientAreaAnimation) { return }
        $motion = New-Motion $from $angle 200
        $motion.FillBehavior = [Windows.Media.Animation.FillBehavior]::Stop
        $turn.BeginAnimation([Windows.Media.RotateTransform]::AngleProperty, $motion)
    }
    # Light and dark cross-fade: a picture of the old look lies over the new one and fades out.
    function Switch-Theme {
        $next = $(if ($state.Theme -eq 'dark') { 'light' } else { 'dark' })
        $picture = $null
        if ([Windows.SystemParameters]::ClientAreaAnimation) {
            try {
                $width = $ui.Root.ActualWidth; $height = $ui.Root.ActualHeight
                $scale = 1.0
                try { $scale = [Windows.Media.VisualTreeHelper]::GetDpi($window).DpiScaleX } catch {}
                $picture = [Windows.Media.Imaging.RenderTargetBitmap]::new([int][math]::Ceiling($width * $scale), [int][math]::Ceiling($height * $scale), 96 * $scale, 96 * $scale, [Windows.Media.PixelFormats]::Pbgra32)
                # Mica itself cannot be drawn, so its plain base colour stands in for it.
                $back = $themes[$state.Theme].Bg
                if ($state.Mica) { $back = $(if ($state.Theme -eq 'dark') { '#202020' } else { '#F3F3F3' }) }
                $drawing = [Windows.Media.DrawingVisual]::new()
                $context = $drawing.RenderOpen()
                $context.DrawRectangle((New-Brush $back), $null, [Windows.Rect]::new(0, 0, $width, $height))
                $context.Close()
                $picture.Render($drawing)
                $picture.Render($ui.Root)
                $picture.Freeze()
            } catch { $picture = $null }
        }
        Set-Theme $next
        Update-AppsBar
        if (-not $picture) { return }
        $ui.ThemeFade.Source = $picture
        Show-Briefly $ui.ThemeFade 200
        $fade = New-Motion 1 0 200
        $fade.FillBehavior = [Windows.Media.Animation.FillBehavior]::Stop
        # A second change may have put its own picture there meanwhile, and that one stays until its own fade ends.
        $image = $ui.ThemeFade
        $fade.Add_Completed({ if ([object]::ReferenceEquals($image.Source, $picture)) { $image.Source = $null } }.GetNewClosure())
        $ui.ThemeFade.BeginAnimation([Windows.UIElement]::OpacityProperty, $fade)
    }
    function Start-Entrance {
        # WinUI's page entrance: the new page rises a little and fades in. Skipped when Windows animations are off.
        if (-not [Windows.SystemParameters]::ClientAreaAnimation) { return }
        $ui.PageHost.RenderTransform.BeginAnimation([Windows.Media.TranslateTransform]::YProperty, (New-Motion 24 0 300))
        $ui.PageHost.BeginAnimation([Windows.UIElement]::OpacityProperty, (New-Motion 0 1 200))
    }
    function Update-AppsBar {
        $count = @($appItems | Where-Object { $_.Selected }).Count
        $ui.AppsCount.Text = if ($count -eq 1) { '1 app selected' } elseif ($count) { [string]$count + ' apps selected' } else { 'No apps selected' }
        $ui.AppsCount.Foreground = $window.FindResource($(if ($count) { 'Text' } else { 'Text2' }))
        $ui.AppsInstall.IsEnabled = [bool]$count -and $installTool.Idle
        $ui.AppsClear.IsEnabled = [bool]$count
        $ui.AppsStatus.Text = $installTool.Status
        $ui.AppsStatus.Foreground = $window.FindResource($(switch ($installTool.StatusKind) { 'ok' { 'Success' } 'fail' { 'Critical' } default { 'Text2' } }))
    }

    # ---------------------------------------------------------------- running tools
    function Set-Status($Item, [string]$Kind, [string]$Text) {
        $Item.StatusKind = $Kind
        $Item.Status = $Text
    }
    function Hide-Result($Item) {
        if (-not $Item.Id -or $Item.Id -eq 'install-apps') { return }
        # The text stays until the next result, so it is still there while the card slides shut.
        $Item.HasResult = $false
    }
    function Save-Report([string]$Name, [string]$Text) {
        # Documents first. If Windows keeps scripts out of it (ransomware protection), the app's own data folder.
        $content = $Name + [Environment]::NewLine + (Get-Date -Format 'yyyy-MM-dd HH:mm') + [Environment]::NewLine + [Environment]::NewLine + $Text + [Environment]::NewLine
        foreach ($base in [Environment]::GetFolderPath('MyDocuments'), $env:LOCALAPPDATA) {
            if (-not $base) { continue }
            try {
                $folder = Join-Path $base 'Toolshed'
                [void][IO.Directory]::CreateDirectory($folder)
                $file = Join-Path $folder ($Name + ' ' + (Get-Date -Format 'yyyy-MM-dd HH.mm.ss') + '.txt')
                [IO.File]::WriteAllText($file, $content, [Text.UTF8Encoding]::new($true))
                return $file
            } catch {}
        }
        ''
    }
    # Shows in the card what a finished tool left behind: its text, and where its file is.
    function Show-Result($Item, [string]$Text, [string]$Path) {
        Hide-Result $Item
        $Item.HasResultText = $false; $Item.HasSaved = $false
        $Item.ResultText = ''; $Item.SavedPath = ''; $Item.SavedText = ''
        if ($Text) { $Item.ResultText = [string]$Text; $Item.HasResultText = $true }
        if ($Path -and (Test-Path -LiteralPath $Path)) { $Item.SavedPath = [string]$Path; $Item.SavedText = 'Saved as ' + $Path; $Item.HasSaved = $true }
        $Item.HasResult = [bool]($Item.HasResultText -or $Item.HasSaved)
    }
    function Read-Result($Run, [bool]$Failed) {
        $file = $Run.StatusFile + '.json'
        if ($Run.Mode -notin 'report', 'launch') { return }
        $data = try { [IO.File]::ReadAllText($file) | ConvertFrom-Json } catch { $null }
        if (-not $data) { if (-not $Failed -and $Run.Mode -eq 'report') { Set-Status $Run.Item 'fail' 'Its result could not be read' }; return }
        $path = if ($Failed) { '' } else { [string]$data.Saved }
        if ($Run.Mode -eq 'report') {
            if (-not $Failed -and -not $path -and $data.Keep -and $data.Text) { $path = Save-Report $Run.Item.Name $data.Text }
            Show-Result $Run.Item ([string]$data.Text) $path
        } elseif (-not $Failed) { Show-Result $Run.Item '' $path }
    }
    function Start-Tool($Item, [string]$Body, [bool]$Admin, [string]$Mode) {
        $runId = [guid]::NewGuid().ToString('N')
        [void][IO.Directory]::CreateDirectory($statusDir)
        $statusFile = Join-Path $(if ($Admin -or $isAdmin) { $adminStatusDir } else { $statusDir }) ($runId + '.txt')
        $script = $prelude.Replace('#TITLE#', $Item.Name.Replace("'", "''")).Replace('#STATUS#', $statusFile.Replace("'", "''")).Replace('#MODE#', $Mode).Replace('#BODY#', $Body)
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script))
        if ($encoded.Length -gt 30000) { throw 'This tool is too long to pass to PowerShell on the command line.' }
        # Process.Start, not Start-Process: it reports "No" at the Windows permission prompt as error 1223,
        # which Invoke-Tool shows as Cancelled. Start-Process hides that code.
        $info = [Diagnostics.ProcessStartInfo]::new($psExe, '-NoProfile -ExecutionPolicy Bypass -EncodedCommand ' + $encoded)
        $info.UseShellExecute = $true
        if ($Admin -and -not $isAdmin) { $info.Verb = 'runas' }
        # A report shows its result in the card, so it runs without a console window.
        if ($Mode -eq 'report') { $info.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden }
        $process = [Diagnostics.Process]::Start($info)
        $state.Runs[$runId] = @{ Item = $Item; Process = $process; ProcessId = $process.Id; StatusFile = $statusFile; Reported = $false; Mode = $Mode; Started = Get-Date; Slow = $false }
        $state.Newest[[string]$Item.Id] = $runId
        Hide-Result $Item
        $Item.Idle = $false
        Set-Status $Item 'run' ('Running' + $ellipsis)
    }
    function Invoke-Tool($Item) {
        $def = $defById[$Item.Id]
        try {
            if ($def.Launch) {
                $target = [string]$def.Launch
                if ($target -notmatch ':') { $target = Join-Path $env:SystemRoot ('System32\' + $target) }
                $info = [Diagnostics.ProcessStartInfo]::new($target, [string]$def.Arguments)
                $info.UseShellExecute = $true
                [void][Diagnostics.Process]::Start($info)
                Set-Status $Item '' ''
                return
            }
            Start-Tool $Item $def.Body ([bool]$def.Admin) ([string]$def.Mode)
        } catch {
            # 1223: the person answered No at the Windows permission prompt.
            $inner = $_.Exception
            while ($inner.InnerException) { $inner = $inner.InnerException }
            if ($inner -is [ComponentModel.Win32Exception] -and $inner.NativeErrorCode -eq 1223) { Set-Status $Item '' 'Cancelled' }
            else { Set-Status $Item 'fail' 'Could not start'; [void][Windows.MessageBox]::Show($window, $inner.Message, $appName, 'OK', 'Error') }
        }
    }
    function Start-Install([string[]]$ids) {
        if (-not $ids.Count) { return }
        $list = ($ids | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ', '
        try { Start-Tool $installTool $installBody.Replace('#IDS#', '@(' + $list + ')') $false '' }
        catch { Set-Status $installTool 'fail' 'Could not start' }
        Update-AppsBar
    }
    # One question at a time, in the WinUI ContentDialog shape. $Kind says what Continue does: 'tool' runs $Item,
    # 'install' installs the ticked apps.
    function Show-Confirm([string]$Title, [string]$Text, [string]$Kind, $Item) {
        $state.Pending = @{ Kind = $Kind; Item = $Item }
        $ui.ConfirmTitle.Text = $Title
        $ui.ConfirmText.Text = $Text
        # The smoke layer takes the mouse and the dialog keeps the keyboard (Tab cycles inside it).
        $ui.Shell.IsHitTestVisible = $false
        $state.FocusBefore = [Windows.Input.Keyboard]::FocusedElement
        $ui.Overlay.Visibility = 'Visible'
        if ([Windows.SystemParameters]::ClientAreaAnimation) {
            $ui.Dialog.RenderTransform.BeginAnimation([Windows.Media.ScaleTransform]::ScaleXProperty, (New-Motion 1.05 1 180))
            $ui.Dialog.RenderTransform.BeginAnimation([Windows.Media.ScaleTransform]::ScaleYProperty, (New-Motion 1.05 1 180))
            $ui.Overlay.BeginAnimation([Windows.UIElement]::OpacityProperty, (New-Motion 0 1 150))
        }
        [void]$ui.ConfirmCancel.Focus()
    }
    function Request-Tool($Item) {
        $def = $defById[$Item.Id]
        if ($def.Confirm) { Show-Confirm ($Item.Name + '?') $def.Confirm 'tool' $Item } else { Invoke-Tool $Item }
    }
    function Close-Confirm([bool]$Run) {
        $pending = $state.Pending
        $state.Pending = $null
        $ui.Overlay.Visibility = 'Collapsed'
        $ui.Shell.IsHitTestVisible = $true
        if ($state.FocusBefore) { try { [void]$state.FocusBefore.Focus() } catch {} }
        $state.FocusBefore = $null
        if (-not $Run -or -not $pending) { return }
        if ($pending.Kind -eq 'tool') { Invoke-Tool $pending.Item } elseif ($pending.Kind -eq 'install') { Start-Install $pending.Item }
    }
    function Update-Runs {
        foreach ($runId in @($state.Runs.Keys)) {
            $run = $state.Runs[$runId]
            # Run can be pressed again while a slow report is still going. Then only the newest run may speak for the card.
            if ($state.Newest[[string]$run.Item.Id] -ne $runId) { $run.Reported = $true }
            # If Windows will not let this process ask about an elevated one, fall back to whether its id still exists.
            $exited = try { $run.Process.HasExited } catch { -not (Get-Process -Id $run.ProcessId -ErrorAction SilentlyContinue) }
            if (-not $run.Reported -and (Test-Path -LiteralPath $run.StatusFile)) {
                $code = try { [IO.File]::ReadAllText($run.StatusFile).Trim() } catch { '' }
                # Some Windows tools only say in their own words what they found, so a green Done would promise too much.
                if ($code -eq '0' -and $run.Mode -eq 'read') { Set-Status $run.Item '' 'Finished, read its window' }
                elseif ($code -eq '0') { Set-Status $run.Item 'ok' $(if ($run.Mode -eq 'launch') { 'Opened' } else { 'Done' }) }
                elseif ($code) { Set-Status $run.Item 'fail' $(if ($run.Mode -eq 'report') { 'Failed' } else { 'Failed, see its window' }) }
                elseif ($exited) { Set-Status $run.Item 'fail' 'Its result could not be read' }
                else { continue }
                if ($code) { Read-Result $run ($code -ne '0') }
                $run.Reported = $true
                $run.Item.Idle = $true
            }
            # A report has no window to close, so a drive that never answers must not block its button for good.
            if (-not $run.Reported -and -not $exited -and $run.Mode -eq 'report' -and -not $run.Slow -and ((Get-Date) - $run.Started).TotalSeconds -gt 120) {
                $run.Slow = $true
                Set-Status $run.Item '' 'No answer after 2 minutes'
                $run.Item.Idle = $true
            }
            if ($exited) {
                if (-not $run.Reported) { Set-Status $run.Item '' 'Closed before it finished'; $run.Item.Idle = $true }
                Remove-Item -LiteralPath $run.StatusFile, ($run.StatusFile + '.json') -Force -ErrorAction SilentlyContinue
                try { $run.Process.Dispose() } catch {}
                $state.Runs.Remove($runId)
            }
        }
    }

    # ---------------------------------------------------------------- events
    $window.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler] {
        param($source, $e)
        $button = $e.OriginalSource
        $item = $button.DataContext
        if (-not $item) { return }
        if ($button.Tag -eq 'finding') {
            $kind, $target = $item.Action -split ':', 2
            if ($kind -eq 'page') {
                for ($i = 0; $i -lt $pages.Count; $i++) { if ($pages[$i].Id -eq $target) { $ui.Nav.SelectedIndex = $i } }
            } elseif ($kind -eq 'open' -and $target -like 'ms-settings:*') { Start-Process -FilePath $target }
            return
        }
        if ($button.Tag -eq 'run') { Request-Tool $item }
        elseif ($button.Tag -eq 'hide') { Hide-Result $item }
        elseif ($button.Tag -eq 'folder' -and $item.SavedPath -and (Test-Path -LiteralPath $item.SavedPath)) {
            Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe') -ArgumentList ('/select,"' + $item.SavedPath + '"')
        }
        elseif ($button.Tag -eq 'source' -and $item.SourceUrl -like 'https://*') { Start-Process -FilePath $item.SourceUrl }
    })
    $window.AddHandler([Windows.Controls.Primitives.ToggleButton]::CheckedEvent, [Windows.RoutedEventHandler] { param($source, $e) if ($e.OriginalSource -is [Windows.Controls.CheckBox]) { Update-AppsBar } })
    $window.AddHandler([Windows.Controls.Primitives.ToggleButton]::UncheckedEvent, [Windows.RoutedEventHandler] { param($source, $e) if ($e.OriginalSource -is [Windows.Controls.CheckBox]) { Update-AppsBar } })

    # Raised when the Tag of a fold or an arrow follows its card. A card that is only just being built is left alone:
    # its style already shows the right state.
    $window.AddHandler([Windows.Data.Binding]::TargetUpdatedEvent, [EventHandler[Windows.Data.DataTransferEventArgs]] {
        param($source, $e)
        $part = $e.OriginalSource
        if (-not $part.IsLoaded) { return }
        if ($part.Name -eq 'Chevron') { Start-Turn $part ([bool]$part.Tag) }
        elseif ($part.Name -like 'Fold*' -and [Windows.SystemParameters]::ClientAreaAnimation) { Start-Fold $part ([bool]$part.Tag) }
    })
    $ui.Nav.Add_SelectionChanged({
        if ($ui.Nav.SelectedIndex -lt 0) { return }
        $state.Page = $pages[$ui.Nav.SelectedIndex].Id
        if ($ui.Search.Text) { $ui.Search.Text = '' } else { Update-View }
        # Pages share their scroll area, so a new page starts at its top.
        Stop-Glide
        foreach ($view in $ui.PageOverview, $ui.PageTools, $ui.PageApps) { $view.ScrollToVerticalOffset(0) }
        Start-Entrance
    })
    $ui.Search.Add_TextChanged({
        Stop-Glide
        $ui.PageTools.ScrollToVerticalOffset(0)
        # Search is its own view. Leave every page selectable, including the one we came from.
        if ($ui.Search.Text.Trim()) {
            if ($ui.Nav.SelectedIndex -ge 0) {
                $state.BeforeSearch = $ui.Nav.SelectedIndex
                $ui.Nav.SelectedIndex = -1
            }
        } elseif ($ui.Nav.SelectedIndex -lt 0) {
            $ui.Nav.SelectedIndex = $state.BeforeSearch
            return
        }
        Update-View
    })
    $ui.ThemeToggle.Add_Click({ Switch-Theme })
    $ui.CheckAgain.Add_Click({ Start-Info })
    $ui.AppsHint.Add_Click({ for ($i = 0; $i -lt $pages.Count; $i++) { if ($pages[$i].Id -eq 'apps') { $ui.Nav.SelectedIndex = $i } } })
    $ui.ConfirmOk.Add_Click({ Close-Confirm $true })
    $ui.ConfirmCancel.Add_Click({ Close-Confirm $false })
    $ui.AppsClear.Add_Click({ foreach ($a in $appItems) { $a.Selected = $false }; Update-AppsBar })
    $ui.AppsInstall.Add_Click({
        # The list is fixed here, so Continue installs exactly what the question named.
        $ids = [string[]]@($appItems | Where-Object { $_.Selected } | ForEach-Object { $_.Id })
        $count = $ids.Count
        if (-not $count) { return }
        $title = 'Install ' + $count + ' apps?'
        if ($count -eq 1) { $title = 'Install 1 app?' }
        Show-Confirm $title 'winget downloads and installs what you ticked, and the licence terms of those apps are accepted for you. Apps that are already installed are skipped. Installers that need administrator rights ask one by one.' 'install' $ids
    })
    $ui.CopyInfo.Add_Click({
        $lines = @($appName + ' summary')
        foreach ($key in $infoLabels.Keys) { $lines += ($infoLabels[$key] + ': ' + $infoRows[$key].Value) }
        if ($ui.Drives.ItemsSource) { foreach ($d in @($ui.Drives.ItemsSource)) { $lines += ('Drive ' + $d.Name + ': ' + $d.Detail) } }
        foreach ($c in @($ui.Checks.ItemsSource)) { $lines += ('- ' + (($c.Title, $c.Text) -ne '' -join ' ')) }
        try {
            [Windows.Clipboard]::SetText(($lines -join [Environment]::NewLine))
            $ui.CopyText.Text = 'Copied'; $ui.CopyIcon.Text = [string][char]0xE73E
            $state.CopyUntil = (Get-Date).AddSeconds(1.6)
        } catch {}
    })
    foreach ($view in $ui.PageOverview, $ui.PageTools, $ui.PageApps) {
        $view.Add_GotKeyboardFocus({
            param($source, $e)
            $target = $e.NewFocus
            # Only for the keyboard: a page that moves under the mouse pointer would swallow the click.
            if ($target -is [Windows.Controls.Primitives.ButtonBase] -and [Windows.Input.InputManager]::Current.MostRecentInputDevice -is [Windows.Input.KeyboardDevice]) {
                # WPF scrolls just the control into view. Its focus ring extends another 3px.
                Stop-Glide
                $target.BringIntoView([Windows.Rect]::new(0, -4, $target.ActualWidth, $target.ActualHeight + 8))
            }
        })
        $view.Add_PreviewMouseWheel({
            param($source, $e)
            $e.Handled = $true
            # A wheel turns in steps of 120, and Windows says how many lines a step is worth (-1: a page).
            $lines = [Windows.SystemParameters]::WheelScrollLines
            $step = $(if ($lines -lt 0) { $source.ViewportHeight * 0.9 } else { $lines * 32 })
            if ($e.Delta % 120) {
                # A touchpad sends many small steps that are smooth already.
                Stop-Glide
                $source.ScrollToVerticalOffset($source.VerticalOffset - $e.Delta / 120 * $step)
            } else { Move-Page $source (-$e.Delta / 120 * $step) }
        })
    }
    $window.Add_PreviewKeyDown({
        param($source, $e)
        if ($e.Key -in 'PageDown', 'Next', 'PageUp', 'Prior' -and $ui.Overlay.Visibility -ne 'Visible' -and
            ($e.OriginalSource -isnot [Windows.Controls.TextBox] -or ($e.OriginalSource -eq $ui.Search -and [Windows.Input.Keyboard]::Modifiers -eq [Windows.Input.ModifierKeys]::None))) {
            $view = @($ui.PageOverview, $ui.PageTools, $ui.PageApps | Where-Object { $_.Visibility -eq 'Visible' })[0]
            Move-Page $view ($view.ViewportHeight * $(if ($e.Key -in 'PageDown', 'Next') { 0.9 } else { -0.9 }))
            $e.Handled = $true
            return
        }
        if ($e.Key -eq 'Escape') {
            if ($ui.Overlay.Visibility -eq 'Visible') { Close-Confirm $false; $e.Handled = $true }
            elseif ($ui.Search.Text) { $ui.Search.Text = ''; $e.Handled = $true }
        } elseif ($e.Key -eq 'F' -and [Windows.Input.Keyboard]::Modifiers -eq 'Control' -and $ui.Overlay.Visibility -ne 'Visible') {
            [void]$ui.Search.Focus(); $ui.Search.SelectAll(); $e.Handled = $true
        }
    })
    $window.Add_SourceInitialized({ Enable-Mica; Set-Theme $state.Theme })
    # An error in one button or timer tick is reported and the window stays open.
    $window.Dispatcher.add_UnhandledException({
        param($source, $e)
        # Three faults within ten seconds mean something is broken for good: let the app close with its message
        # instead of showing box after box.
        $now = Get-Date
        $state.Faults = @($state.Faults | Where-Object { $_ -gt $now.AddSeconds(-10) }) + $now
        if ($state.Faults.Count -ge 3) { return }
        $e.Handled = $true
        try { [void][Windows.MessageBox]::Show($window, ('That did not work: ' + $e.Exception.Message), $appName, 'OK', 'Warning') } catch {}
    })
    # The app picker fills its width with equal columns: as many as fit.
    $ui.PageHost.Add_SizeChanged({
        # Allow for the page margins, border and group label, then the longest app name and its box.
        $columns = [int][math]::Max(2, [math]::Min(4, [math]::Floor(($ui.PageHost.ActualWidth - 210) / 204)))
        if ($window.Resources['AppColumns'] -ne $columns) { $window.Resources['AppColumns'] = $columns }
    })

    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(250)
    $timer.Add_Tick({
        # WPF does not start a timer again after its tick has failed, so nothing in here may get out.
        try {
        if ($state.Contrast -ne (Get-Contrast)) {
            Set-Theme $state.Theme
            Update-AppsBar
        }
        $sync = $state.Info.Sync
        foreach ($key in $infoLabels.Keys) {
            $value = $sync.Data[$key]
            if ($null -eq $value) { if ($sync.Done -or $state.InfoDone) { $value = '' } else { continue } }
            if (-not $value) { $value = 'Not available' }
            if ($infoRows[$key].Value -ne $value) { $infoRows[$key].Value = [string]$value }
        }
        if ($ui.HeroDevice.Text -ne $infoRows['Device'].Value) { $ui.HeroDevice.Text = $infoRows['Device'].Value }
        if (($sync.Done -or $state.InfoDone -or $null -ne $sync.Data['Windows']) -and $ui.HeroWindows.Text -ne $infoRows['Windows'].Value) {
            $ui.HeroWindows.Text = $infoRows['Windows'].Value
        }
        # A read that hangs (it happens on PCs with a damaged WMI store) is given 45 seconds, then the page shows
        # what arrived and says what did not.
        $late = -not $sync.Done -and ((Get-Date) - $state.Info.Started).TotalSeconds -gt 45
        if (($sync.Done -or $late) -and -not $state.InfoDone) {
            $state.InfoDone = $true
            if ($sync.Done) { try { [void]$state.Info.Shell.EndInvoke($state.Info.Job) } catch {} }
            else { foreach ($key in $infoLabels.Keys) { if ($null -eq $sync.Data[$key]) { $infoRows[$key].Value = 'Not available' } } }
            try { Show-Info }
            catch {
                $failed = [System.Collections.Generic.List[object]]::new()
                $failed.Add([System.Dynamic.ExpandoObject](New-Finding 'warn' 'This PC could not be read completely.' ([string]$_.Exception.Message) '' ''))
                $ui.Checks.ItemsSource = $failed
            }
            $ui.CheckAgain.IsEnabled = $true
            $ui.CopyInfo.IsEnabled = $true
        }
        if ($state.CopyUntil -and (Get-Date) -gt $state.CopyUntil) {
            $state.CopyUntil = $null
            $ui.CopyText.Text = 'Copy summary'; $ui.CopyIcon.Text = [string][char]0xE8C8
        }
        if ($state.Runs.Count) { Update-Runs; Update-AppsBar }
        } catch {}
    })

    # On a small or strongly scaled screen the whole window has to fit, even below its usual smallest size.
    # Otherwise it is centred with its title bar above the top of the screen.
    function Set-WindowSize([Windows.Size]$Room) {
        $window.MinHeight = [math]::Min($window.MinHeight, $Room.Height)
        $window.MinWidth = [math]::Min($window.MinWidth, $Room.Width)
        $window.Height = [math]::Max($window.MinHeight, [math]::Min($window.Height, $Room.Height - 24))
        $window.Width = [math]::Max($window.MinWidth, [math]::Min($window.Width, $Room.Width - 24))
    }

    # ---------------------------------------------------------------- start
    $window.Title = $appName
    $ui.PrivilegeText.Text = if ($isAdmin) { 'Running as administrator' } else { 'Running without admin rights' }
    $ui.Privilege.ToolTip = $(if ($isAdmin) { 'Tools start with administrator rights without asking again.' } else { 'Tools with a shield on their button ask Windows for permission when you run them. A few built-in Windows tools ask on their own.' }) + [Environment]::NewLine + $appName + ' ' + $appVersion
    try { if ($native) { [void]$native::SetCurrentProcessExplicitAppUserModelID('Toolshed.App') } } catch {}
    Set-Theme (Get-SystemTheme)
    # The icon is the drawing from assets/icon, painted here in the sizes Windows asks for and packed as an .ico in
    # memory, so the title bar and the taskbar each get a sharp one. Up to 32 pixels a simpler drawing is used.
    try {
        $art = [Windows.Markup.XamlReader]::Parse(@'
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
  <DrawingGroup x:Key="Full">
    <GeometryDrawing Brush="Transparent" Geometry="M0 0H256V256H0Z"/>
    <GeometryDrawing Geometry="M35 165L48 71L44 62L55 18Q56 12 62 13L86 16Q92 17 91 23L90 67L83 75L72 165Z">
      <GeometryDrawing.Brush><LinearGradientBrush StartPoint="0.05,0.4" EndPoint="0.95,0.58"><GradientStop Color="#8D99AE" Offset="0"/><GradientStop Color="#F4F7FB" Offset="0.5"/><GradientStop Color="#7C889E" Offset="1"/></LinearGradientBrush></GeometryDrawing.Brush>
    </GeometryDrawing>
    <GeometryDrawing Brush="#FFFFFF" Geometry="M54 57L63 19L72 20L65 58Z"/>
    <GeometryDrawing Brush="#6B788F" Geometry="M48 71L83 75L90 67L44 62Z"/>
    <GeometryDrawing Geometry="M60 157L133 49Q143 33 159 28L185 20Q195 17 193 28L189 56Q187 71 176 84L106 165Z">
      <GeometryDrawing.Brush><LinearGradientBrush StartPoint="0.36,0.34" EndPoint="0.63,0.66"><GradientStop Color="#8390A6" Offset="0"/><GradientStop Color="#FFFFFF" Offset="0.3333"/><GradientStop Color="#C3CCDA" Offset="0.6667"/><GradientStop Color="#6F7C93" Offset="1"/></LinearGradientBrush></GeometryDrawing.Brush>
    </GeometryDrawing>
    <GeometryDrawing Brush="#8A96AB" Geometry="M92 154L171 77Q183 66 187 49L193 27L189 56Q187 71 176 84L106 165Z"/>
    <GeometryDrawing Brush="#7B88A0" Geometry="M113 97L145 85L138 94L106 106Z M127 78L159 66L152 75L120 87Z M99 116L131 104L124 113L92 125Z"/>
    <GeometryDrawing Geometry="M88 166L182 109L190 95L227 83Q233 81 236 87L245 106Q248 112 242 116L211 136L193 134L122 185Z">
      <GeometryDrawing.Brush><LinearGradientBrush StartPoint="0.49,0" EndPoint="0.68,0.77"><GradientStop Color="#FFD27A" Offset="0"/><GradientStop Color="#FFA938" Offset="0.5"/><GradientStop Color="#D9731A" Offset="1"/></LinearGradientBrush></GeometryDrawing.Brush>
    </GeometryDrawing>
    <GeometryDrawing Brush="#FFE7B5" Geometry="M193 98L228 87L233 96L198 108Z"/>
    <GeometryDrawing Brush="#C9640F" Geometry="M182 109L193 134L211 136L190 95Z"/>
    <GeometryDrawing Geometry="M54 142H202C225.2 142 244 160.8 244 184V185C244 208.2 225.2 227 202 227H54C30.8 227 12 208.2 12 185V184C12 160.8 30.8 142 54 142Z">
      <GeometryDrawing.Brush><LinearGradientBrush StartPoint="0,0" EndPoint="0,1"><GradientStop Color="#3A55D0" Offset="0"/><GradientStop Color="#1C2F9A" Offset="1"/></LinearGradientBrush></GeometryDrawing.Brush>
    </GeometryDrawing>
    <GeometryDrawing Geometry="M56 150H200C224.3 150 244 169.7 244 194C244 218.3 224.3 238 200 238H56C31.7 238 12 218.3 12 194C12 169.7 31.7 150 56 150Z">
      <GeometryDrawing.Brush><LinearGradientBrush StartPoint="0,0" EndPoint="0,1"><GradientStop Color="#7FB0FF" Offset="0"/><GradientStop Color="#4A78FF" Offset="0.3333"/><GradientStop Color="#3553E6" Offset="0.6667"/><GradientStop Color="#2A3CC0" Offset="1"/></LinearGradientBrush></GeometryDrawing.Brush>
    </GeometryDrawing>
    <GeometryDrawing Brush="#2438B0" Geometry="M118 189H204C207.87 189 211 192.13 211 196C211 199.87 207.87 203 204 203H118C114.13 203 111 199.87 111 196C111 192.13 114.13 189 118 189Z"/>
    <GeometryDrawing Brush="#A9C4FF" Geometry="M116 193H206C208.76 193 211 195.24 211 198C211 200.76 208.76 203 206 203H116C113.24 203 111 200.76 111 198C111 195.24 113.24 193 116 193Z"/>
    <GeometryDrawing Brush="#2438B0" Geometry="M57 173C69.7 173 80 183.3 80 196C80 208.7 69.7 219 57 219C44.3 219 34 208.7 34 196C34 183.3 44.3 173 57 173Z"/>
    <GeometryDrawing Geometry="M57 172C68.6 172 78 181.4 78 193C78 204.6 68.6 214 57 214C45.4 214 36 204.6 36 193C36 181.4 45.4 172 57 172Z">
      <GeometryDrawing.Brush><LinearGradientBrush StartPoint="0,0" EndPoint="0.32,1"><GradientStop Color="#FFFFFF" Offset="0"/><GradientStop Color="#D3E1FF" Offset="1"/></LinearGradientBrush></GeometryDrawing.Brush>
    </GeometryDrawing>
    <GeometryDrawing Brush="#4C6BEB" Geometry="M46 198L62 182C66 178 72 184 68 188L52 204C48 208 42 202 46 198Z"/>
  </DrawingGroup>
  <DrawingGroup x:Key="Small">
    <GeometryDrawing Brush="Transparent" Geometry="M0 0H256V256H0Z"/>
    <GeometryDrawing Geometry="M27 150L44 80L44 65L56 16Q57 11 63 12L92 17Q97 18 96 24L92 73L80 84L64 150Z">
      <GeometryDrawing.Brush><LinearGradientBrush StartPoint="0,0" EndPoint="0,1"><GradientStop Color="#D5DCE8" Offset="0"/><GradientStop Color="#A3AEC2" Offset="0.5"/><GradientStop Color="#7D8AA3" Offset="1"/></LinearGradientBrush></GeometryDrawing.Brush>
    </GeometryDrawing>
    <GeometryDrawing Geometry="M75 152L143 42Q143 31 156 27L187 17Q196 14 195 24L191 55Q189 69 181 78L111 160Z">
      <GeometryDrawing.Brush><LinearGradientBrush StartPoint="0,0" EndPoint="0.32,1"><GradientStop Color="#D5DCE8" Offset="0"/><GradientStop Color="#A3AEC2" Offset="0.5"/><GradientStop Color="#7D8AA3" Offset="1"/></LinearGradientBrush></GeometryDrawing.Brush>
    </GeometryDrawing>
    <GeometryDrawing Geometry="M127 153L183 105L194 90L229 81Q235 80 237 85L248 108Q250 113 245 116L215 135L194 135L161 166Z">
      <GeometryDrawing.Brush><LinearGradientBrush StartPoint="0,0" EndPoint="0.32,1"><GradientStop Color="#FFC45E" Offset="0"/><GradientStop Color="#FFA030" Offset="0.5"/><GradientStop Color="#E8801C" Offset="1"/></LinearGradientBrush></GeometryDrawing.Brush>
    </GeometryDrawing>
    <GeometryDrawing Geometry="M56 144H200C226.51 144 248 165.49 248 192C248 218.51 226.51 240 200 240H56C29.49 240 8 218.51 8 192C8 165.49 29.49 144 56 144Z">
      <GeometryDrawing.Brush><LinearGradientBrush StartPoint="0,0" EndPoint="0,1"><GradientStop Color="#6C9DFF" Offset="0"/><GradientStop Color="#3F63F5" Offset="0.5"/><GradientStop Color="#3346CF" Offset="1"/></LinearGradientBrush></GeometryDrawing.Brush>
    </GeometryDrawing>
    <GeometryDrawing Brush="#FFFFFF" Geometry="M56 170C68.15 170 78 179.85 78 192C78 204.15 68.15 214 56 214C43.85 214 34 204.15 34 192C34 179.85 43.85 170 56 170Z"/>
    <GeometryDrawing Brush="#B4C8FF" Geometry="M125 183H201C205.97 183 210 187.03 210 192C210 196.97 205.97 201 201 201H125C120.03 201 116 196.97 116 192C116 187.03 120.03 183 125 183Z"/>
  </DrawingGroup>
</ResourceDictionary>
'@)
        $sizes = 16, 20, 24, 32, 40, 48, 64
        $pictures = [System.Collections.Generic.List[byte[]]]::new()
        foreach ($size in $sizes) {
            $visual = [Windows.Media.DrawingVisual]::new()
            $paint = $visual.RenderOpen()
            $paint.PushTransform([Windows.Media.ScaleTransform]::new($size / 256, $size / 256))
            $paint.DrawDrawing($art[$(if ($size -le 32) { 'Small' } else { 'Full' })])
            $paint.Close()
            $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new($size, $size, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
            $bitmap.Render($visual)
            $png = [Windows.Media.Imaging.PngBitmapEncoder]::new()
            $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
            $buffer = [IO.MemoryStream]::new()
            $png.Save($buffer)
            $pictures.Add($buffer.ToArray())
        }
        $file = [IO.MemoryStream]::new()
        $write = [IO.BinaryWriter]::new($file)
        foreach ($n in 0, 1, $sizes.Count) { $write.Write([uint16]$n) }
        $at = 6 + 16 * $sizes.Count
        for ($i = 0; $i -lt $sizes.Count; $i++) {
            foreach ($n in $sizes[$i], $sizes[$i], 0, 0) { $write.Write([byte]$n) }
            foreach ($n in 1, 32) { $write.Write([uint16]$n) }
            foreach ($n in $pictures[$i].Length, $at) { $write.Write([uint32]$n) }
            $at += $pictures[$i].Length
        }
        foreach ($picture in $pictures) { $write.Write($picture) }
        $write.Flush()
        $file.Position = 0
        $window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create($file, 'None', 'OnLoad')
    } catch {}
    Set-WindowSize ([Windows.SystemParameters]::WorkArea.Size)
    $window.Resources['AppColumns'] = [int]3
    $ui.Nav.SelectedIndex = 0
    Update-View
    Update-AppsBar
    $timer.Start()
    try { [void]$window.ShowDialog() }
    finally {
        $timer.Stop()
        Stop-Info
    }
} catch {
    $message = 'Toolshed ran into a problem and has to close:' + [Environment]::NewLine + ($_ | Out-String)
    try { [void][Windows.MessageBox]::Show($message, 'Toolshed', 'OK', 'Error') } catch { Write-Host $message -ForegroundColor Red }
}
}

try {
    if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') { throw 'PowerShell is restricted by a security policy on this PC (Constrained Language Mode).' }
    if ($env:OS -ne 'Windows_NT') { throw 'Toolshed only runs on Windows.' }
    # The window runs in its own hidden 64-bit Windows PowerShell, so this console is free again at once. The app
    # is too long for a command line, so it travels through a file. That process reads the file once, checks it
    # is exactly what was written here (SHA-256), deletes it and runs the text from memory. A file that was
    # changed in between is never run.
    $text = $app.ToString()
    $sha = [Security.Cryptography.SHA256]::Create()
    $env:TOOLSHED_HASH = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))) -replace '-'
    $dir = Join-Path $env:TEMP 'Toolshed'
    [void](New-Item -ItemType Directory -Force -Path $dir -ErrorAction Stop)
    $env:TOOLSHED_APP = Join-Path $dir ('app-' + [guid]::NewGuid().ToString('N') + '.ps1')
    [IO.File]::WriteAllText($env:TOOLSHED_APP, $text, (New-Object Text.UTF8Encoding $false))
    # Its modules come only from folders that need administrator rights to change, for when it is started as administrator.
    $stub = '$env:PSModulePath = [Environment]::SystemDirectory + ''\WindowsPowerShell\v1.0\Modules;'' + [Environment]::GetFolderPath(''ProgramFiles'') + ''\WindowsPowerShell\Modules''; ' +
        '$t = [IO.File]::ReadAllText($env:TOOLSHED_APP); Remove-Item -LiteralPath $env:TOOLSHED_APP -Force -ErrorAction SilentlyContinue; ' +
        '$h = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($t))) -replace ''-''; ' +
        'if ($h -ne $env:TOOLSHED_HASH) { Add-Type -AssemblyName PresentationFramework; [void][Windows.MessageBox]::Show(''Toolshed did not start: its program file was changed after it was written.'', ''Toolshed''); exit 1 }; ' +
        '& ([scriptblock]::Create($t)); [Environment]::Exit(0) # Toolshed-App'
    # Exit, because a system read that hangs would otherwise keep the process alive after the window has closed.
    $exe = Join-Path $env:SystemRoot 'Sysnative\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $exe)) { $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe' }
    try { $started = Start-Process -FilePath $exe -WindowStyle Hidden -PassThru -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -Command "' + $stub + '"') }
    finally { Remove-Item Env:TOOLSHED_APP, Env:TOOLSHED_HASH -ErrorAction SilentlyContinue }
    Write-Host 'Toolshed is opening...' -ForegroundColor Cyan
    # If that process ends at once, a policy on this PC stopped it; say so instead of leaving a silent prompt.
    if ($started.WaitForExit(1500) -and $started.ExitCode) { Write-Host ('Toolshed closed again at once (code ' + $started.ExitCode + '). A security policy on this PC may block PowerShell scripts.') -ForegroundColor Red }
} catch {
    Write-Host ('Toolshed could not start: ' + $_.Exception.Message) -ForegroundColor Red
}
}
