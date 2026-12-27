# Scripts.Tests.ps1 puts this at the end of a copy of windows\lib.ps1. In the place of Task Scheduler, IIS and Docker, there are
# files below $env:PTK_STUBS, so that the scripts can run from the first to the last line and change nothing on this computer.
# What a scheduled task would start is an ordinary process here.
function Get-StubFile([string]$Name) { return Join-Path $env:PTK_STUBS $Name }
# With the time of its start, because Windows gives the id of a process that has ended to another one.
function Set-StubProcess([string]$Name, $Process) { [System.IO.File]::WriteAllText((Get-StubFile "$Name.pid"), "$($Process.Id) $($Process.StartTime.ToFileTimeUtc())") }
function Get-StubProcess([string]$Name) {
    if (-not [System.IO.File]::Exists((Get-StubFile "$Name.pid"))) { return }
    $id, $started = [System.IO.File]::ReadAllText((Get-StubFile "$Name.pid")) -split ' '
    $process = Get-Process -Id $id -ErrorAction SilentlyContinue
    # The start of a process that belongs to Windows cannot be read, and is empty.
    if ($process -and $process.StartTime -and "$($process.StartTime.ToFileTimeUtc())" -eq $started) { return $process }
}
function Stop-StubProcess([string]$Name) {
    Get-StubProcess $Name | Stop-Process -Force
    [System.IO.File]::Delete((Get-StubFile "$Name.pid"))
}

