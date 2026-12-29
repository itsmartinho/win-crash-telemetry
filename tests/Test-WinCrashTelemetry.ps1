# Unit + finite smoke tests for win-crash-telemetry
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'TelemetryHelpers.ps1')

function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    if ($Actual -ne $Expected) {
        throw "FAIL: $Message`n  Expected: $Expected`n  Actual:   $Actual"
    }
}

# 1. nvidia-smi line parser (including [N/A] / [Not Supported] fields on Optimus/mobile GPUs)
$gpu = Parse-NvidiaSmiLine -Line '64, 48.52, P0'
Assert-Equal $gpu.TempC '64' 'Parses GPU temperature'
Assert-Equal $gpu.PowerW '48.52' 'Parses GPU watts'
Assert-Equal $gpu.PState 'P0' 'Parses GPU P-State'

$gpuNaPower = Parse-NvidiaSmiLine -Line '42, [N/A], P8'
Assert-Equal $gpuNaPower.TempC '42' 'Keeps GPU temp when power.draw is [N/A]'
Assert-Equal $gpuNaPower.PowerW '' 'Normalizes [N/A] power.draw to empty string'
Assert-Equal $gpuNaPower.PState 'P8' 'Keeps P-State when power.draw is [N/A]'

$gpuNotSup = Parse-NvidiaSmiLine -Line '51, [Not Supported], P5'
Assert-Equal $gpuNotSup.TempC '51' 'Keeps GPU temp when power.draw is [Not Supported]'
Assert-Equal $gpuNotSup.PowerW '' 'Normalizes [Not Supported] power.draw to empty string'

Assert-Equal (Parse-NvidiaSmiLine -Line '[N/A], [N/A], [N/A]') $null 'Rejects all-N/A line'
Assert-Equal (Parse-NvidiaSmiLine -Line 'not-valid') $null 'Rejects invalid nvidia-smi output'

# 2. Thermal conversion (tenths of Kelvin -> Celsius) & physical bounds
Assert-Equal (Convert-TenthsKelvinToCelsius -TenthsKelvin 3232) 50.1 '3232 tenths-K -> 50.1 C'
Assert-Equal (Convert-TenthsKelvinToCelsius -TenthsKelvin 0) '' '0 tenths-K returns empty'
Assert-Equal (Convert-TenthsKelvinToCelsius -TenthsKelvin 100) '' 'Bogus low ACPI value returns empty'
Assert-Equal (Convert-TenthsKelvinToCelsius -TenthsKelvin ([double]::NaN)) '' 'NaN returns empty'

# 2b. Locale-independent CSV formatting (comma-decimal culture must still emit dot decimals)
$origCulture = [System.Threading.Thread]::CurrentThread.CurrentCulture
try {
    [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('pt-PT')
    $csvRow = Format-TelemetryCsvLine -Timestamp '2026-01-01 00:00:00' -CpuPct 12.5 -CpuMhz 3400 -ThrmC 50.1 -FreeRamGb 8.25 -AcOnline 1
    Assert-Equal $csvRow '2026-01-01 00:00:00,12.5,3400,50.1,,,,,8.25,1,,' 'CSV formatting stays dot-decimal under pt-PT culture'
} finally {
    [System.Threading.Thread]::CurrentThread.CurrentCulture = $origCulture
}

# 2c. Validation guards for MaxBytes and LogFileName
$threwMaxBytes = $false
try { $null = Rotate-TelemetryLogIfNeeded -LogPath 'unused.csv' -MaxBytes 0 } catch [System.ArgumentOutOfRangeException] { $threwMaxBytes = $true }
Assert-Equal $threwMaxBytes $true 'Rotate-TelemetryLogIfNeeded rejects MaxBytes <= 0'

$threwBadName = $false
try {
    & (Join-Path $root 'Watch-CrashTelemetry.ps1') -LogFileName '..\escape.csv' -MaxTicks 1
} catch [System.ArgumentException] {
    $threwBadName = $true
}
Assert-Equal $threwBadName $true 'Watch-CrashTelemetry rejects path traversal in LogFileName'

# 3. 3-generation log rotation
$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("win-crash-telemetry-test-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
try {
    $log = Join-Path $tmpDir 'crash-telemetry.csv'
    $old = Join-Path $tmpDir 'crash-telemetry.old.csv'
    $old2 = Join-Path $tmpDir 'crash-telemetry.old2.csv'

    [System.IO.File]::WriteAllText($log, ('x' * 200))
    Assert-Equal (Rotate-TelemetryLogIfNeeded -LogPath $log -MaxBytes 100) $true 'Rotates active -> .old'
    Assert-Equal (Test-Path $old) $true '.old created'

    [System.IO.File]::AppendAllText($log, ('y' * 200))
    Assert-Equal (Rotate-TelemetryLogIfNeeded -LogPath $log -MaxBytes 100) $true 'Rotates .old -> .old2'
    Assert-Equal (Test-Path $old2) $true '.old2 created'

    # 4. 1-tick finite smoke run into isolated temp dir with unique mutex
    $smokeDir = Join-Path $tmpDir 'smoke'
    & (Join-Path $root 'Watch-CrashTelemetry.ps1') `
        -LogDir $smokeDir `
        -IntervalSec 1 `
        -MaxTicks 1 `
        -MutexName ("Global\WinCrashTelemetryTest_" + [Guid]::NewGuid().ToString('N'))

    $smokeCsv = Join-Path $smokeDir 'crash-telemetry.csv'
    Assert-Equal (Test-Path $smokeCsv) $true 'Smoke run created crash-telemetry.csv'
    $lines = @(Get-Content $smokeCsv)
    Assert-Equal ($lines.Count -ge 3) $true "Smoke CSV has header + BOOT_START + sample row (got $($lines.Count))"
    Assert-Equal $lines[0] (Get-TelemetryCsvHeader) 'Header matches expected schema'
    Assert-Equal ($lines[1] -match 'BOOT_START') $true 'BOOT_START marker written'
} finally {
    Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host 'PASS: All win-crash-telemetry unit and smoke tests passed'
