Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$testFile = $MyInvocation.MyCommand.Path
$testFileName = Split-Path -Leaf $testFile

Import-Module (Join-Path $repoRoot 'scripts\Config.psm1') -Force
Import-Module (Join-Path $repoRoot 'scripts\TaskQueue.psm1') -Force
Import-Module (Join-Path $repoRoot 'scripts\JsonTaskQueue.psm1') -Force

$script:Passed = 0
$script:Failed = 0

function Assert-Equals {
    param(
        [Parameter(Mandatory)][string]$TestName,
        $Expected,
        $Actual
    )

    if ($Expected -eq $Actual) {
        $script:Passed++
    } else {
        $script:Failed++
        Write-Error "FAIL [$TestName] in $testFileName ($testFile): expected '$Expected', got '$Actual'"
    }
}

function Test-GetOpenIdleTasks {
    $tmp = Join-Path $env:TEMP "agyIdleTasks-test-$([guid]::NewGuid().ToString('N')).md"
    try {
        Set-Content -LiteralPath $tmp -Value @(
            '# Idle Tasks',
            '',
            '## Offen',
            '- [ ] First task',
            '- [x] Already checked in open',
            '',
            '## Erledigt',
            '- [ ] Should be ignored under done'
        ) -Encoding UTF8

        $tasks = @(Get-OpenIdleTasks -Path $tmp)
        Assert-Equals -TestName 'Test-GetOpenIdleTasks_Count' -Expected 1 -Actual $tasks.Count
        Assert-Equals -TestName 'Test-GetOpenIdleTasks_Item' -Expected 'First task' -Actual $tasks[0]

        Set-Content -LiteralPath $tmp -Value @('# Empty', '## Offen') -Encoding UTF8
        $emptyTasks = @(Get-OpenIdleTasks -Path $tmp)
        Assert-Equals -TestName 'Test-GetOpenIdleTasks_Empty' -Expected 0 -Actual $emptyTasks.Count
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

function Test-ShouldRunIdleTasksBranches {
    $cfg = [pscustomobject]@{
        enabled      = $true
        idleMinutes  = 5
        maxAudioPeak = 0.01
    }

    $rReady = Test-ShouldRunIdleTasks -Config $cfg -OpenTaskCount 2 -IsSessionLocked $false -IdleMinutes 6.0 -AudioPeak 0.0 -IsAlreadyRunning $false
    Assert-Equals -TestName 'Test-ShouldRun_Ready' -Expected $true -Actual $rReady.ShouldRun
    Assert-Equals -TestName 'Test-ShouldRun_ReadyReason' -Expected 'ready' -Actual $rReady.Reason

    $rLocked = Test-ShouldRunIdleTasks -Config $cfg -OpenTaskCount 2 -IsSessionLocked $true -IdleMinutes 6.0 -AudioPeak 0.0 -IsAlreadyRunning $false
    Assert-Equals -TestName 'Test-ShouldRun_Locked' -Expected 'session-locked' -Actual $rLocked.Reason

    $rAudio = Test-ShouldRunIdleTasks -Config $cfg -OpenTaskCount 2 -IsSessionLocked $false -IdleMinutes 6.0 -AudioPeak 0.05 -IsAlreadyRunning $false
    Assert-Equals -TestName 'Test-ShouldRun_Audio' -Expected 'audio-active' -Actual $rAudio.Reason

    $rActive = Test-ShouldRunIdleTasks -Config $cfg -OpenTaskCount 2 -IsSessionLocked $false -IdleMinutes 2.5 -AudioPeak 0.0 -IsAlreadyRunning $false
    Assert-Equals -TestName 'Test-ShouldRun_Active' -Expected 'user-active' -Actual $rActive.Reason

    $rRunning = Test-ShouldRunIdleTasks -Config $cfg -OpenTaskCount 2 -IsSessionLocked $false -IdleMinutes 6.0 -AudioPeak 0.0 -IsAlreadyRunning $true
    Assert-Equals -TestName 'Test-ShouldRun_Running' -Expected 'already-running' -Actual $rRunning.Reason

    $rBusy = Test-ShouldRunIdleTasks -Config $cfg -OpenTaskCount 2 -IsSessionLocked $false -IdleMinutes 6.0 -AudioPeak 0.0 -IsAlreadyRunning $false -IsSystemLoadIdle $false
    Assert-Equals -TestName 'Test-ShouldRun_SystemBusy' -Expected 'system-busy' -Actual $rBusy.Reason

    $cfgLockedOk = [pscustomobject]@{
        enabled         = $true
        idleMinutes     = 5
        maxAudioPeak    = 0.01
        allowWhenLocked = $true
    }
    $rLockedOk = Test-ShouldRunIdleTasks -Config $cfgLockedOk -OpenTaskCount 2 -IsSessionLocked $true -IdleMinutes 6.0 -AudioPeak 0.0 -IsAlreadyRunning $false
    Assert-Equals -TestName 'Test-ShouldRun_AllowLocked' -Expected $true -Actual $rLockedOk.ShouldRun
}

function Test-IdleAlertThresholds {
    $tmp = Join-Path $env:TEMP "agyIdleTasks-alert-$([guid]::NewGuid().ToString('N')).json"
    try {
        Set-Content -LiteralPath $tmp -Value '{"cpuMinPercent":55.0,"diskMinPercent":45.0,"durationSeconds":30}' -Encoding UTF8
        $cfg = [pscustomobject]@{
            useIdleAlertThresholds  = $true
            idleAlertConfigPath     = $tmp
            maxCpuPercent           = 70.0
            maxDiskPercent          = 70.0
            loadIdleDurationSeconds = 60
        }
        $res = Get-IdleAlertThresholds -Config $cfg
        Assert-Equals -TestName 'Test-Thresholds_Cpu' -Expected 55.0 -Actual $res.MaxCpuPercent
        Assert-Equals -TestName 'Test-Thresholds_Disk' -Expected 45.0 -Actual $res.MaxDiskPercent
        Assert-Equals -TestName 'Test-Thresholds_Duration' -Expected 30 -Actual $res.DurationSeconds

        $cfgMissing = [pscustomobject]@{
            useIdleAlertThresholds  = $true
            idleAlertConfigPath     = "$tmp.missing"
            maxCpuPercent           = 65.0
            maxDiskPercent          = 75.0
            loadIdleDurationSeconds = 45
        }
        $resFallback = Get-IdleAlertThresholds -Config $cfgMissing
        Assert-Equals -TestName 'Test-Thresholds_FallbackCpu' -Expected 65.0 -Actual $resFallback.MaxCpuPercent
        Assert-Equals -TestName 'Test-Thresholds_FallbackDisk' -Expected 75.0 -Actual $resFallback.MaxDiskPercent
        Assert-Equals -TestName 'Test-Thresholds_FallbackDuration' -Expected 45 -Actual $resFallback.DurationSeconds
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

function Test-ConfigLoads {
    $cfg = Get-AgyIdleTasksConfig -RepoRoot $repoRoot
    Assert-Equals -TestName 'Test-Config_IdleMinutes' -Expected 5 -Actual ([int]$cfg.idleMinutes)
    Assert-Equals -TestName 'Test-Config_Interval' -Expected 2 -Actual ([int]$cfg.checkIntervalMinutes)
    Assert-Equals -TestName 'Test-Config_AllowLocked' -Expected $true -Actual ([bool]$cfg.allowWhenLocked)
}

function Test-JsonTaskQueue {
    $qDir = Join-Path $env:TEMP "agy-tasks-test-$([guid]::NewGuid().ToString('N'))"
    try {
        $t1 = Add-AgyTask -QueueDir $qDir -Title 'First dual task' -Triggers @('c', 'idle') -Command 'echo 1' -DedupeKey 'key-1'
        Start-Sleep -Milliseconds 30
        $t2 = Add-AgyTask -QueueDir $qDir -Title 'Second c-only task' -Triggers @('c') -Command 'echo 2'
        Start-Sleep -Milliseconds 30
        $t3 = Add-AgyTask -QueueDir $qDir -Title 'Third cua task' -Triggers @('cua-idle') -Prompt 'do cua'

        $cNewest = @(Get-AgyOpenTasks -QueueDir $qDir -Trigger 'c' -SortOrder 'Newest')
        Assert-Equals -TestName 'Test-JsonQueue_C_Count' -Expected 2 -Actual $cNewest.Count
        Assert-Equals -TestName 'Test-JsonQueue_NewestOrder' -Expected $t2.Id -Actual $cNewest[0].Id

        $idleOldest = @(Get-AgyOpenTasks -QueueDir $qDir -Trigger 'idle' -SortOrder 'Oldest')
        Assert-Equals -TestName 'Test-JsonQueue_Idle_Count' -Expected 1 -Actual $idleOldest.Count
        Assert-Equals -TestName 'Test-JsonQueue_Idle_Id' -Expected $t1.Id -Actual $idleOldest[0].Id

        # Completing via c removes from both c and idle and writes to done/
        $doneIds = @(Complete-AgyTask -QueueDir $qDir -IdOrKey $t1.Id -CompletedBy 'c' -Outcome 'ran')
        Assert-Equals -TestName 'Test-JsonQueue_CompleteById_Count' -Expected 1 -Actual $doneIds.Count
        Assert-Equals -TestName 'Test-JsonQueue_IdleAfterC_Empty' -Expected 0 -Actual (@(Get-AgyOpenTasks -QueueDir $qDir -Trigger 'idle')).Count
        Assert-Equals -TestName 'Test-JsonQueue_DoneFileExists' -Expected $true -Actual (Test-Path -LiteralPath (Join-Path $qDir "done\$($t1.Id).json"))

        # DedupeKey replacement
        $d1 = Add-AgyTask -QueueDir $qDir -Title 'Dup v1' -Triggers @('idle') -DedupeKey 'same-key'
        $d2 = Add-AgyTask -QueueDir $qDir -Title 'Dup v2' -Triggers @('idle', 'c') -DedupeKey 'same-key'
        $dupOpen = @(Get-AgyOpenTasks -QueueDir $qDir -Trigger 'idle')
        Assert-Equals -TestName 'Test-JsonQueue_DedupeCount' -Expected 1 -Actual $dupOpen.Count
        Assert-Equals -TestName 'Test-JsonQueue_DedupeReplaced' -Expected 'Dup v2' -Actual $dupOpen[0].Title

        # Complete by dedupeKey
        $doneByKey = @(Complete-AgyTask -QueueDir $qDir -IdOrKey 'same-key' -CompletedBy 'chat')
        Assert-Equals -TestName 'Test-JsonQueue_CompleteByKey' -Expected $d2.Id -Actual $doneByKey[0]

        # Clear-AgyOpenTasks -Trigger 'c' strips c from ['c','idle'] and deletes ['c']-only
        $multi = Add-AgyTask -QueueDir $qDir -Title 'Multi' -Triggers @('c', 'idle')
        $cleared = Clear-AgyOpenTasks -QueueDir $qDir -Trigger 'c'
        Assert-Equals -TestName 'Test-JsonQueue_ClearC_Affected' -Expected 2 -Actual $cleared
        Assert-Equals -TestName 'Test-JsonQueue_ClearC_RemainingC' -Expected 0 -Actual (@(Get-AgyOpenTasks -QueueDir $qDir -Trigger 'c')).Count
        $remIdle = @(Get-AgyOpenTasks -QueueDir $qDir -Trigger 'idle')
        Assert-Equals -TestName 'Test-JsonQueue_ClearC_KeptIdle' -Expected 1 -Actual $remIdle.Count
        Assert-Equals -TestName 'Test-JsonQueue_ClearC_KeptIdleId' -Expected $multi.Id -Actual $remIdle[0].Id

        # Implicit dedupe by Command + Cwd when DedupeKey is empty
        $cmd1 = Add-AgyTask -QueueDir $qDir -Title 'Switch v1' -Triggers @('c') -Command 'echo switch' -Cwd 'C:\repo'
        $cmd2 = Add-AgyTask -QueueDir $qDir -Title 'Switch v2' -Triggers @('c') -Command 'echo switch' -Cwd 'C:\repo\'
        $cmdOtherCwd = Add-AgyTask -QueueDir $qDir -Title 'Switch other' -Triggers @('c') -Command 'echo switch' -Cwd 'C:\other'
        $cAfterDedupe = @(Get-AgyOpenTasks -QueueDir $qDir -Trigger 'c')
        Assert-Equals -TestName 'Test-JsonQueue_CmdDedupeCount' -Expected 2 -Actual $cAfterDedupe.Count
        Assert-Equals -TestName 'Test-JsonQueue_CmdDedupeKeptNewest' -Expected $true -Actual (($cAfterDedupe | ForEach-Object { $_.Id }) -contains $cmd2.Id)
        Assert-Equals -TestName 'Test-JsonQueue_CmdDedupeRemovedOld' -Expected $false -Actual (Test-Path -LiteralPath $cmd1.Path)
        Assert-Equals -TestName 'Test-JsonQueue_CmdDedupeDiffCwdKept' -Expected $true -Actual (Test-Path -LiteralPath $cmdOtherCwd.Path)

        # Same Command + Cwd with different non-empty DedupeKeys still dedupes
        $diffKey1 = Add-AgyTask -QueueDir $qDir -Title 'Build v1' -Triggers @('c') -Command 'echo same-build' -Cwd 'C:\proj' -DedupeKey 'proj-v1'
        $diffKey2 = Add-AgyTask -QueueDir $qDir -Title 'Build v2' -Triggers @('c') -Command 'echo same-build' -Cwd 'C:\proj\' -DedupeKey 'proj-v2'
        $diffKeyOpen = @(Get-AgyOpenTasks -QueueDir $qDir -Trigger 'c' | Where-Object { $_.Command -eq 'echo same-build' })
        Assert-Equals -TestName 'Test-JsonQueue_DiffKeySameCmd_Count' -Expected 1 -Actual $diffKeyOpen.Count
        Assert-Equals -TestName 'Test-JsonQueue_DiffKeySameCmd_KeptNewest' -Expected $diffKey2.Id -Actual $diffKeyOpen[0].Id
        Assert-Equals -TestName 'Test-JsonQueue_DiffKeySameCmd_RemovedOld' -Expected $false -Actual (Test-Path -LiteralPath $diffKey1.Path)

        # Same Command + Cwd where one has DedupeKey and the other has empty DedupeKey
        $mixKey1 = Add-AgyTask -QueueDir $qDir -Title 'Mix v1' -Triggers @('c') -Command 'echo mix-cmd' -Cwd 'C:\mix' -DedupeKey 'mix-key'
        $mixKey2 = Add-AgyTask -QueueDir $qDir -Title 'Mix v2' -Triggers @('c') -Command 'echo mix-cmd' -Cwd 'C:\mix'
        $mixOpen = @(Get-AgyOpenTasks -QueueDir $qDir -Trigger 'c' | Where-Object { $_.Command -eq 'echo mix-cmd' })
        Assert-Equals -TestName 'Test-JsonQueue_MixKeySameCmd_Count' -Expected 1 -Actual $mixOpen.Count
        Assert-Equals -TestName 'Test-JsonQueue_MixKeySameCmd_KeptNewest' -Expected $mixKey2.Id -Actual $mixOpen[0].Id
        Assert-Equals -TestName 'Test-JsonQueue_MixKeySameCmd_RemovedOld' -Expected $false -Actual (Test-Path -LiteralPath $mixKey1.Path)

        # Prompt-only tasks (Command = '') with different DedupeKeys do NOT dedupe each other
        $p1 = Add-AgyTask -QueueDir $qDir -Title 'Prompt 1' -Triggers @('idle') -Prompt 'do 1' -DedupeKey 'prompt-1'
        $p2 = Add-AgyTask -QueueDir $qDir -Title 'Prompt 2' -Triggers @('idle') -Prompt 'do 2' -DedupeKey 'prompt-2'
        $pOpen = @(Get-AgyOpenTasks -QueueDir $qDir -Trigger 'idle' | Where-Object { $_.DedupeKey -in @('prompt-1', 'prompt-2') })
        Assert-Equals -TestName 'Test-JsonQueue_PromptOnlyDiffKeysKept' -Expected 2 -Actual $pOpen.Count

        # Expired open tasks are physically removed on Add-AgyTask
        $expiredOpenPath = Join-Path $qDir 'open\expired-open.json'
        $expiredOpenJson = @{
            id        = 'expired-open'
            title     = 'Old expired'
            triggers  = @('c')
            command   = 'echo old'
            createdAt = [DateTimeOffset]::Now.AddDays(-2).ToString('o')
            expiresAt = [DateTimeOffset]::Now.AddHours(-1).ToString('o')
        } | ConvertTo-Json
        [System.IO.File]::WriteAllText($expiredOpenPath, $expiredOpenJson, (New-Object System.Text.UTF8Encoding $false))
        Add-AgyTask -QueueDir $qDir -Title 'Fresh trigger' -Triggers @('c') -Command 'echo fresh' | Out-Null
        Assert-Equals -TestName 'Test-JsonQueue_ExpiredOpenRemovedOnAdd' -Expected $false -Actual (Test-Path -LiteralPath $expiredOpenPath)

        # Project build/switch cleanup removes matching c-entries, strips c from multi-trigger, keeps other projects
        $projBuild = Add-AgyTask -QueueDir $qDir -Title 'DemoApp test-build (1.0)' -Triggers @('c') -Command 'echo build' -Cwd 'L:\Proj\DemoApp' -DedupeKey 'demoapp-test-build'
        $projSwitch = Add-AgyTask -QueueDir $qDir -Title 'DemoApp switch-dev' -Triggers @('c') -Command 'echo switch' -Cwd 'L:\Proj\DemoApp'
        $projDual = Add-AgyTask -QueueDir $qDir -Title 'DemoApp dual' -Triggers @('c', 'idle') -Cwd 'L:\Proj\DemoApp'
        $otherProj = Add-AgyTask -QueueDir $qDir -Title 'OtherApp switch-dev' -Triggers @('c') -Command 'echo other' -Cwd 'L:\Proj\OtherApp'
        $cleaned = @(Clear-AgyProjectBuildTasks -QueueDir $qDir -ProjectName 'DemoApp' -ProjectDir 'L:\Proj\DemoApp' -Trigger 'c')
        Assert-Equals -TestName 'Test-JsonQueue_ProjectCleanup_Count' -Expected 3 -Actual $cleaned.Count
        Assert-Equals -TestName 'Test-JsonQueue_ProjectCleanup_BuildRemoved' -Expected $false -Actual (Test-Path -LiteralPath $projBuild.Path)
        Assert-Equals -TestName 'Test-JsonQueue_ProjectCleanup_SwitchRemoved' -Expected $false -Actual (Test-Path -LiteralPath $projSwitch.Path)
        Assert-Equals -TestName 'Test-JsonQueue_ProjectCleanup_OtherKept' -Expected $true -Actual (Test-Path -LiteralPath $otherProj.Path)
        $dualAfter = @(Get-AgyOpenTasks -QueueDir $qDir -Trigger 'idle' | Where-Object { $_.Id -eq $projDual.Id })
        Assert-Equals -TestName 'Test-JsonQueue_ProjectCleanup_DualKeptIdle' -Expected 1 -Actual $dualAfter.Count

        # Expired done cleanup (>7 days)
        $doneDir = Join-Path $qDir 'done'
        $oldFile = Join-Path $doneDir 'old-task.json'
        $oldJson = @{ id = 'old-task'; completedAt = [DateTimeOffset]::Now.AddDays(-10).ToString('o') } | ConvertTo-Json
        [System.IO.File]::WriteAllText($oldFile, $oldJson, (New-Object System.Text.UTF8Encoding $false))
        $pruned = Clear-AgyExpiredDoneTasks -QueueDir $qDir -RetentionDays 7
        Assert-Equals -TestName 'Test-JsonQueue_PrunedOldDone' -Expected 1 -Actual $pruned
        Assert-Equals -TestName 'Test-JsonQueue_OldDoneRemoved' -Expected $false -Actual (Test-Path -LiteralPath $oldFile)
        Assert-Equals -TestName 'Test-JsonQueue_RecentDoneKept' -Expected $true -Actual (Test-Path -LiteralPath (Join-Path $doneDir "$($t1.Id).json"))
    } finally {
        Remove-Item -LiteralPath $qDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Test-ResolveAgyTaskSelection {
    $s1 = @(Resolve-AgyTaskSelection -InputText '2' -MaxIndex 4)
    Assert-Equals -TestName 'Test-Select_Single' -Expected '2' -Actual ($s1 -join ',')

    $s2 = @(Resolve-AgyTaskSelection -InputText '3 1' -MaxIndex 4)
    Assert-Equals -TestName 'Test-Select_SpaceOrder' -Expected '3,1' -Actual ($s2 -join ',')

    $s3 = @(Resolve-AgyTaskSelection -InputText '2, 4;1+3' -MaxIndex 4)
    Assert-Equals -TestName 'Test-Select_MixedSeparators' -Expected '2,4,1,3' -Actual ($s3 -join ',')

    $s4 = @(Resolve-AgyTaskSelection -InputText '2 1 2' -MaxIndex 4)
    Assert-Equals -TestName 'Test-Select_DedupeOrder' -Expected '2,1' -Actual ($s4 -join ',')

    Assert-Equals -TestName 'Test-Select_OutOfRange' -Expected 0 -Actual (@(Resolve-AgyTaskSelection -InputText '1 5' -MaxIndex 4)).Count
    Assert-Equals -TestName 'Test-Select_Zero' -Expected 0 -Actual (@(Resolve-AgyTaskSelection -InputText '0' -MaxIndex 4)).Count
    Assert-Equals -TestName 'Test-Select_InvalidToken' -Expected 0 -Actual (@(Resolve-AgyTaskSelection -InputText '1 foo' -MaxIndex 4)).Count
    Assert-Equals -TestName 'Test-Select_Empty' -Expected 0 -Actual (@(Resolve-AgyTaskSelection -InputText '' -MaxIndex 4)).Count
}

Test-GetOpenIdleTasks
Test-ShouldRunIdleTasksBranches
Test-IdleAlertThresholds
Test-ConfigLoads
Test-JsonTaskQueue
Test-ResolveAgyTaskSelection

Write-Output "Tests finished: Passed=$($script:Passed), Failed=$($script:Failed)"
if ($script:Failed -gt 0) {
    exit 1
}
