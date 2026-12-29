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
    $parts = $Line.Split(',')
    if ($parts.Length -ne 3) { return $null }

    $rawTemp = $parts[0].Trim()
    $rawPower = $parts[1].Trim()
    $rawPState = $parts[2].Trim()

    $naPattern = '^\[?(?:N/A|Not Supported)\]?$'
    $temp = ''
    if ($rawTemp -match '^\d+(?:\.\d+)?$') { $temp = $rawTemp }
    elseif ($rawTemp -notmatch $naPattern) { return $null }

    $power = ''
    if ($rawPower -match '^\d+(?:\.\d+)?$') { $power = $rawPower }
    elseif ($rawPower -notmatch $naPattern) { return $null }

    $pstate = ''
    if ($rawPState -match '^P\d+$') { $pstate = $rawPState }
    elseif ($rawPState -notmatch $naPattern) { return $null }

    if ($temp -eq '' -and $power -eq '' -and $pstate -eq '') { return $null }
    return [PSCustomObject]@{
        TempC  = $temp
        PowerW = $power
        PState = $pstate
    }
}

function Convert-TenthsKelvinToCelsius {
    [CmdletBinding()]
    param([double]$TenthsKelvin)
    if ([double]::IsNaN($TenthsKelvin) -or [double]::IsInfinity($TenthsKelvin)) { return '' }
    if ($TenthsKelvin -lt 1732 -or $TenthsKelvin -gt 4732) { return '' }
    return [math]::Round(($TenthsKelvin / 10.0) - 273.15, 1)
}

function Format-TelemetryCsvLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Timestamp,
        $CpuPct = '',
        $CpuMhz = '',
        $ThrmC = '',
        $GpuC = '',
        $GpuW = '',
        $GpuPState = '',
        $NvmeC = '',
        $FreeRamGb = '',
        $AcOnline = '',
        $BattPct = '',
        $BattMv = ''
    )
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $vals = @($Timestamp, $CpuPct, $CpuMhz, $ThrmC, $GpuC, $GpuW, $GpuPState, $NvmeC, $FreeRamGb, $AcOnline, $BattPct, $BattMv) | ForEach-Object {
        if ($null -eq $_ -or $_ -eq '') { '' }
        elseif ($_ -is [System.IFormattable]) { $_.ToString($null, $inv) }
        else { [string]$_ }
    }
    return ($vals -join ',')
}

function Rotate-TelemetryLogIfNeeded {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LogPath,
        [Parameter(Mandatory)][long]$MaxBytes
    )
    if ($MaxBytes -le 0) {
        throw [System.ArgumentOutOfRangeException]::new('MaxBytes', 'MaxBytes must be greater than 0.')
    }
    if (-not (Test-Path -LiteralPath $LogPath)) { return $false }
    if ((Get-Item -LiteralPath $LogPath).Length -lt $MaxBytes) { return $false }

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
