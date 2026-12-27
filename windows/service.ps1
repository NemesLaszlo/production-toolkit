<#
.SYNOPSIS
Starts, stops and shows the services of this toolkit, like systemctl and journalctl on Linux.

.DESCRIPTION
Run it as an administrator. Use it instead of "End" in Task Scheduler, which cuts a program off without a warning.

.PARAMETER Strict
For "status": ends with exit code 1 when the service does not work, so that a script can ask too.

.EXAMPLE
.\windows\service.ps1 list

.EXAMPLE
.\windows\service.ps1 restart my-app

.EXAMPLE
.\windows\service.ps1 log my-app -Follow

.EXAMPLE
.\windows\service.ps1 history my-app
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)][ValidateSet('list', 'status', 'start', 'stop', 'restart', 'log', 'history')][string]$Action,
    [Parameter(Position = 1)][string]$Name,
    [int]$Lines = 50,
    [switch]$Follow,
    [switch]$Strict
)

. (Join-Path $PSScriptRoot 'lib.ps1')

function Get-NextRun($Plan) { return (Get-ScheduledTaskInfo -TaskPath $PtkTaskPath -TaskName $Plan.Name).NextRunTime }

function Get-Status($Plan) {
    $status = [ordered]@{ Name = $Plan.Name; Type = $Plan.Type; State = Get-State $Plan; Runs = Get-PlanValue $Plan 'Runs' $Plan.Image; Account = $Plan.Account; Config = $Plan.ConfigFile }
    if ($Plan.Type -eq 'iis') {
        $status.Address = "$(if ($Plan.Certificate) { 'https' } else { 'http' })://$($Plan.HostName)"
        return [pscustomobject]$status
    }
    if ($Plan.Native) { return [pscustomobject]$status }
    $state = Get-RunState $Plan.Name
    if ($state) {
        if (-not $Plan.Schedule) { $status.Restarts = [Math]::Max(0, $state.Starts - 1) }
        $status.LastExitCode = $state.ExitCode
        $status.Since = $state.Time
    }
    if ($Plan.Schedule) { $status.NextRun = Get-NextRun $Plan }
    $status.Log = Get-LogFile $Plan.Name
    return [pscustomobject]$status
}

# A job rests between its runs, and works when the last one ended well.
function Test-Healthy($Plan, $Status) {
    if ($Plan.Schedule) { return $Status.State -eq 'running' -or -not (Get-PlanValue $Status 'LastExitCode' 0) }
    return $Status.State -eq 'running' -and -not ($Plan.HealthUrl -and (Test-Answer $Plan))
}

# The task needs a moment until the program runs.
function Show-State($Plan, [string]$Action) {
    if ($Plan.Schedule) {
        if ($Action -eq 'stop') { Write-Host "$($Plan.Name) was stopped. Its next run: $(Get-NextRun $Plan)" }
        else { Write-Host "$($Plan.Name) runs now. Look at it with: $ToolkitCommand logs $($Plan.Name)" }
        return
    }
    if ($Action -ne 'stop') {
        for ($i = 0; $i -lt 20 -and (Get-State $Plan) -ne 'running'; $i++) { Start-Sleep -Milliseconds 500 }
    }
    Write-Host "$($Plan.Name) is $(Get-State $Plan)"
}

# IIS has no console output, so this shows the event log.
function Show-SiteEvent($Plan, [int]$Lines, [switch]$Follow) {
    $events = @(Get-SiteEvent $Plan $Lines)
    if (-not $events) { Write-Host "Windows has no events about $($Plan.Name). Requests are in the log of IIS: $(Get-SiteLogFolder $Plan.Name)\W3SVC$($Plan.SiteId)" }
    $events | ForEach-Object { Format-SiteEvent $_ }
    $last = if ($events) { $events[-1].TimeCreated } else { [DateTime]::Now }
    while ($Follow) {
        Start-Sleep -Seconds 2
        foreach ($entry in @(Get-SiteEvent $Plan 100 $last)) {
            Format-SiteEvent $entry
            $last = $entry.TimeCreated
        }
    }
}

try {
    if (-not (Test-Administrator)) { Stop-Check 'This needs administrator rights. Open PowerShell with "Run as administrator".' }
    if ($Action -eq 'list') {
        $all = @(Get-ChildItem -LiteralPath $PtkRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                $plan = Get-InstalledPlan $_.Name
                if ($plan) { Get-Status $plan }
            })
        if ($all) { $all | Format-Table Name, Type, State, Runs, Account -AutoSize }
        else { Write-Host "Nothing is installed yet. Start with: $ToolkitCommand new my-app" }
        exit 0
    }
    if ($Action -eq 'history') {
        if ($Name -and $Name -cnotmatch '^[a-z][a-z0-9-]{0,30}$') { Stop-Check "Name a service, for example: service.ps1 $Action my-app" }
        $entries = @(if (Test-Path -LiteralPath (Get-HistoryFile)) { [System.IO.File]::ReadAllLines((Get-HistoryFile)) })
        if ($Name) { $entries = @($entries | Where-Object { ($_ -split '  ')[1] -ceq $Name }) }
        if ($entries) { $entries } else { Write-Host "There is no installation$(if ($Name) { " of $Name" }) in $(Get-HistoryFile) yet." }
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
    'status' {
        $status = Get-Status $plan
        if ($plan.HealthUrl) {
            $problem = Test-Answer $plan
            $status | Add-Member -NotePropertyMembers @{ Health = $(if ($problem) { $problem } else { "$($plan.HealthUrl) answers" }) }
        }
        $status | Format-List
        if ($Strict -and -not (Test-Healthy $plan $status)) { exit 1 }
    }
    'start' { Start-Installed $plan; Show-State $plan $Action }
    'stop' { Stop-Installed $plan; Show-State $plan $Action }
    'restart' { Stop-Installed $plan; Start-Installed $plan; Show-State $plan $Action }
    'log' {
        if ($plan.Type -eq 'iis') { Show-SiteEvent $plan $Lines -Follow:$Follow }
        elseif ($Follow) { Get-Content -LiteralPath (Get-LogFile $Name) -Tail $Lines -Encoding UTF8 -Wait }
        else { Get-LogTail $Name $Lines }
    }
}
exit 0
