<#
.SYNOPSIS
Creates the scheduled task that runs a program with start.cmd, and starts it.

.DESCRIPTION
Run it as an administrator. The task starts with the server, before anybody signs in, and brings the program back within a minute
after a crash. Run it again to create the task anew: that restarts the program. An account of new-account.ps1 gets a new password each
time, which only Windows knows. What the program has encrypted with the password of its account (DPAPI) cannot be read after that.
Guide: docs/by-hand/windows-service.md

Exit codes: 0 = done, 1 = Windows did not accept the task, 2 = nothing was changed.

.PARAMETER Name
The name of the task.

.PARAMETER Start
The whole path of start.cmd, in the folder of the application.

.PARAMETER Account
Who runs the program: an account of new-account.ps1, such as SERVER01\my-app, or a managed account of the domain, such as
EXAMPLE\my-app$. Without it, the account of the task stays as it is, and a new task gets LOCAL SERVICE, which other programs use too.

.EXAMPLE
.\by-hand\windows\register-task.ps1 my-app 'D:\Apps\my-app\start.cmd' "$env:COMPUTERNAME\my-app"
#>
[CmdletBinding()]
param([string]$Name, [string]$Start, [string]$Account)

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
    $old = Get-StartFile $Name
    if ($old -and $old -ne $Start) { Stop-Check "There is a task $Name already, and it runs $old" }
    $user = if ($Account) { Get-TaskAccount $Account } else { Get-CurrentAccount $Name }
    foreach ($path in $Start, $release) {
        if (-not (Test-CanRead $path $user.Sid)) { Stop-Check "$($user.Name) cannot read $path. Run:`n  icacls.exe '$folder' /grant '*$($user.Sid):(OI)(CI)RX'$(if ($user.Kind -eq 'service') { "`nIf the application has an account of its own, name it at the end of the command instead." })" }
    }
    if ($runtime -and -not (Test-CanRead $runtime $user.Sid)) { Stop-Check "$($user.Name) cannot read $runtime. Install it for all users, below C:\Program Files." }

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
    }
    switch ($user.Kind) {
        'service' { $task.Principal = New-ScheduledTaskPrincipal -UserId $user.Sid -LogonType ServiceAccount }
        # Windows gets the password from the domain.
        'managed' { $task.Principal = New-ScheduledTaskPrincipal -UserId $user.Name -LogonType Password }
        # Task Scheduler needs the password once, and keeps it. Nobody else ever does, so it is a new one each time.
        'local' { $task += @{ User = $user.Name; Password = New-RandomPassword } }
    }
    $code = 1
    if ($old) { Stop-Program $Name $old }
    if ($user.Kind -eq 'local') { Set-LocalUser -SID $user.Sid -Password (New-Object System.Net.NetworkCredential '', $task.Password).SecurePassword -ErrorAction Stop }
    $null = Register-ScheduledTask @task -Force
    Start-Program $Name
    $code = 0
    Write-Host "The task $Name runs $Start as $($user.Name), with the server and again after a crash."
} catch { Write-Host "ERROR: $($_.Exception.Message)" }
exit $code
