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
function New-ScheduledTaskPrincipal { return 'principal' }
function Register-ScheduledTask($TaskName, $Action) { [System.IO.File]::WriteAllText((Get-StubFile "$TaskName.task"), $Action.Arguments) }
function Unregister-ScheduledTask($TaskName) { [System.IO.File]::Delete((Get-StubFile "$TaskName.task")) }
function Disable-ScheduledTask { return }
function Enable-ScheduledTask { return }
function Get-ScheduledTaskInfo { return [pscustomobject]@{ NextRunTime = 'tomorrow' } }
function Get-ScheduledTask($TaskName) {
    $file = Get-StubFile "$TaskName.task"
    if ([System.IO.File]::Exists($file)) {
        return [pscustomobject]@{ State = $(if (Get-StubProcess $TaskName) { 'Running' } else { 'Ready' }); Actions = @([pscustomobject]@{ Arguments = [System.IO.File]::ReadAllText($file) }) }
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
    if ($ClassName -eq 'Win32_Service' -and $Filter -match "\AName='(.+)'\z") {
        $name = $Matches[1]
        if ([System.IO.File]::Exists((Get-StubFile "$name.service"))) {
            $process = Get-StubProcess $name
            return [pscustomobject]@{ Name = $name; PathName = [System.IO.File]::ReadAllText((Get-StubFile "$name.service")); ProcessId = $(if ($process) { $process.Id } else { 0 }) }
        }
    }
    return CimCmdlets\Get-CimInstance @PSBoundParameters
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
    if ('WAS', 'W3SVC' -contains $Name) { return [pscustomobject]@{ Name = $Name; Status = 'Running' } }
    if ([System.IO.File]::Exists((Get-StubFile "$Name.service"))) {
        return [pscustomobject]@{ Name = $Name; Status = $(if (Get-StubProcess $Name) { 'Running' } else { 'Stopped' }); DependentServices = @() }
    }
    return Microsoft.PowerShell.Management\Get-Service -Name $Name -ErrorAction SilentlyContinue
}
function Get-NetTCPConnection { return }
