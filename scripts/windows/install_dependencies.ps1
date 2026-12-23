<#
.SYNOPSIS
  Creates .venv with the Python packages the backend needs (about 160 MB). Skips the work if it is already done.
  Only for development. The portable app brings its own Python.
#>
param([switch]$Yes)
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$venv = Join-Path $root '.venv'
$py = Join-Path $venv 'Scripts\python.exe'
$req = Join-Path $root 'windows_engine\requirements.txt'
$stamp = Join-Path $venv 'installed.txt'
function Invoke-Checked([string]$Exe, [string[]]$ArgList) {
    & $Exe @ArgList
    if ($LASTEXITCODE -ne 0) { throw "$Exe failed with exit code $LASTEXITCODE" }
}
function Test-Python([string]$Exe, [string[]]$Pre) {
    if (-not (Get-Command $Exe -ErrorAction SilentlyContinue)) { return $false }
    $ErrorActionPreference = 'Continue'
    & $Exe @Pre -c 'import sys;sys.exit(0 if (3,11)<=sys.version_info[:2]<=(3,13) and sys.maxsize>2**32 else 1)' 2>&1 | Out-Null
    return ($LASTEXITCODE -eq 0)
}
if ((Test-Path $py) -and (Test-Path $stamp) -and ((Get-Content $stamp -Raw) -eq (Get-Content $req -Raw))) {
    Write-Host 'Python packages are already installed.'
    exit 0
}
$exe = $null
foreach ($v in '3.11', '3.12', '3.13') { if (Test-Python 'py' @("-$v")) { $exe = 'py'; $pre = @("-$v"); break } }
if (-not $exe -and (Test-Python 'python' @())) { $exe = 'python'; $pre = @() }
if (-not $exe) { throw 'Python 3.11, 3.12 or 3.13 (64-bit) was not found. Install Python 3.11 from https://www.python.org/downloads/windows/' }
if (-not $Yes -and (Read-Host 'Download about 160 MB of Python packages into .venv? (y/n)') -notmatch '^(y|yes)$') {
    Write-Host 'Cancelled. Nothing was installed.'
    exit 3
}
if (-not (Test-Path $py)) { Invoke-Checked $exe ($pre + @('-m', 'venv', $venv)) }
Invoke-Checked $py @('-m', 'pip', 'install', '--disable-pip-version-check', '-r', $req)
Copy-Item $req $stamp -Force
Write-Host 'Python packages installed.'
