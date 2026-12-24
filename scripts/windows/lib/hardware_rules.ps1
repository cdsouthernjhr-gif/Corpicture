# Pure functions used by system_diagnostics.ps1. No system access, so they can be tested alone.
# Keep this file ASCII: Windows PowerShell 5.1 misreads UTF-8 files without a BOM.

function Get-IntelGeneration([string]$CpuName) {
    # Returns the Core generation number, or $null when the name does not say it.
    if ($CpuName -match '(\d{1,2})(st|nd|rd|th) Gen') { return [int]$Matches[1] }
    if ($CpuName -match '\bi[3579]-(\d{3,5})([A-Z]\w*)?') {
        $digits = $Matches[1]
        $suffix = $Matches[2]
        if ($digits.Length -eq 3) { return 1 }
        if ($digits.Length -eq 5) { return [int]$digits.Substring(0, 2) }
        # Four digits: 1035G1, 1135G7, 1235U are 10th gen and later; 8250U is 8th.
        if ($digits[0] -eq '1' -and $suffix) { return [int]$digits.Substring(0, 2) }
        return [int]$digits.Substring(0, 1)
    }
    return $null
}

function New-Check([string]$Name, [string]$Status, [string]$Detail) {
    [pscustomobject]@{ name = $Name; status = $Status; detail = $Detail }
}

function Get-CompatibilityChecks($Report) {
    # PASS / WARN / FAIL. Only a FAIL blocks Phase 1.
    $checks = @()
    $build = [int]$Report.windows.build
    if ($Report.windows.is64bit -and $build -ge 18362) { $checks += New-Check 'Windows' 'PASS' "64-bit, build $build" }
    elseif ($Report.windows.is64bit -and $build -ge 17763) { $checks += New-Check 'Windows' 'WARN' "build $build is older than 1903: CPU only, no DirectML" }
    else { $checks += New-Check 'Windows' 'FAIL' "needs 64-bit Windows 10 1809 or newer, found build $build" }

    $ram = [double]$Report.ram.total_gb
    if ($ram -ge 14) { $checks += New-Check 'RAM total' 'PASS' "$ram GB" }
    elseif ($ram -ge 7) { $checks += New-Check 'RAM total' 'WARN' "$ram GB: LITE profile only" }
    else { $checks += New-Check 'RAM total' 'FAIL' "$ram GB" }

    if ([double]$Report.ram.available_gb -ge 6) { $checks += New-Check 'RAM available now' 'PASS' "$($Report.ram.available_gb) GB" }
    else { $checks += New-Check 'RAM available now' 'WARN' "$($Report.ram.available_gb) GB free: close other programs before restoring" }

    if ($Report.cpu.avx2 -eq $true) { $checks += New-Check 'CPU AVX2' 'PASS' 'supported' }
    else { $checks += New-Check 'CPU AVX2' 'WARN' 'not reported: AI will be much slower on CPU' }

    $best = $Report.volumes | Sort-Object free_gb -Descending | Select-Object -First 1
    if ($best -and $best.free_gb -ge 50) { $checks += New-Check 'Disk space' 'PASS' "$($best.free_gb) GB free on $($best.drive)" }
    elseif ($best -and $best.free_gb -ge 15) { $checks += New-Check 'Disk space' 'WARN' "$($best.free_gb) GB free on $($best.drive) (enough for photo and audio, tight for video)" }
    else { $checks += New-Check 'Disk space' 'FAIL' 'needs at least 15 GB free on one drive' }

    # Windows can emulate Direct3D 12 in software, so a real GPU must be present too.
    $realGpu = @($Report.gpus | Where-Object { $_.name -and $_.name -notmatch '^Microsoft' }).Count -gt 0
    if ($Report.directx.d3d12_feature_level -and $realGpu) { $checks += New-Check 'DirectX 12' 'PASS' "feature level $($Report.directx.d3d12_feature_level); run verify_environment.ps1 to test DirectML" }
    else { $checks += New-Check 'DirectX 12' 'WARN' 'no GPU with Direct3D 12: CPU only' }

    foreach ($t in $Report.tools) {
        if ($t.found) { $checks += New-Check $t.name 'PASS' $t.version }
        else { $checks += New-Check $t.name 'WARN' "not found. $($t.needed_for)" }
    }
    return $checks
}
