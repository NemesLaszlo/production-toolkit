<#
.SYNOPSIS
Shows what an installed service, and this server, still need for production. Changes nothing.

.DESCRIPTION
Run it as an administrator.

  ok    is fine
  FIX   should be repaired. The line below says how
  LOOK  a script cannot know this. Somebody has to look

Exit codes: 0 = nothing to fix, 1 = something to fix, 2 = it could not check.

.PARAMETER Name
The name of the service. Without it, the script reads NAME from the configuration file.

.PARAMETER Config
The configuration file. The default is service.conf in the current folder.

.EXAMPLE
.\windows\audit.ps1 -Name my-app
#>
[CmdletBinding()]
param([string]$Name, [string]$Config = 'service.conf')

. (Join-Path $PSScriptRoot 'lib.ps1')
. (Join-Path $PSScriptRoot 'config.ps1')
. (Join-Path $PSScriptRoot 'checks.ps1')

$script:Fixes = 0
$script:Looks = 0
function Write-Ok([string]$Text) { Write-Host "  ok    $Text" }
function Write-Fix([string]$Text, [string[]]$Todo) {
    $script:Fixes++
    Write-Host "  FIX   $Text"
    foreach ($line in $Todo) { Write-Host "        $line" }
}
function Write-Look([string]$Text, [string[]]$Todo) {
    $script:Looks++
    Write-Host "  LOOK  $Text"
    foreach ($line in $Todo) { Write-Host "        $line" }
}

# The line that repairs a container, in the file where it belongs.
function Get-Option([string]$Docker, [string]$Compose) {
    if ($Plan.Type -eq 'docker') { return "Add to service.conf: DOCKER_OPTION=$Docker" }
    return "Add to the service in the Compose file: $Compose"
}

# ----------------------------------------------------------------------------------------------------------------------
# The service
# ----------------------------------------------------------------------------------------------------------------------

function Test-Installation {
    try {
        $now = New-ServicePlan (Read-ServiceConfig $Plan.ConfigFile) (-not $WindowsContainers)
    } catch {
        Write-Fix 'service.conf would not be accepted any more' $_.Exception.Message
        return
    }
    $same = Test-SamePlan $Plan $now
    if ($same -and $Plan.Type -eq 'iis') {
        $variables = @($now.Environment) + @(if ($now.SecretFile) { Read-EnvFile $now.SecretFile })
        $same = ($variables -join "`n") -ceq (@([System.IO.File]::ReadAllLines((Join-Path (Get-InstallFolder $Plan.Name) 'variables.env'))) -join "`n")
    }
    if ($same) { Write-Ok 'What is installed is what service.conf says' }
    else { Write-Fix 'service.conf, its secrets, or the toolkit have changed since the installation' "Run: $ToolkitCommand install $Name" }
}

function Test-Job([string]$JobName, [string]$Title) {
    $task = Get-ServiceTask $JobName
    $state = Get-RunState $JobName
    if (-not $task -or "$($task.State)" -eq 'Disabled') { Write-Fix "$Title is not scheduled at the moment" "Run: $ToolkitCommand install $JobName" }
    elseif (-not $state) { Write-Look "$Title has not run yet" "Try it: $ToolkitCommand start $JobName" }
    elseif ($state.State -eq 'running') { Write-Ok "$Title runs at this moment" }
    elseif ($state.ExitCode) { Write-Fix "$Title failed the last time, with exit code $($state.ExitCode)" "Run: $ToolkitCommand logs $JobName" }
    else { Write-Ok "$Title ran without an error the last time, $($state.Time)" }
}

