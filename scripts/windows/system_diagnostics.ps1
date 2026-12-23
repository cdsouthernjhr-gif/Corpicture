<#
.SYNOPSIS
  Reads this PC's hardware and installed tools and writes reports\hardware_report.json and .md.
  Read-only: installs nothing, needs no internet and no administrator rights.
  The report leaves out computer name, user name and serial numbers.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\windows\system_diagnostics.ps1
#>
param([string]$OutDir)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\hardware_rules.ps1')
if (-not $OutDir) { $OutDir = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'reports' }
$problems = New-Object System.Collections.ArrayList

function Try-Read([string]$What, [scriptblock]$Block) {
    # A failed probe is recorded in the report, never hidden.
    try { & $Block } catch { [void]$problems.Add("${What}: $($_.Exception.Message)"); $null }
}
function To-GB($Bytes) { [math]::Round($Bytes / 1GB, 1) }
function Hide-Home([string]$Path) {
    if ($Path -and $env:USERPROFILE) { return $Path.Replace($env:USERPROFILE, '%USERPROFILE%') }
    return $Path
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class RestoreAiNative {
    [DllImport("kernel32.dll")] public static extern bool IsProcessorFeaturePresent(uint feature);
    [DllImport("d3d12.dll")] static extern int D3D12CreateDevice(IntPtr adapter, uint level, ref Guid riid, IntPtr device);
    // A null output pointer asks only "would this work?" on the default adapter.
    public static bool SupportsD3D12(uint level) {
        Guid iid = new Guid("189819f1-1db6-4b57-be54-1821339b85f7");
        return D3D12CreateDevice(IntPtr.Zero, level, ref iid, IntPtr.Zero) >= 0;
    }
}
'@

Write-Host 'Reading hardware...'
$os = Try-Read 'Windows' { Get-CimInstance Win32_OperatingSystem }
$cv = Try-Read 'Windows version' { Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' }
$cpu = Try-Read 'CPU' { Get-CimInstance Win32_Processor }
$cpu0 = $cpu | Select-Object -First 1

$gpus = @(Try-Read 'GPU' {
    Get-CimInstance Win32_VideoController | ForEach-Object {
        [pscustomobject]@{
            name           = $_.Name
            is_intel       = ($_.Name -match 'Intel')
            driver_version = $_.DriverVersion
            driver_date    = $(if ($_.DriverDate) { $_.DriverDate.ToString('yyyy-MM-dd') })
        }
    }
})

$level = Try-Read 'Direct3D 12' {
    $levels = [ordered]@{ '12_2' = 0xc200; '12_1' = 0xc100; '12_0' = 0xc000; '11_1' = 0xb100; '11_0' = 0xb000 }
    foreach ($k in $levels.Keys) { if ([RestoreAiNative]::SupportsD3D12($levels[$k])) { return $k } }
}
$dml = Join-Path $env:SystemRoot 'System32\DirectML.dll'

$media = @{}
Try-Read 'Disk type' {
    $phys = @{}
    Get-PhysicalDisk | ForEach-Object { $phys["$($_.DeviceId)"] = "$($_.MediaType)" }
    Get-Partition | Where-Object { $_.DriveLetter } | ForEach-Object { $media["$($_.DriveLetter):"] = $phys["$($_.DiskNumber)"] }
} | Out-Null
$volumes = @(Try-Read 'Volumes' {
    Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object {
        $type = $media[$_.DeviceID]
        if (-not $type -or $type -eq 'Unspecified') { $type = 'unknown' }
        [pscustomobject]@{ drive = $_.DeviceID; type = $type; file_system = $_.FileSystem; total_gb = (To-GB $_.Size); free_gb = (To-GB $_.FreeSpace) }
    }
})

Write-Host 'Reading installed tools...'
function Get-ToolInfo([string]$Name, [string]$NeededFor, [scriptblock]$Find) {
    $r = Try-Read $Name $Find
    [pscustomobject]@{ name = $Name; found = [bool]$r; version = $r.version; path = (Hide-Home $r.path); needed_for = $NeededFor }
}
function Invoke-Version([string]$Exe, [string[]]$ArgList) {
    # Native programs may write versions to stderr, which must not become an exception.
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $out = & $Exe @ArgList 2>&1 | ForEach-Object { "$_" }; if ($LASTEXITCODE -eq 0) { return $out } }
    finally { $ErrorActionPreference = $old }
}
$pyCode = 'import sys,platform;print(platform.python_version()+chr(124)+str(sys.maxsize>2**32)+chr(124)+sys.executable)'
$pythons = @(Try-Read 'Python list' {
    $found = @()
    if (Get-Command py -ErrorAction SilentlyContinue) {
        foreach ($v in '3.11', '3.12', '3.13') { $found += Invoke-Version 'py' @("-$v", '-c', $pyCode) }
    }
    # Without Python, "python" can be a Microsoft Store shortcut; it exits with an error and is skipped.
    if (Get-Command python -ErrorAction SilentlyContinue) { $found += Invoke-Version 'python' @('-c', $pyCode) }
    $found | Where-Object { $_ -match '^\d+\.\d+\.\S+\|(True|False)\|' } | Sort-Object -Unique | ForEach-Object {
        $p = $_.Split('|')
        [pscustomobject]@{ version = $p[0]; is64bit = ($p[1] -eq 'True'); path = (Hide-Home $p[2]) }
    }
})
$tools = @(
    Get-ToolInfo 'Python 3.11-3.13 64-bit' 'Runs the AI backend. 3.11 is recommended.' {
        $p = $pythons | Where-Object { $_.is64bit -and $_.version -match '^3\.1[123]\.' } | Sort-Object version | Select-Object -First 1
        if ($p) { @{ version = $p.version; path = $p.path } }
    }
    Get-ToolInfo 'Flutter' 'Only to build the desktop app.' {
        $c = Get-Command flutter -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($c) {
            # Read the version file: running "flutter" could start a download.
            $root = Split-Path (Split-Path $c.Source)
            $json = Join-Path $root 'bin\cache\flutter.version.json'
            $txt = Join-Path $root 'version'
            $v = 'installed, version unknown'
            if (Test-Path $json) { $v = (Get-Content $json -Raw | ConvertFrom-Json).frameworkVersion }
            elseif (Test-Path $txt) { $v = (Get-Content $txt -Raw).Trim() }
            @{ version = $v; path = $c.Source }
        }
    }
    Get-ToolInfo 'Visual Studio C++ tools' 'Only to build the desktop app.' {
        $w = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
        if (Test-Path $w) {
            $i = & $w -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -format json | Out-String | ConvertFrom-Json | Select-Object -First 1
            if ($i) { @{ version = "$($i.displayName) $($i.installationVersion)"; path = $i.installationPath } }
        }
    }
    Get-ToolInfo 'FFmpeg' 'Reads and writes video. The app brings its own copy, so a separate one is not needed.' {
        $c = Get-Command ffmpeg -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($c) { @{ version = (@(Invoke-Version $c.Source @('-version'))[0]); path = $c.Source } }
    }
    Get-ToolInfo 'Git' 'Source control.' {
        $c = Get-Command git -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($c) { @{ version = (@(Invoke-Version $c.Source @('--version'))[0]); path = $c.Source } }
    }
)

$report = [pscustomobject]@{
    schema    = 1
    created   = (Get-Date).ToString('s')
    windows   = [pscustomobject]@{ edition = $os.Caption; release = $cv.DisplayVersion; build = [int]$os.BuildNumber; is64bit = [Environment]::Is64BitOperatingSystem }
    cpu       = [pscustomobject]@{
        manufacturer = $cpu0.Manufacturer; model = "$($cpu0.Name)".Trim(); intel_generation = (Get-IntelGeneration $cpu0.Name)
        physical_cores = ($cpu | Measure-Object NumberOfCores -Sum).Sum
        logical_processors = ($cpu | Measure-Object NumberOfLogicalProcessors -Sum).Sum
        max_clock_mhz = $cpu0.MaxClockSpeed
        # Old Windows builds also answer False when they do not know the AVX2 flag.
        avx2 = [RestoreAiNative]::IsProcessorFeaturePresent(40)
    }
    ram       = [pscustomobject]@{ total_gb = (To-GB ($os.TotalVisibleMemorySize * 1KB)); available_gb = (To-GB ($os.FreePhysicalMemory * 1KB)) }
    gpus      = $gpus
    directx   = [pscustomobject]@{ d3d12_feature_level = $level; system_directml_version = $(if (Test-Path $dml) { (Get-Item $dml).VersionInfo.ProductVersion }) }
    volumes   = $volumes
    tools     = $tools
    pythons   = $pythons
    checks    = @()
    problems  = @()
    phase1_ok = $false
}
$report.checks = @(Get-CompatibilityChecks $report)
$report.problems = @($problems)
$report.phase1_ok = -not ($report.checks | Where-Object { $_.status -eq 'FAIL' })

New-Item -ItemType Directory -Force $OutDir | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)
$jsonPath = Join-Path $OutDir 'hardware_report.json'
$mdPath = Join-Path $OutDir 'hardware_report.md'
[IO.File]::WriteAllText($jsonPath, ($report | ConvertTo-Json -Depth 6), $utf8)

