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

# ----------------------------------------------------------------------------------------------------------------------
# Installation
# ----------------------------------------------------------------------------------------------------------------------

function Invoke-AccessTool([string[]]$Arguments) {
    $result = Invoke-Tool (Join-Path $env:SystemRoot 'System32\icacls.exe') $Arguments
    if ($result.Code -ne 0) { throw "icacls $($Arguments -join ' ') failed: $($result.Error) $($result.Output)" }
}

# /L: if the path is a link after all, its own rights change and not those of the folder behind it.
function Grant-Access([string]$Path, [string]$Right, [string]$Sid) {
    Invoke-AccessTool @($Path, '/grant:r', "*${Sid}:(OI)(CI)$Right", '/L')
}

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

# What the account has to read, besides the program itself.
function Get-ReadFolder($Plan) {
    if ($Plan.Type -eq 'iis') { return $Plan.SiteFolder }
    $Plan.Folder
    $working = Get-PlanValue $Plan 'WorkingFolder' $Plan.Folder
    if (-not "$working\".StartsWith("$($Plan.Folder)\", [StringComparison]::OrdinalIgnoreCase)) { $working }
}

# Takes the rights of an account away when the next version runs as another one.
function Revoke-Access($Plan, $Next) {
    if ($Plan.Account -eq $Next.Account) { return }
    try { $sid = Get-AccountSid $Plan.Account } catch { return } # the account is gone
    if ($sid -eq 'S-1-5-18') { return }
    $paths = @((Get-InstallFolder $Plan.Name), (Get-LogFolder $Plan.Name)) + $Plan.WritablePaths
    # The folders of the application, unless another service with this account is in the same one and still has to read it.
    $others = @(Get-ChildItem -LiteralPath $PtkRoot -Directory | Where-Object { $_.Name -ne $Plan.Name } | ForEach-Object { Get-InstalledPlan $_.Name })
    foreach ($folder in Get-ReadFolder $Plan) {
        if (-not @($others | Where-Object { $_.Account -eq $Plan.Account -and @(Get-ReadFolder $_) -contains $folder })) { $paths += $folder }
    }
    foreach ($path in $paths) {
        if (Test-Path -LiteralPath $path) { Invoke-AccessTool @($path, '/remove:g', "*$sid", '/L') }
    }
}

# The plan can hold variables with passwords, so only administrators and the service account may read the folder.
function Initialize-Folder($Plan, [string]$Sid) {
    $folder = Get-InstallFolder $Plan.Name
    Assert-NoLink $Plan # again, because the old version ran until now
    if ($Plan.Type -eq 'iis') {
        # Nobody but administrators has to read in here. What the site may do with its folders, iis.ps1 looks after.
        $null = New-Item -ItemType Directory -Path (@($folder) + $Plan.WritablePaths) -Force
        Invoke-AccessTool @($folder, '/inheritance:r', '/grant:r', '*S-1-5-32-544:(OI)(CI)F', '*S-1-5-18:(OI)(CI)F')
        return
    }
    $null = New-Item -ItemType Directory -Path (Get-LogFolder $Plan.Name) -Force
    Invoke-AccessTool @($folder, '/inheritance:r', '/grant:r', '*S-1-5-32-544:(OI)(CI)F', '*S-1-5-18:(OI)(CI)F')
    if ($Sid -ne 'S-1-5-18') {
        Grant-Access $folder 'RX' $Sid
        Grant-Access (Get-LogFolder $Plan.Name) 'M' $Sid
        foreach ($path in Get-ReadFolder $Plan) { Grant-Access $path 'RX' $Sid }
        foreach ($path in $Plan.WritablePaths) {
            $null = New-Item -ItemType Directory -Path $path -Force
            Grant-Access $path 'M' $Sid
        }
    }
}

function Write-Plan($Plan) {
    $folder = Get-InstallFolder $Plan.Name
    if ($Plan.Type -eq 'iis') {
        # The variables, with the secrets of ENV_FILE, are in a file of their own and never in service.json. Going back needs the
        # old ones, and ENV_FILE can have changed since then.
        [System.IO.File]::WriteAllLines((Join-Path $folder 'variables.env'), [string[]]$Plan.Variables)
        [System.IO.File]::WriteAllText((Join-Path $folder 'service.json'), ($Plan | Select-Object * -ExcludeProperty Variables | ConvertTo-Json -Depth 5))
        return
    }
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'run.ps1'), (Join-Path $PSScriptRoot 'lib.ps1') -Destination $folder -Force
    # A file from a downloaded archive is marked, and some policies then refuse to run it.
    Unblock-File -LiteralPath (Join-Path $folder 'run.ps1'), (Join-Path $folder 'lib.ps1')
    [System.IO.File]::WriteAllText((Join-Path $folder 'service.json'), ($Plan | ConvertTo-Json -Depth 5))
    if ($Plan.ComposeText) { [System.IO.File]::WriteAllText((Join-Path $folder 'compose.yaml'), $Plan.ComposeText) }
}

