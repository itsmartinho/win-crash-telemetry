# Watch-CrashTelemetry.ps1
# Low-overhead Windows thermal, CPU, NVIDIA GPU, NVMe, RAM, and battery/AC CSV logger.
# Designed to survive sudden power-offs / BSODs via write-through flush (`FileStream.Flush($true)`):
#  - Persistent streaming `nvidia-smi -l <interval>` reader (0 child process spawns/tick)
#  - 30-second cached WMI NVMe & Battery sampling (minimizes WMI overhead)
#  - 3-generation file rotation (`crash-telemetry.csv` -> `.old.csv` -> `.old2.csv`)
#  - BelowNormal process priority + single-instance named Mutex
[CmdletBinding()]
param(
    [string]$LogDir = (Join-Path $env:LOCALAPPDATA 'win-crash-telemetry\logs'),
    [string]$LogFileName = 'crash-telemetry.csv',
    [long]$MaxBytes = 10MB,
    [int]$IntervalSec = 3,
    [int]$SlowSampleEveryTicks = 10,
    [string]$DiskNameFilter = '',
    [string]$MutexName = 'Global\WinCrashTelemetryLogger',
    [int]$MaxTicks = 0
)

$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'TelemetryHelpers.ps1')

try {
    [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal'
} catch {}

if ($IntervalSec -lt 1) { $IntervalSec = 1 }
if ($SlowSampleEveryTicks -lt 1) { $SlowSampleEveryTicks = 1 }
if ($MaxBytes -le 0) {
    throw [System.ArgumentOutOfRangeException]::new('MaxBytes', 'MaxBytes must be greater than 0.')
}
if ([string]::IsNullOrWhiteSpace($LogFileName) -or ([System.IO.Path]::GetFileName($LogFileName) -ne $LogFileName)) {
    throw [System.ArgumentException]::new('LogFileName must be a plain file name without directory separators.', 'LogFileName')
}

if (-not (Test-Path -LiteralPath $LogDir)) {
    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
}
$LogPath = Join-Path $LogDir $LogFileName

$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, $MutexName, [ref]$createdNew)
if (-not $createdNew) {
    $mutex.Dispose()
    exit 0
}

$header = Get-TelemetryCsvHeader
$nvidiaSmi = (Get-Command 'nvidia-smi.exe' -ErrorAction SilentlyContinue).Source
if (-not $nvidiaSmi -and (Test-Path 'C:\Windows\System32\nvidia-smi.exe')) {
    $nvidiaSmi = 'C:\Windows\System32\nvidia-smi.exe'
}

function Ensure-Header {
    if (-not (Test-Path -LiteralPath $LogPath) -or (Get-Item -LiteralPath $LogPath).Length -eq 0) {
        [System.IO.File]::AppendAllText($LogPath, "$header`r`n")
    }
}

Ensure-Header
$bootMarker = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),BOOT_START,,,,,,,,,,"
[System.IO.File]::AppendAllText($LogPath, "$bootMarker`r`n")

$cpuCounter = New-Object System.Diagnostics.PerformanceCounter('Processor', '% Processor Time', '_Total')
$null = $cpuCounter.NextValue()
$memCounter = New-Object System.Diagnostics.PerformanceCounter('Memory', 'Available MBytes')
$null = $memCounter.NextValue()

$thrmCounter = $null
try {
    $thrmCounter = New-Object System.Diagnostics.PerformanceCounter('Thermal Zone Information', 'High Precision Temperature', '\_TZ.THRM')
} catch {
    $thrmCounter = $null
}

$perfPctCounter = $null
$freqCounter = $null
try {
    $perfPctCounter = New-Object System.Diagnostics.PerformanceCounter('Processor Information', '% Processor Performance', '_Total')
    $null = $perfPctCounter.NextValue()
    $freqCounter = New-Object System.Diagnostics.PerformanceCounter('Processor Information', 'Processor Frequency', '_Total')
} catch {
    $perfPctCounter = $null
    $freqCounter = $null
}

$nvProc = $null
function Start-NvidiaStream {
    if (-not $nvidiaSmi) { return $null }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $nvidiaSmi
        $psi.Arguments = "--query-gpu=temperature.gpu,power.draw,pstate --format=csv,noheader,nounits -l $IntervalSec"
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $false
        $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        try { $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal } catch {}
        return $p
    } catch {
        return $null
    }
}

$gpuRead = $null
$lastGpuTick = -10
$retryGpuTick = 0

$tick = 0
$cachedNvmeC = ''
$cachedAc = '1'
$cachedBattPct = ''
$cachedBattMv = ''
$cachedGpuC = ''
$cachedGpuW = ''
$cachedGpuP = ''

function Find-TargetDisk {
    $disks = @(Get-PhysicalDisk -ErrorAction SilentlyContinue)
    if ($DiskNameFilter) {
        $matched = $disks | Where-Object { $_.FriendlyName -match $DiskNameFilter } | Select-Object -First 1
        if ($matched) { return $matched }
    }
    $nvme = $disks | Where-Object { $_.BusType -eq 'NVMe' } | Select-Object -First 1
    if ($nvme) { return $nvme }
    return ($disks | Select-Object -First 1)
}

