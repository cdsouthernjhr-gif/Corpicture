<#
.SYNOPSIS
  Builds the Android app: one APK for each kind of processor and one AAB, in dist\android.
  Uses your own key when scripts\android\create_key.ps1 made one, else a test key.
#>
param([switch]$OwnKey)  # stop when there is no key of your own
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$version = (Get-Content (Join-Path $root 'VERSION') -Raw).Trim()
$app = Join-Path (Join-Path $root 'apps') 'android'
$dist = Join-Path (Join-Path $root 'dist') 'android'
$own = Test-Path (Join-Path (Join-Path $app 'android') 'key.properties')
if ($OwnKey -and -not $own) { throw 'There is no key of your own. Run scripts\android\create_key.ps1 first.' }
if (-not $own) { Write-Warning 'Signed with a test key: this app is only for trying, and another build cannot update it.' }
Push-Location $app
try {
    foreach ($what in @('apk', '--release', '--split-per-abi'), @('appbundle', '--release')) {
        & flutter build @what
        if ($LASTEXITCODE -ne 0) { throw "flutter build $what failed with exit code $LASTEXITCODE" }
    }
} finally { Pop-Location }
if (Test-Path $dist) { Remove-Item $dist -Recurse -Force }
New-Item -ItemType Directory -Force $dist | Out-Null
$out = Join-Path (Join-Path (Join-Path $app 'build') 'app') 'outputs'
$mark = if ($own) { '' } else { '-test' }
foreach ($abi in 'arm64-v8a', 'armeabi-v7a', 'x86_64') {
    Copy-Item (Join-Path (Join-Path $out 'flutter-apk') "app-$abi-release.apk") (Join-Path $dist "RestoreAI-Studio-$version-$abi$mark.apk")
}
Copy-Item (Join-Path (Join-Path (Join-Path $out 'bundle') 'release') 'app-release.aab') (Join-Path $dist "RestoreAI-Studio-$version$mark.aab")
Get-ChildItem $dist | ForEach-Object { Write-Host ('{0} ({1:N0} MB)' -f $_.FullName, ($_.Length / 1MB)) }
