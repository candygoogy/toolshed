<#
.SYNOPSIS
    Checks how the window behaves: folding cards, scrolling, search, the theme change, small screens, a read that hangs.
.DESCRIPTION
    Runs the app's own code inside this process, like Render-Pages.ps1, with the window far outside the screen. No tool
    is started and nothing on the PC is changed. Takes about 20 seconds.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File tests\Test-Window.ps1
#>
[CmdletBinding()]
param(
    [string]$Script,
    # Behave as if Windows animations are turned off (Settings > Accessibility > Visual effects).
    [switch]$NoMotion
)
$ErrorActionPreference = 'Stop'
if (-not $Script) { $Script = Join-Path (Split-Path $PSScriptRoot -Parent) 'toolshed.ps1' }
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { throw 'Start this with powershell.exe -STA.' }

$ast = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$null, [ref]$null)
$assignment = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$app' }, $true)
if (-not $assignment) { throw 'Could not find the app block in ' + $Script }
$text = $assignment.Right.Extent.Text.Trim()
$text = $text.Substring(1, $text.Length - 2)
# The window is not opened to wait for a person, and an error is written here instead of shown in a message box.
foreach ($swap in @(
        @('try { [void]$window.ShowDialog() }', 'try { . $global:ToolshedWalk }'),
        @('try { [void][Windows.MessageBox]::Show($message, ''Toolshed'', ''OK'', ''Error'') } catch { Write-Host $message -ForegroundColor Red }', '$global:ToolshedError = $message'))) {
    if (($text.Split([string[]]@($swap[0]), [StringSplitOptions]::None)).Count -ne 2) { throw ('Not found exactly once: ' + $swap[0]) }
    $text = $text.Replace($swap[0], $swap[1])
}

if ($NoMotion) {
    $asks = '[Windows.SystemParameters]::ClientAreaAnimation'
    if (-not $text.Contains($asks)) { throw ('Not found: ' + $asks) }
    $text = $text.Replace($asks, '$false')
}

