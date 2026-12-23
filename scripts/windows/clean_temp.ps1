<#
.SYNOPSIS
  Deletes temporary files that no unfinished job needs. Close RestoreAI Studio first.
  Photos and results are never touched.
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$py = @('python\python.exe', '.venv\Scripts\python.exe') | ForEach-Object { Join-Path $root $_ } |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $py) { throw 'Python is not set up. Run scripts\windows\setup_environment.ps1 first.' }
Push-Location $root
try { & $py -m windows_engine.api.server --clean-temp } finally { Pop-Location }
exit $LASTEXITCODE
