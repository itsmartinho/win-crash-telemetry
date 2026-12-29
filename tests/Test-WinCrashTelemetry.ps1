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

# 1. nvidia-smi line parser
$gpu = Parse-NvidiaSmiLine -Line '64, 48.52, P0'
Assert-Equal $gpu.TempC '64' 'Parses GPU temperature'
Assert-Equal $gpu.PowerW '48.52' 'Parses GPU watts'
Assert-Equal $gpu.PState 'P0' 'Parses GPU P-State'
Assert-Equal (Parse-NvidiaSmiLine -Line 'not-valid') $null 'Rejects invalid nvidia-smi output'

# 2. Thermal conversion (tenths of Kelvin -> Celsius)
Assert-Equal (Convert-TenthsKelvinToCelsius -TenthsKelvin 3232) 50.1 '3232 tenths-K -> 50.1 C'
Assert-Equal (Convert-TenthsKelvinToCelsius -TenthsKelvin 0) '' '0 tenths-K returns empty'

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
