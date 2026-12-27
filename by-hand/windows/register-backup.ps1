<#
.SYNOPSIS
Creates the scheduled task that runs backup.ps1 every night.

.DESCRIPTION
Run it as an administrator. The task is called like the application, with "-backup" at the end. It runs as the system, which is the
account of the computer on the network, such as EXAMPLE\SERVER01$: this one has to be allowed to write to the target.
To change a value, run it again with all of them. Guides: docs/by-hand/iis.md, docs/by-hand/windows-service.md and
docs/by-hand/go-live-windows.md

Exit codes: 0 = done, 1 = Windows did not accept the task, 2 = nothing was changed.

.PARAMETER Name
The name of the application.

.PARAMETER Folder
The whole path of the folder with the data. backup.ps1 has to be next to it.

.PARAMETER Target
Where the files go, best a share of another server. A folder of its own for each application.

.PARAMETER At
When it runs.

.PARAMETER Keep
How many files stay.

.PARAMETER Report
An address of your monitoring, http or https, that is called after each success. The monitoring complains when no call comes.

.EXAMPLE
.\by-hand\windows\register-backup.ps1 my-app 'C:\Program Files\my-app\data' '\\backup.example.com\my-app'

.EXAMPLE
.\by-hand\windows\register-backup.ps1 my-app 'C:\Program Files\my-app\data' '\\backup.example.com\my-app' -Report 'https://monitoring.example.com/ping/my-app'
#>
[CmdletBinding()]
param([string]$Name, [string]$Folder, [string]$Target, [string]$At = '03:30', [int]$Keep = 14, [string]$Report)

. (Join-Path $PSScriptRoot 'shared.ps1')

$code = 2
try {
    Assert-AppName $Name
    if ($At -notmatch '\A([01]\d|2[0-3]):[0-5]\d\z') { Stop-Check "'$At' is not a time such as 03:30" }
    if ($Keep -lt 1) { Stop-Check 'At least one file has to stay.' }
    if ($Target -notmatch '\A(?:[A-Za-z]:\\|\\\\)[^"%*?<>|]+\z') { Stop-Check "'$Target' is not the whole path of a folder, such as \\backup.example.com\my-app" }
    if ($Report -and -not (Test-ReportAddress $Report)) { Stop-Check 'What follows -Report is not an address that can be called. It starts with http:// or https://, and has no spaces and quotes.' }
    $Folder = Resolve-Existing $Folder 'folder'
    Assert-Administrator
    # The letter of a share belongs to whoever is signed in. The system does not have it.
    if ($Target -match '\A[A-Za-z]:' -and "$((New-Object System.IO.DriveInfo $Target.Substring(0, 1)).DriveType)" -eq 'Network') {
        Stop-Check "The task cannot see the drive $($Target.Substring(0, 2)). Name the share itself, such as \\backup.example.com\my-app"
    }
    $base = Split-Path $Folder -Parent
    $script = Join-Path $base 'backup.ps1'
    if (-not (Test-Path -LiteralPath $script -PathType Leaf)) { Stop-Check "There is no $script. Run:`n  Copy-Item '$(Join-Path $PSScriptRoot 'backup.ps1')' '$base'" }
    # An older copy would refuse the value, and every backup would fail.
    if ($Report -and [System.IO.File]::ReadAllText($script) -notmatch '\[string\]\$Report') { Stop-Check "$script is older than -Report. Run:`n  Copy-Item '$(Join-Path $PSScriptRoot 'backup.ps1')' '$base'" }
    # The system runs this file, so nobody else may change it.
    Assert-SafePath $base, $script
    $task = "$Name-backup"
    $old = Get-ScheduledTask -TaskPath '\' -TaskName $task -ErrorAction SilentlyContinue
    if ($old -and "$(@($old.Actions)[0].Arguments)" -notmatch '\\backup\.ps1(?:"|\s|\z)') { Stop-Check "There is a task $task already that does something else." }

    $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $script, '-Folder', $Folder, '-Target', $Target.TrimEnd('\'), '-Keep', "$Keep")
    if ($Report) { $arguments += '-Report', $Report }
    $job = @{
        TaskPath = '\'
        TaskName = $task
        Action = New-ScheduledTaskAction -Execute $PowerShellExe -Argument (ConvertTo-CommandLine $arguments)
        Trigger = New-ScheduledTaskTrigger -Daily -At $At
        # Without a limit, a run that hangs would block all later ones.
        Settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 2)
        Principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount
    }
    $code = 1
    $null = Register-ScheduledTask @job -Force
    $code = 0
    Write-Host "The task $task writes $Folder to $Target every day at $At, and keeps $Keep files.$(if ($Report) { " After each success, it calls $(([uri]$Report).Host)." }) Run it now: Start-ScheduledTask $task"
} catch { Write-Host "ERROR: $($_.Exception.Message)" }
exit $code
