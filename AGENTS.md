# AGENTS.md - agyIdleTasks

Architecture, module map, and platform constraints for `agyIdleTasks`:

## Module & Script Map

- `scripts/Config.psm1`: Loads `config.json` (fallback `config.example.json`), resolves `IdleAlert` CPU/Disk thresholds via `Get-IdleAlertThresholds` (`%LOCALAPPDATA%\IdleAlert\config.json`), manages `%LOCALAPPDATA%\agyIdleTasks`, writes trimmed logs (`agyIdleTasks.log`), and provides `Invoke-WithStateLock` (`Local\agyIdleTasks_StateMutex`).
- `scripts/NativeSensors.psm1`: P/Invoke + COM sensors (`GetLastInputInfo`, `OpenInputDesktop` + `LogonUI` lock check, `IAudioMeterInformation::GetPeakValue`, `GetSystemTimes` + `PdhAddEnglishCounterW` for `Test-SystemLoadIdle`).
- `scripts/TaskQueue.psm1`: Legacy Markdown parser (`Get-OpenIdleTasks`) and pure `Test-ShouldRunIdleTasks` evaluator (supports `allowWhenLocked` and `IsSystemLoadIdle`).
- `scripts/JsonTaskQueue.psm1`: Unified per-task JSON queue (`%LOCALAPPDATA%\agy-tasks\open\` + `done\`) with multi-trigger support (`c`, `idle`, `cua-idle`), `dedupeKey` replacement, cross-trigger completion, and 7-day `done\` retention.
- `scripts/Test-UserReturned.ps1`: Exits `1` (and optionally sends a `BurntToast` via `pwsh -NoProfile`) if `Get-UserIdleSeconds < MinIdleSeconds`.
- `scripts/Invoke-IdleTasksCheck.ps1`: Fast-path scheduled watcher; exits with zero token cost if disabled or queue is empty, otherwise runs `agy --print` under `run-state.json` lock (uses `tasksQueueDir` JSON queue when set, or legacy `tasksFilePath`).
- `scripts/Install-Task.ps1` & `scripts/Uninstall-Task.ps1`: Writes `%LOCALAPPDATA%\agyIdleTasks\Run-Hidden.vbs` (hidden `wscript.exe` wrapper) and registers/unregisters `\agyIdleTasks`.
- `tests/Run-Tests.ps1`: Unit tests for queue parsing, decision logic, and config loading.

## Constraints & Quirks

- **PowerShell 5.1 StrictMode:** Always wrap array returns with `@(...)` before `.Count`.
- **BurntToast in `pwsh`:** `BurntToast` is installed for PowerShell 7 (`pwsh`), not Windows PowerShell 5.1; `Test-UserReturned.ps1` invokes `pwsh -NoProfile` for toast notifications.
- **Hidden Scheduled Task execution:** `Install-Task.ps1` places `Run-Hidden.vbs` on `C:` (`%LOCALAPPDATA%\agyIdleTasks`) with a `FileExists` guard so ticks while `L:` is locked exit silently without a console flash.
- **Runtime state separation:** `config.json` and `%LOCALAPPDATA%\agyIdleTasks\` (`run-state.json`, `agyIdleTasks.log`) stay outside git/Dropbox sync.
