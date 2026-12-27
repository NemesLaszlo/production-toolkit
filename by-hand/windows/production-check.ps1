<#
.SYNOPSIS
Shows what an application that was set up step by step, and this server, still need for production. Changes nothing.

.DESCRIPTION
Run it as an administrator. It finds out by itself whether the name belongs to a Windows service, to a scheduled task of
register-task.ps1, or to a site in IIS. Guide: docs/by-hand/go-live-windows.md

  ok    is fine
  FIX   should be repaired. The line below says how
  LOOK  a script cannot know this. Somebody has to look

Exit codes: 0 = nothing to fix, 1 = something to fix, 2 = it could not check.

.PARAMETER Name
The name of the service, the task or the site.

.PARAMETER Address
The address that visitors use, with https://. It has to answer without an error, and without a sign-in.

.PARAMETER Port
Where a service or a task listens on this server, such as 8080. A site in IIS does not need it.

.EXAMPLE
.\by-hand\windows\production-check.ps1 my-app https://app.example.com/health -Port 8080
#>
[CmdletBinding()]
param([string]$Name, [string]$Address, [string]$Port)

# ----------------------------------------------------------------------------------------------------------------------
# What all three have in common
# ----------------------------------------------------------------------------------------------------------------------

# Whether somebody else can change what runs here
function Test-Folder([string[]]$Paths) {
    $found = @($Paths | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
    if (-not $found) { return }
    try { Assert-SafePath $found } catch [System.InvalidOperationException] {
        $first, $rest = $_.Exception.Message -split '\r?\n'
        Write-Fix $first $rest
        return
    }
    Write-Ok 'Only administrators can change its files'
}

# The files of the guides for passwords
function Test-SecretFile([string]$Folder, [string]$Account) {
    foreach ($file in 'secrets.json', 'settings.env') {
        $path = Join-Path $Folder $file
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $readers = Get-SecretReader ([pscustomobject]@{ Type = 'program'; SecretFile = $path; Account = $Account })
        if ($readers) { Write-Fix "Other accounts can read ${path}: $($readers.Names)" @($readers.Commands | ForEach-Object { "Run: $_" }) }
        else { Write-Ok "Only administrators and the application can read $path" }
    }
}

# Windows writes an account of this computer as .\name, and Task Scheduler can name one by its number.
function Get-FullAccount([string]$Account) {
    if ($Account -match '\AS-1-') { return Get-AccountName $Account }
    return $Account -replace '\A\.\\', "$env:COMPUTERNAME\"
}

function Test-RunAccount([string]$Account, [string]$Todo) {
    $sid = Get-AccountSid $Account
    if ($sid -eq 'S-1-5-18') { Write-Fix 'It runs as the system, which may do everything on this server' $Todo; return }
    # Windows cannot list a group with an account that is deleted. net.exe can.
    try { $members = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { $_.SID.Value }) } catch {
        Write-Look "It runs as $Account. Who is an administrator could not be read" 'It must not be in this list: net.exe localgroup (Get-LocalGroup -SID S-1-5-32-544).Name'
        return
    }
    if ($members -contains $sid) { Write-Fix "It runs as $Account, an administrator, who may do everything on this server" $Todo }
    else { Write-Ok "It runs as $Account" }
}

