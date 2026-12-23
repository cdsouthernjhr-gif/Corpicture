<#
.SYNOPSIS
  Makes the installer dist\RestoreAI-Studio-<version>-Setup.exe from dist\RestoreAI. Run build_windows.ps1 first.
  Needs Inno Setup 6, a free program: winget install JRSoftware.InnoSetup
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$version = (Get-Content (Join-Path $root 'VERSION') -Raw).Trim()
if (-not (Test-Path (Join-Path $root 'dist\RestoreAI\restoreai_studio.exe'))) { throw 'Run scripts\windows\build_windows.ps1 first.' }
$iscc = @("${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe", "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe") |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw 'Inno Setup 6 was not found. Install it with: winget install JRSoftware.InnoSetup' }
& $iscc /Qp "/DVersion=$version" (Join-Path $PSScriptRoot 'installer.iss')
if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed with exit code $LASTEXITCODE" }
$setup = Get-Item (Join-Path $root "dist\RestoreAI-Studio-$version-Setup.exe")
Write-Host ('Built {0} ({1:N0} MB)' -f $setup.FullName, ($setup.Length / 1MB))