function Test-Administrator { return -not [System.IO.File]::Exists((Get-StubFile 'user')) }
function New-ScheduledTaskAction($Execute, $Argument) { return [pscustomobject]@{ Execute = $Execute; Arguments = $Argument } }
function New-ScheduledTaskTrigger { return 'trigger' }
function New-ScheduledTaskSettingsSet { return 'settings' }
function New-ScheduledTaskPrincipal($UserId, $LogonType) { return "$UserId $LogonType" }
function Register-ScheduledTask($TaskName, $Action, $Principal) {
    # The others, such as -User and -Password
    $more = @{}
    for ($i = 0; $i -lt $args.Count - 1; $i++) { if ("$($args[$i])" -match '\A-(\w+):?\z') { $more[$Matches[1]] = $args[$i + 1] } }
    [System.IO.File]::WriteAllText((Get-StubFile "$TaskName.task"), $Action.Arguments)
    [System.IO.File]::WriteAllText((Get-StubFile "$TaskName.account"), $(if ($more['User']) { "$($more['User']) $($more['Password'])" } else { $Principal }))
}
# The file "refuse" stands for a Windows that does not take the task.
function Register-PasswordTask($Task, $User, [securestring]$Password) {
    if ([System.IO.File]::Exists((Get-StubFile 'refuse'))) { throw 'Windows refuses this task' }
    [System.IO.File]::WriteAllText((Get-StubFile "$($Task.TaskName).task"), $Task.Action.Arguments)
    [System.IO.File]::WriteAllText((Get-StubFile "$($Task.TaskName).account"), "$User $([Net.NetworkCredential]::new('', $Password).Password)")
}
function Unregister-ScheduledTask($TaskName) { [System.IO.File]::Delete((Get-StubFile "$TaskName.task")) }
function Disable-ScheduledTask { return }
function Enable-ScheduledTask { return }
function Get-ScheduledTaskInfo($TaskPath, $TaskName) {
    $file = Get-StubFile "$TaskName.result"
    $result = if ([System.IO.File]::Exists($file)) { [int][System.IO.File]::ReadAllText($file) } else { 0 }
    return [pscustomobject]@{ NextRunTime = 'tomorrow'; LastRunTime = [DateTime]'2020-01-02T03:30:00'; LastTaskResult = $result }
}
# What is in a JSON file for one test, or what is normal
function Get-StubLook([string]$Name, [hashtable]$Look) {
    $file = Get-StubFile "$Name.look"
    if ([System.IO.File]::Exists($file)) { foreach ($property in ([System.IO.File]::ReadAllText($file) | ConvertFrom-Json).PSObject.Properties) { $Look[$property.Name] = $property.Value } }
    return [pscustomobject]$Look
}
function Get-ScheduledTask($TaskName) {
    if (-not $TaskName) { return Get-ChildItem $env:PTK_STUBS -Filter '*.task' | ForEach-Object { Get-ScheduledTask $_.BaseName } }
    $file = Get-StubFile "$TaskName.task"
    if ([System.IO.File]::Exists($file)) {
        $account = if ([System.IO.File]::Exists((Get-StubFile "$TaskName.account"))) { ([System.IO.File]::ReadAllText((Get-StubFile "$TaskName.account")) -split ' ')[0] } else { 'S-1-5-19' }
        $look = Get-StubLook $TaskName @{ State = $(if (Get-StubProcess $TaskName) { 'Running' } else { 'Ready' }); UserId = $account; Boot = $true; Interval = 'PT1M' }
        return [pscustomobject]@{
            TaskPath = '\'; TaskName = $TaskName; State = $look.State
            Actions = @([pscustomobject]@{ Arguments = [System.IO.File]::ReadAllText($file) })
            Principal = [pscustomobject]@{ UserId = $look.UserId }
            Triggers = @(
                [pscustomobject]@{ Enabled = $look.Boot; Repetition = $null; CimClass = [pscustomobject]@{ CimClassName = 'MSFT_TaskBootTrigger' } }
                [pscustomobject]@{ Enabled = $true; Repetition = [pscustomobject]@{ Interval = $look.Interval }; CimClass = [pscustomobject]@{ CimClassName = 'MSFT_TaskTimeTrigger' } }
            )
        }
    }
}
function Start-ScheduledTask($TaskName) {
    $arguments = [System.IO.File]::ReadAllText((Get-StubFile "$TaskName.task"))
    if ($arguments -like '/d /c *') {
        # A task of by-hand\windows: the real start.cmd in a real cmd.exe
        if (-not (Get-StubProcess $TaskName)) { Set-StubProcess $TaskName (Start-Process "$env:SystemRoot\System32\cmd.exe" $arguments -WindowStyle Hidden -PassThru) }
        return
    }
    $process = Start-Process $PowerShellExe "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$(Join-Path (Get-InstallFolder $TaskName) 'run.ps1')`"" -WindowStyle Hidden -PassThru
    Set-StubProcess $TaskName $process
}
function Stop-ScheduledTask($TaskName) { Stop-StubProcess $TaskName }

foreach ($function in 'Get-LogTail', 'Get-SiteEvent') {
    Set-Item "function:$function" ([scriptblock]::Create("if ([System.IO.File]::Exists((Get-StubFile 'unreadable'))) { throw 'this log is broken' }`n& { $((Get-Item "function:$function").Definition) } @args"))
}

