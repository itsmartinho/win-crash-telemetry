# TelemetryHelpers.ps1
# Pure, testable helpers for win-crash-telemetry (CSV formatting, nvidia-smi line parsing,
# thermal conversion, and 3-generation log rotation).

$script:TelemetryHeader = 'Timestamp,CPU_Pct,CPU_MHz,THRM0_C,GPU_C,GPU_W,GPU_PState,NVMe_C,FreeRAM_GB,AC_Online,Batt_Pct,Batt_mV'

function Get-TelemetryCsvHeader {
    return $script:TelemetryHeader
}

function Parse-NvidiaSmiLine {
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Line)
    if ([string]::IsNullOrWhiteSpace($Line)) { return $null }
    if ($Line -match '^\s*([\d.]+),\s*([\d.]+),\s*(P\d+)\s*$') {
        return [PSCustomObject]@{
            TempC  = $Matches[1]
            PowerW = $Matches[2]
            PState = $Matches[3]
        }
    }
    return $null
}

function Convert-TenthsKelvinToCelsius {
    [CmdletBinding()]
    param([double]$TenthsKelvin)
    if ($TenthsKelvin -le 0) { return '' }
    return [math]::Round(($TenthsKelvin / 10.0) - 273.15, 1)
}

function Rotate-TelemetryLogIfNeeded {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LogPath,
        [Parameter(Mandatory)][long]$MaxBytes
    )
    if (-not (Test-Path -LiteralPath $LogPath)) { return $false }
    if ((Get-Item -LiteralPath $LogPath).Length -le $MaxBytes) { return $false }

    $dir = Split-Path -Parent $LogPath
    $base = [System.IO.Path]::GetFileNameWithoutExtension($LogPath)
    $ext = [System.IO.Path]::GetExtension($LogPath)
    $oldPath = Join-Path $dir "$base.old$ext"
    $old2Path = Join-Path $dir "$base.old2$ext"

    if (Test-Path -LiteralPath $oldPath) {
        Move-Item -LiteralPath $oldPath -Destination $old2Path -Force -ErrorAction SilentlyContinue
    }
    Move-Item -LiteralPath $LogPath -Destination $oldPath -Force
    [System.IO.File]::AppendAllText($LogPath, "$($script:TelemetryHeader)`r`n")
    return $true
}
