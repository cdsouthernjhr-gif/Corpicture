$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\windows\lib\hardware_rules.ps1')
$script:failed = 0
function Assert-Equal($Actual, $Expected, [string]$What) {
    if ($Actual -ne $Expected) { Write-Host "FAIL $What : expected '$Expected', got '$Actual'"; $script:failed++ } else { Write-Host "ok   $What" }
}
$cpus = [ordered]@{
    'Intel(R) Core(TM) i7 CPU 860 @ 2.80GHz' = $null
    'Intel(R) Core(TM) i5-2400 CPU @ 3.10GHz' = 2
    'Intel(R) Core(TM) i5-4570 CPU @ 3.20GHz' = 4
    'Intel(R) Core(TM) i5-8250U CPU @ 1.60GHz' = 8
    'Intel(R) Core(TM) i7-10700 CPU @ 2.90GHz' = 10
    'Intel(R) Core(TM) i5-1035G1 CPU @ 1.00GHz' = 10
    '11th Gen Intel(R) Core(TM) i5-1135G7 @ 2.40GHz' = 11
    'Intel(R) Core(TM) i5-1235U' = 12
    'Intel(R) Celeron(R) N4020 CPU @ 1.10GHz' = $null
    'AMD Ryzen 5 3600 6-Core Processor' = $null
}
foreach ($c in $cpus.Keys) { Assert-Equal (Get-IntelGeneration $c) $cpus[$c] $c }

function New-Report($Build, $Ram, $Free, $Level, $Gpu = 'Intel(R) UHD Graphics 620') {
    [pscustomobject]@{
        windows = [pscustomobject]@{ build = $Build; is64bit = $true }; cpu = [pscustomobject]@{ avx2 = $true }
        ram = [pscustomobject]@{ total_gb = $Ram; available_gb = 8 }; directx = [pscustomobject]@{ d3d12_feature_level = $Level }; gpus = @([pscustomobject]@{ name = $Gpu })
        volumes = @([pscustomobject]@{ drive = 'C:'; free_gb = 5 }, [pscustomobject]@{ drive = 'D:'; free_gb = $Free }); tools = @()
    }
}
function Get-Status($Report, $Name) { (Get-CompatibilityChecks $Report | Where-Object { $_.name -eq $Name }).status }
Assert-Equal (Get-Status (New-Report 19045 15.8 200 '12_1') 'Windows') 'PASS' 'Windows 10 22H2'
Assert-Equal (Get-Status (New-Report 17763 15.8 200 '12_1') 'Windows') 'WARN' 'Windows 10 1809'
Assert-Equal (Get-Status (New-Report 9600 15.8 200 '12_1') 'Windows') 'FAIL' 'Windows 8.1'
Assert-Equal (Get-Status (New-Report 19045 7.9 200 '12_1') 'RAM total') 'WARN' '8 GB RAM'
Assert-Equal (Get-Status (New-Report 19045 15.8 200 '12_1') 'Disk space') 'PASS' 'second drive has space'
Assert-Equal (Get-Status (New-Report 19045 15.8 8 '12_1') 'Disk space') 'FAIL' 'disk nearly full'
Assert-Equal (Get-Status (New-Report 19045 15.8 200 $null) 'DirectX 12') 'WARN' 'no D3D12 is not fatal'
Assert-Equal (Get-Status (New-Report 19045 15.8 200 '12_1') 'DirectX 12') 'PASS' 'Intel GPU with D3D12'
Assert-Equal (Get-Status (New-Report 19045 15.8 200 '12_1' 'Microsoft Basic Display Adapter') 'DirectX 12') 'WARN' 'software D3D12 is not a GPU'
if ($script:failed) { exit 1 }
