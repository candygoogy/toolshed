<#
.SYNOPSIS
    Starts toolshed.ps1 the way a user would, drives it through UI Automation and saves a screenshot of every page.
.DESCRIPTION
    Only tools that change nothing are started: the read-only "Recent crashes" report and the confirmation dialog
    of "Reset Windows Update", which is cancelled. No tool that needs administrator rights is run.
    Screenshots are taken with PrintWindow from the one window this script launched, never from the screen.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Capture-Ui.ps1 -OutDir D:\shots
#>
[CmdletBinding()]
param(
    [string]$Script,
    [Parameter(Mandatory = $true)][string]$OutDir,
    [switch]$KeepOpen,
    # How the app is started: from the file, or the way the one-liner does it (script text piped to Invoke-Expression)
    # in Windows PowerShell, 32-bit Windows PowerShell or PowerShell 7.
    [ValidateSet('file', 'iex', 'iex-x86', 'iex-pwsh')][string]$Launcher = 'file',
    # Give the app (not this script) a temp folder with a space, Cyrillic and CJK characters in its name: the kind
    # of path a Windows account with a non-Latin name has, and one that compilers and old tools choke on.
    [switch]$OddAppTemp,
    # Leave the window where it opens. By default it is moved off-screen at once, so a run does not light up the desk.
    [switch]$OnScreen
)
$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 leaves $PSScriptRoot empty inside the param block, so the default is set here.
if (-not $Script) { $Script = Join-Path (Split-Path $PSScriptRoot -Parent) 'toolshed.ps1' }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing
Add-Type -Namespace Shot -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
[DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hwnd, int x, int y, int w, int h, bool repaint);
[DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
[DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);
[DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
'@
[void][Shot.Native]::SetProcessDPIAware()
[void](New-Item -ItemType Directory -Force -Path $OutDir)
$results = New-Object System.Collections.Generic.List[string]
$failures = New-Object System.Collections.Generic.List[string]
function Assert-That([bool]$Condition, [string]$What) {
    if ($Condition) { $results.Add('ok   ' + $What) } else { $failures.Add($What); $results.Add('FAIL ' + $What) }
}

# How the app's own process is recognised: its command line carries this marker (see the bootstrap in toolshed.ps1).
$appMarker = 'Toolshed-App'
$started = Get-Date
$piped = "Get-Content -Raw -LiteralPath '" + $Script.Replace("'", "''") + "' | Invoke-Expression"
$ownTemp = $env:TEMP, $env:TMP
if ($OddAppTemp) {
    # Built from code points so this file stays plain ASCII.
    $appTemp = Join-Path $env:TEMP ('Toolshed test ' + [string][char]0x0418 + [char]0x0432 + [char]0x0430 + [char]0x043D + ' ' + [char]0x6E2C + [char]0x8A66)
    [void](New-Item -ItemType Directory -Force -Path $appTemp)
    $env:TEMP = $appTemp; $env:TMP = $appTemp
}
switch ($Launcher) {
    'file' { & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $Script | Out-Null }
    'iex' { & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -Command $piped | Out-Null }
    'iex-x86' { & (Join-Path $env:SystemRoot 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -Command $piped | Out-Null }
    'iex-pwsh' { & pwsh.exe -NoProfile -Command $piped | Out-Null }
}
$env:TEMP, $env:TMP = $ownTemp

# The window is looked up by its title and the id of the process this script started, through UI Automation.
# (A process's "main window" is not reliable here: on a hidden desktop it can be the console.)
function Find-AppWindow([int]$ProcessId) {
    $title = New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::NameProperty), 'Toolshed'
    $owner = New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::ProcessIdProperty), $ProcessId
    [Windows.Automation.AutomationElement]::RootElement.FindFirst([Windows.Automation.TreeScope]::Children, (New-Object Windows.Automation.AndCondition $title, $owner))
}
$app = $null
$root = $null
for ($i = 0; $i -lt 100 -and -not $root; $i++) {
    Start-Sleep -Milliseconds 200
    $candidate = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -like ('*' + $appMarker + '*') -and $_.CreationDate -ge $started.AddSeconds(-2) } |
        Sort-Object CreationDate -Descending | Select-Object -First 1
    if ($candidate) {
        $app = Get-Process -Id $candidate.ProcessId -ErrorAction SilentlyContinue
        if ($app) { $root = Find-AppWindow $app.Id }
    }
}
if (-not $root) { throw 'The Toolshed window did not appear within 20 seconds.' }
$opened = ((Get-Date) - $started).TotalSeconds
$hwnd = [IntPtr]$root.Current.NativeWindowHandle
$scale = [Shot.Native]::GetDpiForWindow($hwnd) / 96.0
if (-not $OnScreen) {
    # Past the right edge of the virtual screen (metrics 76 and 78 are its left edge and width). WPF keeps drawing there.
    $place = New-Object Shot.Native+RECT
    [void][Shot.Native]::GetWindowRect($hwnd, [ref]$place)
    $beyond = [Shot.Native]::GetSystemMetrics(76) + [Shot.Native]::GetSystemMetrics(78) + 200
    [void][Shot.Native]::MoveWindow($hwnd, $beyond, $place.Top, $place.Right - $place.Left, $place.Bottom - $place.Top, $true)
}

