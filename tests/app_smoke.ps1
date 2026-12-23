# Starts the built app like a user would, checks that its backend works, then closes it.
param([string]$Exe = 'dist\RestoreAI\restoreai_studio.exe')
$ErrorActionPreference = 'Stop'
$env:RESTOREAI_DATA = Join-Path $env:TEMP "restoreai-smoke-$PID"
$py = Join-Path (Split-Path (Resolve-Path $Exe)) 'python\python.exe'
$db = Join-Path $env:RESTOREAI_DATA 'restoreai.db'
$app = Start-Process $Exe -PassThru
$query = "import sqlite3,json,sys;r=sqlite3.connect(sys.argv[1]).execute('select report,inference from hardware_profiles').fetchone();print('READY '+json.loads(r[0])['cpu']['model']+' / '+json.loads(r[1])['selected'] if r else 'WAIT')"
$answer = ''
for ($i = 0; $i -lt 60 -and $answer -notmatch '^READY'; $i++) {
    Start-Sleep 2
    if ($app.HasExited) { throw "The app closed with code $($app.ExitCode)" }
    if (Test-Path $db) { $answer = & $py -c $query $db }
}
Start-Sleep 3
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$img = New-Object System.Drawing.Bitmap $b.Width, $b.Height
[System.Drawing.Graphics]::FromImage($img).CopyFromScreen(0, 0, 0, 0, $img.Size)
New-Item -ItemType Directory -Force reports | Out-Null
$img.Save((Join-Path (Resolve-Path reports) 'app.png'))
if ($answer -notmatch '^READY') { Stop-Process -Id $app.Id -Force; throw 'The hardware check did not finish within 2 minutes. See the app-screenshot artifact.' }
Write-Host $answer
Stop-Process -Id $app.Id -Force   # the hardest case: the app has no chance to clean up
Start-Sleep 6
$left = Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object { $_.CommandLine -match 'windows_engine|ai_engine' }
if ($left) { throw "The backend is still running: $($left.CommandLine)" }
Write-Host 'The backend stopped with the app.'