function Test-Service {
    if ($Plan.Schedule) { Test-Job $Name 'The job'; return }
    $state = Get-State $Plan
    if ($state -ne 'running') { Write-Fix "It does not run, its state is `"$state`"" "Run: $ToolkitCommand logs $Name"; return }
    Write-Ok 'It runs and starts with the computer'
    $run = if (-not $Plan.Native -and $Plan.Type -ne 'iis') { Get-RunState $Name }
    if ($run -and $run.Starts -gt 1) { Write-Look "It has ended and was started again $($run.Starts - 1) times" "The reason: $ToolkitCommand logs $Name" }
    if (-not $Plan.HealthUrl) {
        $example = if ($Plan.Type -eq 'iis') { "$(if ($Plan.Certificate) { 'https' } else { 'http' })://$($Plan.HostName)/health" } else { 'http://127.0.0.1:8080/health' }
        Write-Fix 'HEALTH_URL is not set, so an update that does not work is not noticed' "Add an address that answers when the application works: HEALTH_URL=$example"
        return
    }
    $problem = Test-Answer $Plan
    if ($problem) { Write-Fix $problem "Run: $ToolkitCommand logs $Name" } else { Write-Ok "$($Plan.HealthUrl) answers" }
}

function Test-FixedVersion {
    if ('program', 'iis' -contains $Plan.Type) {
        if ((Get-PlanValue $Plan 'Runs' '') -match 'releases[\\/]') { Write-Ok 'Each version has a folder of its own, so going back is possible'; return }
        $key = if ($Plan.Type -eq 'iis') { 'SITE_FOLDER' } else { 'WORKING_FOLDER' }
        $todo = @("Put it into releases\1.0.0, and name that folder in service.conf: $key=./releases/1.0.0")
        if ($Plan.Type -eq 'program') { $todo += 'and COMMAND=./releases/1.0.0/..., when the program itself is in it' }
        Write-Fix 'There is no folder for each version, so there is no way back after an update' $todo
        return
    }
    $images = if ($Plan.Type -eq 'docker') { @($Plan.Image) } else { @((Get-PlanValue $Plan 'Runs' '') -split ', ' | Where-Object { $_ }) }
    foreach ($image in $images) {
        # Behind the last slash, because a colon in front of it belongs to the port of a registry.
        if ($image -match '[:@][^/]*[0-9][^/]*$') { Write-Ok "$image is a fixed version" }
        else { Write-Fix "$image is no fixed version, so nobody can say what runs, or go back" "Name one, such as $(Get-ImageName $image):1.2.3" }
    }
}

# The names of variables that look like secrets. Never with the value.
function Get-SecretName([string[]]$Variables) {
    foreach ($variable in $Variables) {
        $key, $value = $variable -split '=', 2
        # An empty value, or the path of a file with the secret, is fine.
        if (-not $value -or $key -match '_FILE$') { continue }
        if ($key -match 'PASSWORD|PASSWD|SECRET|TOKEN|API_?KEY|(^|_)KEY(_|$)|(ACCESS|PRIVATE|ACCOUNT)_?KEY|CREDENTIAL' -or $value -match '(password|pwd|accountkey|sharedaccesskey)\s*=') { $key }
    }
}

function Test-Secret {
    $variables = switch ($Plan.Type) {
        'docker' { for ($i = 0; $i -lt $Plan.Arguments.Count - 1; $i++) { if ($Plan.Arguments[$i] -ceq '--env') { $Plan.Arguments[$i + 1] } } }
        # NAME: value or - NAME=value. With ${...} the value comes from ENV_FILE.
        'compose' {
            foreach ($line in $Plan.ComposeText -split '\r?\n') {
                if ($line -match '^\s*(?:-\s*)?["'']?([A-Za-z_][A-Za-z0-9_]*)["'']?\s*(?:=|:\s)\s*["'']?([^\s"''#$].*)$' -and $line -notmatch '\$\{') { "$($Matches[1])=$($Matches[2])" }
            }
        }
        default { $Plan.Environment }
    }
    $names = @(Get-SecretName @($variables | Where-Object { $_ }))
    $place = if ($Plan.Type -eq 'compose') { 'the Compose file' } else { 'ENV of service.conf' }
    if (-not $names) { Write-Ok "No secret in $place" }
    elseif ($Plan.Native) {
        Write-Fix "These look like secrets, and every user of the server can read them in the registry: $($names -join ', ')" 'Let the program read them from a file of its own, which only administrators and its account can read'
    } elseif ($Plan.Type -eq 'compose') {
        Write-Fix "These look like secrets in ${place}: $($names -join ', ')" "Write $($names[0]): `${$($names[0])} there, and $($names[0])=... into the file that ENV_FILE names"
    } else {
        Write-Fix "These look like secrets in ${place}, which ends up in backups and tickets: $($names -join ', ')" `
            "Move the lines to the file that ENV_FILE names, without ENV= in front, and then run: $ToolkitCommand install $Name"
    }
    if (-not $Plan.SecretFile) { return }
    if (-not (Test-Path -LiteralPath $Plan.SecretFile)) { Write-Fix "The file with the secrets is gone: $($Plan.SecretFile)" 'Bring it back from your password store. The next installation needs it'; return }
    $readers = Get-SecretReader $Plan
    if ($readers) { Write-Fix "Other accounts can read $($Plan.SecretFile): $($readers.Names)" @($readers.Commands | ForEach-Object { "Run: $_" }) }
    else { Write-Ok "Only administrators$(if ($Plan.Type -eq 'program') { ' and the service' }) can read $($Plan.SecretFile)" }
}

function Test-ServiceAccount {
    $account = $Plan.Account
    $sid = try { Get-AccountSid $account } catch { '' }
    if ($sid -eq 'S-1-5-18') { Write-Fix 'It runs as SYSTEM, which may do everything on this server' 'Remove ACCOUNT from service.conf: the service then gets an account with few rights'; return }
    Write-Ok "It runs as $account"
    if ('S-1-5-19', 'S-1-5-20' -notcontains $sid) { return }
    $others = @(Get-ChildItem -LiteralPath $PtkRoot -Directory | Where-Object { $_.Name -ne $Name } | ForEach-Object { Get-InstalledPlan $_.Name } |
            Where-Object { $_.Type -eq 'program' -and $_.Account -eq $account } | ForEach-Object { $_.Name })
    if ($others) {
        Write-Look "These services run as $account too, so each can read the files and secrets of the others: $($others -join ', ')" `
            'When they must not: a managed account for each, ACCOUNT=DOMAIN\name$, see docs/windows.md#accounts'
    }
}