$md = @('# RestoreAI hardware report', '', "Created: $($report.created)", '',
    "- Windows: $($report.windows.edition) $($report.windows.release) (build $($report.windows.build))",
    "- CPU: $($report.cpu.model), generation $(if ($report.cpu.intel_generation) { $report.cpu.intel_generation } else { 'unknown' }), $($report.cpu.physical_cores) cores / $($report.cpu.logical_processors) threads, AVX2: $($report.cpu.avx2)",
    "- RAM: $($report.ram.total_gb) GB total, $($report.ram.available_gb) GB available")
foreach ($g in $gpus) { $md += "- GPU: $($g.name), driver $($g.driver_version) ($($g.driver_date))" }
$md += "- Direct3D 12: $(if ($level) { "feature level $level" } else { 'not available' }); system DirectML: $($report.directx.system_directml_version)"
foreach ($v in $volumes) { $md += "- Drive $($v.drive) $($v.type), $($v.free_gb) GB free of $($v.total_gb) GB" }
$md += @('', '| Check | Result | Detail |', '|---|---|---|')
foreach ($c in $report.checks) { $md += "| $($c.name) | $($c.status) | $($c.detail) |" }
if ($problems.Count) { $md += @('', 'Could not read:', ''); foreach ($p in $problems) { $md += "- $p" } }
$md += @('', "Basic requirements met: $(if ($report.phase1_ok) { 'YES' } else { 'NO' })")
[IO.File]::WriteAllText($mdPath, ($md -join "`r`n"), $utf8)

$md | ForEach-Object { Write-Host $_ }
Write-Host "`nSaved: $jsonPath`n       $mdPath"
