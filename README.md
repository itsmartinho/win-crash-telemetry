# win-crash-telemetry

Low-overhead Windows thermal, CPU, NVIDIA GPU, NVMe, RAM, and battery/AC CSV telemetry daemon designed for diagnosing sudden power-offs, thermal shutdowns, and BSODs.

## Why?
- **Write-through crash durability:** Uses `FileStream.Flush($true)` after every 3-second row so the final sensor readings right before a hard crash or power cut survive on disk.
- **Zero child-process spawns per tick for NVIDIA GPUs:** Runs a single persistent `nvidia-smi --query-gpu=... -l 3` child stream via async stdout reads (`ReadLineAsync()`) instead of spawning 28,800 `nvidia-smi.exe` processes per day, with bounded post-sleep backlog drain and automatic stall recovery.
- **Low WMI overhead:** Samples NVMe temperature (`Get-StorageReliabilityCounter`) and battery/AC status every 30 seconds instead of every tick.
- **Bounded disk footprint:** Automatically rotates across 3 files (`crash-telemetry.csv` → `.old.csv` → `.old2.csv`, default `10 MB` each ≈ 14+ days of 3-second history).
- **Zero-impact background execution:** Runs at `BelowNormal` priority with a single-instance named `Mutex`.

## CSV Schema

```text
Timestamp,CPU_Pct,CPU_MHz,THRM0_C,GPU_C,GPU_W,GPU_PState,NVMe_C,FreeRAM_GB,AC_Online,Batt_Pct,Batt_mV
```

## Usage

```powershell
# Run continuously in the background (default logs to %LOCALAPPDATA%\win-crash-telemetry\logs)
powershell -NoProfile -ExecutionPolicy Bypass -File .\Watch-CrashTelemetry.ps1

# Custom log directory, 5-second interval, 20 MB per file
powershell -NoProfile -ExecutionPolicy Bypass -File .\Watch-CrashTelemetry.ps1 -LogDir D:\Logs\Telemetry -IntervalSec 5 -MaxBytes 20MB

# Finite 10-tick sample capture
powershell -NoProfile -ExecutionPolicy Bypass -File .\Watch-CrashTelemetry.ps1 -MaxTicks 10
```

## Testing

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Test-WinCrashTelemetry.ps1
```

## License

MIT — see [LICENSE](LICENSE).