function Test-ProgramPort([int[]]$Ports) {
    if (-not $Ports) {
        Write-Look 'It is not known on which port it listens, so nobody has checked whether other computers get around HTTPS' `
            'Run this again with the port at the end, such as: -Port 8080'
        return
    }
    if (-not (Get-NetTCPConnection -State Listen -LocalPort $Ports -ErrorAction SilentlyContinue)) {
        Write-Fix "Nothing listens on port $Ports" 'Either the application does not work, or it listens on another port. This lists them all: Get-NetTCPConnection -State Listen'
        return
    }
    Test-Port $Ports 'Let it listen on 127.0.0.1 only: docs/by-hand/windows-service.md, "Settings and passwords"'
}

# ----------------------------------------------------------------------------------------------------------------------
# A Windows service
# ----------------------------------------------------------------------------------------------------------------------

# The folder of the application: above its versions, or the one of its program
function Get-ServiceFolder([string]$Path) {
    $release = Get-ServiceRelease $Path
    if ($release) { return Split-Path $release.Releases -Parent }
    $program = if (-not (Test-MissingQuote $Path)) { Get-ServiceProgram $Path }
    if ($program) { return Split-Path $program -Parent }
}

function Test-WindowsService([string]$Name, $Service, [string]$Folder, [string]$Port) {
    $guide = 'docs/by-hand/windows-service.md'
    $key = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    if ($Service.State -eq 'Running') { Write-Ok 'It runs' }
    else { Write-Fix 'It does not run' "Run: Start-Service $Name. When that fails, the event log says why: $guide, step 6 of the service" }
    if ($Service.StartMode -eq 'Auto') { Write-Ok 'It starts with the server' }
    else { Write-Fix 'It does not start with the server' "Run: Set-Service $Name -StartupType Automatic" }

    # SERVICE_FAILURE_ACTIONS: the number of actions at 12, and from 20 on two numbers for each, what to do and after how long. 1 is a
    # restart. Windows repeats the last action, so a 0 at the end means that it gives up.
    $bytes = [byte[]]@(Get-PlanValue $key 'FailureActions' @())
    $actions = @(if ($bytes.Count -ge 20) {
            $end = [Math]::Min($bytes.Count, 20 + 8 * [BitConverter]::ToInt32($bytes, 12))
            for ($i = 20; $i + 8 -le $end; $i += 8) { [BitConverter]::ToInt32($bytes, $i) }
        })
    if (-not $actions -or @($actions | Where-Object { $_ -ne 1 }).Count) {
        Write-Fix 'Windows does not start it again after every crash' "Run: sc.exe failure $Name reset= 86400 actions= restart/5000/restart/5000/restart/5000", "Then: sc.exe failureflag $Name 1"
    } elseif ((Get-PlanValue $key 'FailureActionsOnNonCrashFailures' 0) -ne 1) {
        Write-Fix 'Windows starts it again after a crash, but not when it ends with an error' "Run: sc.exe failureflag $Name 1"
    } else { Write-Ok 'Windows starts it again after a crash' }

    $account = Get-FullAccount $Service.StartName
    Test-RunAccount $account "Give it an account with few rights: $guide, steps 1 and 2 of the service"

    $program = Get-ServiceProgram $Service.PathName
    if (Test-MissingQuote $Service.PathName) {
        Write-Fix "Its path has a space and no quotes, so Windows can start another program: $($Service.PathName)" "Write it with quotes inside of the quotes: $guide, step 1 of the service"
        $program = ''
    }
    $release = Get-ServiceRelease $Service.PathName
    if ($release) {
        Write-Ok "Each version has a folder of its own, so going back is possible. It runs $($release.Version)"
        Test-Folder $Folder, (Join-Path $release.Releases $release.Version), $program
        Test-ProgramReader $Folder (Join-Path $release.Releases $release.Version) $account
    } else {
        Write-Fix 'There is no folder for each version, so there is no way back after an update' "Put it into C:\Program Files\$Name\releases\1.0.0, and create the service with this path: $guide"
        Test-Folder $Folder, $program
    }

    $names = @(Get-SecretName @(Get-PlanValue $key 'Environment' @()))
    if ($names) {
        Write-Fix "These look like secrets, and every user of the server can read them in the registry: $($names -join ', ')" "Move them to a file that only the service can read: $guide, step 3 of the service"
    } else { Write-Ok 'No secret in its environment variables' }
    if ($Folder) { Test-SecretFile $Folder $account }

    Test-ProgramPort @(if ($Port) { $Port } elseif ($Service.ProcessId) {
            Get-NetTCPConnection -State Listen -OwningProcess $Service.ProcessId -ErrorAction SilentlyContinue | ForEach-Object { $_.LocalPort } | Sort-Object -Unique
        })
}

# ----------------------------------------------------------------------------------------------------------------------
# A scheduled task of register-task.ps1
# ----------------------------------------------------------------------------------------------------------------------

function Test-ProgramTask([string]$Name, [string]$File, [string]$Port) {
    $folder = Split-Path $File -Parent
    $again = "Run: $(Get-CommandText 'register-task.ps1') $Name '$File'"
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $Name
    if ("$($task.State)" -eq 'Disabled') { Write-Fix 'It is switched off, also after a restart of the server' "Run: Enable-ScheduledTask $Name; Start-ScheduledTask $Name" }
    else {
        if ("$($task.State)" -eq 'Running') { Write-Ok 'It runs' }
        else { Write-Fix 'It does not run' "The end of its log says why: Get-Content '$folder\logs\output.log' -Tail 20" }
        $triggers = @($task.Triggers | Where-Object { $_.Enabled })
        if (@($triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskBootTrigger' })) { Write-Ok 'It starts with the server' }
        else { Write-Fix 'It does not start with the server' $again }
        if (@($triggers | Where-Object { $_.Repetition -and $_.Repetition.Interval })) { Write-Ok 'Windows starts it again after a crash' }
        else { Write-Fix 'Windows does not start it again after a crash' $again }
    }

    $account = Get-FullAccount $task.Principal.UserId
    Test-RunAccount $account $again
    if ((Get-AccountSid $account) -eq 'S-1-5-19') {
        Write-Look 'Other programs can run as LOCAL SERVICE too, and each of them can read the files and passwords of the others' `
            'An account of its own keeps them apart: docs/by-hand/windows-service.md, "Its account, folders and rights"'
    }

    $release = ''
    $paths = @($folder, $File)
    try {
        $version = Get-StartVersion $File
        $release = Join-Path $folder "releases\$version"
        $paths += $release, (Get-Runtime $File)
        if (Test-Path -LiteralPath $release -PathType Container) { Write-Ok "Each version has a folder of its own, so going back is possible. It runs $version" }
        else { Write-Fix "$File names a version that has no folder: $release" 'Copy the version there: docs/by-hand/windows-service.md' }
    } catch [System.InvalidOperationException] { Write-Fix $_.Exception.Message 'See: docs/by-hand/windows-service.md, "The file that starts it"' }
    Test-Folder $paths
    Test-ProgramReader $folder $release $account
    Test-SecretFile $folder $account
    Test-ProgramPort @(if ($Port) { $Port })
}

