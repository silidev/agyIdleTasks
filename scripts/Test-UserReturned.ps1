param(
    [double]$MinIdleSeconds = 30,
    [switch]$Notify
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'NativeSensors.psm1') -Force

$idleSeconds = Get-UserIdleSeconds
if ($idleSeconds -lt $MinIdleSeconds) {
    if ($Notify) {
        try {
            pwsh -NoProfile -WindowStyle Hidden -Command "Import-Module BurntToast; New-BurntToastNotification -Text 'agyIdleTasks paused', 'User returned to PC; remaining idle tasks will run later.'" | Out-Null
        } catch {
            # Ignore toast errors so exit code 1 still signals pause cleanly.
        }
    }
    exit 1
}

exit 0
