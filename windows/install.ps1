<#
.SYNOPSIS
Installs or updates a service, a scheduled job or a site in IIS from a service.conf file.

.DESCRIPTION
Run it as an administrator. Everything that can fail is checked while the old version still runs. When the new version
does not come up, the old one is put back.

Exit codes: 0 = done, 1 = the new version did not come up, 2 = a check failed and nothing was changed.

.PARAMETER Config
The configuration file. The default is service.conf in the current folder.

.PARAMETER Check
Runs every check and installs nothing. Missing Docker images are downloaded.

.PARAMETER Print
Shows what would be installed and changes nothing. Works without administrator rights.

.PARAMETER Credential
Name and password of the account in ACCOUNT. Only needed for an ordinary user account.

.EXAMPLE
.\windows\install.ps1 -Config C:\Apps\my-app\service.conf
#>
[CmdletBinding()]
param(
    [string]$Config = 'service.conf',
    [switch]$Check,
    [switch]$Print,
    [pscredential]$Credential,
    # Only for update.ps1, which has the lock of this service already, and keeps it until its files are right again.
    [Parameter(DontShow)][object]$HeldLock
)

. (Join-Path $PSScriptRoot 'lib.ps1')
. (Join-Path $PSScriptRoot 'config.ps1')
. (Join-Path $PSScriptRoot 'checks.ps1')
. (Join-Path $PSScriptRoot 'accounts.ps1')

# ---- Installation

# From then on, other users of the server and other applications cannot read the program, not even its settings. The service gets its own
# right a moment later. Administrators stay the owner: whoever owns a file can always change it, and the program should not change itself.
# Only at the first installation, and only for a folder with the name of the service: somebody can count on the folder of a service that is
# installed already. audit.ps1 shows the command for that one. The files of a site without a program are public anyway.
function Protect-Folder($Plan) {
    if ('program', 'iis' -notcontains $Plan.Type -or ($Plan.Type -eq 'iis' -and -not $Plan.AspNetCore)) { return }
    if ((Split-Path $Plan.Folder -Leaf) -ne $Plan.Name -or -not (Get-WideReader $Plan.Folder)) { return }
    Write-Host "Closing $($Plan.Folder): from now on, only administrators and the service can read it"
    Invoke-AccessTool (Get-CloseArgument $Plan.Folder)
}

# The plan can hold variables with passwords, so only administrators and the service account may read the folder.
function Initialize-Folder($Plan, [string]$Sid) {
    $folder = Get-InstallFolder $Plan.Name
    $logs = Get-LogFolder $Plan.Name
    Assert-NoLink $Plan # again, because the old version ran until now
    $null = New-Item -ItemType Directory -Path (@($(if ($Plan.Type -eq 'iis') { $folder } else { $logs })) + $Plan.WritablePaths) -Force
    Invoke-AccessTool (Get-CloseArgument $folder)
    # Nobody but administrators has to read in the folder of a site. What it may do with its own folders, iis.ps1 looks after.
    if ($Plan.Type -eq 'iis' -or $Sid -eq 'S-1-5-18') { return }
    foreach ($path in @($folder) + @(Get-ReadFolder $Plan)) { Grant-Access $path 'RX' $Sid }
    foreach ($path in @($logs) + $Plan.WritablePaths) { Grant-Access $path 'M' $Sid }
    # "new" closes this file for everybody but administrators, because the account is not there yet.
    if ((Test-OwnAccount $Plan) -and $Plan.SecretFile) { Invoke-AccessTool @($Plan.SecretFile, '/grant:r', "*${Sid}:R", '/L') }
}

function Write-Plan($Plan) {
    $folder = Get-InstallFolder $Plan.Name
    [IO.File]::WriteAllText((Join-Path $folder 'service.json'), ($Plan | Select-Object * -ExcludeProperty Variables | ConvertTo-Json -Depth 5))
    if ($Plan.Type -eq 'iis') {
        # The variables, with the secrets of ENV_FILE, are in a file of their own and never in service.json. Going back needs the
        # old ones, and ENV_FILE can have changed since then.
        [IO.File]::WriteAllLines((Join-Path $folder 'variables.env'), [string[]]$Plan.Variables)
        return
    }
    foreach ($file in 'run.ps1', 'run.cs', 'lib.ps1') {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $folder -Force
        # A file from a downloaded archive is marked, and some policies then refuse to run it.
        Unblock-File -LiteralPath (Join-Path $folder $file)
    }
    if ($Plan.ComposeText) { [IO.File]::WriteAllText((Join-Path $folder 'compose.yaml'), $Plan.ComposeText) }
}

