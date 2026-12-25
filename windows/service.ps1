<#
.SYNOPSIS
Starts, stops and shows the services of this toolkit, like systemctl and journalctl on Linux.

.DESCRIPTION
Run it as an administrator. Use it instead of "End" in Task Scheduler, which cuts a program off without a warning.

.EXAMPLE
.\windows\service.ps1 list

.EXAMPLE
.\windows\service.ps1 restart my-app

.EXAMPLE
.\windows\service.ps1 log my-app -Follow
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)][ValidateSet('list', 'status', 'start', 'stop', 'restart', 'log')][string]$Action,
    [Parameter(Position = 1)][string]$Name,
    [int]$Lines = 50,
    [switch]$Follow
)

. (Join-Path $PSScriptRoot 'lib.ps1')

function Get-Status($Plan) {
    $status = [ordered]@{ Name = $Plan.Name; Type = $Plan.Type; State = 'not running'; Account = $Plan.Account; Config = $Plan.ConfigFile }
    if ($Plan.Native) {
        $status.State = "$((Get-Service -Name $Plan.Name).Status)".ToLowerInvariant()
        return [pscustomobject]$status
    }
    $state = Get-RunState $Plan.Name
    if (Test-TaskRunning $Plan.Name) { $status.State = if ($state) { $state.State } else { 'starting' } }
    if ($state) {
        if (-not $Plan.Schedule) { $status.Restarts = [Math]::Max(0, $state.Starts - 1) }
        $status.LastExitCode = $state.ExitCode
        $status.Since = $state.Time
    }
    if ($Plan.Schedule) { $status.NextRun = (Get-ScheduledTaskInfo -TaskPath $PtkTaskPath -TaskName $Plan.Name).NextRunTime }
    $status.Log = Get-LogFile $Plan.Name
    return [pscustomobject]$status
}

try {
    if (-not (Test-Administrator)) { Stop-Check 'This needs administrator rights. Open PowerShell with "Run as administrator".' }
    if ($Action -eq 'list') {
        Get-ChildItem -LiteralPath $PtkRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $plan = Get-InstalledPlan $_.Name
            if ($plan) { Get-Status $plan }
        } | Format-Table Name, Type, State, Account -AutoSize
        exit 0
    }
    if ($Name -cnotmatch '^[a-z][a-z0-9-]{0,30}$') { Stop-Check "Name a service, for example: service.ps1 $Action my-app" }
    $plan = Get-InstalledPlan $Name
    if (-not $plan) { Stop-Check "$Name is not installed. See: service.ps1 list" }
    if ($Action -eq 'log' -and $plan.Native) { Stop-Check 'A native Windows service writes its own log, often the event log.' }
} catch [System.InvalidOperationException] {
    Write-Host "ERROR: $($_.Exception.Message)"
    exit 2
}

switch ($Action) {
    'status' { Get-Status $plan | Format-List }
    'start' { Start-Installed $plan }
    'stop' { Stop-Installed $plan }
    'restart' { Stop-Installed $plan; Start-Installed $plan }
    'log' {
        if ($Follow) { Get-Content -LiteralPath (Get-LogFile $Name) -Tail $Lines -Encoding UTF8 -Wait }
        else { Get-LogTail $Name $Lines }
    }
}
exit 0