$targetDisk = Find-TargetDisk

try {
    while ($MaxTicks -le 0 -or $tick -lt $MaxTicks) {
        if ($nvidiaSmi -and $tick -ge $retryGpuTick -and (-not $nvProc -or $nvProc.HasExited)) {
            if ($nvProc) { $nvProc.Dispose() }
            $nvProc = Start-NvidiaStream
            $gpuRead = if ($nvProc) { $nvProc.StandardOutput.ReadLineAsync() }
            $lastGpuTick = $tick
            $retryGpuTick = $tick + 10
        }
        Start-Sleep -Seconds $IntervalSec

        $null = Rotate-TelemetryLogIfNeeded -LogPath $LogPath -MaxBytes $MaxBytes

        $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        $cpu = [math]::Round($cpuCounter.NextValue(), 1)
        $freeRamGb = [math]::Round($memCounter.NextValue() / 1024.0, 2)

        if ($tick % $SlowSampleEveryTicks -eq 0) {
            if (-not $targetDisk) { $targetDisk = Find-TargetDisk }
            if ($targetDisk) {
                $rel = Get-StorageReliabilityCounter -PhysicalDisk $targetDisk -ErrorAction SilentlyContinue
                if ($rel -and $null -ne $rel.Temperature) { $cachedNvmeC = $rel.Temperature }
            }
            $bs = Get-CimInstance -Namespace 'root/wmi' -ClassName 'BatteryStatus' -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($bs) {
                $cachedAc = if ($bs.PowerOnline) { '1' } else { '0' }
                $cachedBattMv = $bs.Voltage
            }
            $bat = Get-CimInstance -ClassName 'Win32_Battery' -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($bat) { $cachedBattPct = $bat.EstimatedChargeRemaining }
        }
        $tick++

        $cachedCpuMhz = ''
        if ($perfPctCounter -and $freqCounter) {
            try { $cachedCpuMhz = [math]::Round($freqCounter.NextValue() * $perfPctCounter.NextValue() / 100.0, 0) } catch { $cachedCpuMhz = '' }
        }

        $thrm = ''
        if ($thrmCounter) {
            try {
                $thrm = Convert-TenthsKelvinToCelsius -TenthsKelvin $thrmCounter.NextValue()
            } catch {
                $thrm = ''
            }
        }
        if ($thrm -eq '') {
            $tzp = Get-CimInstance -ClassName 'Win32_PerfFormattedData_Counters_ThermalZoneInformation' -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($tzp -and $tzp.HighPrecisionTemperature) {
                $thrm = Convert-TenthsKelvinToCelsius -TenthsKelvin $tzp.HighPrecisionTemperature
            }
        }

        # Keep one outstanding async read, draining a bounded backlog after system sleep.
        for ($i = 0; $i -lt 8 -and $gpuRead -and $gpuRead.IsCompleted; $i++) {
            if ($gpuRead.IsFaulted -or $null -eq $gpuRead.Result) { $gpuRead = $null; break }
            $parsed = Parse-NvidiaSmiLine -Line $gpuRead.Result
            if ($parsed) {
                $cachedGpuC = $parsed.TempC
                $cachedGpuW = $parsed.PowerW
                $cachedGpuP = $parsed.PState
                $lastGpuTick = $tick
            }
            $gpuRead = $nvProc.StandardOutput.ReadLineAsync()
        }
        if ($tick - $lastGpuTick -ge 4 -or -not $gpuRead) {
            $cachedGpuC = ''; $cachedGpuW = ''; $cachedGpuP = ''
            if ($nvProc -and -not $nvProc.HasExited) { try { $nvProc.Kill() } catch {} }
        }

        $line = (Format-TelemetryCsvLine `
            -Timestamp $ts `
            -CpuPct $cpu `
            -CpuMhz $cachedCpuMhz `
            -ThrmC $thrm `
            -GpuC $cachedGpuC `
            -GpuW $cachedGpuW `
            -GpuPState $cachedGpuP `
            -NvmeC $cachedNvmeC `
            -FreeRamGb $freeRamGb `
            -AcOnline $cachedAc `
            -BattPct $cachedBattPct `
            -BattMv $cachedBattMv) + "`r`n"
        $fs = [System.IO.File]::Open($LogPath, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
        try {
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($line)
            $fs.Write($bytes, 0, $bytes.Length)
            $fs.Flush($true)
        } finally {
            $fs.Close()
        }
    }
} finally {
    if ($nvProc) {
        if (-not $nvProc.HasExited) { try { $nvProc.Kill() } catch {} }
        try { $nvProc.Dispose() } catch {}
    }
    foreach ($counter in @($cpuCounter, $memCounter, $thrmCounter, $perfPctCounter, $freqCounter)) {
        if ($counter) { try { $counter.Dispose() } catch {} }
    }
    if ($mutex) {
        try { $mutex.ReleaseMutex() } catch {}
        $mutex.Dispose()
    }
}