function Get-Trigger($Plan) {
    $schedule = $Plan.Schedule
    if (-not $schedule) { return New-ServiceTrigger }
    switch ($schedule.Kind) {
        'daily' { New-ScheduledTaskTrigger -Daily -At $schedule.Time }
        'weekly' { New-ScheduledTaskTrigger -Weekly -DaysOfWeek $schedule.Days -At $schedule.Time }
        'every' {
            $interval = New-TimeSpan -Minutes $schedule.Minutes
            New-ScheduledTaskTrigger -Once -At ([DateTime]::Now + $interval) -RepetitionInterval $interval
        }
    }
}

# Windows wants the password for every change of a task with an account of its own, and nobody knows it. A new one at each update is no way out:
# Windows could not read any more what the program has encrypted with it (DPAPI). So a task that is right stays as it is. The file task.txt says
# what was registered with the password that the account has now. The number in front goes up when the task itself changes below.
function Register-Task($Plan, [string]$Sid, [pscredential]$Credential) {
    $file = Join-Path (Get-InstallFolder $Plan.Name) 'task.txt'
    $made = ConvertTo-SortedText @(1, $Sid, $Plan.Schedule, $Plan.Description)
    if ((Test-Path -LiteralPath $file) -and [IO.File]::ReadAllText($file) -ceq $made -and (Test-OwnAccount $Plan) -and (Get-ServiceTask $Plan.Name)) {
        $null = Enable-ScheduledTask -TaskPath $PtkTaskPath -TaskName $Plan.Name
        return
    }
    if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
    $script = Join-Path (Get-InstallFolder $Plan.Name) 'run.ps1'
    $task = @{
        TaskPath = $PtkTaskPath; TaskName = $Plan.Name; Description = $Plan.Description; Force = $true
        Action = New-ScheduledTaskAction -Execute $PowerShellExe -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`""
        Trigger = Get-Trigger $Plan
        Settings = New-TaskSetting
    }
    if (Test-OwnAccount $Plan) {
        # Task Scheduler keeps the password, and nobody else ever knows it.
        $password = New-RandomPassword
        Set-LocalUser -SID $Sid -Password $password
        Register-PasswordTask $task "$env:COMPUTERNAME\$($Plan.Account)" $password
        [IO.File]::WriteAllText($file, $made)
        return
    }
    if (Test-PasswordAccount $Plan) {
        $task.RunLevel = 1 # Highest
        Register-PasswordTask $task $Credential.UserName $Credential.Password
        return
    }
    if ($Plan.Account.EndsWith('$')) {
        $task.Principal = New-ScheduledTaskPrincipal -UserId $Plan.Account -LogonType Password -RunLevel Highest
    } else {
        $task.Principal = New-ScheduledTaskPrincipal -UserId $Sid -LogonType ServiceAccount -RunLevel Highest
    }
    $null = Register-ScheduledTask @task
}

function Set-NativeService($Plan, [pscredential]$Credential) {
    $command = ConvertTo-CommandLine (@($Plan.Program) + $Plan.Arguments)
    # Without quotes around a path with spaces, Windows would try C:\Program.exe first.
    if (-not $command.StartsWith('"')) { $command = '"' + $Plan.Program + '"' + $command.Substring($Plan.Program.Length) }
    if (-not (Get-Service -Name $Plan.Name -ErrorAction SilentlyContinue)) {
        $null = New-Service -Name $Plan.Name -BinaryPathName $command -DisplayName $Plan.Name -StartupType Automatic
    }
    $account = switch ($BuiltinSids[$Plan.Account]) {
        'S-1-5-18' { 'LocalSystem' }
        'S-1-5-19' { 'NT AUTHORITY\LocalService' }
        'S-1-5-20' { 'NT AUTHORITY\NetworkService' }
        default { $Plan.Account }
    }
    $change = @{ PathName = $command; StartName = $account }
    # Only with a password: Windows refuses an empty one.
    if (Test-PasswordAccount $Plan) { $change.StartPassword = $Credential.GetNetworkCredential().Password }
    $result = Get-CimInstance Win32_Service -Filter "Name='$($Plan.Name)'" | Invoke-CimMethod -MethodName Change -Arguments $change
    if ($result.ReturnValue -ne 0) { throw "Windows did not accept the service, Win32_Service.Change returned $($result.ReturnValue)." }
    $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$($Plan.Name)"
    Set-ItemProperty -LiteralPath $key -Name Description -Value $Plan.Description
    if ($Plan.Environment) { $null = New-ItemProperty -LiteralPath $key -Name Environment -PropertyType MultiString -Value $Plan.Environment -Force }
    else { Remove-ItemProperty -LiteralPath $key -Name Environment -ErrorAction SilentlyContinue }
    $milliseconds = $Plan.RestartDelay * 1000
    foreach ($arguments in @('failure', $Plan.Name, 'reset=', '86400', 'actions=', "restart/$milliseconds/restart/$milliseconds/restart/$milliseconds"),
        @('failureflag', $Plan.Name, '1')) { # 1: an exit code other than 0 is a failure too, not only a crash
        $result = Invoke-Tool "$System32\sc.exe" $arguments
        if ($result.Code -ne 0) { throw "sc.exe $($arguments -join ' ') failed: $($result.Output)" }
    }
}

# The same for a site in IIS. It always asks for something, because an application that cannot start leaves its pool running
# and answers every request with an error.
function Wait-Site($Plan) {
    $end = [DateTime]::UtcNow.AddSeconds($Plan.HealthTimeout)
    $url = "$(Get-SiteAddress $Plan)/"
    $stable = 0
    $reason = "it did not become ready within $($Plan.HealthTimeout) seconds"
    while ([DateTime]::UtcNow -lt $end) {
        Start-Sleep -Seconds 1
        if ($Plan.HealthUrl) {
            $problem = Test-Answer $Plan
            if (-not $problem) { return }
        } else {
            $code = (Get-SiteAnswer $Plan $url).Code
            $problem = if ($code -eq 0) { "$url does not answer" } elseif ($code -ge 500) { "$url answers with the error $code" }
        }
        # IIS gives up on a pool that has crashed five times within five minutes.
        if ((Get-State $Plan) -eq 'stopped') { return 'the application crashed several times, and IIS stopped its application pool' }
        if ($problem) {
            $reason = $problem
            $stable = 0
            continue
        }
        $stable++
        if ($stable -ge 5) { return }
    }
    return $reason
}

# Returns nothing when the service works, or the reason why it does not.
function Wait-Ready($Plan) {
    if ($Plan.Type -eq 'iis') { return Wait-Site $Plan }
    $end = [DateTime]::UtcNow.AddSeconds($Plan.HealthTimeout)
    $started = [IO.File]::GetLastWriteTimeUtc((Get-RequestFile $Plan.Name))
    $seen = $false
    $stable = 0
    $reason = "it did not become ready within $($Plan.HealthTimeout) seconds"
    while ([DateTime]::UtcNow -lt $end) {
        Start-Sleep -Seconds 1
        if ($Plan.Native) {
            $status = "$((Get-Service -Name $Plan.Name).Status)"
            if ($status -eq 'Stopped') { return 'it stopped right after the start' }
            $running = $status -eq 'Running'
        } else {
            # An older state is from the version before. The time has to be read first: when run.ps1 writes between these two lines, the next
            # round sees the new state. The other way round, the "stopped" of the old version would come with the new time.
            $written = [IO.File]::GetLastWriteTimeUtc((Join-Path (Get-LogFolder $Plan.Name) 'state.json'))
            $state = Get-RunState $Plan.Name
            if (-not $state -or $written -lt $started) { continue }
            # Before the first start with a new account, Windows creates its profile. That can take half a minute, which is not the application's.
            if (-not $seen) { $end = [DateTime]::UtcNow.AddSeconds($Plan.HealthTimeout) }
            $seen = $true
            if ($state.Starts -gt 1 -or 'stopped', 'failed' -contains $state.State) { return 'it stopped right after the start' }
            $running = $state.State -eq 'running'
        }
        if ($running -and $Plan.Type -eq 'docker') {
            $id = @(Get-OwnContainer $Plan)
            if (-not $id) { $stable = 0; continue }
            $health = Invoke-Docker $Plan 'container', 'inspect', '--format', '{{if .State.Health}}{{.State.Health.Status}}{{end}}', $id[0]
            if ($health.Output -eq 'unhealthy') { return 'the health check of the image reports unhealthy' }
            $running = $health.Code -eq 0 -and $health.Output -ne 'starting'
        }
        if (-not $running) { $stable = 0; continue }
        if ($Plan.HealthUrl) {
            $reason = "$($Plan.HealthUrl) did not answer within $($Plan.HealthTimeout) seconds"
            if (Test-Answer $Plan) { continue }
            return
        }
        # Without a health check, five seconds without a crash have to be enough.
        $stable++
        if ($stable -ge 5) { return }
    }
    return $reason
}

function Install-Plan($Plan, [pscredential]$Credential) {
    if ($Plan.Type -eq 'iis') {
        Initialize-Folder $Plan ''
        Write-Plan $Plan
        $Plan.SiteId = (Invoke-IisTool 'set' $Plan.Name).SiteId # its name in the event log
        Write-Plan $Plan
        return
    }
    if ($Plan.Native) { Set-NativeService $Plan $Credential } # only after this, Windows knows the name of its account
    if (Test-OwnAccount $Plan) { Initialize-OwnAccount $Plan }
    $sid = Get-PlanSid $Plan
    Initialize-Folder $Plan $sid
    Write-Plan $Plan
    if ($Plan.Native) { return }
    # It starts with Start-Installed, and not already with the trigger of the next minute.
    if (-not $Plan.Schedule) { [IO.File]::WriteAllText((Get-RequestFile $Plan.Name), 'stop') }
    Register-Task $Plan $sid $Credential
}

# Every step is tried, whatever happened to the one before.
function Restore-Previous($Plan, $Old, [bool]$WasRunning, [string]$Reason, [DateTime]$Since, [pscredential]$Credential) {
    Write-Host "ERROR: $($Plan.Name) did not come up: $Reason."
    try {
        if ($Plan.Type -eq 'iis') {
            Write-Host 'What the event log of Windows says since the installation started:'
            # .NET writes its events a moment later.
            Start-Sleep -Seconds 2
            Get-SiteEvent $Plan 10 $Since | ForEach-Object { Write-Host "  $((Format-SiteEvent $_) -replace '\r?\n', "`n  ")" }
        } elseif (-not $Plan.Native) {
            Write-Host 'Its last log lines:'
            Get-LogTail $Plan.Name | ForEach-Object { Write-Host "  $_" }
        } else {
            Write-Host '  Windows keeps the reason in the event log: Get-WinEvent -LogName Application, System -MaxEvents 20'
        }
    } catch { Write-Host "  They could not be read: $($_.Exception.Message)" }
    if ($Plan.Account.EndsWith('$')) {
        Write-Host "  A managed account needs the right to log on as a batch job (task) or as a service (native service). Has $($Plan.Account) got it?"
    } elseif (Test-OwnAccount $Plan) {
        Write-Host "  If the program itself wrote nothing: a group policy can forbid $($Plan.Account) to log on as a batch job. The task needs that right."
        Write-Host "  Has somebody given it another password? Delete $(Join-Path (Get-InstallFolder $Plan.Name) 'task.txt'), and install again."
    }
    try { Stop-Installed $Plan } catch { Write-Host "  $($_.Exception.Message)" }
    if (-not $Old) {
        try {
            Remove-Installed $Plan
            $rest = Remove-OwnAccount $Plan
            if ($rest) { Write-Host "  Windows can keep the profile of its account until the next restart. This deletes it then:`n    $(Get-ProfileCommand $rest)" }
            Remove-InstallFolder $Plan.Name
            Write-Host 'It was removed again.'
            $result = 'failed, removed again'
        } catch {
            Write-Host "  It could not be removed completely: $($_.Exception.Message)"
            Write-Host "  Try it again with: $ToolkitCommand uninstall $($Plan.Name)"
            $result = 'failed, and it was not removed completely'
        }
        Write-History $Plan $result
        return
    }
    $result = 'failed, the previous version is back'
    Write-Host 'Putting the previous version back'
    try {
        Revoke-Access $Plan $Old
        Install-Plan $Old $Credential
        $rest = Remove-OwnAccount $Plan $Old
        if ($rest) { Write-Host "  Windows can keep the profile of the account $($Plan.Account) until the next restart. This deletes it then:`n    $(Get-ProfileCommand $rest)" }
    } catch {
        Write-Host "  This did not work completely: $($_.Exception.Message)"
        $result = 'failed, and the previous version did not come back completely'
    }
    if (-not $Old.Schedule -and -not $WasRunning) { Write-Host 'It was not running before, so it was not started.' }
    elseif (-not $Old.Schedule) {
        try { Start-Installed $Old } catch {
            Write-Host "  It could not be started: $($_.Exception.Message)"
            $result = 'failed, and the previous version did not start'
        }
    }
    Write-History $Plan $result
}

