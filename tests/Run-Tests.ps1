Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$testFile = $MyInvocation.MyCommand.Path
$testFileName = Split-Path -Leaf $testFile

Import-Module (Join-Path $repoRoot 'scripts\Config.psm1') -Force
Import-Module (Join-Path $repoRoot 'scripts\TaskQueue.psm1') -Force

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
}

function Test-ConfigLoads {
    $cfg = Get-AgyIdleTasksConfig -RepoRoot $repoRoot
    Assert-Equals -TestName 'Test-Config_IdleMinutes' -Expected 5 -Actual ([int]$cfg.idleMinutes)
    Assert-Equals -TestName 'Test-Config_Interval' -Expected 2 -Actual ([int]$cfg.checkIntervalMinutes)
}

Test-GetOpenIdleTasks
Test-ShouldRunIdleTasksBranches
Test-ConfigLoads

Write-Output "Tests finished: Passed=$($script:Passed), Failed=$($script:Failed)"
if ($script:Failed -gt 0) {
    exit 1
}
