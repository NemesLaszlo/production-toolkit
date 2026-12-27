# Shared by all scripts in windows/: programs, and services that are installed. install.ps1 copies this file next to every
# installed service, because run.ps1 needs it there. What only the tools need is in config.ps1 and checks.ps1.
# Works with Windows PowerShell 5.1 and PowerShell 7.
# NOTE: keep all scripts here ASCII-only. Windows PowerShell 5.1 reads a file without a byte order mark as ANSI.

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$PtkLabel = 'production-toolkit.service'
$PtkTaskPath = '\production-toolkit\'
$PtkRoot = Join-Path $env:ProgramFiles 'production-toolkit'

$PowerShellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

# How a person calls the toolkit, for the messages. A path with spaces needs the quotes and the &.
$ToolkitCommand = Join-Path (Split-Path $PSScriptRoot -Parent) 'toolkit.ps1'
if ($ToolkitCommand -match '\s') { $ToolkitCommand = "& '$ToolkitCommand'" }

# Stops with a message. The scripts turn it into exit code 2: a check failed and nothing was changed.
function Stop-Check([string]$Message) { throw [System.InvalidOperationException]$Message }

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ----------------------------------------------------------------------------------------------------------------------
# Programs
# ----------------------------------------------------------------------------------------------------------------------

# Joins arguments the way Windows programs take them apart again. PowerShell 5.1 loses quotes inside arguments.
function ConvertTo-CommandLine([string[]]$Arguments) {
    $words = foreach ($argument in $Arguments) {
        if ($argument -cmatch '^[^\s"]+$') { $argument; continue }
        # Backslashes count double before a quote, also before the closing one.
        '"' + ([regex]::Replace(([regex]::Replace($argument, '(\\*)"', '$1$1\"')), '(\\+)$', '$1$1')) + '"'
    }
    return $words -join ' '
}

function New-ProcessStartInfo([string]$File, [string[]]$Arguments) {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $File
    $info.Arguments = ConvertTo-CommandLine $Arguments
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    return $info
}

# Runs a program to its end and returns its exit code and output.
function Invoke-Tool([string]$File, [string[]]$Arguments, [hashtable]$Environment = @{}) {
    $info = New-ProcessStartInfo $File $Arguments
    $info.CreateNoWindow = $true
    foreach ($name in $Environment.Keys) { $info.EnvironmentVariables[$name] = $Environment[$name] }
    $process = [System.Diagnostics.Process]::Start($info)
    $errorText = $process.StandardError.ReadToEndAsync()
    $output = $process.StandardOutput.ReadToEnd()
    $process.WaitForExit()
    return [pscustomobject]@{ Code = $process.ExitCode; Output = $output.Trim(); Error = $errorText.Result.Trim() }
}

# ----------------------------------------------------------------------------------------------------------------------
# Installed services
# ----------------------------------------------------------------------------------------------------------------------

# Only administrators can write here: service.json is the plan, run.ps1 runs it, and request.txt holds "start" or "stop",
# the last thing that an administrator asked for. The service account can write to logs\ and nowhere else. These scripts
# never write or delete anything in there: the account could have replaced the folder with a link to another one.
function Get-InstallFolder([string]$Name) { return Join-Path $PtkRoot $Name }
function Get-LogFolder([string]$Name) { return Join-Path (Get-InstallFolder $Name) 'logs' }
function Get-LogFile([string]$Name) { return Join-Path (Get-LogFolder $Name) 'service.log' }

function Get-RequestFile([string]$Name) { return Join-Path (Get-InstallFolder $Name) 'request.txt' }

function Test-Link([string]$Path) {
    try { return ([int][System.IO.File]::GetAttributes($Path) -band [int][System.IO.FileAttributes]::ReparsePoint) -ne 0 } catch { return $false }
}

function Read-Plan([string]$File) { return [System.IO.File]::ReadAllText($File) | ConvertFrom-Json }

# A value that a plan from an older version of the toolkit does not have.
function Get-PlanValue($Plan, [string]$Key, $Default) {
    $property = $Plan.PSObject.Properties[$Key]
    if ($property) { return $property.Value }
    return $Default
}