${function:Invoke-RealTool} = ${function:Invoke-Tool}
function Invoke-Tool([string]$File, [string[]]$Arguments, [hashtable]$Environment = @{}) {
    $text = ''
    $code = 0
    switch -Wildcard ($File) {
        '*icacls.exe' {
            # Whoever runs the tests has to stay able to read what the scripts close for everybody but administrators.
            if ($Arguments -contains '/inheritance:r' -and (Test-Administrator)) {
                $Arguments += "*$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value):$(if ([System.IO.Directory]::Exists($Arguments[0])) { '(OI)(CI)' })F"
            }
            return Invoke-RealTool $File $Arguments $Environment
        }
        '*docker*' {
            switch -Wildcard ("$Arguments") {
                'version*' { $text = 'linux' }
                'ps*' { $text = if ([System.IO.File]::Exists((Get-StubFile 'container'))) { 'abc' } }
                'container inspect*json .Config.Labels*' { $code = 1; break }
                'container inspect*' { $text = [System.IO.File]::ReadAllText((Get-StubFile 'container')) }
            }
        }
        '*appcmd.exe' {
            # The site "web" with an application pool of its own, and the site "both" that shares one. The file holds the folder of web.
            $web = Get-StubFile 'web'
            $look = Get-StubLook 'web' @{ State = 'Started'; AutoStart = 'true'; Identity = 'ApplicationPoolIdentity'; User = '' }
            $stopped = Get-StubFile 'stopped'
            if ("$Arguments" -match '\A(set|start|stop) ') {
                switch -Wildcard ("$Arguments") {
                    'set vdir *' { [System.IO.File]::WriteAllText($web, ("$Arguments" -replace '\A.*?/physicalPath:')) }
                    'start apppool *' { [System.IO.File]::Delete($stopped) }
                    'stop apppool *' { [System.IO.File]::WriteAllText($stopped, '') }
                }
            } else {
                $text = switch -Wildcard ("$Arguments") {
                    'list site /name:web /text:id' { '8' }
                    'list site /name:both /text:id' { '9' }
                    'list site *:state' { $look.State }
                    'list site *:serverAutoStart' { 'true' }
                    'list apppool *:autoStart' { $look.AutoStart }
                    'list apppool *:processModel.identityType' { $look.Identity }
                    'list apppool *:processModel.userName' { $look.User }
                    'list site *:logFile.directory' { '%SystemDrive%\inetpub\logs\LogFiles' }
                    'list site *:bindings' { 'http/*:80:app.example.test,https/*:443:app.example.test' }
                    'list app /app.name:web/ *' { 'web' }
                    'list app /app.name:both/ *' { 'shared' }
                    'list app /apppool.name:web *' { 'web/' }
                    'list app /apppool.name:shared *' { "both/`r`nother/" }
                    'list vdir *' { [System.IO.File]::ReadAllText($web) }
                    'list apppool /name:web' { 'APPPOOL "web"' }
                    'list apppool *:state' { if ([System.IO.File]::Exists($stopped)) { 'Stopped' } else { 'Started' } }
                }
                # Like appcmd.exe, which ends with an error when it finds nothing.
                if (-not $text) { $code = 1 }
            }
        }
        '*curl.exe' {
            if ($Arguments -contains '--ssl-revoke-best-effort') {
                # production-check.ps1 asks as a visitor does. The file says who gets an answer: everybody, only this server ("here"), or nobody.
                $public = [System.IO.File]::ReadAllText((Get-StubFile 'public'))
                if ($public -like 'nobody*' -or ($public -like 'here*' -and $Arguments -notcontains '--resolve')) { return [pscustomobject]@{ Code = 7; Output = ''; Error = 'curl: (7) the error of this stub' } }
                return [pscustomobject]@{ Code = 0; Output = $(if ($Arguments -contains '%{redirect_url}' -and $public -notlike '*plain*') { 'https://app.example.test/' }); Error = '' }
            }
            $site = if ([System.IO.File]::Exists((Get-StubFile 'web'))) { 'web' } else { 'site' }
            $text = if ([System.IO.File]::Exists((Get-StubFile 'stopped'))) { '503 ' } elseif ([System.IO.File]::ReadAllText((Get-StubFile $site)) -like '*1.2.0') { '500 ' } else { '200 ' }
        }
        '*netsh.exe' { $code = if ([System.IO.File]::Exists((Get-StubFile 'certificate'))) { 0 } else { 1 } }
        default { return Invoke-RealTool $File $Arguments $Environment }
    }
    return [pscustomobject]@{ Code = $code; Output = $text; Error = '' }
}

