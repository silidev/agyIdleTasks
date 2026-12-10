param(
    [string]$TaskName = 'agyIdleTasks'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'Config.psm1') -Force

$repoRoot = Split-Path -Parent $PSScriptRoot
$config = Get-AgyIdleTasksConfig -RepoRoot $repoRoot
$intervalMinutes = [math]::Max(1, [int]$config.checkIntervalMinutes)

# Place the wscript wrapper on local C: storage so ticks while L: is encrypted exit silently.
$stateDir = Get-AgyIdleTasksStateDir
$localVbsPath = Join-Path $stateDir 'Run-Hidden.vbs'
$targetScript = (Join-Path $PSScriptRoot 'Invoke-IdleTasksCheck.ps1').Replace('"', '""')
$vbsContent = @"
Option Explicit

Dim fso, targetScript, shell, cmd
targetScript = "$targetScript"
Set fso = CreateObject("Scripting.FileSystemObject")
If Not fso.FileExists(targetScript) Then
    WScript.Quit 0
End If

Set shell = CreateObject("WScript.Shell")
cmd = "powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & targetScript & """"
shell.Run cmd, 0, False
"@
[System.IO.File]::WriteAllText($localVbsPath, $vbsContent, [System.Text.Encoding]::Default)

$wscriptPath = Join-Path $env:WINDIR 'System32\wscript.exe'
$userId = "$env:USERDOMAIN\$env:USERNAME"

$action = New-ScheduledTaskAction -Execute $wscriptPath -Argument "`"$localVbsPath`""
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $intervalMinutes)
$principal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 60)

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger $trigger `
    -Principal $principal `
    -Settings $settings `
    -Description 'Processes queued Antigravity idle tasks when the user is away from the PC.' `
    -Force | Out-Null

Write-Output "Registered scheduled task '$TaskName' (every $intervalMinutes min) for $userId."