# KEY=value lines, as Docker reads them: no quotes, no variables.
function Read-EnvFile([string]$File) {
    foreach ($line in [System.IO.File]::ReadAllLines($File)) {
        if ($line.Trim() -and -not $line.TrimStart().StartsWith('#') -and $line.Contains('=')) { $line.TrimStart() }
    }
}

function Get-InstalledPlan([string]$Name) {
    $file = Join-Path (Get-InstallFolder $Name) 'service.json'
    if (Test-Path -LiteralPath $file) { return Read-Plan $file }
}

# What run.ps1 last wrote about itself, or nothing.
function Get-RunState([string]$Name) {
    try { return [System.IO.File]::ReadAllText((Join-Path (Get-LogFolder $Name) 'state.json')) | ConvertFrom-Json } catch { return $null }
}

function Get-ServiceTask([string]$Name) {
    return Get-ScheduledTask -TaskPath $PtkTaskPath -TaskName $Name -ErrorAction SilentlyContinue
}

function Test-TaskRunning([string]$Name) {
    $task = Get-ServiceTask $Name
    return $task -and "$($task.State)" -eq 'Running'
}

# The variables that every docker command needs, so that SYSTEM talks to the same engine as the user who installed.
function Get-DockerEnvironment($Plan) {
    $variables = @{}
    if ($Plan.DockerHost) { $variables['DOCKER_HOST'] = $Plan.DockerHost }
    return $variables
}

# Our own containers, found by the label and not by the name, so that a container of somebody else is never touched.
function Get-OwnContainer($Plan) {
    $result = Invoke-Tool $Plan.Program @('ps', '--all', '--quiet', '--filter', "label=$PtkLabel=$($Plan.Name)") (Get-DockerEnvironment $Plan)
    if ($result.Code -eq 0 -and $result.Output) { return $result.Output -split '\r?\n' }
}

function Remove-OwnContainer($Plan) {
    if ($Plan.Type -eq 'docker') {
        $ids = @(Get-OwnContainer $Plan)
        if ($ids) {
            $null = Invoke-Tool $Plan.Program (@('stop', '-t', "$($Plan.StopTimeout)") + $ids) (Get-DockerEnvironment $Plan)
            $null = Invoke-Tool $Plan.Program (@('rm', '--force', '--volumes') + $ids) (Get-DockerEnvironment $Plan)
        }
    } elseif ($Plan.Type -eq 'compose') {
        $down = Invoke-Tool $Plan.Program @($Plan.ComposeDown) (Get-DockerEnvironment $Plan)
        if ($down.Code -eq 0) { return }
        # For example because ENV_FILE is gone. The containers must not go on without anybody who looks after them. Compose
        # writes on each one from which file it was started: with the installed copy, it is ours.
        $copy = Join-Path (Get-InstallFolder $Plan.Name) 'compose.yaml'
        $found = Invoke-Tool $Plan.Program @('ps', '--all', '--quiet', '--filter', "label=com.docker.compose.project=$($Plan.Name)",
            '--filter', "label=com.docker.compose.project.config_files=$copy") (Get-DockerEnvironment $Plan)
        $ids = @($found.Output -split '\s+' | Where-Object { $_ })
        if ($ids) {
            $null = Invoke-Tool $Plan.Program (@('stop', '-t', "$($Plan.StopTimeout)") + $ids) (Get-DockerEnvironment $Plan)
            $null = Invoke-Tool $Plan.Program (@('rm', '--force') + $ids) (Get-DockerEnvironment $Plan)
        }
    }
}

# Everything about IIS happens in iis.ps1, in Windows PowerShell: PowerShell 7 does not load the library of IIS reliably.
# The arguments hold no secret, because every user can see the arguments of a process.
function Invoke-IisTool([string]$Action, [string]$Name) {
    $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'iis.ps1'), $Action)
    if ($Name) { $arguments += $Name }
    # Windows PowerShell must not inherit the module folders of PowerShell 7.
    $result = Invoke-Tool $PowerShellExe $arguments @{ PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine') }
    if ($result.Code -ne 0) { throw "IIS: $("$($result.Output) $($result.Error)".Trim())" }
    if ($result.Output) { return $result.Output | ConvertFrom-Json }
}

