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
$stopped = $false # the old task ran, and the new one is not there yet
try {
    Assert-AppName $Name
    $Start = Resolve-Existing $Start 'file'
    if ([IO.Path]::GetExtension($Start) -ne '.cmd') { Stop-Check "$Start is not a .cmd file." }
    Assert-Administrator
    $folder = Split-Path $Start -Parent
    $release = Join-Path $folder "releases\$(Get-StartVersion $Start)"
    if (-not (Test-Path -LiteralPath $release -PathType Container)) { Stop-Check "$Start names a version that has no folder: $release" }
    $runtime = Get-Runtime $Start
    if ($runtime -and -not (Test-Path -LiteralPath $runtime -PathType Leaf)) { Stop-Check "The last line of $Start names a program that is not there: $runtime" }
    Assert-FolderSafety (@($folder, $Start, $release) + @($runtime | Where-Object { $_ }))
    $old = Get-StartFile $Name
    if ($old -and $old -ne $Start) { Stop-Check "There is a task $Name already, and it runs $old" }
    $user = if ($Account) { Get-TaskAccount $Account } else { Get-CurrentAccount $Name }
    foreach ($path in $Start, $release) {
        if (-not (Test-CanRead $path $user.Sid)) { Stop-Check "$($user.Name) cannot read $path. Run:`n  icacls.exe '$folder' /grant '*$($user.Sid):(OI)(CI)RX'$(if ($user.Kind -eq 'service') { "`nIf the application has an account of its own, name it at the end of the command instead." })" }
    }
    if ($runtime -and -not (Test-CanRead $runtime $user.Sid)) { Stop-Check "$($user.Name) cannot read $runtime. Install it for all users, below C:\Program Files." }
    if ($user.Kind -eq 'local') {
        $others = @(Get-OtherUse $user $Name)
        if ($others) {
            Stop-Check ("$($user.Name) also runs $($others -join ', '). The account gets a new password here, so that would not start any more.`n" +
                "Give each program an account of its own. This creates one: $(Get-CommandText 'new-account.ps1') NAME")
        }
    }

    $task = @{
        TaskPath = '\'
        TaskName = $Name
        Action = New-ScheduledTaskAction -Execute "$System32\cmd.exe" -Argument "/d /c `"`"$Start`"`""
        Trigger = New-ServiceTrigger
        Settings = New-TaskSetting
    }
    # Windows gets the password of a managed account from the domain.
    if ($user.Kind -eq 'managed') { $task.Principal = New-ScheduledTaskPrincipal -UserId $user.Name -LogonType Password }
    if ($user.Kind -eq 'service') { $task.Principal = New-ScheduledTaskPrincipal -UserId $user.Sid -LogonType ServiceAccount }
    $code = 1
    if ($old) {
        $stopped = "$((Get-ScheduledTask -TaskPath '\' -TaskName $Name).State)" -ne 'Disabled'
        Stop-Program $Name $old
    }
    if ($user.Kind -eq 'local') {
        # Task Scheduler needs the password once, and keeps it. Nobody else ever does, so it is a new one each time.
        $password = New-RandomPassword
        Set-LocalUser -SID $user.Sid -Password $password -ErrorAction Stop
        Register-PasswordTask $task $user.Name $password
    } else { $null = Register-ScheduledTask @task -Force }
    $stopped = $false
    Start-Program $Name
    $code = 0
    Write-Host "The task $Name runs $Start as $($user.Name), with the server and again after a crash."
} catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    if ($stopped) {
        try { Start-Program $Name } catch { Write-Host "ERROR: The old task did not start again: $($_.Exception.Message)" }
        Write-Host "The task $Name is still the old one, and was told to start again. It cannot when its account has the new password already."
        Write-Host 'When the cause of the error is gone, run this script again.'
    }
}
exit $code