# The port of HEALTH_URL. Whoever reaches it from outside goes past HTTPS.
function Test-Listening {
    if ($Plan.HealthUrl -notmatch '^http://[^/:]+(?::(\d+))?') { return }
    $port = if ($Matches[1]) { [int]$Matches[1] } else { 80 }
    $open = @(Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue | Where-Object { $_.LocalAddress -notmatch '^(127\.|::1$|::ffff:127\.)' } |
            ForEach-Object { $_.LocalAddress } | Sort-Object -Unique)
    if ($open) {
        Write-Fix "Other computers can reach the application directly, without HTTPS: port $port listens on $($open -join ', ')" `
            "Let it listen on 127.0.0.1 only, for example with ENV=ASPNETCORE_URLS=http://127.0.0.1:$port, and put a reverse proxy in front: docs/reverse-proxy.md"
    } else { Write-Ok 'It listens only on this server' }
}

function Test-Container {
    $filter = if ($Plan.Type -eq 'docker') { "label=$PtkLabel=$Name" } else { "label=com.docker.compose.project=$Name" }
    $environment = Get-DockerEnvironment $Plan
    $ids = @((Invoke-Tool $Plan.Program @('ps', '--quiet', '--filter', $filter) $environment).Output -split '\s+' | Where-Object { $_ })
    if (-not $ids) {
        # A job rests between its runs. For everything else, silence would look like "all fine".
        if ($Plan.Schedule) { Write-Look 'Its container exists only while the job runs, so its rights were not checked' 'Run the audit again during a run' }
        else { Write-Fix 'None of its containers runs at the moment, so their rights were not checked' "Run: $ToolkitCommand logs $Name, and then the audit again" }
    }
    $format = '{"Name":{{json .Name}},"User":{{json .Config.User}},"Caps":{{json .HostConfig.CapDrop}},"ReadOnly":{{json .HostConfig.ReadonlyRootfs}},' +
        '"Memory":{{json .HostConfig.Memory}},"Processes":{{json .HostConfig.PidsLimit}},"Privileged":{{json .HostConfig.Privileged}},' +
        '"Network":{{json .HostConfig.NetworkMode}},"Mounts":{{json .Mounts}},"Ports":{{json .NetworkSettings.Ports}}}'
    foreach ($id in $ids) {
        $inspect = Invoke-Tool $Plan.Program @('container', 'inspect', '--format', $format, $id) $environment
        if ($inspect.Code -ne 0) { continue }
        $found = ConvertFrom-Json $inspect.Output
        $container = $found.Name.TrimStart('/')
        $user = $found.User
        if ($WindowsContainers) {
            # An empty user is the one of the image, which can be either of the two.
            if ($user -eq 'ContainerAdministrator') { Write-Fix "$container runs as ContainerAdministrator" (Get-Option '--user=ContainerUser' 'user: ContainerUser') }
            elseif ($user) { Write-Ok "$container runs as $user" }
            else { Write-Look "The image decides which account $container uses" 'docker exec CONTAINER whoami shows it. ContainerUser has few rights' }
        } else {
            if ($user -match '^(|0|root)(:.*)?$') { Write-Fix "$container runs as root" 'Use an image with a user of its own, or', (Get-Option '--user=10001:10001' 'user: "10001:10001"') }
            else { Write-Ok "$container runs as the user $user" }
            if ($found.Privileged) { Write-Fix "$container is privileged, which gives it the whole server" 'Remove --privileged, and give it only what it needs' }
            elseif (@($found.Caps) -notcontains 'ALL') { Write-Fix "$container has special rights of root" (Get-Option '--cap-drop=ALL' 'cap_drop: [ALL]') }
            else { Write-Ok "$container has no special rights of root" }
            if ($found.ReadOnly) { Write-Ok "$container cannot change its own files" }
            else { Write-Fix "$container can change its own files" (Get-Option '--read-only and DOCKER_OPTION=--tmpfs=/tmp' 'read_only: true and tmpfs: [/tmp]') }
            if ($found.Processes -gt 0) { Write-Ok "$container can start at most $($found.Processes) processes" }
            else { Write-Fix "$container can start as many processes as it wants" (Get-Option '--pids-limit=500' 'pids_limit: 500') }
            if ($found.Network -eq 'host') { Write-Fix "$container uses the network of the server directly" 'Remove the network "host" and publish its port with PORT=127.0.0.1:8080:8080' }
        }
        if ($found.Memory -gt 0) { Write-Ok "$container can use at most $([int]($found.Memory / 1MB)) MB of memory" }
        else { Write-Fix "$container can use all the memory of the server" (Get-Option '--memory=1g' 'mem_limit: 1g') }
        if (@($found.Mounts | Where-Object { $_ -and "$($_.Source)" -match 'docker\.sock|docker_engine' })) {
            Write-Fix "$container can control Docker, and with it the whole server" 'Remove the volume with the socket of Docker'
        }
        if ($found.Network -eq 'host') { continue }
        $open = @(if ($found.Ports) { $found.Ports.PSObject.Properties | ForEach-Object { $_.Value } | Where-Object { $_ -and $_.HostPort -and $_.HostIp -notmatch '^(127\.|::1$)' } | ForEach-Object { $_.HostPort } })
        $open = @($open | Sort-Object -Unique) -join ', '
        if (-not $open) { Write-Ok "$container can only be reached from this server" }
        elseif ($WindowsContainers) { Write-Look "$container publishes port $open, and Windows containers cannot limit that to this server" 'The firewall must not let other computers in. Try it from one: Test-NetConnection SERVER -Port PORT' }
        else { Write-Fix "Other computers can reach $container directly, without HTTPS: port $open" 'Publish it only on this server, 127.0.0.1:8080:8080, and put a reverse proxy in front: docs/reverse-proxy.md' }
    }
}

function Test-Site {
    $state = Invoke-IisTool 'state' $Name
    # 4 is ApplicationPoolIdentity.
    $expected = if ($Plan.Account.EndsWith('$')) { $state.UserName -eq $Plan.Account } else { '4', 'ApplicationPoolIdentity' -contains $state.Identity }
    if ($expected) { Write-Ok "It runs as $($Plan.Account), an account that no other site uses" }
    else { Write-Fix 'Somebody has changed the account of its application pool' "Run: $ToolkitCommand install $Name" }
    if (-not $Plan.Certificate) {
        Write-Fix 'It uses plain HTTP, so others on the way can read and change everything' `
            'Import a certificate, and name its thumbprint in service.conf: CERTIFICATE=... This lists them: Get-ChildItem Cert:\LocalMachine\My'
        return
    }
    $certificate = Get-Item "Cert:\LocalMachine\My\$($Plan.Certificate)" -ErrorAction SilentlyContinue
    if (-not $certificate) { Write-Fix "Its certificate $($Plan.Certificate) is gone from this server" 'Import it again, or name another one in service.conf: CERTIFICATE=...'; return }
    $end = $certificate.NotAfter.ToString('yyyy-MM-dd')
    if ($certificate.NotAfter -gt [DateTime]::Now.AddDays(30)) { Write-Ok "Its certificate is good until $end" }
    else { Write-Fix "Its certificate ends on $end" "Import a new one, write its thumbprint into service.conf, CERTIFICATE=..., and run: $ToolkitCommand install $Name" }
}

