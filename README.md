# agyIdleTasks

Automatically runs queued Antigravity tasks from a Markdown checklist when you step away from your Windows PC.

## How It Works

1. Add tasks as `- [ ] <task>` under `## Offen` (or `## Open`) in your configured `tasksFilePath` Markdown file.
2. A lightweight Windows Scheduled Task checks every 2 minutes with zero AI token usage:
   - Are there open tasks?
   - Is the Windows session unlocked?
   - Has mouse/keyboard input been idle for at least `idleMinutes` (default `5`)?
   - Is system audio silent (`maxAudioPeak <= 0.01`, so watching videos won't trigger runs)?
3. Only when all checks pass, it launches `agy --print` to process the open tasks one by one.
4. Before each next task, it checks if you returned to the PC. If you are back, it pauses cleanly (with a Windows toast notification) and leaves remaining tasks for the next idle window.

## Setup

1. Copy `config.example.json` to `config.json` and set `tasksFilePath` to your Markdown queue file.
2. Install the Scheduled Task:
   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Install-Task.ps1"
   ```
3. To remove the Scheduled Task later:
   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Uninstall-Task.ps1"
   ```
