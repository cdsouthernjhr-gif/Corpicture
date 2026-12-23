<#
.SYNOPSIS
  Lists what is needed to build the Android app and whether this PC has it. Changes and installs nothing.
  You do not need this to use the app: the finished APK comes from the GitHub build.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\android\check_android_environment.ps1
#>
$ErrorActionPreference = 'Continue'
$rows = New-Object System.Collections.ArrayList
function Add-Row([string]$Name, [string]$Found, [string]$Fix) {
    [void]$rows.Add([pscustomobject]@{ Name = $Name; Status = $(if ($Found) { 'OK' } else { 'MISSING' }); Found = $Found; Fix = $(if ($Found) { '' } else { $Fix }) })
}
function Get-Output([string]$Exe, [string[]]$ArgList) {
    if (-not (Get-Command $Exe -ErrorAction SilentlyContinue)) { return @() }
    return @(& $Exe @ArgList 2>&1 | ForEach-Object { "$_" })
}

$flutter = Get-Output 'flutter' @('--version') | Where-Object { $_ -match '^Flutter' } | Select-Object -First 1
Add-Row 'Flutter' $flutter 'Install Flutter 3.50.4 from https://docs.flutter.dev/get-started'
$java = Get-Output 'java' @('-version') | Where-Object { $_ -match 'version "(\d+)' } | Select-Object -First 1
if ($java -match 'version "(\d+)' -and [int]$Matches[1] -lt 17) { $java = '' }
Add-Row 'Java 17 or newer' $java 'Android Studio brings its own Java; or install Temurin 17'
$sdk = @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, (Join-Path "$env:LOCALAPPDATA" 'Android\Sdk')) |
    Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
Add-Row 'Android SDK' $sdk 'Install Android Studio from https://developer.android.com/studio'
$platform = ''; $adb = ''
if ($sdk) {
    $platform = (Get-ChildItem (Join-Path $sdk 'platforms') -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name } | Sort-Object) -join ', '
    $exe = Join-Path $sdk 'platform-tools\adb.exe'
    if (Test-Path $exe) { $adb = $exe }
}
Add-Row 'Android platform' $platform 'Open Android Studio, SDK Manager, and install the newest platform'
Add-Row 'adb (to install on a phone)' $adb 'Open Android Studio, SDK Manager, SDK Tools, Platform-Tools'
$phone = ''
if ($adb) {
    # Only the number of devices is shown, never a serial number.
    $n = @(& $adb devices 2>$null | Where-Object { $_ -match '\tdevice$' }).Count
    if ($n) { $phone = "$n connected" }
}
Add-Row 'Phone or emulator' $phone 'Optional: turn on USB debugging on the phone and connect it'
$rows | Format-Table -AutoSize -Wrap | Out-String -Width 200 | Write-Host
exit 0
