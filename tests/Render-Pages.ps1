<#
.SYNOPSIS
    Draws every page of toolshed.ps1 to PNG files without showing anything, even with no monitor attached.
.DESCRIPTION
    Runs the app's own code inside this process, with one change: the line that opens the window and waits is
    replaced by a script that walks through the pages and renders the window's content with WPF's software
    renderer. Use it to look at the design; tests\Capture-Ui.ps1 stays the proof that the real window works.
    What the pictures do not show: the title bar and the Mica backdrop (the solid fallback colour stands in for it).
    Nothing is started except the read-only system check of the Home page.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File tests\Render-Pages.ps1 -OutDir D:\shots
#>
[CmdletBinding()]
param(
    [string]$Script,
    [Parameter(Mandatory = $true)][string]$OutDir,
    [double]$Scale = 1.5
)
$ErrorActionPreference = 'Stop'
if (-not $Script) { $Script = Join-Path (Split-Path $PSScriptRoot -Parent) 'toolshed.ps1' }
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { throw 'Start this with powershell.exe -STA.' }
[void](New-Item -ItemType Directory -Force -Path $OutDir)

$ast = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$null, [ref]$null)
$assignment = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$app' }, $true)
if (-not $assignment) { throw 'Could not find the app block in ' + $Script }
$text = $assignment.Right.Extent.Text.Trim()
$text = $text.Substring(1, $text.Length - 2)
$open = 'try { [void]$window.ShowDialog() }'
if (($text.Split([string[]]@($open), [StringSplitOptions]::None)).Count -ne 2) { throw 'The line that opens the window was not found exactly once.' }
$text = $text.Replace($open, 'try { . $global:ToolshedWalk }')
# An error is written here instead of shown in a message box that waits for a click.
$box = 'try { [void][Windows.MessageBox]::Show($message, ''Toolshed'', ''OK'', ''Error'') } catch { Write-Host $message -ForegroundColor Red }'
if (($text.Split([string[]]@($box), [StringSplitOptions]::None)).Count -ne 2) { throw 'The line that shows an error was not found exactly once.' }
$text = $text.Replace($box, '$global:ToolshedError = $message')
$global:ToolshedError = ''

