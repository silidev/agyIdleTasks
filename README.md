# agyIdleTasks

Automatically runs queued Antigravity tasks from a Markdown checklist when you step away from your Windows PC.

## Motivation

Many background or research tasks are easiest to queue up and let Antigravity handle while you are away from your desk — without burning tokens or interrupting you while you are actively working or watching a video. `agyIdleTasks` checks idle time, lock state, and audio activity locally before starting queued tasks, and pauses cleanly as soon as you return.

## How It Works

1. Add tasks to your configured `tasksQueueDir` (`%LOCALAPPDATA%\agy-tasks\open\*.json`, with `"idle"` in `triggers`) or legacy `tasksFilePath` Markdown file.
2. A lightweight Windows Scheduled Task checks every 2 minutes with zero AI token usage:
   - Are there open tasks?
   - Is the Windows session unlocked?
   - Has mouse/keyboard input been idle for at least `idleMinutes` (default `5`)?
   - Is system audio silent (`maxAudioPeak <= 0.01`, so watching videos won't trigger runs)?
3. Only when all checks pass, it launches `agy --print` to process the open tasks one by one.
4. Before each next task, it checks if you returned to the PC. If you are back, it pauses cleanly (with a Windows toast notification) and leaves remaining tasks for the next idle window.

## Setup

1. Copy `config.example.json` to `config.json` (defaults to `tasksQueueDir = "%LOCALAPPDATA%\\agy-tasks"`, or set `tasksFilePath` for legacy Markdown).
2. Install the Scheduled Task:
   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Install-Task.ps1"
   ```
3. To remove the Scheduled Task later:
   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Uninstall-Task.ps1"
   ```

## Tested Environment

Tested on Windows 10 Pro (build 19045) with Windows PowerShell 5.1.

## More Antigravity Tools

This project is part of [agyTools](https://github.com/silidev/agyTools) — a collection of tools and plugins for Google Antigravity. Check out the full list there for more utilities.
- Searchable web catalog: [silidev.github.io](https://silidev.github.io/#antigravity)
