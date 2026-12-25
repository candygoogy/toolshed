# Builds site/dist: the page from site/public, the headers, and the script people run.
# The script is copied byte for byte, so what the address serves is what the repository shows.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$dist = Join-Path $PSScriptRoot 'dist'
$script = Join-Path $root 'toolshed.ps1'
$errors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($script, [ref]$null, [ref]$errors)
if ($errors.Count) { throw ('toolshed.ps1 does not parse: ' + $errors[0].Message) }
if ([IO.File]::ReadAllBytes($script) | Where-Object { $_ -gt 127 } | Select-Object -First 1) { throw 'toolshed.ps1 must stay plain ASCII.' }
if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'public\index.html'))) { throw 'site/public/index.html is missing.' }
if (Test-Path -LiteralPath $dist) { Remove-Item -LiteralPath $dist -Recurse -Force }
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'public') -Destination $dist -Recurse
Copy-Item -LiteralPath (Join-Path $PSScriptRoot '_headers') -Destination $dist
Copy-Item -LiteralPath $script -Destination $dist
if ((Get-FileHash -LiteralPath (Join-Path $dist 'toolshed.ps1')).Hash -ne (Get-FileHash -LiteralPath $script).Hash) { throw 'The copy of toolshed.ps1 differs.' }
'site/dist is ready. toolshed.ps1 SHA-256: ' + (Get-FileHash -LiteralPath $script).Hash.ToLower()
