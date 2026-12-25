Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'Config.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'NativeSensors.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'TaskQueue.psm1') -Force
Import-Module 'L:\Dropbox\Prog\antigravity\agent-continue\scripts\JsonTaskQueue.psm1' -Force

$repoRoot = Split-Path -Parent $PSScriptRoot
$config = Get-AgyIdleTasksConfig -RepoRoot $repoRoot

if (-not [bool]$config.enabled) {
    exit 0
}

$useJsonQueue = -not [string]::IsNullOrWhiteSpace([string]$config.tasksQueueDir) -or [string]::IsNullOrWhiteSpace([string]$config.tasksFilePath)
if ($useJsonQueue) {
    $queueDir = Resolve-AgyTasksQueueDir -QueueDir ([string]$config.tasksQueueDir)
    $openTasks = @(Get-AgyOpenTasks -QueueDir $queueDir -Trigger 'idle' -SortOrder 'Oldest')
} else {
    $tasksPath = [string]$config.tasksFilePath
    if (-not (Test-Path -LiteralPath $tasksPath)) {
        exit 0
    }
    $openTasks = @(Get-OpenIdleTasks -Path $tasksPath)
}

if ($openTasks.Count -eq 0) {
    exit 0
}

$stateDir = Get-AgyIdleTasksStateDir
$runStatePath = Join-Path $stateDir 'run-state.json'

function Test-RunStateActive {
    param([string]$Path, [double]$MaxRunMinutes)
    if (-not (Test-Path -LiteralPath $Path)) {
        return $false
    }
    try {
        $state = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        $startedUtc = [datetime]::Parse($state.startedUtc).ToUniversalTime()
        $ageMinutes = ((Get-Date).ToUniversalTime() - $startedUtc).TotalMinutes
        $proc = Get-Process -Id ([int]$state.pid) -ErrorAction SilentlyContinue
        if ($null -ne $proc -and $ageMinutes -lt ($MaxRunMinutes + 10)) {
            return $true
        }
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    } catch {
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    }
    return $false
}

$preLocked = Test-IsSessionLocked
$preIdleMin = Get-UserIdleMinutes
$preAudioPeak = Get-MasterAudioPeak
$preRunning = Test-RunStateActive -Path $runStatePath -MaxRunMinutes ([double]$config.maxRunMinutes)

$preEval = Test-ShouldRunIdleTasks `
    -Config $config `
    -OpenTaskCount $openTasks.Count `
    -IsSessionLocked $preLocked `
    -IdleMinutes $preIdleMin `
    -AudioPeak $preAudioPeak `
    -IsAlreadyRunning $preRunning

if (-not $preEval.ShouldRun) {
    Write-AgyIdleLog -Message "Skip ($($preEval.Reason)): tasks=$($openTasks.Count) idle=${preIdleMin}m audio=$([math]::Round($preAudioPeak, 4))" -MaxLines ([int]$config.logMaxLines)
    exit 0
}

if ([bool]$config.useIdleAlertThresholds) {
    $thresholds = Get-IdleAlertThresholds -Config $config
    $loadResult = Test-SystemLoadIdle `
        -MaxCpuPercent $thresholds.MaxCpuPercent `
        -MaxDiskPercent $thresholds.MaxDiskPercent `
        -DurationSeconds $thresholds.DurationSeconds `
        -MinUserIdleMinutes ([double]$config.idleMinutes)
    if (-not $loadResult.IsIdle) {
        Write-AgyIdleLog -Message "Skip ($($loadResult.Reason)): tasks=$($openTasks.Count) cpu=$($loadResult.CpuPercent)% disk=$($loadResult.DiskPercent)%" -MaxLines ([int]$config.logMaxLines)
        exit 0
    }
}