function Test-Backup {
    if ($Name -match '-(backup|offsite)$') { return }
    $job = Get-InstalledPlan "$Name-backup"
    if ($job -and $job.Schedule) { Test-Job "$Name-backup" "The backup job $Name-backup" }
    elseif (-not $Plan.Schedule) { Write-Look "There is no job named $Name-backup" "If $Name keeps data, and nothing else copies it: docs/operations.md#backups" }
}

# ----------------------------------------------------------------------------------------------------------------------
# The server
# ----------------------------------------------------------------------------------------------------------------------

function Test-Server {
    $off = @(Get-NetFirewallProfile -PolicyStore ActiveStore | Where-Object { "$($_.Enabled)" -ne 'True' } | ForEach-Object { $_.Name })
    if ($off) {
        Write-Fix "The firewall is off for: $($off -join ', ')" @(
            'First, every port that other computers use needs a rule: Remote Desktop, SSH, HTTPS, databases, monitoring. This lists the rules:'
            '  Get-NetFirewallRule -Direction Inbound -Action Allow -Enabled True | Get-NetFirewallPortFilter'
            'Then run: Set-NetFirewallProfile -All -Enabled True -DefaultInboundAction Block'
            'When it stays off, a group policy decides about it: ask whoever manages that')
    } else { Write-Ok 'The firewall is on' }

    $disk = New-Object System.IO.DriveInfo $env:SystemDrive
    $free = [int](100 * $disk.AvailableFreeSpace / $disk.TotalSize)
    if ($free -gt 20) { Write-Ok "$free % of the disk $env:SystemDrive is free" }
    else { Write-Fix "Only $free % of the disk $env:SystemDrive is free" 'Run: Dism.exe /Online /Cleanup-Image /StartComponentCleanup, and look for old versions, logs and images: docker system df' }

    $time = Get-Service -Name W32Time -ErrorAction SilentlyContinue
    if ($time -and "$($time.Status)" -eq 'Running') { Write-Ok 'The time service runs' }
    else { Write-Fix 'The time service does not run: sign-ins and certificates can fail' 'Run: Set-Service W32Time -StartupType Automatic; Start-Service W32Time' }

    # Docker brings this group along. Not every server has it.
    $members = @(try { Get-LocalGroupMember -Name 'docker-users' -ErrorAction Stop | ForEach-Object { $_.Name } } catch { Write-Verbose "$_" })
    if ($members) { Write-Look "These accounts control Docker, and with it the whole server: $($members -join ', ')" 'Run for each that is no administrator: Remove-LocalGroupMember docker-users ACCOUNT' }
}