function Find-Element([string]$Id, [switch]$Optional) {
    $condition = New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::AutomationIdProperty), $Id
    $element = $root.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
    if (-not $element -and -not $Optional) { throw ('No element with automation id ' + $Id) }
    $element
}
function Get-Texts {
    $condition = New-Object Windows.Automation.PropertyCondition ([Windows.Automation.AutomationElement]::ControlTypeProperty), ([Windows.Automation.ControlType]::Text)
    # Only what is on screen: collapsed and hidden parts stay in the automation tree, and a text check that
    # counted them would pass without the text being visible.
    @($root.FindAll([Windows.Automation.TreeScope]::Descendants, $condition) | Where-Object { -not $_.Current.IsOffscreen } | ForEach-Object { $_.Current.Name })
}
function Invoke-Element([string]$Id) { (Find-Element $Id).GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke(); Start-Sleep -Milliseconds 350 }
function Select-Element([string]$Id) { (Find-Element $Id).GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select(); Start-Sleep -Milliseconds 650 }
function Switch-Element([string]$Id) { (Find-Element $Id).GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Toggle(); Start-Sleep -Milliseconds 350 }
function Set-Search([string]$Text) { (Find-Element 'search').GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($Text); Start-Sleep -Milliseconds 350 }
function Save-Shot([string]$Name) {
    $current = Find-AppWindow $app.Id
    if (-not $current -or [IntPtr]$current.Current.NativeWindowHandle -ne $hwnd) { throw 'The window to capture is no longer the one this script launched.' }
    $rect = New-Object Shot.Native+RECT
    [void][Shot.Native]::GetWindowRect($hwnd, [ref]$rect)
    $bitmap = New-Object Drawing.Bitmap ($rect.Right - $rect.Left), ($rect.Bottom - $rect.Top)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $hdc = $graphics.GetHdc()
    try { [void][Shot.Native]::PrintWindow($hwnd, $hdc, 2) } finally { $graphics.ReleaseHdc($hdc); $graphics.Dispose() }
    $file = Join-Path $OutDir ($Name + '.png')
    # Windows does not draw window contents on a hidden desktop. Such a picture proves nothing, so it is not kept.
    $colours = @{}
    foreach ($x in 1..12) { foreach ($y in 2..12) { $colours[$bitmap.GetPixel([int]($bitmap.Width * $x / 13), [int]($bitmap.Height * $y / 13)).ToArgb()] = $true } }
    if ($colours.Count -gt 1) { $bitmap.Save($file, [Drawing.Imaging.ImageFormat]::Png); $results.Add('shot ' + $file) }
    else { $results.Add('info blank picture, not kept: ' + $Name + ' (use Render-Pages.ps1 to look at the design)') }
    $bitmap.Dispose()
}
function Resize-Window([int]$Width, [int]$Height) {
    $rect = New-Object Shot.Native+RECT
    [void][Shot.Native]::GetWindowRect($hwnd, [ref]$rect)
    [void][Shot.Native]::MoveWindow($hwnd, $rect.Left, $rect.Top, [int]($Width * $scale), [int]($Height * $scale), $true)
    Start-Sleep -Milliseconds 400
}

