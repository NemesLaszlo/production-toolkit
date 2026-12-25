<#
.SYNOPSIS
Installs or updates a Windows service, a scheduled task or a scheduled job from a service.conf file.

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
    [pscredential]$Credential
)

. (Join-Path $PSScriptRoot 'lib.ps1')

$PowerShellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

# Names of these accounts differ between the languages of Windows, their SIDs do not.
$BuiltinSids = @{
    'SYSTEM' = 'S-1-5-18'; 'LocalSystem' = 'S-1-5-18'; 'NT AUTHORITY\SYSTEM' = 'S-1-5-18'
    'LOCAL SERVICE' = 'S-1-5-19'; 'NT AUTHORITY\LOCAL SERVICE' = 'S-1-5-19'
    'NETWORK SERVICE' = 'S-1-5-20'; 'NT AUTHORITY\NETWORK SERVICE' = 'S-1-5-20'
}

# ----------------------------------------------------------------------------------------------------------------------
# Checks. They change nothing.
# ----------------------------------------------------------------------------------------------------------------------

# The accounts, apart from administrators and Windows itself, that hold one of these rights on a path.
function Get-ForeignRight([string]$Path, [int]$Rights, [string[]]$Allowed, [switch]$OnlyThisFolder) {
    $trustedInstaller = 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
    $trusted = @('S-1-5-32-544', 'S-1-5-18', 'S-1-3-0', $trustedInstaller, [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) + $Allowed
    $sidType = [System.Security.Principal.SecurityIdentifier]
    $acl = Get-Acl -LiteralPath $Path
    $sids = @($acl.GetOwner($sidType).Value) # the owner can always change the rights
    foreach ($rule in $acl.GetAccessRules($true, $true, $sidType)) {
        if ("$($rule.AccessControlType)" -ne 'Allow' -or ([int]$rule.FileSystemRights -band $Rights) -eq 0) { continue }
        if ($OnlyThisFolder -and "$($rule.PropagationFlags)" -match 'InheritOnly') { continue }
        $sids += $rule.IdentityReference.Value
    }
    foreach ($sid in $sids | Where-Object { $trusted -notcontains $_ } | Sort-Object -Unique) {
        try { ([System.Security.Principal.SecurityIdentifier]$sid).Translate([System.Security.Principal.NTAccount]).Value } catch { $sid }
    }
}

# Whoever can change these files decides what the service runs, for Docker with the rights of SYSTEM.
function Assert-FolderSafety($Plan) {
    $rights = [System.Security.AccessControl.FileSystemRights]
    $replace = [int]$rights::Delete -bor [int]$rights::DeleteSubdirectoriesAndFiles -bor [int]$rights::ChangePermissions -bor [int]$rights::TakeOwnership
    $write = $replace -bor [int]$rights::WriteData -bor [int]$rights::AppendData -bor 0x40000000 -bor 0x10000000 # GENERIC_WRITE, GENERIC_ALL
    $paths = @($Plan.Folder) + $Plan.ReadFiles + $Plan.Program
    $problems = [ordered]@{}
    foreach ($path in $paths) {
        foreach ($name in Get-ForeignRight $path $write) { $problems["  $path  <-  $name"] = $path }
    }
    # With these rights on a folder above, somebody could put something else in the place of the file.
    foreach ($path in $paths) {
        $parent = Split-Path $path -Parent
        while ($parent -and (Split-Path $parent -Parent)) {
            if ($paths -notcontains $parent) {
                foreach ($name in Get-ForeignRight $parent $replace -OnlyThisFolder) { $problems["  $parent  <-  $name"] = $parent }
            }
            $parent = Split-Path $parent -Parent
        }
    }
    if ($problems.Count -eq 0) { return }
    $message = @('Other users can change what this service runs:') + @($problems.Keys)
    if (@($problems.Values | Where-Object { "$_\".StartsWith("$($Plan.Folder)\", [StringComparison]::OrdinalIgnoreCase) })) {
        $message += @(
            '  A folder directly below C:\ gives every user write access. Move the application below C:\Program Files,'
            '  or let only administrators change it:'
            "    icacls `"$($Plan.Folder)`" /inheritance:r /grant:r `"*S-1-5-32-544:(OI)(CI)F`" `"*S-1-5-18:(OI)(CI)F`" /T"
            "    icacls `"$($Plan.Folder)`" /setowner `"*S-1-5-32-544`" /T")
    } else {
        $message += '  Take these rights away, or use a program below C:\Program Files, where only administrators can write.'
    }
    Stop-Check ($message -join "`n")
}

function Show-SecretNote($Plan) {
    if (-not $Plan.SecretFile) { return }
    $sid = Get-AccountSid $Plan.Account
    $readers = @(Get-ForeignRight $Plan.SecretFile ([int][System.Security.AccessControl.FileSystemRights]::ReadData -bor 0x80000000 -bor 0x10000000) @($sid)) # GENERIC_READ, GENERIC_ALL
    if (-not $readers) { return }
    $account = if ($sid -eq 'S-1-5-18') { '' } else { " `"*${sid}:R`"" }
    Write-Host "NOTE: these accounts can read $($Plan.SecretFile): $($readers -join ', '). If it holds secrets, run:"
    Write-Host "  icacls `"$($Plan.SecretFile)`" /inheritance:r /grant:r `"*S-1-5-32-544:F`" `"*S-1-5-18:F`"$account"
}

# The service account can write to these folders, so it could replace one of them with a link. The rights that it gets
# there would then open the folder behind the link.
function Assert-NoLink($Plan) {
    foreach ($path in @(Get-LogFolder $Plan.Name) + $Plan.WritablePaths) {
        $folder = $path
        while ($folder) {
            if (Test-Link $folder) {
                Stop-Check "$folder is a link to another folder. Name the real folder. If nobody here created the link, the service did: find out why."
            }
            # A folder above is only of interest when the account can write there too.
            $folder = Split-Path $folder -Parent
            if (-not @($Plan.WritablePaths | Where-Object { "$folder\".StartsWith("$_\", [StringComparison]::OrdinalIgnoreCase) })) { break }
        }
    }
}

# Windows itself keeps the passwords of its own accounts and of managed service accounts.
function Test-PasswordAccount($Plan) {
    return -not ($BuiltinSids.ContainsKey($Plan.Account) -or $Plan.Account -eq "NT SERVICE\$($Plan.Name)" -or $Plan.Account.EndsWith('$'))
}

# Tries the kind of login that the service will need. Returns why Windows refuses it, or nothing. After the old version was
# stopped, it is too late to find out.
function Test-Password([pscredential]$Login, [bool]$Native) {
    $user = $Login.GetNetworkCredential()
    try {
        $logon = Add-Type -PassThru -Name Logon -Namespace Sdt -MemberDefinition @'
[DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
static extern bool LogonUser(string user, string domain, string password, int type, int provider, out IntPtr token);
[DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
public static int Try(string user, string domain, string password, int type) {
    IntPtr token;
    if (!LogonUser(user, domain, password, type, 0, out token)) return Marshal.GetLastWin32Error();
    CloseHandle(token);
    return 0;
}
'@
        $domain = if ($user.UserName.Contains('@')) { $null } elseif ('', '.' -contains $user.Domain) { $env:COMPUTERNAME } else { $user.Domain }
        $code = $logon::Try($user.UserName, $domain, $user.Password, $(if ($Native) { 5 } else { 4 })) # LOGON32_LOGON_SERVICE, _BATCH
    } catch { return } # compiled code is not allowed on this computer, so Windows decides later
    # Wrong, not at this time, expired, account disabled, must be changed, account locked. Other codes are not about it.
    if (1326, 1328, 1330, 1331, 1907, 1909 -contains $code) { return "Windows does not accept the password: $((New-Object System.ComponentModel.Win32Exception $code).Message)" }
    if ($code -eq 1385) {
        $right = if ($Native) { 'Log on as a service' } else { 'Log on as a batch job' }
        return "The account lacks the right '$right'. Grant it in secpol.msc, Local Policies, User Rights Assignment, or in a group policy."
    }
}

function Assert-Account($Plan, $Old) {
    $sid = ''
    if ($Plan.Account -ne "NT SERVICE\$($Plan.Name)") {
        try { $sid = Get-AccountSid $Plan.Account } catch {
            Stop-Check "ACCOUNT $($Plan.Account) does not exist on Windows. For a value that is only meant for Linux, write LINUX_ACCOUNT."
        }
    }
    if (-not (Test-PasswordAccount $Plan)) {
        if ($Credential) { Stop-Check "The service runs as $($Plan.Account), which needs no password. Leave -Credential out, or name the other account with ACCOUNT." }
    } else {
        if (-not $Credential) {
            Stop-Check "ACCOUNT $($Plan.Account) needs its password. Run install.ps1 with: -Credential (Get-Credential '$($Plan.Account)')"
        }
        $given = try { Get-AccountSid $Credential.UserName } catch { '' }
        if ($given -ne $sid) { Stop-Check "-Credential is for $($Credential.UserName), but ACCOUNT is $($Plan.Account)." }
        $refusal = Test-Password $Credential $Plan.Native
        if ($refusal) { Stop-Check "ACCOUNT $($Plan.Account): $refusal" }
    }
    # Putting the old version back would need the password of the old account.
    if ($Old -and $Old.Account -ne $Plan.Account -and (Test-PasswordAccount $Old)) {
        Stop-Check "ACCOUNT changes from $($Old.Account) to $($Plan.Account). Run uninstall.ps1 first, then install.ps1 again. No data is deleted."
    }
}

function Assert-Docker($Plan) {
    $environment = Get-DockerEnvironment $Plan
    if ($Plan.Type -eq 'docker') {
        $labels = Invoke-Tool $Plan.Program @('container', 'inspect', '--format', '{{json .Config.Labels}}', $Plan.Name) $environment
        if ($labels.Code -eq 0) {
            $label = ($labels.Output | ConvertFrom-Json).PSObject.Properties[$SdtLabel]
            if (-not $label -or $label.Value -ne $Plan.Name) {
                Stop-Check ("A container named $($Plan.Name) already exists, and this toolkit did not create it. Remove it with: docker rm -f $($Plan.Name)`n" +
                    '  (data inside the container is lost, volumes are kept) or choose another NAME.')
            }
        }
        if ((Invoke-Tool $Plan.Program @('image', 'inspect', $Plan.Image) $environment).Code -ne 0) {
            Write-Host "Downloading $($Plan.Image)"
            $pull = Invoke-Tool $Plan.Program @('pull', '--quiet', $Plan.Image) $environment
            if ($pull.Code -ne 0) { Stop-Check "The image $($Plan.Image) is not on this computer and could not be downloaded: $($pull.Error)" }
        }
        $user = (Invoke-Tool $Plan.Program @('image', 'inspect', '--format', '{{.Config.User}}', $Plan.Image) $environment).Output.Trim()
        if ($user -match '^(|0|root|ContainerAdministrator)(:.*)?$' -and -not ($Plan.Arguments -match '^(--user=|-u|--cap-drop=ALL$)')) {
            Write-Host "NOTE: the image $($Plan.Image) starts as root or ContainerAdministrator. Safer, when the application allows it: an image"
            Write-Host '  that does not, or DOCKER_OPTION=--user=ContainerUser. See docs/hardening.md'
        }
        return
    }
    $compose = Invoke-Tool $Plan.Program (@($Plan.ComposeArguments) + @('config', '--quiet')) $environment
    if ($compose.Code -ne 0) { Stop-Check "Docker Compose does not accept the project: $($compose.Error)" }
    if (-not (Get-InstalledPlan $Plan.Name)) {
        $others = Invoke-Tool $Plan.Program @('ps', '--all', '--quiet', '--filter', "label=com.docker.compose.project=$($Plan.Name)") $environment
        if ($others.Output) {
            Stop-Check "A Compose project named $($Plan.Name) already exists, and this toolkit did not start it. Stop it with: docker compose -p $($Plan.Name) down"
        }
    }
    $pull = Invoke-Tool $Plan.Program (@($Plan.ComposeArguments) + @('pull', '--quiet', '--policy', 'missing', '--ignore-buildable')) $environment
    if ($pull.Code -ne 0) { Stop-Check "The images of the project could not be downloaded: $($pull.Error)" }
}

function Assert-Installed($Plan, $Old) {
    if (-not $Old) {
        if ($Plan.Native -and (Get-Service -Name $Plan.Name -ErrorAction SilentlyContinue)) {
            Stop-Check "A service named $($Plan.Name) already exists, and this toolkit did not create it. Choose another NAME."
        }
    } elseif ($Old.Native -ne $Plan.Native) {
        Stop-Check "NATIVE_SERVICE changed. Run uninstall.ps1 first, then install.ps1 again. No data is deleted."
    }
}

# ----------------------------------------------------------------------------------------------------------------------
# Installation
# ----------------------------------------------------------------------------------------------------------------------

function Get-AccountSid([string]$Account) {
    if ($BuiltinSids.ContainsKey($Account)) { return $BuiltinSids[$Account] }
    return ([System.Security.Principal.NTAccount]$Account).Translate([System.Security.Principal.SecurityIdentifier]).Value
}

function Invoke-AccessTool([string[]]$Arguments) {
    $result = Invoke-Tool (Join-Path $env:SystemRoot 'System32\icacls.exe') $Arguments
    if ($result.Code -ne 0) { throw "icacls $($Arguments -join ' ') failed: $($result.Error) $($result.Output)" }
}

# /L: if the path is a link after all, its own rights change and not those of the folder behind it.
function Grant-Access([string]$Path, [string]$Right, [string]$Sid) {
    Invoke-AccessTool @($Path, '/grant:r', "*${Sid}:(OI)(CI)$Right", '/L')
}

# Takes the rights of an account away when the next version runs as another one.
function Revoke-Access($Plan, $Next) {
    if ($Plan.Account -eq $Next.Account) { return }
    try { $sid = Get-AccountSid $Plan.Account } catch { return } # the account is gone
    if ($sid -eq 'S-1-5-18') { return }
    $paths = @((Get-InstallFolder $Plan.Name), (Get-LogFolder $Plan.Name)) + $Plan.WritablePaths
    # The folder of the application, unless another service with this account is in the same one and still has to read it.
    $others = @(Get-ChildItem -LiteralPath $SdtRoot -Directory | Where-Object { $_.Name -ne $Plan.Name } | ForEach-Object { Get-InstalledPlan $_.Name })
    if (-not @($others | Where-Object { $_.Account -eq $Plan.Account -and $_.Folder -eq $Plan.Folder })) { $paths += $Plan.Folder }
    foreach ($path in $paths) {
        if (Test-Path -LiteralPath $path) { Invoke-AccessTool @($path, '/remove:g', "*$sid", '/L') }
    }
}

# The plan can hold variables with passwords, so only administrators and the service account may read the folder.
function Initialize-Folder($Plan, [string]$Sid) {
    $folder = Get-InstallFolder $Plan.Name
    Assert-NoLink $Plan # again, because the old version ran until now
    $null = New-Item -ItemType Directory -Path (Get-LogFolder $Plan.Name) -Force
    Invoke-AccessTool @($folder, '/inheritance:r', '/grant:r', '*S-1-5-32-544:(OI)(CI)F', '*S-1-5-18:(OI)(CI)F')
    if ($Sid -ne 'S-1-5-18') {
        Grant-Access $folder 'RX' $Sid
        Grant-Access (Get-LogFolder $Plan.Name) 'M' $Sid
        Grant-Access $Plan.Folder 'RX' $Sid
        foreach ($path in $Plan.WritablePaths) {
            $null = New-Item -ItemType Directory -Path $path -Force
            Grant-Access $path 'M' $Sid
        }
    }
}

function Write-Plan($Plan) {
    $folder = Get-InstallFolder $Plan.Name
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

function Register-Task($Plan, [string]$Sid) {
    $script = Join-Path (Get-InstallFolder $Plan.Name) 'run.ps1'
    # The defaults of a task are made for small chores: they stop it after three days and on battery power, and give it a
    # low priority for processor and disk.
    $settings = @{
        ExecutionTimeLimit = [TimeSpan]::Zero; AllowStartIfOnBatteries = $true; DontStopIfGoingOnBatteries = $true
        DontStopOnIdleEnd = $true; StartWhenAvailable = $true; MultipleInstances = 'IgnoreNew'; Priority = 5
    }
    $task = @{
        TaskPath = $SdtTaskPath; TaskName = $Plan.Name; Description = $Plan.Description; Force = $true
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

function Set-NativeService($Plan) {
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

# Returns nothing when the service works, or the reason why it does not.
function Wait-Ready($Plan) {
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
            # The service is on this server, so the variables for the proxy of a company network must not count. Only PowerShell 7
            # follows them, and only it has this parameter.
            $direct = @{}
            if ((Get-Command Invoke-WebRequest).Parameters.ContainsKey('NoProxy')) { $direct.NoProxy = $true }
            try { $null = Invoke-WebRequest -Uri $Plan.HealthUrl -UseBasicParsing -TimeoutSec 5 @direct; return } catch { continue }
        }
        # Without a health check, five seconds without a crash have to be enough.
        $stable++
        if ($stable -ge 5) { return }
    }
    return $reason
}

function Install-Plan($Plan) {
    $sid = ''
    if ($Plan.Native) {
        Set-NativeService $Plan # Windows knows the name of its account only now
        Initialize-Folder $Plan (Get-AccountSid $Plan.Account)
    } else {
        $sid = Get-AccountSid $Plan.Account
        Initialize-Folder $Plan $sid
    }
    Write-Plan $Plan
    # It starts with Start-Installed, and not already with the trigger of the next minute.
    if (-not $Plan.Native -and -not $Plan.Schedule) { [System.IO.File]::WriteAllText((Get-RequestFile $Plan.Name), 'stop') }
    if (-not $Plan.Native) { Register-Task $Plan $sid }
}

function Uninstall-Plan($Plan) {
    if ($Plan.Native) {
        if (Get-Service -Name $Plan.Name -ErrorAction SilentlyContinue) {
            $null = Invoke-Tool (Join-Path $env:SystemRoot 'System32\sc.exe') @('delete', $Plan.Name)
        }
    } elseif (Get-ServiceTask $Plan.Name) {
        Unregister-ScheduledTask -TaskPath $SdtTaskPath -TaskName $Plan.Name -Confirm:$false
    }
    Remove-InstallFolder $Plan.Name
}

function Restore-Previous($Plan, $Old, [bool]$WasRunning, [string]$Reason) {
    Write-Host "ERROR: $($Plan.Name) did not come up: $Reason."
    if (-not $Plan.Native) {
        Write-Host 'Its last log lines:'
        Get-LogTail $Plan.Name | ForEach-Object { Write-Host "  $_" }
    } else {
        Write-Host '  Windows keeps the reason in the event log: Get-WinEvent -LogName Application, System -MaxEvents 20'
    }
    if ($Plan.Account.EndsWith('$')) {
        Write-Host "  A managed account needs the right to log on as a batch job (task) or as a service (native service). Has $($Plan.Account) got it?"
    }
    # Every step is tried, whatever happened to the one before.
    try { Stop-Installed $Plan } catch { Write-Host "  $($_.Exception.Message)" }
    if (-not $Old) {
        Uninstall-Plan $Plan
        Write-Host 'It was removed again.'
        return
    }
    Write-Host 'Putting the previous version back'
    try {
        Revoke-Access $Plan $Old
        Install-Plan $Old
    } catch { Write-Host "  This did not work completely: $($_.Exception.Message)" }
    if ($Old.Schedule) { return }
    if (-not $WasRunning) { Write-Host 'It was not running before, so it was not started.'; return }
    try { Start-Installed $Old } catch { Write-Host "  It could not be started: $($_.Exception.Message)" }
}

function Install-Service($Plan, $Old) {
    $wasRunning = $false
    if ($Old) { $wasRunning = if ($Old.Native) { "$((Get-Service -Name $Old.Name).Status)" -eq 'Running' } else { Test-TaskRunning $Old.Name } }
    $reason = 'the installation was interrupted'
    try {
        if ($Old) {
            Write-Host "Stopping the installed version of $($Plan.Name)"
            # Otherwise the schedule could start it while its files are replaced. The registration switches it on again.
            if (-not $Old.Native -and (Get-ServiceTask $Old.Name)) { $null = Disable-ScheduledTask -TaskPath $SdtTaskPath -TaskName $Old.Name }
            Stop-Installed $Old
            Revoke-Access $Old $Plan
        }
        Install-Plan $Plan
        if ($Plan.Schedule) { $reason = '' } else {
            Start-Installed $Plan
            $reason = Wait-Ready $Plan
        }
    } catch {
        $reason = $_.Exception.Message
    } finally {
        # Also runs after Ctrl+C.
        if ($reason) { Restore-Previous $Plan $Old $wasRunning $reason }
    }
    return -not $reason
}

function Show-Result($Plan) {
    $script = Join-Path $PSScriptRoot 'service.ps1'
    Write-Host ''
    if ($Plan.Schedule) {
        $next = (Get-ScheduledTaskInfo -TaskPath $SdtTaskPath -TaskName $Plan.Name).NextRunTime
        Write-Host "The job $($Plan.Name) is installed. Next run: $next"
        Write-Host "  Run it now:  $script start $($Plan.Name)"
    } else {
        Write-Host "$($Plan.Name) is running and starts with the computer."
        Write-Host "  Restart:     $script restart $($Plan.Name)"
    }
    Write-Host "  Status:      $script status $($Plan.Name)"
    if (-not $Plan.Native) { Write-Host "  Log:         $(Get-LogFile $Plan.Name)" }
}

# ----------------------------------------------------------------------------------------------------------------------

try {
    $settings = Read-ServiceConfig $Config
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

    if (-not (Test-Administrator)) { Stop-Check 'This needs administrator rights. Open PowerShell with "Run as administrator".' }
    # From here on the plan looks the same as one that was read from an installed service.
    $plan = $plan | ConvertTo-Json -Depth 5 | ConvertFrom-Json
    $old = Get-InstalledPlan $plan.Name
    Assert-Installed $plan $old
    Assert-Account $plan $old
    Assert-NoLink $plan
    Assert-FolderSafety $plan
    Show-SecretNote $plan
    if ($docker) { Assert-Docker $plan }
    Write-Host "All checks passed for $($plan.Name) ($($plan.Type))."
    if ($Check) { exit 0 }
} catch [System.InvalidOperationException] {
    Write-Host "ERROR: $($_.Exception.Message)"
    exit 2
}

if (-not (Install-Service $plan $old)) { exit 1 }
Show-Result $plan
exit 0