$global:ToolshedMoves = -not $NoMotion
$global:ToolshedError = ''
$global:ToolshedFailures = 0
$global:ToolshedWalk = {
    function Write-Result([bool]$Ok, [string]$What) {
        if ($Ok) { Write-Host ('ok   ' + $What) } else { $global:ToolshedFailures++; Write-Host ('FAIL ' + $What) -ForegroundColor Red }
    }
    function Wait-Ui([int]$Milliseconds) {
        $frame = New-Object Windows.Threading.DispatcherFrame
        $stop = New-Object Windows.Threading.DispatcherTimer
        $stop.Interval = [TimeSpan]::FromMilliseconds($Milliseconds)
        $stop.Add_Tick({ $stop.Stop(); $frame.Continue = $false }.GetNewClosure())
        $stop.Start()
        [Windows.Threading.Dispatcher]::PushFrame($frame)
    }
    function Get-Tool([string]$Id) { $toolItems | Where-Object { $_.Id -eq $Id } }
    function Show-Page([string]$Id) { for ($i = 0; $i -lt $pages.Count; $i++) { if ($pages[$i].Id -eq $Id) { $ui.Nav.SelectedIndex = $i } } }
    function Find-Part($Root, [string]$Name, $Item) {
        if ($Root.Name -eq $Name -and [object]::ReferenceEquals($Root.DataContext, $Item)) { return $Root }
        for ($i = 0; $i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($Root); $i++) {
            $found = Find-Part ([Windows.Media.VisualTreeHelper]::GetChild($Root, $i)) $Name $Item
            if ($found) { return $found }
        }
    }
    # Watches a value while something moves: the values seen on the way, until it has rested for a moment.
    function Watch-Move([scriptblock]$Read) {
        $seen = @(& $Read); $still = 0
        for ($i = 0; $i -lt 200 -and $still -lt 15; $i++) {
            Wait-Ui 20
            $now = & $Read
            if ($now -eq $seen[-1]) { $still++ } else { $still = 0; $seen += $now }
        }
        $seen
    }
    function Push-Wheel($View, [int]$Delta) {
        $turn = New-Object Windows.Input.MouseWheelEventArgs ([Windows.Input.Mouse]::PrimaryDevice), 0, $Delta
        $turn.RoutedEvent = [Windows.UIElement]::PreviewMouseWheelEvent
        $View.RaiseEvent($turn)
    }
    $moves = $global:ToolshedMoves -and [Windows.SystemParameters]::ClientAreaAnimation
    if (-not $moves) { Write-Host 'info Windows animations are off here: only the end states are checked' }

    $window.ShowInTaskbar = $false; $window.ShowActivated = $false
    $window.WindowStartupLocation = 'Manual'; $window.Left = -20000; $window.Top = -20000
    $window.Show()
    for ($i = 0; $i -lt 150 -and -not $state.InfoDone; $i++) { Wait-Ui 200 }
    Write-Result $state.InfoDone 'the system check finishes'

    Write-Host '== Cards'
    Show-Page 'cleanup'; Wait-Ui 400
    $card = Get-Tool 'winutil'
    $fold = Find-Part $ui.PageTools 'FoldDetails' $card
    $card.Expanded = $true
    $seen = @(Watch-Move { $fold.ActualHeight })
    # Without the slide there is no height between shut and open. A busy PC may draw only one of them.
    $full = $fold.ActualHeight
    if ($moves) { Write-Result (@($seen | Where-Object { $_ -gt 0 -and $_ -lt $full }).Count) ('a card slides open (' + $seen.Count + ' steps seen)') }
    Write-Result ($full -gt 100 -and $fold.Opacity -eq 1 -and [math]::Abs($full - $fold.Child.ActualHeight) -lt 1) 'an open card shows all of its details'
    $card.Expanded = $false
    $seen = @(Watch-Move { $fold.ActualHeight })
    if ($moves) { Write-Result (@($seen | Where-Object { $_ -gt 0 -and $_ -lt $full }).Count) ('a card slides shut (' + $seen.Count + ' steps seen)') }
    Write-Result ($fold.Visibility -eq 'Collapsed') 'a closed card hides its details'
    foreach ($i in 1..7) { $card.Expanded = -not $card.Expanded; Wait-Ui (30 * ($i % 4)) }
    Wait-Ui 500
    Write-Result ($card.Expanded -and $fold.Visibility -eq 'Visible' -and [math]::Abs($fold.ActualHeight - $full) -lt 1 -and $fold.Opacity -eq 1) 'a card clicked seven times in a row ends fully open'
    $card.Expanded = $false; Wait-Ui 400

    Write-Host '== Scrolling'
    Show-Page 'apps'; Wait-Ui 400
    $view = $ui.PageApps
    $lines = [Windows.SystemParameters]::WheelScrollLines
    $step = $(if ($lines -lt 0) { $view.ViewportHeight * 0.9 } else { $lines * 32 })
    $goal = [math]::Min($step, $view.ScrollableHeight)
    Push-Wheel $view -120
    $seen = @(Watch-Move { $view.VerticalOffset })
    if ($moves) { Write-Result (@($seen | Where-Object { $_ -gt 0 -and $_ -lt $goal }).Count -ge 3) ('one turn of the wheel glides (' + $seen.Count + ' steps seen)') }
    Write-Result ([math]::Abs($view.VerticalOffset - $goal) -lt 1) 'and stops exactly one step further'
    1..30 | ForEach-Object { Push-Wheel $view -120 }; [void](Watch-Move { $view.VerticalOffset })
    Write-Result ([math]::Abs($view.VerticalOffset - $view.ScrollableHeight) -lt 1 -and -not $glide.View) ('many turns stop at the end of the page (at ' + [int]$view.VerticalOffset + ' of ' + [int]$view.ScrollableHeight + ')')
    Push-Wheel $view 240; Wait-Ui 40; $view.ScrollToVerticalOffset(20); Wait-Ui 500
    Write-Result ([math]::Abs($view.VerticalOffset - 20) -lt 1) 'dragging the scroll bar stops the glide'
    Show-Page 'repair'; Wait-Ui 200; Show-Page 'apps'; Wait-Ui 200
    Write-Result ($view.VerticalOffset -eq 0) 'a page opens at its top'

    Write-Host '== Search'
    $ui.Search.Text = 'firefox'; Wait-Ui 100
    Write-Result ($ui.AppsHint.IsVisible -and $ui.AppsHint.Content -match 'Firefox' -and -not $ui.NoResults.IsVisible) 'searching for an app points to the Apps page'
    $ui.AppsHint.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))); Wait-Ui 100
    Write-Result ($ui.PageApps.IsVisible -and -not $ui.Search.Text) 'and takes you there'
    $ui.Search.Text = 'zzzz'; Wait-Ui 100
    Write-Result ($ui.NoResults.IsVisible -and -not $ui.AppsHint.IsVisible) 'a search without any match says so'
    $ui.Search.Text = ''; Wait-Ui 100
    Write-Result ($ui.PageApps.IsVisible -and -not $ui.AppsHint.IsVisible) 'clearing the search returns to the page'

    Write-Host '== Theme'
    $first = $state.Theme
    Switch-Theme; Wait-Ui 110; Switch-Theme
    $second = $ui.ThemeFade.Source
    Wait-Ui 130
    if ($moves) { Write-Result ($second -and [object]::ReferenceEquals($ui.ThemeFade.Source, $second)) 'a second change during the fade keeps its own fade' }
    Wait-Ui 400
    Write-Result ($state.Theme -eq $first -and -not $ui.ThemeFade.Source -and -not $ui.ThemeFade.IsVisible) 'nothing of the old theme is left over'

    Write-Host '== A read that hangs'
    $sync = [hashtable]::Synchronized(@{ Data = [hashtable]::Synchronized(@{}); Flags = [hashtable]::Synchronized(@{}); Drives = @(); Done = $false })
    $shell = [powershell]::Create().AddScript('[Threading.Thread]::Sleep(6000)')
    $state.Info = @{ Sync = $sync; Shell = $shell; Job = $shell.BeginInvoke(); Started = (Get-Date).AddSeconds(-50) }
    $state.InfoDone = $false
    Wait-Ui 600
    Write-Result ($state.InfoDone -and $ui.CheckAgain.IsEnabled) 'the page gives up waiting and offers Check again'
    $clock = [Diagnostics.Stopwatch]::StartNew(); Start-Info
    Write-Result ($clock.ElapsedMilliseconds -lt 1000) ('Check again does not freeze the window (' + $clock.ElapsedMilliseconds + ' ms)')
    for ($i = 0; $i -lt 150 -and -not $state.InfoDone; $i++) { Wait-Ui 200 }
    Write-Result ($infoRows['Windows'].Value -match 'Windows') 'and reads the PC again'

    Write-Host '== Small screens'
    foreach ($room in @(960, 492), @(911, 480), @(1280, 680), @(2560, 1392)) {
        $window.MinWidth = 900; $window.MinHeight = 560; $window.Width = 1120; $window.Height = 760
        Set-WindowSize ([Windows.Size]::new($room[0], $room[1]))
        Write-Result ($window.Width -le $room[0] -and $window.Height -le $room[1] -and $window.MinHeight -le $room[1] -and $window.Width -ge 800) ('the window fits a work area of ' + $room[0] + ' x ' + $room[1])
    }
    $window.Close()
}
& ([scriptblock]::Create($text))
if ($global:ToolshedError) { Write-Host $global:ToolshedError -ForegroundColor Red; exit 1 }
if ($global:ToolshedFailures) { Write-Host ([string]$global:ToolshedFailures + ' check(s) failed.') -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed.' -ForegroundColor Green