function Get-Trigger($Plan) {
    $schedule = $Plan.Schedule
    if (-not $schedule) {
        # The second one is for the case that run.ps1 itself was ended. "If the task fails, restart" in the settings does
        # not help here: it is about tasks that could not be started.
        New-ScheduledTaskTrigger -AtStartup
        New-ScheduledTaskTrigger -Once -At ([DateTime]::Now) -RepetitionInterval (New-TimeSpan -Minutes 1)
        return
    }
    switch ($schedule.Kind) {
        'daily' { return New-ScheduledTaskTrigger -Daily -At $schedule.Time }
        'weekly' { return New-ScheduledTaskTrigger -Weekly -DaysOfWeek $schedule.Days -At $schedule.Time }
        'every' {
            $interval = New-TimeSpan -Minutes $schedule.Minutes
            return New-ScheduledTaskTrigger -Once -At ([DateTime]::Now + $interval) -RepetitionInterval $interval
        }
    }
}

function Register-Task($Plan, [string]$Sid, [pscredential]$Credential) {
    $script = Join-Path (Get-InstallFolder $Plan.Name) 'run.ps1'
    # The defaults of a task are made for small chores: they stop it after three days and on battery power, and give it a
    # low priority for processor and disk.
    $settings = @{
        ExecutionTimeLimit = [TimeSpan]::Zero; AllowStartIfOnBatteries = $true; DontStopIfGoingOnBatteries = $true
        DontStopOnIdleEnd = $true; StartWhenAvailable = $true; MultipleInstances = 'IgnoreNew'; Priority = 5
    }
    $task = @{
        TaskPath = $PtkTaskPath; TaskName = $Plan.Name; Description = $Plan.Description; Force = $true
        Action = New-ScheduledTaskAction -Execute $PowerShellExe -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`""
        Trigger = Get-Trigger $Plan
        Settings = New-ScheduledTaskSettingsSet @settings
    }
    if (Test-PasswordAccount $Plan) {
        $task += @{ User = $Credential.UserName; Password = $Credential.GetNetworkCredential().Password; RunLevel = 'Highest' }
    } elseif ($Plan.Account.EndsWith('$')) {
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
        $result = Invoke-Tool (Join-Path $env:SystemRoot 'System32\sc.exe') $arguments
        if ($result.Code -ne 0) { throw "sc.exe $($arguments -join ' ') failed: $($result.Output)" }
    }
}

# The same for a site in IIS. It always asks for something, because an application that cannot start leaves its pool running
# and answers every request with an error.
function Wait-Site($Plan) {
    $end = [DateTime]::UtcNow.AddSeconds($Plan.HealthTimeout)
    $url = "$(if ($Plan.Certificate) { 'https' } else { 'http' })://$($Plan.HostName)/"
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
    $started = [System.IO.File]::GetLastWriteTimeUtc((Get-RequestFile $Plan.Name))
    $stable = 0
    $reason = "it did not become ready within $($Plan.HealthTimeout) seconds"
    while ([DateTime]::UtcNow -lt $end) {
        Start-Sleep -Seconds 1
        if ($Plan.Native) {
            $status = "$((Get-Service -Name $Plan.Name).Status)"
            if ($status -eq 'Stopped') { return 'it stopped right after the start' }
            $running = $status -eq 'Running'
        } else {
            $state = Get-RunState $Plan.Name
            # An older one is from the version before.
            if (-not $state -or [System.IO.File]::GetLastWriteTimeUtc((Join-Path (Get-LogFolder $Plan.Name) 'state.json')) -lt $started) { continue }
            if ($state.Starts -gt 1 -or 'stopped', 'failed' -contains $state.State) { return 'it stopped right after the start' }
            $running = $state.State -eq 'running'
        }
        if ($running -and $Plan.Type -eq 'docker') {
            $id = @(Get-OwnContainer $Plan)
            if (-not $id) { $stable = 0; continue }
            $health = Invoke-Tool $Plan.Program @('container', 'inspect', '--format', '{{if .State.Health}}{{.State.Health.Status}}{{end}}', $id[0]) (Get-DockerEnvironment $Plan)
            if ($health.Output -eq 'unhealthy') { return 'the health check of the image reports unhealthy' }
            if ($health.Code -ne 0 -or 'starting' -eq $health.Output) { $running = $false }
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
    $sid = ''
    if ($Plan.Native) {
        Set-NativeService $Plan $Credential # Windows knows the name of its account only now
        Initialize-Folder $Plan (Get-AccountSid $Plan.Account)
    } else {
        $sid = Get-AccountSid $Plan.Account
        Initialize-Folder $Plan $sid
    }
    Write-Plan $Plan
    # It starts with Start-Installed, and not already with the trigger of the next minute.
    if (-not $Plan.Native -and -not $Plan.Schedule) { [System.IO.File]::WriteAllText((Get-RequestFile $Plan.Name), 'stop') }
    if (-not $Plan.Native) { Register-Task $Plan $sid $Credential }
}

function Uninstall-Plan($Plan) {
    if ($Plan.Type -eq 'iis') { Remove-Site $Plan.Name }
    elseif ($Plan.Native) {
        if (Get-Service -Name $Plan.Name -ErrorAction SilentlyContinue) {
            $null = Invoke-Tool (Join-Path $env:SystemRoot 'System32\sc.exe') @('delete', $Plan.Name)
        }
    } elseif (Get-ServiceTask $Plan.Name) {
        Unregister-ScheduledTask -TaskPath $PtkTaskPath -TaskName $Plan.Name -Confirm:$false
    }
    Remove-InstallFolder $Plan.Name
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
    }
    try { Stop-Installed $Plan } catch { Write-Host "  $($_.Exception.Message)" }
    if (-not $Old) {
        try {
            Uninstall-Plan $Plan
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
    } catch {
        Write-Host "  This did not work completely: $($_.Exception.Message)"
        $result = 'failed, and the previous version did not come back completely'
    }
    if (-not $Old.Schedule) {
        if (-not $WasRunning) { Write-Host 'It was not running before, so it was not started.' } else {
            try { Start-Installed $Old } catch {
                Write-Host "  It could not be started: $($_.Exception.Message)"
                $result = 'failed, and the previous version did not start'
            }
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
            [System.IO.File]::WriteAllText((Get-UnfinishedFile $Plan.Name), '')
            Protect-Folder $Plan
        }
        Install-Plan $Plan $Credential
        if ($Plan.Schedule) { $reason = '' } else {
            Start-Installed $Plan
            $reason = Wait-Ready $Plan
        }
        if (-not $reason) { [System.IO.File]::Delete((Get-UnfinishedFile $Plan.Name)) }
    } catch {
        $reason = $_.Exception.Message
    } finally {
        # Also runs after Ctrl+C.
        if ($reason) { Restore-Previous $Plan $Old $WasRunning $reason $started $Credential }
    }
    return -not $reason
}

function Show-Result($Plan) {
    $script = Join-Path $PSScriptRoot 'service.ps1'
    Write-Host ''
    if ($Plan.Schedule) {
        $next = (Get-ScheduledTaskInfo -TaskPath $PtkTaskPath -TaskName $Plan.Name).NextRunTime
        Write-Host "The job $($Plan.Name) is installed. Next run: $next"
        Write-Host "  Run it now:  $script start $($Plan.Name)"
    } elseif ($Plan.Type -eq 'iis') {
        Write-Host "$($Plan.Name) is running at $(if ($Plan.Certificate) { 'https' } else { 'http' })://$($Plan.HostName) and starts with the computer."
        Write-Host "  Restart:     $script restart $($Plan.Name)"
    } else {
        Write-Host "$($Plan.Name) is running and starts with the computer."
        Write-Host "  Restart:     $script restart $($Plan.Name)"
    }
    Write-Host "  Status:      $script status $($Plan.Name)"
    if ($Plan.Type -eq 'iis') { Write-Host "  Log:         $script log $($Plan.Name)" }
    elseif (-not $Plan.Native) { Write-Host "  Log:         $(Get-LogFile $Plan.Name)" }
    Write-Host "  Production:  $(Join-Path $PSScriptRoot 'audit.ps1') -Name $($Plan.Name)     what is still missing"
}

# ----------------------------------------------------------------------------------------------------------------------

$lock = $null
try {
    try {
        $settings = Read-ServiceConfig $Config
        if (-not $Print) {
            if (-not (Test-Administrator)) { Stop-Check 'This needs administrator rights. Open PowerShell with "Run as administrator".' }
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
        Assert-FolderSafety $plan
        Assert-SecretAccess $plan
        Show-SecretNote $plan
        if ($docker) { Assert-Docker $plan }
        if ($plan.Type -eq 'iis') { Assert-WebServer $plan $old }
        if ($plan.Type -eq 'iis') {
            # Also those of the installed version, because it takes them to go back.
            $variables = @($plan.Environment) + @(if ($plan.SecretFile) { Read-EnvFile $plan.SecretFile })
            $plan | Add-Member -NotePropertyMembers @{ SiteId = 0; Variables = $variables }
            if ($old) { $old | Add-Member -NotePropertyMembers @{ Variables = @([System.IO.File]::ReadAllLines((Join-Path (Get-InstallFolder $old.Name) 'variables.env'))) } }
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
    Write-History $plan 'installed'
    Show-Result $plan
    exit 0
} finally {
    # The PowerShell window goes on after this script, and would keep the lock.
    if ($lock) { $lock.Dispose() }
}