function Install-Service($Plan, $Old, [bool]$WasRunning, [pscredential]$Credential) {
    $started = [DateTime]::Now
    $reason = 'the installation was interrupted'
    try {
        if ($Old) {
            Write-Host "Stopping the installed version of $($Plan.Name)"
            # Otherwise the schedule could start it while its files are replaced. The registration switches it on again.
            if (-not $Old.Native -and $Old.Type -ne 'iis' -and (Get-ServiceTask $Old.Name)) { $null = Disable-ScheduledTask -TaskPath $PtkTaskPath -TaskName $Old.Name }
            Stop-Installed $Old
            Revoke-Access $Old $Plan
        } else {
            $null = New-Item -ItemType Directory -Path (Get-InstallFolder $Plan.Name) -Force
            [IO.File]::WriteAllText((Get-UnfinishedFile $Plan.Name), '')
            Protect-Folder $Plan
        }
        Install-Plan $Plan $Credential
        if ($Plan.Schedule) { $reason = '' } else {
            Start-Installed $Plan
            $reason = Wait-Ready $Plan
        }
        if (-not $reason) { [IO.File]::Delete((Get-UnfinishedFile $Plan.Name)) }
    } catch {
        $reason = $_.Exception.Message
    } finally {
        # Also runs after Ctrl+C.
        if ($reason) { Restore-Previous $Plan $Old $WasRunning $reason $started $Credential }
    }
    return -not $reason
}

