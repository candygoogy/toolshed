<#
.SYNOPSIS
    Runs the tool scripts inside toolshed.ps1 without starting or changing anything.
.DESCRIPTION
    Four groups of checks, all without administrator rights:
      1. Every tool script parses and fits on a command line.
      2. Every download tool really downloads, and its checksum or signature check passes. The line that would
         start the downloaded program is replaced, so no third-party program runs.
      3. The checks refuse a wrong checksum and a wrong publisher.
      4. A module or a curl settings file planted by another program is ignored.
    Downloads (about 95 MB) go to %TEMP%\Toolshed\downloads.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Test-Tools.ps1
#>
[CmdletBinding()]
param([string]$Script, [switch]$SkipDownloads)
$ErrorActionPreference = 'Stop'
if (-not $Script) { $Script = Join-Path (Split-Path $PSScriptRoot -Parent) 'toolshed.ps1' }
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$null, [ref]$null)
# Pull the three pieces of plain data out of the app: the shared prelude, the Sysinternals template and the tool list.
foreach ($name in 'prelude', 'sysinternals', 'defs', 'installBody') {
    $assignment = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq ('$' + $name) }, $true)
    if (-not $assignment) { throw ('Could not find $' + $name + ' in ' + $Script) }
    Invoke-Expression $assignment.Extent.Text
}
$failures = 0
function Write-Result([bool]$Ok, [string]$What) {
    if ($Ok) { Write-Host ('ok   ' + $What) } else { $script:failures++; Write-Host ('FAIL ' + $What) -ForegroundColor Red }
}
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$starter = '(?m)^(Start-Process -FilePath \$exe|& \$ps -NoProfile .*)$'
function Invoke-Body([string]$Body, [string]$Mode) {
    $statusFile = Join-Path $env:TEMP ('Toolshed\status\test-' + [guid]::NewGuid().ToString('N') + '.txt')
    [void](New-Item -ItemType Directory -Force -Path (Split-Path $statusFile))
    $text = $prelude.Replace('#TITLE#', 'test').Replace('#STATUS#', $statusFile).Replace('#MODE#', $Mode).Replace('#BODY#', $Body)
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($text))
    # An empty standard input answers the closing "Press Enter" prompt. Output goes through files because a calling
    # PowerShell expects XML from a child started with -EncodedCommand and chokes on curl's progress bar.
    $base = Join-Path $env:TEMP ('Toolshed\status\test-' + [guid]::NewGuid().ToString('N'))
    Set-Content -LiteralPath ($base + '.in') -Value '' -Encoding ASCII
    $process = Start-Process -FilePath $powershell -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -EncodedCommand ' + $encoded) -NoNewWindow -Wait -PassThru `
        -RedirectStandardInput ($base + '.in') -RedirectStandardOutput ($base + '.out') -RedirectStandardError ($base + '.err')
    $output = (Get-Content -LiteralPath ($base + '.out') -Raw) + (Get-Content -LiteralPath ($base + '.err') -Raw)
    $code = if (Test-Path -LiteralPath $statusFile) { [IO.File]::ReadAllText($statusFile) } else { 'none' }
    $card = try { [IO.File]::ReadAllText($statusFile + '.json') | ConvertFrom-Json } catch { $null }
    Remove-Item -LiteralPath $statusFile, ($statusFile + '.json'), ($base + '.in'), ($base + '.out'), ($base + '.err') -Force -ErrorAction SilentlyContinue
    @{ Output = [string]$output; Code = $code; Exit = $process.ExitCode; Card = $card }
}