function Remove-Site([string]$Name) {
    foreach ($note in (Invoke-IisTool 'remove' $Name).Notes) { Write-Host "  $note" }
}

function Start-Installed($Plan) {
    if ($Plan.Type -eq 'iis') { $null = Invoke-IisTool 'start' $Plan.Name; return }
    if ($Plan.Native) { Start-Service -Name $Plan.Name; return }
    [System.IO.File]::WriteAllText((Get-RequestFile $Plan.Name), 'start')
    Start-ScheduledTask -TaskPath $PtkTaskPath -TaskName $Plan.Name
}

# Asks run.ps1 to stop the program properly. Stop-ScheduledTask alone would cut it off, and leave a container running.
function Stop-Installed($Plan) {
    if ($Plan.Type -eq 'iis') { $null = Invoke-IisTool 'stop' $Plan.Name; return }
    if ($Plan.Native) {
        if (Get-Service -Name $Plan.Name -ErrorAction SilentlyContinue) { Stop-Service -Name $Plan.Name -Force }
        return
    }
    if (Test-Path -LiteralPath (Get-InstallFolder $Plan.Name)) { [System.IO.File]::WriteAllText((Get-RequestFile $Plan.Name), 'stop') }
    if (Test-TaskRunning $Plan.Name) {
        $end = [DateTime]::UtcNow.AddSeconds($Plan.StopTimeout + 20)
        while ((Test-TaskRunning $Plan.Name) -and [DateTime]::UtcNow -lt $end) { Start-Sleep -Milliseconds 500 }
        if (Test-TaskRunning $Plan.Name) {
            Write-Warning "$($Plan.Name) did not stop in time and is ended now."
            Stop-ScheduledTask -TaskPath $PtkTaskPath -TaskName $Plan.Name
        }
    }
    if ($Plan.Type -ne 'program') { Remove-OwnContainer $Plan }
}

# Deletes the folder of an installed service. rd removes a link itself, and never what is behind it.
function Remove-InstallFolder([string]$Name) {
    $folder = Get-InstallFolder $Name
    if (-not (Test-Path -LiteralPath $folder)) { return }
    $result = Invoke-Tool (Join-Path $env:SystemRoot 'System32\cmd.exe') @('/d', '/c', 'rd', '/s', '/q', $folder)
    if (Test-Path -LiteralPath $folder) { Write-Warning "The folder $folder could not be deleted: $($result.Error)" }
}

# A first installation writes this file before it changes anything, and deletes it when the service works. Is it still there,
# then the service never worked, and what is left of it is nothing to go back to.
function Get-UnfinishedFile([string]$Name) { return Join-Path (Get-InstallFolder $Name) 'unfinished' }

# Not with Get-Content -Tail, which can fail with a NullReferenceException while the service writes into the file.
function Get-LogTail([string]$Name, [int]$Lines = 20) {
    $last = New-Object 'System.Collections.Generic.Queue[string]'
    try {
        $stream = New-Object System.IO.FileStream((Get-LogFile $Name), 'Open', 'Read', ([System.IO.FileShare]'ReadWrite, Delete'))
    } catch [System.IO.FileNotFoundException], [System.IO.DirectoryNotFoundException] { return }
    try {
        $reader = New-Object System.IO.StreamReader($stream) # UTF-8
        while ($null -ne ($line = $reader.ReadLine())) {
            $last.Enqueue($line)
            if ($last.Count -gt $Lines) { $null = $last.Dequeue() }
        }
    } finally { $stream.Dispose() }
    return $last.ToArray()
}