$global:ToolshedShots = @{ OutDir = $OutDir; Scale = $Scale; Saved = (New-Object System.Collections.Generic.List[string]) }
# Runs inside the app's own scope (dot-sourced), so $window, $ui, $state and the app's functions are all in reach.
$global:ToolshedWalk = {
    function Wait-Ui([int]$Milliseconds) {
        $frame = New-Object Windows.Threading.DispatcherFrame
        $stop = New-Object Windows.Threading.DispatcherTimer
        $stop.Interval = [TimeSpan]::FromMilliseconds($Milliseconds)
        $stop.Add_Tick({ $stop.Stop(); $frame.Continue = $false }.GetNewClosure())
        $stop.Start()
        [Windows.Threading.Dispatcher]::PushFrame($frame)
    }
    function Save-Page([string]$Name) {
        Wait-Ui 500
        # The entrance animation is not part of a still picture.
        $ui.PageHost.BeginAnimation([Windows.UIElement]::OpacityProperty, $null)
        $ui.PageHost.RenderTransform.BeginAnimation([Windows.Media.TranslateTransform]::YProperty, $null)
        $ui.Overlay.BeginAnimation([Windows.UIElement]::OpacityProperty, $null)
        $ui.Root.UpdateLayout()
        $width = $ui.Root.ActualWidth; $height = $ui.Root.ActualHeight
        $scale = $global:ToolshedShots.Scale
        $area = New-Object Windows.Rect 0, 0, $width, $height
        $drawing = New-Object Windows.Media.DrawingVisual
        $context = $drawing.RenderOpen()
        $context.DrawRectangle((New-Brush $themes[$state.Theme].Bg), $null, $area)
        $context.Close()
        $bitmap = New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]($width * $scale)), ([int]($height * $scale)), (96 * $scale), (96 * $scale), ([Windows.Media.PixelFormats]::Pbgra32)
        # The backdrop colour first, then the window's content on top, at its real position and size.
        $bitmap.Render($drawing)
        $bitmap.Render($ui.Root)
        $encoder = New-Object Windows.Media.Imaging.PngBitmapEncoder
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
        $file = Join-Path $global:ToolshedShots.OutDir ($Name + '-' + $state.Theme + '.png')
        $stream = [IO.File]::Create($file)
        try { $encoder.Save($stream) } finally { $stream.Dispose() }
        $global:ToolshedShots.Saved.Add($file)
    }
    function Get-Tool([string]$Id) { $toolItems | Where-Object { $_.Id -eq $Id } }
    function Show-Page([string]$Id) { for ($i = 0; $i -lt $pages.Count; $i++) { if ($pages[$i].Id -eq $Id) { $ui.Nav.SelectedIndex = $i } } }

    $window.ShowInTaskbar = $false
    $window.ShowActivated = $false
    # Far away from the mouse pointer, so no control is drawn in its hover state.
    $window.WindowStartupLocation = 'Manual'; $window.Left = -20000; $window.Top = -20000
    $window.Show()
    for ($i = 0; $i -lt 150 -and -not $state.InfoDone; $i++) { Wait-Ui 200 }

    foreach ($theme in 'light', 'dark') {
        Set-Theme $theme
        Update-AppsBar
        Show-Page 'overview'; Save-Page '01-home'
        Show-Page 'repair'; Save-Page '02-repair'
        Show-Page 'cleanup'; Save-Page '03-cleanup'
        (Get-Tool 'winutil').Expanded = $true; Save-Page '04-cleanup-expanded'; (Get-Tool 'winutil').Expanded = $false
        Show-Page 'apps'
        $picked = @($appItems | Where-Object { $_.Id -in 'Mozilla.Firefox', '7zip.7zip', 'voidtools.Everything' })
        foreach ($a in $picked) { $a.Selected = $true }; Update-AppsBar
        Save-Page '05-apps'
        foreach ($a in $picked) { $a.Selected = $false }; Update-AppsBar
        Show-Page 'diagnose'; Save-Page '06-diagnose'
        # A sample result, so the picture shows the card as it looks after a run (no tool is started here).
        $sample = @('Drive                      Type     Size   Health  Wear Temp Hours Errors', '-----                      ----     ----   ------  ---- ---- ----- ------', 'Sample NVMe drive 1TB      NVMe SSD 932 GB Healthy 1%   45 C 1,234 0', 'Sample SATA drive 1TB      SATA SSD 931 GB Healthy 4%   33 C 9,876 -') -join [Environment]::NewLine
        $drive = Get-Tool 'drive-health'; $auto = Get-Tool 'autoruns'
        Show-Result $drive $sample ([Environment]::GetFolderPath('MyDocuments')); Set-Status $drive 'ok' 'Done'
        Show-Result $auto '' (Join-Path $env:SystemRoot 'explorer.exe'); Set-Status $auto 'ok' 'Opened'
        Save-Page '06b-diagnose-results'
        foreach ($t in $drive, $auto) { Hide-Result $t; Set-Status $t '' '' }
        Show-Page 'windows'; Save-Page '07-windows-tools'
        $ui.Search.Text = 'update'; Save-Page '08-search'
        $ui.Search.Text = 'zzzz'; Save-Page '09-search-empty'
        $ui.Search.Text = ''
        Show-Page 'repair'; Request-Tool (Get-Tool 'wu-reset'); Save-Page '10-confirm'; Close-Confirm $false
    }
    # The smallest size the window allows, in the last theme.
    $window.Width = $window.MinWidth; $window.Height = $window.MinHeight
    Show-Page 'cleanup'; Save-Page '11-cleanup-minimum-size'
    Show-Page 'overview'; Save-Page '12-home-minimum-size'
    $window.Close()
}
& ([scriptblock]::Create($text))
if ($global:ToolshedError) { throw $global:ToolshedError }
$global:ToolshedShots.Saved
'Rendered ' + $global:ToolshedShots.Saved.Count + ' pictures.'