$decision = Invoke-WithStateLock -Action {
    $isRunning = Test-RunStateActive -Path $runStatePath -MaxRunMinutes ([double]$config.maxRunMinutes)

    $locked = Test-IsSessionLocked
    $idleMin = Get-UserIdleMinutes
    $audioPeak = Get-MasterAudioPeak

    $eval = Test-ShouldRunIdleTasks `
        -Config $config `
        -OpenTaskCount $openTasks.Count `
        -IsSessionLocked $locked `
        -IdleMinutes $idleMin `
        -AudioPeak $audioPeak `
        -IsAlreadyRunning $isRunning `
        -IsSystemLoadIdle $true

    if ($eval.ShouldRun -and -not [bool]$config.dryRun) {
        $payload = @{
            pid        = $PID
            startedUtc = (Get-Date).ToUniversalTime().ToString('o')
        } | ConvertTo-Json
        Set-Content -LiteralPath $runStatePath -Value $payload -Encoding UTF8
    }

    return [pscustomobject]@{
        ShouldRun = $eval.ShouldRun
        Reason    = $eval.Reason
        IdleMin   = $idleMin
        AudioPeak = [math]::Round($audioPeak, 4)
        TaskCount = $openTasks.Count
    }
}

if (-not $decision.ShouldRun) {
    Write-AgyIdleLog -Message "Skip ($($decision.Reason)): tasks=$($decision.TaskCount) idle=$($decision.IdleMin)m audio=$($decision.AudioPeak)" -MaxLines ([int]$config.logMaxLines)
    exit 0
}

if ([bool]$config.dryRun) {
    Write-AgyIdleLog -Message "DryRun ready: tasks=$($decision.TaskCount) idle=$($decision.IdleMin)m audio=$($decision.AudioPeak)" -MaxLines ([int]$config.logMaxLines)
    exit 0
}

$returnCheckScript = Join-Path $PSScriptRoot 'Test-UserReturned.ps1'
$notifyFlag = if ([bool]$config.notifyOnPause) { ' -Notify' } else { '' }
$split = if ($useJsonQueue) {
    Split-IdleTasksByExecutionMode -Tasks $openTasks
} else {
    [pscustomobject]@{ CommandTasks = @(); PromptTasks = @($openTasks) }
}

function Invoke-IdleCommandTask {
    param(
        [Parameter(Mandatory)]$Task,
        [Parameter(Mandatory)][string]$QueueDir,
        [Parameter(Mandatory)][int]$LogMaxLines
    )
    $pushed = $false
    $cmdExit = 0
    try {
        if ($Task.Cwd -and (Test-Path -LiteralPath $Task.Cwd)) {
            Push-Location -LiteralPath $Task.Cwd
            $pushed = $true
        }
        Write-AgyIdleLog -Message "Running command task (0 tokens): $($Task.Id) :: $($Task.Title)" -MaxLines $LogMaxLines
        Invoke-AgyTaskCommand -Command $Task.Command -SuppressOutput
        $cmdExit = $LASTEXITCODE
    } catch {
        $cmdExit = 1
        Write-AgyIdleLog -Message "Command task error ($($Task.Id)): $($_.Exception.Message)" -MaxLines $LogMaxLines
    } finally {
        if ($pushed) { Pop-Location }
    }
    $status = if ($cmdExit -eq 0) { 'done' } else { 'cancelled' }
    Complete-AgyTask -QueueDir $QueueDir -IdOrKey $Task.Id -CompletedBy 'idle-cmd' -Outcome "exit=$cmdExit" -Status $status | Out-Null
    Write-AgyIdleLog -Message "Finished command task $($Task.Id) (exit=$cmdExit, status=$status)." -MaxLines $LogMaxLines
}

$shouldStop = $false
try {
    foreach ($cmdTask in @($split.CommandTasks)) {
        $returnArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $returnCheckScript)
        if ([bool]$config.notifyOnPause) { $returnArgs += '-Notify' }
        & powershell.exe @returnArgs *> $null
        if ($LASTEXITCODE -ne 0) {
            Write-AgyIdleLog -Message 'User returned before command task; stopping.' -MaxLines ([int]$config.logMaxLines)
            $shouldStop = $true
            break
        }
        Invoke-IdleCommandTask -Task $cmdTask -QueueDir $queueDir -LogMaxLines ([int]$config.logMaxLines)
    }

    if (-not $shouldStop -and @($split.PromptTasks).Count -gt 0) {
        if ($useJsonQueue) {
            $openDir = Join-Path $queueDir 'open'
            $prompt = @"
Process the open tasks in "$openDir" that contain "idle" in their `triggers` array AND have no non-empty `command` field, oldest first.
Before starting each task (and before each subsequent task), run:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$returnCheckScript"$notifyFlag
If that command exits with a non-zero exit code (the user returned to the PC), stop immediately without starting the next task.
After completing each task, mark it done across all triggers using:
agy-task done <id> -By idle -Outcome "<brief outcome>"
(which moves it to done\ and prunes done\ entries older than 7 days).
"@
        } else {
            $doneTasksPath = Join-Path (Split-Path -Parent $tasksPath) "$([System.IO.Path]::GetFileNameWithoutExtension($tasksPath))-done.md"
            $prompt = @"
Process the open tasks (`- [ ] ...` under `## Offen` / `## Open`) in "$tasksPath" one by one.
Before starting each task (and before each subsequent task), run:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$returnCheckScript"$notifyFlag
If that command exits with a non-zero exit code (the user returned to the PC), stop immediately without starting the next task.
After completing a task, remove it from "$tasksPath", append it as `- [x] (YYYY-MM-DD) ...` (with today's date and a brief outcome) to "$doneTasksPath", and delete any entries in "$doneTasksPath" older than 7 days.
"@
        }

        Write-AgyIdleLog -Message "Starting agy run: promptTasks=$(@($split.PromptTasks).Count) idle=$($decision.IdleMin)m audio=$($decision.AudioPeak)" -MaxLines ([int]$config.logMaxLines)
        $agyArgs = @('--print', '--mode', [string]$config.agyMode)
        if ([bool]$config.dangerouslySkipPermissions) {
            $agyArgs += '--dangerously-skip-permissions'
        }
        if (-not [string]::IsNullOrWhiteSpace([string]$config.agyModel)) {
            $agyArgs += @('--model', [string]$config.agyModel)
        }
        $agyArgs += $prompt

        $output = & ([string]$config.agyCommand) @agyArgs 2>&1
        $exitCode = $LASTEXITCODE
        Write-AgyIdleLog -Message "Finished agy run (exit=$exitCode)." -MaxLines ([int]$config.logMaxLines)
        if ($exitCode -ne 0 -and $output) {
            $snippet = (($output | Select-Object -First 5) -join ' | ')
            Write-AgyIdleLog -Message "agy output: $snippet" -MaxLines ([int]$config.logMaxLines)
        }
    }
} finally {
    Invoke-WithStateLock -Action {
        Remove-Item -LiteralPath $runStatePath -Force -ErrorAction SilentlyContinue
    } | Out-Null
}
