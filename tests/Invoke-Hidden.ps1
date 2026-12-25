<#
.SYNOPSIS
    Runs a command on a separate, invisible Windows desktop and waits for it.
.DESCRIPTION
    Windows opened by the command and by everything it starts live on that desktop, so nothing appears on the
    screen you are looking at and nothing takes the keyboard focus. Used to run tests\Capture-Ui.ps1 without
    showing its windows. The command's output is written to -LogPath.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Hidden.ps1 -LogPath D:\out.txt -CommandLine 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File D:\repo\tests\Capture-Ui.ps1 -OutDir D:\shots'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$CommandLine,
    [Parameter(Mandatory = $true)][string]$LogPath,
    [int]$TimeoutSeconds = 300
)
$ErrorActionPreference = 'Stop'
Add-Type -Namespace Hidden -Name Native -MemberDefinition @'
[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
public struct STARTUPINFO {
    public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
    public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
    public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
}
[StructLayout(LayoutKind.Sequential)]
public struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern IntPtr CreateDesktop(string name, IntPtr device, IntPtr devmode, int flags, uint access, IntPtr security);
[DllImport("user32.dll", SetLastError = true)] public static extern bool CloseDesktop(IntPtr desktop);
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern bool CreateProcess(string app, System.Text.StringBuilder commandLine, IntPtr pa, IntPtr ta, bool inherit, uint flags, IntPtr env, string dir, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
[DllImport("kernel32.dll", SetLastError = true)] public static extern uint WaitForSingleObject(IntPtr handle, uint ms);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool GetExitCodeProcess(IntPtr handle, out uint code);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool TerminateProcess(IntPtr handle, uint code);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool CloseHandle(IntPtr handle);
'@
$name = 'ToolshedTest-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$desktop = [Hidden.Native]::CreateDesktop($name, [IntPtr]::Zero, [IntPtr]::Zero, 0, [uint32]0x10000000, [IntPtr]::Zero)
if ($desktop -eq [IntPtr]::Zero) { throw ('CreateDesktop failed with error ' + [Runtime.InteropServices.Marshal]::GetLastWin32Error()) }
try {
    $si = New-Object Hidden.Native+STARTUPINFO
    $si.cb = [Runtime.InteropServices.Marshal]::SizeOf($si)
    $si.lpDesktop = 'WinSta0\' + $name
    $pi = New-Object Hidden.Native+PROCESS_INFORMATION
    # cmd.exe does the redirection, so the log holds everything the command printed.
    $full = New-Object System.Text.StringBuilder ('cmd.exe /d /c "' + $CommandLine + ' > "' + $LogPath + '" 2>&1"')
    # [NullString]::Value, because PowerShell would turn a plain $null into an empty application name.
    if (-not [Hidden.Native]::CreateProcess([NullString]::Value, $full, [IntPtr]::Zero, [IntPtr]::Zero, $false, 0, [IntPtr]::Zero, [NullString]::Value, [ref]$si, [ref]$pi)) {
        throw ('CreateProcess failed with error ' + [Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
    try {
        if ([Hidden.Native]::WaitForSingleObject($pi.hProcess, [uint32]($TimeoutSeconds * 1000))) {
            [void][Hidden.Native]::TerminateProcess($pi.hProcess, 1)
            throw ('The command did not finish within ' + $TimeoutSeconds + ' seconds.')
        }
        $code = [uint32]0
        [void][Hidden.Native]::GetExitCodeProcess($pi.hProcess, [ref]$code)
    } finally {
        [void][Hidden.Native]::CloseHandle($pi.hThread)
        [void][Hidden.Native]::CloseHandle($pi.hProcess)
    }
} finally { [void][Hidden.Native]::CloseDesktop($desktop) }
exit [int]$code