try {
    if (-not (Find-Element 'theme-toggle' -Optional)) {
        $everything = $root.FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name }
        throw ('The app showed an error instead of its window: ' + ($everything -join ' | '))
    }
    $results.Add(('info started through "{2}", window appeared after {0:N1} s at {1:P0} scale' -f $opened, $scale, $Launcher))
    if ($OddAppTemp) { Assert-That (Test-Path -LiteralPath (Join-Path $appTemp 'Toolshed')) 'the app really used the temp folder with non-Latin characters' }
    # The icons the window really handed to Windows: the small one for the title bar, the large one for the taskbar.
    foreach ($kind in 0, 1) {
        $what = ('title bar', 'taskbar')[$kind]
        $given = [Shot.Native]::SendMessage($hwnd, 0x7F, [IntPtr]$kind, [IntPtr]::Zero)
        if ($given -eq [IntPtr]::Zero) { Assert-That $false ('the ' + $what + ' has an icon'); continue }
        $picture = [Drawing.Icon]::FromHandle($given).ToBitmap()
        # The pocket knife: a blue handle along the bottom, an amber tool at the right, nothing in the top right corner.
        $handle = $picture.GetPixel([int]($picture.Width * 0.38), [int]($picture.Height * 0.86))
        $driver = $picture.GetPixel([int]($picture.Width * 0.88), [int]($picture.Height * 0.42))
        $corner = $picture.GetPixel($picture.Width - 1, 0)
        Assert-That ($handle.B -gt $handle.R + 60 -and $handle.A -gt 200 -and $driver.R -gt $driver.B + 60 -and $driver.A -gt 200 -and $corner.A -lt 30) ('the ' + $what + ' shows the Toolshed icon (' + $picture.Width + ' px)')
        $picture.Save((Join-Path $OutDir ('icon-' + ('small', 'large')[$kind] + '.png')), [Drawing.Imaging.ImageFormat]::Png)
        $picture.Dispose()
    }
    # Wait for the background system check to finish.
    for ($i = 0; $i -lt 60 -and ((Get-Texts) -match '^Checking'); $i++) { Start-Sleep -Milliseconds 500 }
    $texts = Get-Texts
    Assert-That (-not ($texts -match '^Checking')) 'system check finished'
    Assert-That (-not ($texts -contains 'Not available')) 'every system fact has a value'
    Assert-That (((Find-Element 'check-again').Current.Name -eq 'Check again') -and ((Find-Element 'copy-summary').Current.Name -eq 'Copy summary')) 'the Home buttons have names for screen readers'
    $theme = (Find-Element 'theme-toggle').Current.Name
    $first = if ($theme -eq 'Light theme') { 'dark' } else { 'light' }
    $second = if ($first -eq 'dark') { 'light' } else { 'dark' }
    Save-Shot ('01-overview-' + $first)
    Invoke-Element 'check-again'
    Assert-That ([bool]((Get-Texts) -match '^Checking')) 'Check again starts a new read'
    # The button comes back once the whole read is done, a moment after the last fact has appeared.
    for ($i = 0; $i -lt 60 -and -not (Find-Element 'check-again').Current.IsEnabled; $i++) { Start-Sleep -Milliseconds 500 }
    Assert-That (-not ((Get-Texts) -match '^Checking') -and -not ((Get-Texts) -contains 'Not available') -and [bool](Find-Element 'check-again').Current.IsEnabled) 'Check again finishes with every fact filled in'

    foreach ($page in 'repair', 'cleanup', 'apps', 'diagnose', 'windows') {
        Select-Element ('nav-' + $page)
        Save-Shot ('02-' + $page + '-' + $first)
    }
    Assert-That ([bool](Find-Element 'run-devmgmt' -Optional)) 'Windows tools page lists Device Manager'

    Select-Element 'nav-cleanup'
    Assert-That (-not ((Get-Texts) -contains 'What runs')) 'a closed card does not show what runs'
    Switch-Element 'more-winutil'
    Assert-That ((Get-Texts) -contains 'What runs') 'expanding a card shows what runs'
    Save-Shot ('03-cleanup-expanded-' + $first)
    Switch-Element 'more-winutil'

    Set-Search 'update'
    $texts = Get-Texts
    Assert-That (($texts -contains 'Reset Windows Update') -and ($texts -contains 'Update all installed apps') -and -not ($texts -contains 'Drive health')) 'search finds tools across pages and hides the rest'
    Save-Shot ('04-search-' + $first)
    Assert-That (-not ((Get-Texts) -match '^Nothing matches')) 'a search with hits does not show the no-match text'
    Set-Search 'zzzz'
    Assert-That ([bool]((Get-Texts) -match '^Nothing matches')) 'search with no match explains itself'
    Save-Shot ('05-search-empty-' + $first)
    Set-Search ''
    Assert-That ((Find-Element 'nav-cleanup').GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Current.IsSelected) 'clearing search returns to the previous page'
    Set-Search 'update'
    Select-Element 'nav-cleanup'
    Assert-That (((Find-Element 'search').GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -eq '') -and
                 -not (Find-Element 'run-winutil').Current.IsOffscreen) 'the previous page can be selected directly from search results'

    Select-Element 'nav-apps'
    Switch-Element 'app-Mozilla.Firefox'
    Switch-Element 'app-7zip.7zip'
    Assert-That ((Get-Texts) -contains '2 apps selected') 'app picker counts the selection'
    Save-Shot ('06-apps-selected-' + $first)
    Invoke-Element 'apps-install'
    Assert-That (((Get-Texts) -contains 'Install 2 apps?') -and -not (Find-Element 'confirm-ok').Current.IsOffscreen) 'installing apps asks first and says how many'
    Assert-That ([bool]((Get-Texts) -match 'licence terms of those apps are accepted for you')) 'the install question says that licence terms are accepted'
    Invoke-Element 'confirm-cancel'
    Start-Sleep -Milliseconds 600
    Assert-That (-not @(Get-CimInstance Win32_Process -Filter ("ParentProcessId=" + $app.Id) | Where-Object { $_.Name -eq 'powershell.exe' }).Count) 'cancelling the install starts nothing'
    Invoke-Element 'apps-clear'
    Assert-That ((Get-Texts) -contains 'No apps selected') 'Clear empties the selection'

    Select-Element 'nav-repair'
    Invoke-Element 'run-wu-reset'
    Assert-That (((Get-Texts) -contains 'Reset Windows Update?') -and -not (Find-Element 'confirm-ok').Current.IsOffscreen) 'a risky tool asks before it runs'
    Save-Shot ('07-confirm-' + $first)
    Invoke-Element 'confirm-cancel'
    Assert-That ([bool](Find-Element 'confirm-ok').Current.IsOffscreen) 'Cancel closes the question without running'
    Start-Sleep -Milliseconds 600
    $started = @(Get-CimInstance Win32_Process -Filter ("ParentProcessId=" + $app.Id) | Where-Object { $_.Name -eq 'powershell.exe' })
    Assert-That (-not $started.Count -and -not ((Get-Texts) -match '^Running.$')) 'nothing was started after Cancel'

    # End to end through the real runner, with a tool that only reads the event log.
    Select-Element 'nav-diagnose'
    $runStart = (Get-Date).AddSeconds(-1)
    Invoke-Element 'run-crashes'
    $done = $false
    for ($i = 0; $i -lt 80 -and -not $done; $i++) { Start-Sleep -Milliseconds 500; $done = (Get-Texts) -contains 'Done' }
    Assert-That $done 'a read-only report runs and says Done'
    $shown = Find-Element 'result-crashes'
    Assert-That ($shown.Current.Name -eq 'Result for Recent crashes' -and (Find-Element 'hide-crashes').Current.Name -eq 'Hide result for Recent crashes') 'the report and its Hide button name the tool for screen readers'
    Assert-That (-not $shown.Current.IsOffscreen -and $shown.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -match 'last 30 days|event\(s\)') 'its result is shown in the card'
    $savedLine = (Find-Element 'saved-crashes').Current.Name
    $savedFile = $savedLine -replace '^Saved as '
    Assert-That ($savedLine -like 'Saved as *Recent crashes*.txt' -and (Test-Path -LiteralPath $savedFile) -and (Get-Content -LiteralPath $savedFile -Raw) -match 'last 30 days|event\(s\)') 'the card says where the report was saved, and it is there'
    # Only the file this run created is removed again, and the folder if nothing else is in it.
    if ($savedFile -like '*\Toolshed\Recent crashes*.txt' -and (Test-Path -LiteralPath $savedFile) -and (Get-Item -LiteralPath $savedFile).CreationTime -ge $runStart) {
        Remove-Item -LiteralPath $savedFile
        $folder = Split-Path $savedFile
        if (-not @(Get-ChildItem -LiteralPath $folder -Force).Count) { Remove-Item -LiteralPath $folder }
    }
    Save-Shot ('08-tool-done-' + $first)
    Start-Sleep -Milliseconds 900
    Assert-That (-not @(Get-CimInstance Win32_Process -Filter ("ParentProcessId=" + $app.Id) | Where-Object { $_.Name -eq 'powershell.exe' }).Count) 'a report leaves no process or console behind'
    Invoke-Element 'hide-crashes'
    $hidden = Find-Element 'result-crashes' -Optional
    Assert-That (-not $hidden -or $hidden.Current.IsOffscreen) 'Hide puts the result away'
    Assert-That ([bool](Find-Element 'run-crashes').Current.IsEnabled) 'the Run button is enabled again once the tool has reported'

    Invoke-Element 'theme-toggle'
    Select-Element 'nav-overview'
    Save-Shot ('09-overview-' + $second)
    foreach ($page in 'repair', 'apps') {
        Select-Element ('nav-' + $page)
        Save-Shot ('10-' + $page + '-' + $second)
    }
    Select-Element 'nav-diagnose'
    Switch-Element 'more-crashes'
    Save-Shot ('11-diagnose-expanded-' + $second)
    Switch-Element 'more-crashes'

    Resize-Window 900 560
    Select-Element 'nav-cleanup'
    Save-Shot ('12-cleanup-minimum-size-' + $second)
    Select-Element 'nav-overview'
    Save-Shot ('13-overview-minimum-size-' + $second)
} finally {
    if (-not $KeepOpen) {
        Get-CimInstance Win32_Process -Filter ("ParentProcessId=" + $app.Id) | Where-Object { $_.Name -eq 'powershell.exe' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue
    }
}
$results
if ($failures.Count) { Write-Host ([string]$failures.Count + ' check(s) failed.') -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed.' -ForegroundColor Green