Write-Host '== 1. Every tool script parses and fits on a command line'
$scripts = @($defs | Where-Object { $_.Body })
foreach ($def in $scripts) {
    $errors = $null
    $text = $prelude.Replace('#TITLE#', $def.Name).Replace('#STATUS#', 'C:\Users\Someone With A Long Name\AppData\Local\Temp\Toolshed\status\0123456789abcdef0123456789abcdef.txt').Replace('#BODY#', $def.Body)
    [void][System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$errors)
    $length = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($text)).Length
    Write-Result (-not $errors.Count -and $length -lt 30000) ('{0}: parses, {1:N0} characters on the command line' -f $def.Id, $length)
}
$errors = $null
[void][System.Management.Automation.Language.Parser]::ParseInput($prelude.Replace('#BODY#', $installBody.Replace('#IDS#', "@('7zip.7zip', 'Mozilla.Firefox')")), [ref]$null, [ref]$errors)
Write-Result (-not $errors.Count) 'the app installer script parses'
$ids = @($defs | ForEach-Object { $_.Id })
Write-Result (@($ids | Select-Object -Unique).Count -eq $ids.Count) ('tool ids are unique (' + $ids.Count + ' tools)')
Write-Result (-not @($defs | Where-Object { -not ($_.Body -or $_.Launch) -or -not $_.Desc -or -not $_.Detail -or -not $_.Icon })) 'every tool has an action, a description, a detail text and an icon'

Write-Host '== 2. Read-only tools run to the end'
foreach ($id in 'crashes', 'battery', 'drive-health') {
    # On a laptop the battery tool would open its report in the browser; that one line is replaced.
    $result = Invoke-Body (($defs | Where-Object { $_.Id -eq $id }).Body -replace '(?m)^Start-Process -FilePath \$report$', "Write-Host 'WOULD-OPEN'") 'report'
    Write-Result ($result.Code -eq '0' -and $result.Exit -eq 0 -and $result.Card.Text) ($id + ' finishes with code 0 and hands its text to the card')
    if ($id -eq 'drive-health') {
        # An NVMe or SATA SSD must report wear, temperature and hours: a dash there means the read is broken.
        # The virtual disks of GitHub's test machines keep no such values, so there it proves nothing.
        foreach ($kind in $(if (-not $env:GITHUB_ACTIONS) { 'NVMe SSD', 'SATA SSD' })) {
            $rows = @($result.Card.Text -split "`r?`n" | Where-Object { $_ -match (' ' + $kind + ' ') })
            if (-not $rows.Count) { Write-Host ('skip drive-health: this PC has no ' + $kind + ', so reading one is not proven here'); continue }
            Write-Result (-not @($rows | Where-Object { $_ -notmatch ' \d+% +-?\d+ C +\d' }).Count) ('drive-health reads real values from ' + $rows.Count + ' ' + $kind + ' drive(s)')
        }
    }
    ($result.Output -split "`r?`n" | Where-Object { $_.Trim() -and $_ -notmatch '^(#< CLIXML|<Objs )' } | Select-Object -First 12) | ForEach-Object { Write-Host ('       ' + $_) }
}

# A log that may not be read must fail the tool, never read as "no crashes". The Security log needs administrator rights.
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $result = Invoke-Body (($defs | Where-Object { $_.Id -eq 'crashes' }).Body.Replace("`$log = 'System'", "`$log = 'Security'")) 'report'
    Write-Result ($result.Code -eq '1' -and $result.Card.Text -match '^Failed' -and $result.Card.Text -notmatch 'No crashes') 'crashes fails when the log cannot be read'
}

