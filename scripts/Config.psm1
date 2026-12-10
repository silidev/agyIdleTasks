Set-StrictMode -Version Latest

function Get-AgyIdleTasksStateDir {
    <#
    .SYNOPSIS
    Returns the local machine state directory outside Dropbox.
    #>
    $dir = Join-Path $env:LOCALAPPDATA 'agyIdleTasks'
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    return $dir
}

function Get-AgyIdleTasksConfig {
    <#
    .SYNOPSIS
    Loads config.json (falling back to config.example.json) with safe defaults.
    #>
    param([Parameter(Mandatory)][string]$RepoRoot)

    $defaults = [ordered]@{
        enabled                    = $true
        dryRun                     = $false
        tasksFilePath              = ''
        idleMinutes                = 5
        checkIntervalMinutes       = 2
        maxAudioPeak               = 0.01
        agyCommand                 = 'agy'
        agyModel                   = ''
        agyMode                    = 'auto'
        dangerouslySkipPermissions = $true
        maxRunMinutes              = 45
        notifyOnPause              = $true
        logMaxLines                = 1000
    }

    $configPath = Join-Path $RepoRoot 'config.json'
    if (-not (Test-Path -LiteralPath $configPath)) {
        $configPath = Join-Path $RepoRoot 'config.example.json'
    }

    $loaded = $null
    if (Test-Path -LiteralPath $configPath) {
        $loaded = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }

    $result = @{}
    foreach ($key in $defaults.Keys) {
        if ($null -ne $loaded -and ($loaded.PSObject.Properties.Name -contains $key)) {
            $result[$key] = $loaded.$key
        } else {
            $result[$key] = $defaults[$key]
        }
    }
    return [pscustomobject]$result
}

function Write-AgyIdleLog {
    <#
    .SYNOPSIS
    Appends a timestamped log line and trims the log file to logMaxLines.
    #>
    param(
        [Parameter(Mandatory)][string]$Message,
        [int]$MaxLines = 1000
    )

    $logPath = Join-Path (Get-AgyIdleTasksStateDir) 'agyIdleTasks.log'
    $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    Add-Content -LiteralPath $logPath -Value "[$stamp] $Message" -Encoding UTF8

    if ($MaxLines -gt 0 -and (Test-Path -LiteralPath $logPath)) {
        $lines = @(Get-Content -LiteralPath $logPath -Encoding UTF8)
        if ($lines.Count -gt $MaxLines) {
            $trimmed = $lines[($lines.Count - $MaxLines)..($lines.Count - 1)]
            Set-Content -LiteralPath $logPath -Value $trimmed -Encoding UTF8
        }
    }
}

function Invoke-WithStateLock {
    <#
    .SYNOPSIS
    Runs a scriptblock under a per-session named mutex.
    #>
    param([Parameter(Mandatory)][scriptblock]$Action)

    $createdNew = $false
    $mutex = New-Object System.Threading.Mutex($false, 'Local\agyIdleTasks_StateMutex', [ref]$createdNew)
    $acquired = $false
    try {
        $acquired = $mutex.WaitOne([TimeSpan]::FromSeconds(10))
        if (-not $acquired) {
            throw 'Timed out waiting for Local\agyIdleTasks_StateMutex.'
        }
        return & $Action
    } finally {
        if ($acquired) {
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
    }
}

Export-ModuleMember -Function Get-AgyIdleTasksStateDir, Get-AgyIdleTasksConfig, Write-AgyIdleLog, Invoke-WithStateLock
