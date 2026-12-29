# Contributing

1. Keep scripts compatible with Windows PowerShell 5.1 and PowerShell 7+ with zero external dependencies.
2. Put pure parsing/rotation helpers in `TelemetryHelpers.ps1` and cover them in `tests/Test-WinCrashTelemetry.ps1`.
3. Run `powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Test-WinCrashTelemetry.ps1` before opening a pull request.
