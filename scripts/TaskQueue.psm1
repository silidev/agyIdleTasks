Set-StrictMode -Version Latest

function Get-OpenIdleTasks {
    <#
    .SYNOPSIS
    Parses open '- [ ] ...' tasks under '## Offen' or '## Open' from the tasks Markdown file.
    #>
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return @()
    }

    $lines = @(Get-Content -LiteralPath $Path -Encoding UTF8)
    $inOpenSection = $false
    $tasks = New-Object System.Collections.Generic.List[string]

    foreach ($line in $lines) {
        if ($line -match '^\s*##\s+(.+?)\s*$') {
            $heading = $Matches[1].Trim().ToLowerInvariant()
            if ($heading -eq 'offen' -or $heading -eq 'open') {
                $inOpenSection = $true
            } elseif ($inOpenSection) {
                break
            }
            continue
        }

        if ($inOpenSection -and $line -match '^\s*-\s*\[\s\]\s+(.+?)\s*$') {
            $tasks.Add($Matches[1].Trim())
        }
    }

    return @($tasks.ToArray())
}

function Test-ShouldRunIdleTasks {
    <#
    .SYNOPSIS
    Pure evaluator determining whether agyIdleTasks should launch an Antigravity run now.
    #>
    param(
        [Parameter(Mandatory)][psobject]$Config,
        [Parameter(Mandatory)][int]$OpenTaskCount,
        [Parameter(Mandatory)][bool]$IsSessionLocked,
        [Parameter(Mandatory)][double]$IdleMinutes,
        [Parameter(Mandatory)][double]$AudioPeak,
        [Parameter(Mandatory)][bool]$IsAlreadyRunning,
        [bool]$IsSystemLoadIdle = $true
    )

    if (-not [bool]$Config.enabled) {
        return [pscustomobject]@{ ShouldRun = $false; Reason = 'disabled' }
    }
    if ($OpenTaskCount -le 0) {
        return [pscustomobject]@{ ShouldRun = $false; Reason = 'no-open-tasks' }
    }
    if ($IsAlreadyRunning) {
        return [pscustomobject]@{ ShouldRun = $false; Reason = 'already-running' }
    }
    $allowLocked = ($Config.PSObject.Properties.Name -contains 'allowWhenLocked') -and [bool]$Config.allowWhenLocked
    if ($IsSessionLocked -and -not $allowLocked) {
        return [pscustomobject]@{ ShouldRun = $false; Reason = 'session-locked' }
    }
    if ($IdleMinutes -lt [double]$Config.idleMinutes) {
        return [pscustomobject]@{ ShouldRun = $false; Reason = 'user-active' }
    }
    if ($AudioPeak -gt [double]$Config.maxAudioPeak) {
        return [pscustomobject]@{ ShouldRun = $false; Reason = 'audio-active' }
    }
    if (-not $IsSystemLoadIdle) {
        return [pscustomobject]@{ ShouldRun = $false; Reason = 'system-busy' }
    }

    return [pscustomobject]@{ ShouldRun = $true; Reason = 'ready' }
}

function Split-IdleTasksByExecutionMode {
    <#
    .SYNOPSIS
    Partitions JSON queue tasks into zero-token direct CommandTasks and AI PromptTasks.
    #>
    param([AllowEmptyCollection()][object[]]$Tasks = @())

    $commandTasks = New-Object System.Collections.Generic.List[object]
    $promptTasks = New-Object System.Collections.Generic.List[object]

    foreach ($task in @($Tasks)) {
        if ($null -eq $task) { continue }
        $cmd = if ($task.PSObject.Properties.Name -contains 'Command') { [string]$task.Command } else { '' }
        if (-not [string]::IsNullOrWhiteSpace($cmd)) {
            $commandTasks.Add($task)
        } else {
            $promptTasks.Add($task)
        }
    }

    return [pscustomobject]@{
        CommandTasks = @($commandTasks.ToArray())
        PromptTasks  = @($promptTasks.ToArray())
    }
}

Export-ModuleMember -Function Get-OpenIdleTasks, Test-ShouldRunIdleTasks, Split-IdleTasksByExecutionMode