# What a site has to say about itself. IIS has no console output, but the ASP.NET Core module writes to the event log why an
# application did not start, .NET why it crashed, and WAS when it gave up on an application pool.
function Get-SiteEvent($Plan, [int]$Lines = 20, [DateTime]$After = [DateTime]::MinValue) {
    $events = @(Get-WinEvent -LogName Application -MaxEvents 500 -ErrorAction SilentlyContinue `
            -FilterXPath "*[System[Provider[@Name='IIS AspNetCore Module V2' or @Name='.NET Runtime']]]")
    $events += @(Get-WinEvent -LogName System -MaxEvents 200 -ErrorAction SilentlyContinue -FilterXPath "*[System[Provider[@Name='Microsoft-Windows-WAS']]]")
    $site = "/LM/W3SVC/$(Get-PlanValue $Plan 'SiteId' 'x')/"
    $events | Where-Object {
        # .NET does not say which application it was, so its events can come from another one on this server.
        $_.TimeCreated -gt $After -and ($_.ProviderName -eq '.NET Runtime' -or "$($_.Message)".Contains("'$($Plan.Name)'") -or
            "$($_.Message)".Contains($site) -or "$($_.Message)".IndexOf($Plan.Folder, [StringComparison]::OrdinalIgnoreCase) -ge 0)
    } | Sort-Object TimeCreated | Select-Object -Last $Lines
}

# Where IIS writes down the requests to a site. Its default is on the disk of Windows, and somebody can have moved it.
function Get-SiteLogFolder([string]$Name) {
    $folder = (Invoke-Tool (Join-Path $env:SystemRoot 'System32\inetsrv\appcmd.exe') @('list', 'site', "/name:$Name", '/text:logFile.directory')).Output
    return [Environment]::ExpandEnvironmentVariables($(if ($folder) { $folder.Trim() } else { '%SystemDrive%\inetpub\logs\LogFiles' }))
}

function Format-SiteEvent($Entry) {
    return "$($Entry.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss')) [$($Entry.ProviderName)] $("$($Entry.Message)".Trim())"
}

# Asks the site for an address: the status code, or 0 without an answer, and where it leads. It asks this server, whatever DNS
# says about the name. The certificate is not checked, because this is not about who answers.
function Get-SiteAnswer($Plan, [string]$Url) {
    $resolve = foreach ($port in @(80, 443, ([uri]$Url).Port) | Select-Object -Unique) { '--resolve', "$($Plan.HostName):${port}:127.0.0.1" }
    $result = Invoke-Tool (Join-Path $env:SystemRoot 'System32\curl.exe') (@('--silent', '--insecure', '--proto', '=http,https', '--noproxy', '*', '--max-time', '5', '--output', 'NUL',
        '--write-out', '%{http_code} %{redirect_url}') + $resolve + $Url)
    if ($result.Output -match '^(\d{3})(?: (\S+))?') { return [pscustomobject]@{ Code = [int]$Matches[1]; Next = "$(if ($Matches.Count -gt 2) { $Matches[2] })" } }
    return [pscustomobject]@{ Code = 0; Next = '' }
}

# Asks HEALTH_URL of a site, and follows where it leads. The page of another server, such as one for signing in, says nothing
# about this site, so it is never asked.
function Test-SiteAnswer($Plan) {
    $url = $Plan.HealthUrl
    for ($i = 0; $i -lt 5; $i++) {
        $answer = Get-SiteAnswer $Plan $url
        if ($answer.Code -ge 200 -and $answer.Code -lt 300) { return }
        if ($answer.Code -lt 300 -or $answer.Code -ge 400 -or -not $answer.Next) {
            return "$url $(if ($answer.Code) { "answers with the error $($answer.Code)" } else { 'does not answer' })"
        }
        $url = $answer.Next
        $next = [uri]$url
        if ($next.Scheme -eq 'https' -and $next.Host -eq $Plan.HostName -and -not (Get-PlanValue $Plan 'Certificate' '')) {
            return "$($Plan.HealthUrl) leads to $($next.GetLeftPart([UriPartial]::Path)), but the site has no CERTIFICATE. Name an address that answers over HTTP"
        }
        if ('http', 'https' -notcontains $next.Scheme -or $next.Host -ne $Plan.HostName -or -not ($next.IsDefaultPort -or $next.Port -eq ([uri]$Plan.HealthUrl).Port)) {
            return "$($Plan.HealthUrl) leads to $($next.GetLeftPart([UriPartial]::Path)). Name an address that answers without a sign-in"
        }
    }
    return "$($Plan.HealthUrl) leads from one address to the next, and never answers"
}

# Asks HEALTH_URL once. Returns nothing when it answers without an error, or what is wrong.
function Test-Answer($Plan) {
    if ($Plan.Type -eq 'iis') { return Test-SiteAnswer $Plan }
    # The service is on this server, so the variables for the proxy of a company network must not count. Only PowerShell 7
    # follows them, and only it has this parameter.
    $direct = @{}
    if ((Get-Command Invoke-WebRequest).Parameters.ContainsKey('NoProxy')) { $direct.NoProxy = $true }
    try { $null = Invoke-WebRequest -Uri $Plan.HealthUrl -UseBasicParsing -TimeoutSec 5 @direct } catch {
        # Only an answer with an error has this.
        $response = $_.Exception.PSObject.Properties['Response']
        return "$($Plan.HealthUrl) $(if ($response -and $response.Value) { "answers with the error $([int]$response.Value.StatusCode)" } else { 'does not answer' })"
    }
}

# One word for the state of a service.
function Get-State($Plan) {
    if ($Plan.Type -eq 'iis') { return (Invoke-IisTool 'state' $Plan.Name).State }
    if ($Plan.Native) {
        $service = Get-Service -Name $Plan.Name -ErrorAction SilentlyContinue
        return $(if ($service) { "$($service.Status)".ToLowerInvariant() } else { 'missing' })
    }
    if (-not (Test-TaskRunning $Plan.Name)) { return 'not running' }
    $state = Get-RunState $Plan.Name
    return $(if ($state) { $state.State } else { 'starting' })
}

# ----------------------------------------------------------------------------------------------------------------------
# Who does what
# ----------------------------------------------------------------------------------------------------------------------

# Two at the same time would stop and start the same service. Windows lets go of the file when this process ends, however it
# ends. Returns nothing when somebody else holds it.
function Lock-Service([string]$Name, [string]$What = 'install') {
    $null = New-Item -ItemType Directory -Path $PtkRoot -Force
    $file = Join-Path $PtkRoot "$Name.$What.lock"
    # With the types spelled out: Windows PowerShell cannot choose between the constructors when it gets text.
    try {
        return New-Object System.IO.FileStream($file, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None, 1,
            [System.IO.FileOptions]::DeleteOnClose)
    }
    catch [System.IO.IOException], [System.UnauthorizedAccessException] { return }
}

# Whether this is the open lock of an installation, which only Lock-Service can have returned.
function Test-HeldLock($Stream, [string]$Name) {
    return $Stream -is [System.IO.FileStream] -and $Stream.CanWrite -and $Stream.Name -eq [System.IO.Path]::GetFullPath((Join-Path $PtkRoot "$Name.install.lock"))
}

function Get-HistoryFile { return Join-Path $PtkRoot 'history.log' }

# One line for "toolkit.ps1 history", never with a value of ENV. It must not stop an installation when it fails.
function Write-History($Plan, [string]$Result) {
    try {
        $file = Get-HistoryFile
        $runs = Get-PlanValue $Plan 'Runs' ''
        if (-not $runs) { $runs = if ($Plan.Image) { $Plan.Image } else { $Plan.Program } }
        $line = "$([DateTime]::Now.ToString('yyyy-MM-ddTHH:mm:sszzz'))  $($Plan.Name)  $Result  $runs  by $([Security.Principal.WindowsIdentity]::GetCurrent().Name)`r`n"
        $new = -not (Test-Path -LiteralPath $file)
        [System.IO.File]::AppendAllText($file, $line)
        # Whoever may write here could change what happened.
        if ($new) { $null = Invoke-Tool (Join-Path $env:SystemRoot 'System32\icacls.exe') @($file, '/inheritance:r', '/grant:r', '*S-1-5-32-544:F', '*S-1-5-18:F') }
    } catch { Write-Warning "The history could not be written: $($_.Exception.Message)" }
}
