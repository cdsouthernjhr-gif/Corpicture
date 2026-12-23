<#
.SYNOPSIS
  Starts RestoreAI Studio, from the portable folder or from a local build. Needs no internet.
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = @('restoreai_studio.exe', 'dist\RestoreAI\restoreai_studio.exe', 'apps\windows\build\windows\x64\runner\Release\restoreai_studio.exe') |
    ForEach-Object { Join-Path $root $_ } | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $exe) { throw 'The app is not built yet. Run scripts\windows\build_windows.ps1 first.' }
Start-Process $exe