function Invoke-IisTool([string]$Action, [string]$Name) {
    $site = Get-StubFile 'site'
    if ($Action -eq 'remove' -and [System.IO.File]::Exists((Get-StubFile 'broken'))) { throw 'IIS: this stub is broken' }
    switch ($Action) {
        'look' { return [pscustomobject]@{ Modules = 'ApplicationInitializationModule', 'StaticFileModule', 'DefaultDocumentModule'; Pools = @(); Sites = @() } }
        'set' {
            [System.IO.File]::WriteAllText($site, (Get-InstalledPlan $Name).SiteFolder)
            return [pscustomobject]@{ SiteId = 7 }
        }
        'remove' {
            [System.IO.File]::Delete($site)
            return [pscustomobject]@{ Notes = @('a note of this stub') }
        }
        'start' { [System.IO.File]::Delete((Get-StubFile 'stopped')) }
        'stop' { [System.IO.File]::WriteAllText((Get-StubFile 'stopped'), '') }
        'state' {
            $state = if (-not [System.IO.File]::Exists($site)) { 'missing' } elseif ([System.IO.File]::Exists((Get-StubFile 'stopped'))) { 'stopped' } else { 'running' }
            return [pscustomobject]@{ State = $state; Identity = '4'; UserName = '' }
        }
    }
}

# A Windows service is an ordinary process too. Its file holds the path of its program.
${function:Get-CimInstance} = {
    param($ClassName, $Filter)
    if ($ClassName -eq 'Win32_ComputerSystem') { return [pscustomobject]@{ DomainRole = $(if ([System.IO.File]::Exists((Get-StubFile 'controller'))) { 5 } else { 2 }) } }
    if ($ClassName -eq 'Win32_Service' -and -not $Filter) {
        return Get-ChildItem $env:PTK_STUBS -Filter '*.service' | ForEach-Object { Get-CimInstance Win32_Service -Filter "Name='$($_.BaseName)'" }
    }
    if ($ClassName -eq 'Win32_Service' -and $Filter -match "\AName='(.+)'\z") {
        $name = $Matches[1]
        if ([System.IO.File]::Exists((Get-StubFile "$name.service"))) {
            $process = Get-StubProcess $name
            return Get-StubLook $name @{
                Name = $name; PathName = [System.IO.File]::ReadAllText((Get-StubFile "$name.service")); ProcessId = $(if ($process) { $process.Id } else { 0 })
                State = $(if ($process) { 'Running' } else { 'Stopped' }); StartMode = 'Auto'; StartName = 'NT AUTHORITY\LocalService'
            }
        }
    }
    return CimCmdlets\Get-CimInstance @PSBoundParameters
}
# What the registry says about this service. Three restarts, as sc.exe writes them.
${function:Get-ItemProperty} = {
    param($LiteralPath)
    $name = Split-Path $LiteralPath -Leaf
    if ($LiteralPath -like 'HKLM:\SYSTEM\CurrentControlSet\Services\*' -and [System.IO.File]::Exists((Get-StubFile "$name.service"))) {
        return Get-StubLook $name @{ FailureActions = [byte[]](@(0) * 12 + 3, 0, 0, 0, 20, 0, 0, 0 + @(1, 0, 0, 0, 136, 19, 0, 0) * 3); FailureActionsOnNonCrashFailures = 1 }
    }
    return Microsoft.PowerShell.Management\Get-ItemProperty @PSBoundParameters
}
${function:Invoke-CimMethod} = {
    param([Parameter(ValueFromPipeline)]$InputObject, $MethodName, $Arguments)
    process {
        [System.IO.File]::WriteAllText((Get-StubFile "$($InputObject.Name).service"), $Arguments.PathName)
        return [pscustomobject]@{ ReturnValue = $(if ($MethodName -eq 'Change') { 0 } else { 1 }) }
    }
}
${function:Start-Service} = {
    param($Name)
    $program = (Get-CimInstance Win32_Service -Filter "Name='$Name'").PathName.Trim('"')
    Set-StubProcess $Name (Start-Process $program -WorkingDirectory (Split-Path $program -Parent) -WindowStyle Hidden -PassThru)
}
${function:Stop-Service} = { param($Name) Stop-StubProcess $Name }

