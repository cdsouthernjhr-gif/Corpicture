<#
.SYNOPSIS
  Tests real AI inference on this PC: CPU first, then the Intel GPU through DirectML.
  Asks before downloading about 60 MB of Python packages into .venv-probe. The AI model
  used (5 MB) is already in the repository. Needs internet on the first run only.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\windows\verify_environment.ps1
#>
param([switch]$Yes)
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$venv = Join-Path $root '.venv-probe'
$py = Join-Path $venv 'Scripts\python.exe'
$req = Join-Path $root 'windows_engine\requirements-probe.txt'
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

$ready = (Test-Path $py) -and (Test-Path $stamp) -and ((Get-Content $stamp -Raw) -eq (Get-Content $req -Raw))
if (-not $ready) {
    $exe = $null
    foreach ($v in '3.11', '3.12', '3.13') { if (Test-Python 'py' @("-$v")) { $exe = 'py'; $pre = @("-$v"); break } }
    if (-not $exe -and (Test-Python 'python' @())) { $exe = 'python'; $pre = @() }
    if (-not $exe) {
        Write-Host 'Python 3.11, 3.12 or 3.13 (64-bit) was not found. Install Python 3.11 from https://www.python.org/downloads/windows/ and run this again.'
        exit 2
    }
    if (-not $Yes) {
        $a = Read-Host 'Download about 60 MB of Python packages into .venv-probe? (y/n)'
        if ($a -notmatch '^(y|yes)$') { Write-Host 'Cancelled. Nothing was installed.'; exit 3 }
    }
    if (-not (Test-Path $py)) { Invoke-Checked $exe ($pre + @('-m', 'venv', $venv)) }
    Invoke-Checked $py @('-m', 'pip', 'install', '--disable-pip-version-check', '-r', $req)
    Copy-Item $req $stamp -Force
}
Invoke-Checked $py @((Join-Path $root 'ai_engine\inference\probe.py'), '--out', (Join-Path $root 'reports\inference_report.json'))
