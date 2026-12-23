<#
.SYNOPSIS
  Makes your private key for signing the Android app. Do this once and keep the key: Android only installs an update
  that is signed with the same key. The key and its password stay on this PC and are never put in git.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\android\create_key.ps1
#>
param([string]$Folder = (Join-Path $HOME 'RestoreAI-key'))
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$settings = Join-Path (Join-Path (Join-Path (Join-Path $root 'apps') 'android') 'android') 'key.properties'
$key = Join-Path $Folder 'restoreai.jks'
foreach ($f in $settings, $key) { if (Test-Path $f) { throw "$f exists already. It was not changed." } }
$tool = Get-Command keytool -ErrorAction SilentlyContinue | ForEach-Object { $_.Source }
if (-not $tool) {
    $tool = @("$env:JAVA_HOME\bin\keytool.exe", "$env:ProgramFiles\Android\Android Studio\jbr\bin\keytool.exe") |
        Where-Object { Test-Path $_ } | Select-Object -First 1
}
if (-not $tool) { throw 'keytool was not found. It is part of Java and Android Studio.' }
$bytes = New-Object byte[] 24
$random = [System.Security.Cryptography.RandomNumberGenerator]::Create()
$random.GetBytes($bytes)
$env:RESTOREAI_KEY_PASSWORD = [Convert]::ToBase64String($bytes) -replace '[+/=]', ''
New-Item -ItemType Directory -Force $Folder | Out-Null
try {
    # The password goes through the environment, so that it is not in the list of processes.
    $ErrorActionPreference = 'Continue'  # keytool writes its messages as errors
    & $tool -genkeypair -keystore $key -storetype PKCS12 -alias restoreai -keyalg RSA -keysize 4096 -validity 10950 -dname 'CN=RestoreAI Studio' `
        '-storepass:env' RESTOREAI_KEY_PASSWORD 2>&1 | ForEach-Object { "$_" }
    $ErrorActionPreference = 'Stop'
    if ($LASTEXITCODE -ne 0) { throw 'keytool failed.' }
    $lines = "storeFile=$($key -replace '\\', '/')", "storePassword=$env:RESTOREAI_KEY_PASSWORD", 'keyAlias=restoreai'
    [IO.File]::WriteAllLines($settings, $lines)
    Copy-Item $settings (Join-Path $Folder 'key.properties')
} finally { Remove-Item Env:RESTOREAI_KEY_PASSWORD }
Write-Host "Your key: $key"
Write-Host "Copy the folder $Folder to a safe second place, such as a USB stick. Without it you cannot update the app."