# These are real, apart from what belongs to IIS and to the service above.
${function:Test-Path} = {
    if ("$args" -like '*Microsoft.Web.Administration.dll*' -or "$args" -like '*appcmd.exe*') { return $true }
    return Microsoft.PowerShell.Management\Test-Path @args
}
${function:Get-Service} = {
    param($Name)
    if ('WAS', 'W3SVC' -contains $Name) { return [pscustomobject]@{ Name = $Name; Status = 'Running'; StartType = 'Automatic' } }
    if ([System.IO.File]::Exists((Get-StubFile "$Name.service"))) {
        return [pscustomobject]@{ Name = $Name; Status = $(if (Get-StubProcess $Name) { 'Running' } else { 'Stopped' }); DependentServices = @() }
    }
    return Microsoft.PowerShell.Management\Get-Service -Name $Name -ErrorAction SilentlyContinue
}
# The slow part of what the checks ask about the server, when a test does not need the real one.
${function:Get-NetFirewallProfile} = {
    param([Parameter()]$PolicyStore)
    if (-not [System.IO.File]::Exists((Get-StubFile 'server'))) { return NetSecurity\Get-NetFirewallProfile @PSBoundParameters }
    foreach ($name in 'Domain', 'Private', 'Public') { [pscustomobject]@{ Name = $name; Enabled = $true } }
}
# The file holds the numbers of the administrators, or "broken", as for a group with an account that is deleted.
${function:Get-LocalGroupMember} = {
    param([Parameter()]$SID, $Name)
    if (-not $SID -or -not [System.IO.File]::Exists((Get-StubFile 'members'))) { return Microsoft.PowerShell.LocalAccounts\Get-LocalGroupMember @PSBoundParameters }
    $lines = [System.IO.File]::ReadAllLines((Get-StubFile 'members'))
    if ($lines -contains 'broken') { throw 'Failed to compare two elements in the array.' }
    # In PowerShell 7, new-account.ps1 leaves the module of Windows PowerShell behind, whose objects hold the number as text.
    foreach ($line in $lines) { [pscustomobject]@{ SID = $(if ($PSVersionTable.PSVersion.Major -ge 6) { $line } else { [Security.Principal.SecurityIdentifier]$line }) } }
}
# This server has one account of its own: the one that runs the tests, because the scripts ask Windows for its number. Without the file it
# is not there. The first line is its description, and a second one says that it is switched off.
function Get-LocalUser {
    param([Parameter()]$Name, $SID)
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User
    if (-not [System.IO.File]::Exists((Get-StubFile 'account')) -or ($Name -and $Name -ne $env:USERNAME) -or ($SID -and "$SID" -ne $me.Value)) { return }
    $lines = [System.IO.File]::ReadAllLines((Get-StubFile 'account'))
    return [pscustomobject]@{ Name = $env:USERNAME; SID = $me; Description = $lines[0]; Enabled = $lines.Length -eq 1 }
}
function Set-LocalUser {
    param([Parameter()]$SID, [securestring]$Password)
    [System.IO.File]::WriteAllText((Get-StubFile 'password'), "$SID $((New-Object System.Net.NetworkCredential '', $Password).Password)")
}
# The file holds an address and a port in each line, for the programs of these tests.
function Get-NetTCPConnection {
    param([Parameter()]$State, $LocalPort, $OwningProcess)
    if (-not [System.IO.File]::Exists((Get-StubFile 'listen'))) { return }
    foreach ($line in [System.IO.File]::ReadAllLines((Get-StubFile 'listen'))) {
        $address, $number = $line -split ' '
        if (-not $LocalPort -or $LocalPort -contains $number) { [pscustomobject]@{ LocalAddress = $address; LocalPort = [int]$number } }
    }
}