# ----------------------------------------------------------------------------------------------------------------------
# A site in IIS
# ----------------------------------------------------------------------------------------------------------------------

# The folder with the version that runs
function Get-SiteFolder([string]$Name) { return [Environment]::ExpandEnvironmentVariables((Invoke-AppCmd 'list', 'vdir', "/vdir.name:$Name/", '/text:physicalPath')) }

function Test-IisSite([string]$Name, [string]$Folder) {
    $guide = 'docs/by-hand/iis.md'
    $pool = Invoke-AppCmd 'list', 'app', "/app.name:$Name/", '/text:applicationPool'
    $ofSite = 'list', 'site', "/name:$Name"
    $ofPool = 'list', 'apppool', "/name:$pool"
    if ((Invoke-AppCmd ($ofSite + '/text:state')) -ne 'Started') { Write-Fix 'The site is stopped' "Run: & '$AppCmd' start site $Name" }
    elseif ((Invoke-AppCmd ($ofPool + '/text:state')) -ne 'Started') { Write-Fix "Its application pool $pool is stopped" "The event log says why: $guide, step 11. Then run: & '$AppCmd' start apppool $pool" }
    else { Write-Ok 'It runs, and IIS starts it again after a crash' }

    $off = @(
        if ("$((Get-Service -Name W3SVC).StartType)" -ne 'Automatic') { 'Set-Service W3SVC -StartupType Automatic' }
        if ((Invoke-AppCmd ($ofSite + '/text:serverAutoStart')) -ne 'true') { "& '$AppCmd' set site $Name /serverAutoStart:true" }
        if ((Invoke-AppCmd ($ofPool + '/text:autoStart')) -ne 'true') { "& '$AppCmd' set apppool $pool /autoStart:true" }
    )
    if ($off) { Write-Fix 'It does not start with the server' @($off | ForEach-Object { "Run: $_" }) } else { Write-Ok 'It starts with the server' }

    $identity = Invoke-AppCmd ($ofPool + '/text:processModel.identityType')
    $user = "$(if ($identity -eq 'SpecificUser') { Invoke-AppCmd ($ofPool + '/text:processModel.userName') })"
    $others = @((Invoke-AppCmd 'list', 'app', "/apppool.name:$pool", '/text:app.name') -split '\r?\n' | Where-Object { $_ -and $_ -notlike "$Name/*" })
    # Nobody knows the password of a managed account, whose name ends in $.
    if ($identity -ne 'ApplicationPoolIdentity' -and $user -notmatch '\$\z') {
        Write-Fix "Its application pool runs as $(if ($user) { $user } else { $identity }), and not with an identity of its own" `
            "Run: & '$AppCmd' set apppool $pool /processModel.identityType:ApplicationPoolIdentity", "Then give it its rights: $guide, step 6"
    } elseif ($others) {
        Write-Fix "Its application pool also runs others, which can read its files and secrets: $($others -join ', ')" "Give it a pool of its own: $guide, steps 5, 6 and 8"
    } else { Write-Ok "It runs as $(if ($user) { $user } else { "IIS AppPool\$pool" }), an account that no other site uses" }

    $account = if ($user) { $user } else { "IIS AppPool\$pool" }
    if ($Folder -match '\A([A-Za-z]:\\.+)\\releases\\([^\\]+)\\?\z') {
        $base = $Matches[1]
        Write-Ok "Each version has a folder of its own, so going back is possible. It runs $($Matches[2])"
        Test-Folder $base, $Folder
        # The files of a site without a program are public anyway.
        $config = Join-Path $Folder 'web.config'
        if ((Test-Path -LiteralPath $config) -and [System.IO.File]::ReadAllText($config) -match '<aspNetCore\b') { Test-ProgramReader $base $Folder $account }
        Test-SecretFile $base $account
    } else {
        Write-Fix "The site leads to $Folder, so there is no way back after an update" "Put each version into a folder of its own, such as C:\Program Files\$Name\releases\1.0.0: $guide, steps 4 and 8"
        Test-Folder $Folder
    }
}

# ----------------------------------------------------------------------------------------------------------------------
# What visitors see
# ----------------------------------------------------------------------------------------------------------------------

# Best effort: not every certificate says where its list of revoked ones is, and not every server reaches this list.
function Invoke-Curl([string[]]$Arguments) {
    return Invoke-Tool (Join-Path $env:SystemRoot 'System32\curl.exe') (@('--silent', '--show-error', '--noproxy', '*', '--max-time', '10', '--output', 'NUL', '--ssl-revoke-best-effort') + $Arguments)
}

function Test-Address([string]$Address) {
    $url = [uri]$Address
    $ask = '--fail', '--location', '--proto-redir', '=https', $Address
    $server = $url.Host
    $here = ''
    $direct = @()
    $public = Invoke-Curl $ask
    if ($public.Code) {
        # Some networks do not let a server reach its own public address. Then the question goes to IIS on this server.
        $server = '127.0.0.1'
        $here = ' on this server'
        $direct = '--resolve', "$($url.Host):$($url.Port):127.0.0.1", '--resolve', "$($url.Host):80:127.0.0.1"
        $local = Invoke-Curl ($direct + $ask)
        if ($local.Code) {
            Write-Fix "$Address does not work" "What curl.exe says: $($public.Error)", "And when it asks this server directly: $($local.Error)", 'See: docs/by-hand/iis.md, step 9, or docs/by-hand/windows-service.md#https'
            return
        }
    }
    Write-Ok "$Address answers$here, with a certificate that is accepted"
    if ($here) { Write-Look "$Address does not work from here: $($public.Error)" 'IIS on this server answers. Many networks do not let a server reach its own public address: ask from another computer' }
    $end = Get-CertificateEnd $url.Host $server $url.Port
    $day = $end.ToString('yyyy-MM-dd')
    if ($end -gt [DateTime]::Now.AddDays(14)) { Write-Ok "The certificate is good until $day" }
    else { Write-Fix "The certificate ends on $day" 'Import a new one: docs/by-hand/iis.md, step 13, or docs/by-hand/windows-service.md#a-new-certificate' }
    if ($url.Port -ne 443) { return }
    $next = (Invoke-Curl ($direct + '--write-out', '%{redirect_url}', "http://$($url.Host)/")).Output
    if ($next -like 'https://*') { Write-Ok "http://$($url.Host) leads to HTTPS" }
    else { Write-Fix "http://$($url.Host) does not lead to HTTPS" 'See: docs/by-hand/iis.md, step 9, or docs/by-hand/windows-service.md#3-create-the-site' }
}

# ----------------------------------------------------------------------------------------------------------------------
# The backup
# ----------------------------------------------------------------------------------------------------------------------

function Test-BackupTask([string]$Name) {
    $job = "$Name-backup"
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $job -ErrorAction SilentlyContinue
    if (-not $task) {
        Write-Look "There is no task named $job" "If $Name keeps data, and nothing else copies it: docs/by-hand/iis.md, step 12, or docs/by-hand/windows-service.md#a-job-at-night"
        return
    }
    $last = Get-ScheduledTaskInfo -TaskPath '\' -TaskName $job
    # The numbers of Task Scheduler: 267009 runs now, 267011 has never run.
    if ("$($task.State)" -eq 'Disabled') { Write-Fix 'The backup is switched off' "Run: Enable-ScheduledTask $job" }
    elseif ("$($task.State)" -eq 'Running' -or $last.LastTaskResult -eq 267009) { Write-Ok 'The backup runs at this moment' }
    elseif ($last.LastTaskResult -eq 267011) { Write-Look 'The backup has not run yet' "Try it: Start-ScheduledTask $job" }
    elseif ($last.LastTaskResult -ne 0) {
        Write-Fix "The backup failed the last time, with the result $($last.LastTaskResult)" "Run backup.ps1 yourself, because it says why. The values are in: (Get-ScheduledTask $job).Actions.Arguments"
    } else { Write-Ok "The backup ran without an error the last time, $($last.LastRunTime.ToString('yyyy-MM-dd HH:mm'))" }
    # The address of the guide is no monitoring.
    if ("$(@($task.Actions)[0].Arguments)" -match '\s-Report\s+(?!"?https?://([^/\s"]*\.)?example\.com\b)') { Write-Ok 'The backup reports to your monitoring' }
    else { Write-Look "Nobody gets a message when $job does not run any more" 'See: docs/by-hand/go-live-windows.md, step 2' }
}

# ----------------------------------------------------------------------------------------------------------------------

try {
    # In here, because a file that is missing means "it could not check" too, and never "something to fix".
    . (Join-Path $PSScriptRoot 'shared.ps1')
    . (Join-Path $windows 'audit-checks.ps1')

    Assert-AppName $Name
    if ($Address -notmatch '\Ahttps://[A-Za-z0-9.-]+(:\d{1,5})?(/[^\s"]*)?\z' -or -not [uri]::IsWellFormedUriString($Address, [UriKind]::Absolute)) {
        Stop-Check "'$Address' is not an address that starts with https://, such as https://app.example.com/health"
    }
    if ($Port -and ($Port -notmatch '\A\d{1,5}\z' -or [int]$Port -lt 1 -or [int]$Port -gt 65535)) { Stop-Check "'$Port' is not a port such as 8080" }
    Assert-Administrator
    Assert-ByHand $Name "audit $Name"
    $service = Get-CimInstance Win32_Service -Filter "Name='$Name'"
    # appcmd.exe ends with an error when it finds nothing.
    $site = if (Test-Path -LiteralPath $AppCmd) { (Invoke-Tool $AppCmd @('list', 'site', "/name:$Name", '/text:id')).Output }
    if ($service -and $site) { Stop-Check "There is a service $Name and a site $Name, and this script cannot know which one you mean." }
    $start = if (-not $service -and -not $site) { Get-StartFile $Name }
    if (-not $service -and -not $site -and -not $start) {
        Stop-Check "There is no service, no scheduled task and no site in IIS with the name $Name. The guides: docs/by-hand/windows-service.md and docs/by-hand/iis.md"
    }

    Write-Host "$Name, $(if ($service) { 'a Windows service' } elseif ($site) { 'a site in IIS' } else { 'a scheduled task' })"
    $folder = if ($service) { Get-ServiceFolder $service.PathName } elseif ($site) { Get-SiteFolder $Name } else { Split-Path $start -Parent }
    $count = & {
        if ($service) { Test-WindowsService $Name $service $folder $Port } elseif ($site) { Test-IisSite $Name $folder } else { Test-ProgramTask $Name $start $Port }
        Write-Host ''
        Write-Host 'What visitors see'
        Test-Address $Address
        Write-Host ''
        Write-Host 'The backup'
        Test-BackupTask $Name
        Write-Host ''
        Write-Host 'This server'
        $logs = if ($site) { Get-SiteLogFolder $Name }
        Test-Server $folder, $logs
        Write-PersonPart
    } | Show-Finding
    Complete-Audit $count 'write the reason where the next person finds it'
} catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    exit 2
}