function Show-Result($Plan) {
    $name = $Plan.Name
    $script = Join-Path $PSScriptRoot 'service.ps1'
    Write-Host ''
    if ($Plan.Schedule) {
        Write-Host "The job $name is installed. Next run: $(Get-NextRun $Plan)"
        Write-Host "  Run it now:  $script start $name"
    } else {
        Write-Host "$name is running$(if ($Plan.Type -eq 'iis') { " at $(Get-SiteAddress $Plan)" }) and starts with the computer."
        Write-Host "  Restart:     $script restart $name"
    }
    Write-Host "  Status:      $script status $name"
    if (-not $Plan.Native) { Write-Host "  Log:         $(if ($Plan.Type -eq 'iis') { "$script log $name" } else { Get-LogFile $name })" }
    Write-Host "  Production:  $(Join-Path $PSScriptRoot 'audit.ps1') -Name $name     what is still missing"
}

# ---- The script starts here

$lock = $null
try {
    try {
        $settings = Read-ServiceConfig $Config
        if (-not $Print) {
            Assert-Administrator
            if (-not $Check) {
                $name = $settings.NAME
                Assert-Name $name
                if ($PSBoundParameters.ContainsKey('HeldLock')) {
                    if (-not (Test-HeldLock $HeldLock $name)) { Stop-Check "-HeldLock is only for update.ps1, and this is not the open lock of $name. Run install.ps1 without it." }
                } else {
                    $lock = Lock-Service $name
                    if (-not $lock) { Stop-Check "Another installation of $name runs at the moment. Try again when it is done." }
                }
                # Until now, an update could have written into the file.
                $settings = Read-ServiceConfig $Config
                if ($settings.NAME -cne $name) { Stop-Check "$($settings.File) was changed at this moment. Try again." }
            }
        }
        $docker = ''
        $dockerHost = ''
        $linuxContainers = $true
        if ('docker', 'compose' -ccontains $settings.TYPE) {
            $docker = Find-Program 'docker'
            if (-not $docker -and -not $Print) { Stop-Check 'Docker is not installed, or docker.exe is not in the PATH of the machine.' }
            if ($docker) {
                $engine = Invoke-Tool $docker @('version', '--format', '{{.Server.Os}}')
                if ($engine.Code -ne 0 -and -not $Print) { Stop-Check 'The Docker engine does not answer. Start Docker Desktop or the service docker.' }
                $linuxContainers = $engine.Output -ne 'windows'
                # The service account has no Docker settings of its own, so it gets the address of the engine that is used here.
                $dockerHost = if ($env:DOCKER_HOST) { $env:DOCKER_HOST } else { (Invoke-Tool $docker @('context', 'inspect', '--format', '{{.Endpoints.docker.Host}}')).Output }
            }
        }
        $plan = New-ServicePlan $settings $linuxContainers
        if ($docker) { $plan.Program = $docker }
        $plan.DockerHost = $dockerHost
        if ($Print) {
            # The output ends up in tickets and logs, and a Compose file can hold passwords.
            if ($plan.ComposeText) { $plan.ComposeText = '(not shown)' }
            $plan | ConvertTo-Json -Depth 5
            exit 0
        }

        # From here on the plan looks the same as one that was read from an installed service.
        $plan = $plan | ConvertTo-Json -Depth 5 | ConvertFrom-Json
        $old = Get-InstalledPlan $plan.Name
        if ($old -and (Test-Path -LiteralPath (Get-UnfinishedFile $plan.Name))) {
            Stop-Check "The first installation of $($plan.Name) did not come to its end, and a part of it is still there. Remove that first: $ToolkitCommand uninstall $($plan.Name)"
        }
        Assert-Installed $plan $old
        Assert-Account $plan $old $Credential
        Assert-NoLink $plan
        Assert-FolderSafety (@($plan.Folder, $plan.WorkingFolder, $plan.SiteFolder, $plan.Program) + $plan.ReadFiles) $plan.Folder
        Assert-SecretAccess $plan
        Show-SecretNote $plan
        if ($docker) { Assert-Docker $plan }
        if ($plan.Type -eq 'iis') {
            Assert-WebServer $plan $old
            # Also those of the installed version, because it takes them to go back.
            $variables = @($plan.Environment) + @(if ($plan.SecretFile) { Read-EnvFile $plan.SecretFile })
            $plan | Add-Member -NotePropertyMembers @{ SiteId = 0; Variables = $variables }
            if ($old) { $old | Add-Member -NotePropertyMembers @{ Variables = @([IO.File]::ReadAllLines((Join-Path (Get-InstallFolder $old.Name) 'variables.env'))) } }
        }
        $wasRunning = $false
        if ($old) { $wasRunning = if ($old.Native -or $old.Type -eq 'iis') { (Get-State $old) -eq 'running' } else { Test-TaskRunning $old.Name } }
        Write-Host "All checks passed for $($plan.Name) ($($plan.Type))."
        if ($Check) { exit 0 }
    } catch {
        # Nothing was changed until here, whatever went wrong.
        Write-Host "ERROR: $($_.Exception.Message)"
        exit 2
    }

    if (-not (Install-Service $plan $old $wasRunning $Credential)) { exit 1 }
    if ($old) {
        # Only now, because going back would have needed it.
        try {
            $rest = Remove-OwnAccount $old $plan
            if ($rest) { Write-Host "The account $($old.Account) was removed. When you are sure, delete its profile after the next restart with:`n  $(Get-ProfileCommand $rest)" }
        } catch { Write-Warning "Nothing needs the account $($old.Account) any more, but it could not be removed: $($_.Exception.Message)" }
    }
    Write-History $plan 'installed'
    Show-Result $plan
    exit 0
} finally {
    # The PowerShell window goes on after this script, and would keep the lock.
    if ($lock) { $lock.Dispose() }
}
