# Installs the finished installer like a user, starts the app, installs again over the running app, and removes it.
$ErrorActionPreference = 'Stop'
$version = (Get-Content VERSION -Raw).Trim()
$setup = Resolve-Path "dist\RestoreAI-Studio-$version-Setup.exe"
$target = Join-Path $env:TEMP "Program $([char]0xE9)\RestoreAI Studio"  # a space and an accent
$entry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{7D0B5C1E-3B0F-4E61-9C0B-5A8E0F6B21D4}_is1'
$link = Join-Path ([Environment]::GetFolderPath('Programs')) 'RestoreAI Studio.lnk'
$data = Join-Path $env:LOCALAPPDATA 'RestoreAI'
function Invoke-Setup([string]$File, [string[]]$More) {
    $p = Start-Process $File (@('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') + $More) -PassThru
    if (-not $p.WaitForExit(300000)) { $p.Kill(); throw "$File did not end within 5 minutes." }
    if ($p.ExitCode -ne 0) { throw "$File ended with code $($p.ExitCode)" }
}
# The compiled Python files must be used, also where the clock is not that of the PC that built them.
function Test-Compiled {
    Push-Location $target
    $env:PYTHONDONTWRITEBYTECODE = '1'
    $ErrorActionPreference = 'Continue'
    $time = Measure-Command { $script:lines = & '.\python\python.exe' -v -c 'import windows_engine.api.server' 2>&1 | ForEach-Object { "$_" } }
    $code = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    Remove-Item Env:PYTHONDONTWRITEBYTECODE
    Pop-Location
    if ($code -ne 0) { throw "The engine cannot be loaded: $($lines | Select-Object -Last 5)" }
    $good = @($lines -match "^# code object from '.*\.pyc'")
    $bad = @($lines -match '^# code object from [^'']*\.py$')
    if ($bad.Count -or $good.Count -lt 300) { throw "$($bad.Count) files are compiled at every start, $($good.Count) are not: $($bad | Select-Object -First 3)" }
    Write-Host ('{0} compiled files used, engine loaded in {1:N1} s' -f $good.Count, $time.TotalSeconds)
}
function Get-Backend { Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object { $_.ExecutablePath -like "$target\*" } }

$log = Join-Path $env:TEMP 'setup.log'
$zone = (Get-TimeZone).Id
Set-TimeZone -Id 'Singapore Standard Time'
$time = Measure-Command { Invoke-Setup $setup @('/CURRENTUSER', "/DIR=`"$target`"", "/LOG=`"$log`"") }
Write-Host ('Installed in {0:N0} s: {1:N0} MB' -f $time.TotalSeconds, ((Get-ChildItem $target -Recurse -File | Measure-Object Length -Sum).Sum / 1MB))
if ((Get-ItemProperty $entry).DisplayVersion -ne $version) { throw 'Windows shows another version.' }
if (-not (Test-Path $link)) { throw 'The Start menu has no entry.' }
$shown = (Get-Item "$target\restoreai_studio.exe").VersionInfo
if ($shown.ProductName -ne 'RestoreAI Studio' -or $shown.ProductVersion -notlike "$version*") { throw "The program says $($shown.ProductName) $($shown.ProductVersion)" }
Test-Compiled
& (Join-Path $PSScriptRoot 'app_smoke.ps1') -Exe "$target\restoreai_studio.exe"

# An update while the app is open, with the user's real data folder.
Remove-Item Env:RESTOREAI_DATA -ErrorAction SilentlyContinue
$app = Start-Process "$target\restoreai_studio.exe" -PassThru
for ($i = 0; $i -lt 60 -and -not (Test-Path "$data\restoreai.db"); $i++) { Start-Sleep 1 }
if (-not (Test-Path "$data\restoreai.db")) { throw 'The app made no database.' }
Set-Content "$target\ai_engine\old_module.py" 'left over from an older version'
Set-Content "$data\mine.txt" 'keep me'
Invoke-Setup $setup @('/CURRENTUSER')
if (Test-Path "$target\ai_engine\old_module.py") { throw 'An old program file is still there.' }
Start-Sleep 5
if (-not $app.HasExited) { throw 'The old app is still open.' }
if (Get-Backend) { throw 'The old engine is still running.' }
Write-Host 'Updated while the app was open.'
& (Join-Path $PSScriptRoot 'app_smoke.ps1') -Exe "$target\restoreai_studio.exe"
Remove-Item Env:RESTOREAI_DATA -ErrorAction SilentlyContinue

Invoke-Setup "$target\unins000.exe" @()
for ($i = 0; $i -lt 30 -and (Test-Path "$target\restoreai_studio.exe"); $i++) { Start-Sleep 1 }  # it ends in a copy of itself
Start-Sleep 3
if (Test-Path $target) { throw "Files are left: $((Get-ChildItem $target -Recurse -File | Select-Object -First 5).FullName)" }
if ((Test-Path $entry) -or (Test-Path $link)) { throw 'Windows still lists the app.' }
if ((Get-Content "$data\mine.txt") -ne 'keep me' -or -not (Test-Path "$data\restoreai.db")) { throw 'The data of the user is gone.' }
Set-TimeZone -Id $zone
Write-Host 'Removed. The projects of the user were kept.'
