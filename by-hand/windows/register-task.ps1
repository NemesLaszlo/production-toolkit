<#
.SYNOPSIS
Creates the scheduled task that runs a program with start.cmd, and starts it.

.DESCRIPTION
Run it as an administrator. The task starts with the server, before anybody signs in, and brings the program back within a minute
after a crash. It runs as LOCAL SERVICE, an account with few rights. Run it again to create the task anew: that restarts the program.
Guide: docs/by-hand/windows-service.md

Exit codes: 0 = done, 1 = Windows did not accept the task, 2 = nothing was changed.

.PARAMETER Name
The name of the task.

.PARAMETER Start
The whole path of start.cmd, in the folder of the application.

.EXAMPLE
.\by-hand\windows\register-task.ps1 my-app 'C:\Program Files\my-app\start.cmd'
#>
[CmdletBinding()]
param([string]$Name, [string]$Start)

. (Join-Path $PSScriptRoot 'shared.ps1')

$code = 2
try {
    Assert-AppName $Name
    $Start = Resolve-Existing $Start 'file'
    if ([System.IO.Path]::GetExtension($Start) -ne '.cmd') { Stop-Check "$Start is not a .cmd file." }
    Assert-Administrator
    $folder = Split-Path $Start -Parent
    $release = Join-Path $folder "releases\$(Get-StartVersion $Start)"
    if (-not (Test-Path -LiteralPath $release -PathType Container)) { Stop-Check "$Start names a version that has no folder: $release" }
    $runtime = Get-Runtime $Start
    if ($runtime -and -not (Test-Path -LiteralPath $runtime -PathType Leaf)) { Stop-Check "The last line of $Start names a program that is not there: $runtime" }
    Assert-SafePath (@($folder, $Start, $release) + @($runtime | Where-Object { $_ }))
    foreach ($path in $Start, $release) {
        if (-not (Test-CanRead $path 'S-1-5-19')) { Stop-Check "LOCAL SERVICE cannot read $path. Run:`n  icacls.exe '$folder' /grant '*S-1-5-19:(OI)(CI)RX'" }
    }
    if ($runtime -and -not (Test-CanRead $runtime 'S-1-5-19')) { Stop-Check "LOCAL SERVICE cannot read $runtime. Install it for all users, below C:\Program Files." }
    $old = Get-StartFile $Name
    if ($old -and $old -ne $Start) { Stop-Check "There is a task $Name already, and it runs $old" }

    # Windows ignores the trigger of every minute while the program runs. After a crash, it brings the program back. "If the task
    # fails, restart" does not: it is about tasks that could not be started.
    $again = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 1)
    # The defaults are made for small chores: they end a task after three days and on battery power, and give it a low priority.
    $settings = @{
        MultipleInstances = 'IgnoreNew'; ExecutionTimeLimit = [TimeSpan]::Zero; Priority = 5; StartWhenAvailable = $true
        AllowStartIfOnBatteries = $true; DontStopIfGoingOnBatteries = $true; DontStopOnIdleEnd = $true
    }
    $task = @{
        TaskPath = '\'
        TaskName = $Name
        Action = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\cmd.exe') -Argument "/d /c `"`"$Start`"`""
        Trigger = (New-ScheduledTaskTrigger -AtStartup), $again
        Settings = New-ScheduledTaskSettingsSet @settings
        Principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-19' -LogonType ServiceAccount
    }
    $code = 1
    if ($old) { Stop-Program $Name $old }
    $null = Register-ScheduledTask @task -Force
    Start-Program $Name
    $code = 0
    Write-Host "The task $Name runs $Start as LOCAL SERVICE, with the server and again after a crash."
} catch { Write-Host "ERROR: $($_.Exception.Message)" }
exit $code