# ----------------------------------------------------------------------------------------------------------------------

try {
    if (-not (Test-Administrator)) { Stop-Check 'This needs administrator rights. Open PowerShell with "Run as administrator".' }
    if (-not $Name) { $Name = (Read-ServiceConfig $Config).NAME }
    Assert-Name $Name
    $Plan = Get-InstalledPlan $Name
    if (-not $Plan) { Stop-Check "$Name is not installed. Run: $ToolkitCommand install $Name" }
    $WindowsContainers = $false
    if ('docker', 'compose' -contains $Plan.Type) {
        $engine = Invoke-Tool $Plan.Program @('version', '--format', '{{.Server.Os}}') (Get-DockerEnvironment $Plan)
        if ($engine.Code -ne 0) { Stop-Check 'The Docker engine does not answer. Start Docker Desktop or the service docker.' }
        $WindowsContainers = $engine.Output -eq 'windows'
    }

    Write-Host $Name
    Test-Installation
    Test-Service
    Test-FixedVersion
    Test-Secret
    switch ($Plan.Type) {
        'program' { Test-ServiceAccount; Test-Listening }
        'iis' { Test-Site }
        default { Test-Container }
    }
    Test-Backup
    Write-Host ''
    Write-Host 'This server'
    Test-Server
} catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    exit 2
}
if (-not $Plan.Schedule) {
    Write-Host ''
    Write-Host 'Only a person can tell'
    Write-Look 'From another computer, https://YOUR-NAME works, and http:// leads there'
    Write-Look 'A backup was restored, and the application worked with it'
    Write-Look 'Somebody gets a message when the application is down, tried by stopping it'
    Write-Look 'The next version was tried on another server first'
}
Write-Host ''
if ($script:Fixes -eq 0) { Write-Host "Nothing to fix. $script:Looks to look at."; exit 0 }
Write-Host "$script:Fixes to fix, $script:Looks to look at. When one is that way on purpose, write the reason into service.conf."
exit 1
