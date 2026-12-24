<#
.SYNOPSIS
  Builds the app and puts everything it needs, Python included, in dist\RestoreAI.
  That folder runs on a PC without Python, Flutter or Visual Studio. Needs internet, Flutter and Visual Studio C++.
#>
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$dist = Join-Path $root 'dist\RestoreAI'
# The Python Software Foundation's own NuGet package: a complete Python that needs no installer.
$pyUrl = 'https://api.nuget.org/v3-flatcontainer/python/3.11.9/python.3.11.9.nupkg'
$pySha = '9283876d58c017e0e846f95b490da3bca0fc0a6ee1134b2870677cfb7eec3c67'
function Invoke-Checked([string]$Exe, [string[]]$ArgList) {
    & $Exe @ArgList
    if ($LASTEXITCODE -ne 0) { throw "$Exe failed with exit code $LASTEXITCODE" }
}

Push-Location (Join-Path $root 'apps\windows')
try { Invoke-Checked 'flutter' @('build', 'windows', '--release') } finally { Pop-Location }

if (Test-Path $dist) { Remove-Item $dist -Recurse -Force }
New-Item -ItemType Directory -Force $dist | Out-Null
Copy-Item (Join-Path $root 'apps\windows\build\windows\x64\runner\Release\*') $dist -Recurse
foreach ($d in 'ai_engine', 'windows_engine', 'cloud', 'database', 'models', 'scripts') { Copy-Item (Join-Path $root $d) $dist -Recurse }
Get-ChildItem $dist -Recurse -Directory -Filter '__pycache__' | Remove-Item -Recurse -Force
foreach ($d in 'README.md', 'LICENSES.md', 'CHANGELOG.md', 'docs') { Copy-Item (Join-Path $root $d) $dist -Recurse }

$work = Join-Path $root 'dist\work'
if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory -Force $work | Out-Null
$pkg = Join-Path $work 'python.zip'
Invoke-WebRequest $pyUrl -OutFile $pkg -UseBasicParsing
if ((Get-FileHash $pkg -Algorithm SHA256).Hash -ne $pySha) { throw 'The Python package does not match its checksum.' }
Expand-Archive $pkg (Join-Path $work 'python')
Copy-Item (Join-Path $work 'python\tools') (Join-Path $dist 'python') -Recurse
Invoke-Checked (Join-Path $dist 'python\python.exe') @('-m', 'pip', 'install', '--disable-pip-version-check', '--no-warn-script-location', '-r', (Join-Path $root 'windows_engine\requirements.txt'))
Remove-Item $work -Recurse -Force

# Compiled Python files that are used whatever the time of the source says. The usual ones compare that time, and the
# installer moves it by the difference between time zones, so on most PCs every start would compile everything again.
$py = Join-Path $dist 'python\python.exe'
Invoke-Checked $py (@('-m', 'compileall', '-q', '-f', '-j', '0', '--invalidation-mode', 'unchecked-hash', '-s', $dist, '-x', '[\\/](test|tests|lib2to3)[\\/]') +
    ('python\Lib', 'ai_engine', 'windows_engine', 'cloud' | ForEach-Object { Join-Path $dist $_ }))

# The Visual C++ runtime, for PCs that do not have it.
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -products * -property installationPath
$crt = Get-ChildItem (Join-Path $vs 'VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT') -Directory | Sort-Object FullName | Select-Object -Last 1
if (-not $crt) { throw 'The Visual C++ runtime files were not found in Visual Studio.' }
foreach ($to in $dist, (Join-Path $dist 'python')) { Copy-Item (Join-Path $crt.FullName '*.dll') $to -Force }

$size = (Get-ChildItem $dist -Recurse -File | Measure-Object Length -Sum).Sum / 1MB
Write-Host ("Built {0} ({1:N0} MB)" -f $dist, $size)
