<#
.SYNOPSIS
  Lists what is needed to run or build RestoreAI Studio and whether this PC has it. Changes and installs nothing.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\windows\check_dependencies.ps1
#>
$ErrorActionPreference = 'Continue'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$rows = New-Object System.Collections.ArrayList
function Add-Row([string]$Name, [string]$NeededFor, [bool]$Ok, [string]$Found, [string]$Fix) {
    [void]$rows.Add([pscustomobject]@{ Name = $Name; For = $NeededFor; Status = $(if ($Ok) { 'OK' } else { 'MISSING' }); Found = $Found; Fix = $(if ($Ok) { '' } else { $Fix }) })
}
function Get-FirstLine([string]$Exe, [string[]]$ArgList) {
    if (-not (Get-Command $Exe -ErrorAction SilentlyContinue)) { return '' }
    $lines = @(& $Exe @ArgList 2>&1)
    if ($LASTEXITCODE -ne 0 -or $lines.Count -eq 0) { return '' }
    return "$($lines[0])".Trim()
}

$portable = Test-Path (Join-Path $root 'python\python.exe')
if ($portable) {
    Add-Row 'Python in the app folder' 'run' $true (Get-FirstLine (Join-Path $root 'python\python.exe') @('--version')) ''
} else {
    $py = ''
    foreach ($v in '3.11', '3.12', '3.13') { if (-not $py) { $py = Get-FirstLine 'py' @("-$v", '--version') } }
    if (-not $py) { $t = Get-FirstLine 'python' @('--version'); if ($t -match '3\.1[123]\.') { $py = $t } }
    Add-Row 'Python 3.11 to 3.13' 'development' ($py -ne '') $py 'Install Python 3.11 from https://www.python.org/downloads/windows/'
    $venv = Test-Path (Join-Path $root '.venv\installed.txt')
    Add-Row 'Python packages' 'development' $venv $(if ($venv) { '.venv' }) 'Run scripts\windows\install_dependencies.ps1'
    $git = Get-FirstLine 'git' @('--version')
    Add-Row 'Git' 'build' ($git -ne '') $git 'Install Git from https://git-scm.com/'
    $flutter = Get-FirstLine 'flutter' @('--version')
    Add-Row 'Flutter' 'build' ($flutter -ne '') $flutter 'Install Flutter 3.50.4 from https://docs.flutter.dev/get-started'
    $vs = ''
    $where = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $where) {
        $vs = "$(& $where -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property displayName)"
    }
    Add-Row 'Visual Studio C++ tools' 'build' ($vs -ne '') $vs 'Install "Desktop development with C++" with the Visual Studio installer'
}
foreach ($m in 'models\manifest.json', 'models\bundled\realesr-general-x4v3.onnx') {
    Add-Row $m 'run' (Test-Path (Join-Path $root $m)) '' 'Get a complete copy of the app folder again'
}
$free = [math]::Round((New-Object System.IO.DriveInfo ([System.IO.Path]::GetPathRoot($root))).AvailableFreeSpace / 1GB, 1)
Add-Row 'Free disk space (10 GB)' 'run' ($free -ge 10) "$free GB" 'Free some space; long videos need it for temporary files'

$rows | Format-Table -AutoSize -Wrap | Out-String -Width 200 | Write-Host
if ($rows | Where-Object { $_.Status -eq 'MISSING' -and $_.For -eq 'run' }) { exit 1 }
exit 0
