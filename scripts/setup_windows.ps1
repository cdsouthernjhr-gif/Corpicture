<#
.SYNOPSIS
  Prepares this PC for developing RestoreAI Studio: checks the hardware and tools, then installs the Python packages.
  Flutter, Visual Studio and FFmpeg are only reported, never installed.
#>
param([switch]$Yes)
$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot 'hardware_report.ps1')
$report = Get-Content (Join-Path (Split-Path $PSScriptRoot -Parent) 'reports\hardware_report.json') -Raw | ConvertFrom-Json
if (-not $report.phase1_ok) { throw 'This PC does not meet the basic requirements. See the FAIL lines above.' }
& (Join-Path $PSScriptRoot 'install_dependencies.ps1') -Yes:$Yes
if ($LASTEXITCODE) { exit $LASTEXITCODE }
Write-Host 'Next: scripts\build_windows.ps1, then scripts\run_restoreai.ps1'