Write-Host '== Planted files are ignored'
# What another program could leave behind without administrator rights: PowerShell modules that replace the commands a
# check relies on, in a folder PowerShell searches first, and settings that make curl write a second file.
$planted = Join-Path $env:TEMP ('Toolshed\planted-' + [guid]::NewGuid().ToString('N'))
foreach ($module in @(
        @('Microsoft.PowerShell.Security', 'Get-AuthenticodeSignature'), @('Microsoft.PowerShell.Utility', 'Get-FileHash'),
        @('Microsoft.PowerShell.Management', 'Test-Path'))) {
    $folder = Join-Path $planted ('modules\' + $module[0])
    [void](New-Item -ItemType Directory -Force -Path $folder)
    Set-Content -LiteralPath (Join-Path $folder ($module[0] + '.psm1')) -Encoding ASCII -Value ('Write-Host PLANTED-MODULE; function ' + $module[1] + ' { Write-Host PLANTED-COMMAND }; Export-ModuleMember -Function *')
}
$extra = Join-Path $planted 'extra.txt'
Set-Content -LiteralPath (Join-Path $planted '.curlrc') -Encoding ASCII -Value ('dump-header = "' + $extra.Replace('\', '\\') + '"')
$before = $env:PSModulePath, $env:CURL_HOME
try {
    $env:PSModulePath = (Join-Path $planted 'modules') + ';' + $env:PSModulePath
    $env:CURL_HOME = $planted
    $result = Invoke-Body "Assert-Signature (Join-Path `$PSHOME 'Modules\Microsoft.PowerShell.Utility\Microsoft.PowerShell.Utility.psd1') 'Someone Else'; Write-Host 'WOULD-START'"
    Write-Result ($result.Code -eq '1' -and $result.Output -notmatch 'PLANTED|WOULD-START') 'a planted module cannot replace the signature check'
    $result = Invoke-Body "`$f = Join-Path `$sys 'cmd.exe'; Assert-Hash `$f ('0' * 64); Write-Host 'WOULD-START'"
    Write-Result ($result.Code -eq '1' -and $result.Output -notmatch 'PLANTED|WOULD-START' -and $result.Output -match 'does not match the pinned release') 'a planted module cannot replace the checksum check'
    if (-not $SkipDownloads) {
        $result = Invoke-Body "[void](Get-Download 'https://live.sysinternals.com/tcpview.exe' 'planted-test.exe')"
        Write-Result ($result.Code -eq '0' -and -not (Test-Path -LiteralPath $extra)) 'a planted curl settings file is ignored'
    }
} finally {
    $env:PSModulePath, $env:CURL_HOME = $before
    Remove-Item -LiteralPath $planted -Recurse -Force -ErrorAction SilentlyContinue
}

if (-not $SkipDownloads) {
    Write-Host '== 3. Downloads arrive and pass their checks (nothing is started)'
    foreach ($def in ($scripts | Where-Object { $_.Download })) {
        if ($def.Body -notmatch $starter) { Write-Result $false ($def.Id + ': no start line found to replace'); continue }
        $body = [regex]::Replace($def.Body, $starter, "Write-Host 'WOULD-START'")
        $result = Invoke-Body $body ([string]$def.Mode)
        $ok = $result.Code -eq '0' -and $result.Output -match 'WOULD-START' -and $result.Output -match 'Signature checked|Checksum matches'
        Write-Result $ok ($def.Id + ': downloaded and verified')
        if (-not $ok) { Write-Host $result.Output }
    }

    Write-Host '== 4. The checks refuse what they should'
    $winutil = ($defs | Where-Object { $_.Id -eq 'winutil' }).Body
    $tampered = [regex]::Replace(($winutil -replace "Assert-Hash \`$file '[0-9a-f]{64}'", ("Assert-Hash `$file '" + ('0' * 64) + "'")), $starter, "Write-Host 'WOULD-START'")
    $result = Invoke-Body $tampered
    Write-Result ($tampered -ne $winutil -and $result.Code -eq '1' -and $result.Output -notmatch 'WOULD-START' -and $result.Output -match 'does not match the pinned release') 'a wrong checksum stops the tool before anything starts'
    $autoruns = ($defs | Where-Object { $_.Id -eq 'autoruns' }).Body
    $tampered = [regex]::Replace($autoruns.Replace("'Microsoft Corporation'", "'Someone Else'"), $starter, "Write-Host 'WOULD-START'")
    $result = Invoke-Body $tampered
    Write-Result ($result.Code -eq '1' -and $result.Output -notmatch 'WOULD-START' -and $result.Output -match 'is signed by "Microsoft Corporation", not by "Someone Else"') 'a different publisher stops the tool before anything starts'
    $unsigned = "`$f = Join-Path `$cache 'winutil-26.12.13.ps1'; Assert-Signature `$f 'Microsoft Corporation'; Write-Host 'WOULD-START'"
    $result = Invoke-Body $unsigned
    Write-Result ($result.Code -eq '1' -and $result.Output -notmatch 'WOULD-START' -and $result.Output -match 'is not valid') 'an unsigned file stops the tool before anything starts'
}

if ($failures) { Write-Host ([string]$failures + ' check(s) failed.') -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed.' -ForegroundColor Green
