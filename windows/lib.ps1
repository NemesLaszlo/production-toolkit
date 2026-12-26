# Shared by the other scripts: reads service.conf, checks it, and turns it into a plan that run.ps1 can follow.
# Works with Windows PowerShell 5.1 and PowerShell 7.
# NOTE: keep all scripts here ASCII-only. Windows PowerShell 5.1 reads a file without a byte order mark as ANSI.

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$PtkLabel = 'production-toolkit.service'
$PtkTaskPath = '\production-toolkit\'
$PtkRoot = Join-Path $env:ProgramFiles 'production-toolkit'

$SingleKeys = 'NAME', 'DESCRIPTION', 'TYPE', 'COMMAND', 'ACCOUNT', 'NATIVE_SERVICE', 'ALLOW_LOW_PORTS', 'IMAGE', 'COMPOSE_FILE',
    'ENV_FILE', 'SCHEDULE', 'JOB_TIMEOUT', 'STOP_TIMEOUT', 'RESTART_DELAY', 'NO_RESTART_EXIT_CODE', 'HEALTH_URL', 'HEALTH_TIMEOUT', 'HARDENING'
$ListKeys = 'ARGUMENT', 'ENV', 'WRITABLE_PATH', 'PORT', 'VOLUME', 'DOCKER_OPTION'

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
# service.conf
# ----------------------------------------------------------------------------------------------------------------------

# Reads the file as text. WINDOWS_<key> replaces <key> here, LINUX_<key> is only checked for typing errors.
function Read-ServiceConfig([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Stop-Check "The configuration file $Path does not exist. Start with service.conf.example, or name another file with -Config."
    }
    $file = (Resolve-Path -LiteralPath $Path).ProviderPath
    $seen = @{}
    $entries = @()
    $number = 0
    foreach ($line in [System.IO.File]::ReadAllLines($file)) {
        $number++
        $line = $line.Trim()
        if ($line -eq '' -or $line.StartsWith('#')) { continue }
        $key, $value = $line -split '=', 2
        if ($null -eq $value) { Stop-Check "$file, line ${number}: expected KEY=value." }
        $key = $key.Trim()
        $value = $value.Trim()
        if ($value -match '[\x00-\x1f\x7f]') { Stop-Check "$file, line ${number}: control characters are not allowed." }
        $platform = ''
        $base = $key
        if ($key -cmatch '^(LINUX|WINDOWS)_(.+)$') { $platform = $Matches[1]; $base = $Matches[2] }
        if ($SingleKeys -ccontains $base) {
            if ($seen.ContainsKey($key)) { Stop-Check "$file, line ${number}: $key is set twice." }
        } elseif ($ListKeys -cnotcontains $base) {
            Stop-Check "$file, line ${number}: unknown key $key. All keys are listed in docs/configuration.md."
        }
        $seen[$key] = $true
        if ($platform -ne 'LINUX') { $entries += [pscustomobject]@{ Platform = $platform; Key = $base; Value = $value } }
    }

    $config = @{ File = $file; Folder = Split-Path $file -Parent }
    foreach ($key in $SingleKeys) { $config[$key] = '' }
    foreach ($key in $ListKeys) { $config[$key] = @() }
    foreach ($entry in $entries) {
        # WINDOWS_<key> wins, whatever the order of the lines.
        if (-not $entry.Platform -and $seen.ContainsKey("WINDOWS_$($entry.Key)")) { continue }
        if ($ListKeys -ccontains $entry.Key) {
            if ($entry.Value) { $config[$entry.Key] += $entry.Value }
        } else {
            $config[$entry.Key] = $entry.Value
        }
    }
    return $config
}

# A path from service.conf. A relative one starts at the folder of service.conf.
function Resolve-ConfigPath($Config, [string]$Path) {
    return [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($Config.Folder, $Path)).TrimEnd('\')
}

function Get-Number($Config, [string]$Key, [int]$Default) {
    if (-not $Config[$Key]) { return $Default }
    if ($Config[$Key] -notmatch '^\d{1,6}$') { Stop-Check "$Key must be a whole number, not '$($Config[$Key])'." }
    return [int]$Config[$Key]
}

function Get-YesNo($Config, [string]$Key, [bool]$Default) {
    if (-not $Config[$Key]) { return $Default }
    if ('yes', 'no' -cnotcontains $Config[$Key]) { Stop-Check "$Key must be yes or no, not '$($Config[$Key])'." }
    return $Config[$Key] -ceq 'yes'
}

# Finds a program in the PATH of the machine. The service account does not have the PATH of the user who installs it.
function Find-Program([string]$Name) {
    $names = if ([System.IO.Path]::GetExtension($Name)) { @($Name) } else { @("$Name.exe") }
    foreach ($folder in [Environment]::ExpandEnvironmentVariables([Environment]::GetEnvironmentVariable('Path', 'Machine')) -split ';') {
        foreach ($name in $names) {
            if ($folder.Trim() -and (Test-Path -LiteralPath (Join-Path $folder.Trim() $name) -PathType Leaf)) { return Join-Path $folder.Trim() $name }
        }
    }
}

# "daily 03:00", "weekly Mon,Thu 03:00", "every 15m" -> the parts of a trigger. The same words give a timer on Linux.
function ConvertFrom-Schedule([string]$Schedule) {
    if (-not $Schedule) { return $null }
    $time = '((?:[01]\d|2[0-3]):[0-5]\d)'
    $day = '(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)'
    if ($Schedule -cmatch "^daily $time$") { return @{ Kind = 'daily'; Time = $Matches[1] } }
    if ($Schedule -cmatch "^weekly ($day(?:,$day)*) $time$") {
        $names = @{ Mon = 'Monday'; Tue = 'Tuesday'; Wed = 'Wednesday'; Thu = 'Thursday'; Fri = 'Friday'; Sat = 'Saturday'; Sun = 'Sunday' }
        return @{ Kind = 'weekly'; Time = $Matches[2]; Days = @($Matches[1] -split ',' | ForEach-Object { $names[$_] }) }
    }
    if ($Schedule -cmatch '^every ([1-9]\d{0,2}(?=m)|[1-9]\d?(?=h))(m|h)$') {
        return @{ Kind = 'every'; Minutes = [int]$Matches[1] * $(if ($Matches[2] -ceq 'h') { 60 } else { 1 }) }
    }
    Stop-Check "SCHEDULE '$Schedule' is not understood. Use one of: daily 03:00 | weekly Mon,Thu 03:00 | every 15m | every 6h"
}

function Get-DockerVolume($Config, [string]$Entry) {
    if ($Entry -notmatch '^([A-Za-z]:[\\/][^:]*|[^:]+):((?:/|[A-Za-z]:\\).*)$') {
        Stop-Check "VOLUME '$Entry' must look like name:/path or ./file:/path."
    }
    $source = $Matches[1]
    $target = $Matches[2]
    if ($source -match '^(\.|[A-Za-z]:)') {
        $source = Resolve-ConfigPath $Config $source
        # Docker would create a missing file as an empty folder, and the application would fail in a confusing way.
        if (-not (Test-Path -LiteralPath $source)) { Stop-Check "VOLUME $source does not exist on this computer." }
    } elseif ($source -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') {
        Stop-Check "VOLUME '$Entry': '$source' is not a volume name. A path starts with ./ or a drive, such as C:\."
    }
    return "${source}:$target"
}

function Get-DockerArgument($Config, [string]$Name, [int]$StopTimeout, [string]$EnvFile, [bool]$Hardening) {
    if ($Config.IMAGE -notmatch '^[A-Za-z0-9][A-Za-z0-9._/:@-]*$') { Stop-Check "TYPE=docker needs IMAGE. It is '$($Config.IMAGE)'." }
    $arguments = @('run', '--name', $Name, '--label', "$PtkLabel=$Name", '--stop-timeout', "$StopTimeout", '--log-driver', 'local')
    if ($Hardening) { $arguments += '--security-opt', 'no-new-privileges' }
    foreach ($port in $Config.PORT) {
        if ($port -notmatch '^([\d.]+:|\[[0-9a-f:]+\]:)?[\d-]+:[\d-]+(/(tcp|udp))?$') {
            Stop-Check "PORT '$port' must look like 8080:80 or 127.0.0.1:8080:80."
        }
        $arguments += '--publish', $port
    }
    foreach ($volume in $Config.VOLUME) { $arguments += '--volume', (Get-DockerVolume $Config $volume) }
    if ($EnvFile) { $arguments += '--env-file', $EnvFile }
    foreach ($variable in $Config.ENV) { $arguments += '--env', $variable }
    foreach ($option in $Config.DOCKER_OPTION) {
        if (-not $option.StartsWith('-')) {
            Stop-Check "DOCKER_OPTION '$option' must start with a hyphen. Write the option and its value in one line: DOCKER_OPTION=--memory=512m"
        }
        # Short options can be joined: -itd is -i, -t and -d.
        if ($option -cmatch "^(--name|--rm|--restart|--detach)(=.*)?$|^--label=$([regex]::Escape($PtkLabel))|^--label-file|^-[itPq]*[dl]") {
            Stop-Check "DOCKER_OPTION $option is not possible, because the toolkit manages it. For a label of your own, write DOCKER_OPTION=--label=name=value"
        }
        $arguments += $option
    }
    return $arguments + $Config.IMAGE + $Config.ARGUMENT
}

# Checks service.conf and returns the plan: everything that run.ps1 has to know, with full paths. DockerHardening is off
# for Windows containers, which do not know the option.
function New-ServicePlan($Config, [bool]$DockerHardening = $true) {
    $name = $Config.NAME
    $type = $Config.TYPE
    if ($name -cnotmatch '^[a-z][a-z0-9-]{0,30}$') {
        Stop-Check "NAME must be 1 to 31 lower-case letters, digits or hyphens and start with a letter. It is '$name'."
    }
    # A key without effect is an error, because somebody expects it to do something.
    $refused = switch -CaseSensitive ($type) {
        'program' { 'IMAGE', 'COMPOSE_FILE', 'PORT', 'VOLUME', 'DOCKER_OPTION' }
        'docker' { 'COMMAND', 'COMPOSE_FILE', 'ACCOUNT', 'WRITABLE_PATH', 'NATIVE_SERVICE', 'ALLOW_LOW_PORTS' }
        'compose' { 'COMMAND', 'IMAGE', 'ACCOUNT', 'WRITABLE_PATH', 'NATIVE_SERVICE', 'ALLOW_LOW_PORTS', 'PORT', 'VOLUME', 'DOCKER_OPTION', 'ARGUMENT', 'ENV', 'SCHEDULE', 'HARDENING' }
        default { Stop-Check "TYPE must be program, docker or compose, not '$type'." }
    }
    foreach ($key in $refused) { if ($Config[$key]) { Stop-Check "$key cannot be used with TYPE=$type." } }
    # systemd would join the next line of the unit file to this one. The same file has to work on both platforms.
    if ($Config.DESCRIPTION.EndsWith('\')) { Stop-Check 'DESCRIPTION must not end with a backslash.' }
    foreach ($variable in $Config.ENV) {
        # Without the value in the message: it can be a password.
        if ($variable -notmatch '^[A-Za-z_][A-Za-z0-9_]*=') { Stop-Check 'Every ENV line must look like ENV=NAME=value.' }
    }

    $native = Get-YesNo $Config 'NATIVE_SERVICE' $false
    $null = Get-YesNo $Config 'ALLOW_LOW_PORTS' $false # Windows has no low ports
    $hardening = Get-YesNo $Config 'HARDENING' $true
    $schedule = ConvertFrom-Schedule $Config.SCHEDULE
    $stopTimeout = Get-Number $Config 'STOP_TIMEOUT' 30
    $noRestart = Get-Number $Config 'NO_RESTART_EXIT_CODE' 78
    if ($noRestart -lt 1 -or $noRestart -gt 255) { Stop-Check 'NO_RESTART_EXIT_CODE must be between 1 and 255.' }
    $jobTimeout = Get-Number $Config 'JOB_TIMEOUT' 0
    if ($jobTimeout -and -not $schedule) { Stop-Check 'JOB_TIMEOUT needs SCHEDULE.' }
    if ($native -and $schedule) { Stop-Check 'NATIVE_SERVICE=yes cannot be used with SCHEDULE.' }
    if ($Config.HEALTH_URL) {
        if ($Config.HEALTH_URL -notmatch '^https?://\S+$') { Stop-Check 'HEALTH_URL must start with http:// or https://.' }
        if ($schedule) { Stop-Check 'HEALTH_URL cannot be used with SCHEDULE: a job does not run all the time.' }
    }
    $envFile = ''
    if ($Config.ENV_FILE) {
        $envFile = Resolve-ConfigPath $Config $Config.ENV_FILE
        if (-not (Test-Path -LiteralPath $envFile -PathType Leaf)) { Stop-Check "ENV_FILE $envFile does not exist." }
        # The variables of a Windows service are in the registry, where every user can read them.
        if ($native) { Stop-Check 'ENV_FILE cannot be used with NATIVE_SERVICE=yes on Windows. Let the program read its secrets from a file of its own.' }
    }

    $plan = [ordered]@{
        Name = $name; Type = $type; Description = $(if ($Config.DESCRIPTION) { $Config.DESCRIPTION } else { $name })
        ConfigFile = $Config.File; Folder = $Config.Folder; Native = $native; Account = $Config.ACCOUNT
        DockerHost = ''; Program = ''; Arguments = @(); Environment = @($Config.ENV); EnvFile = ''; SecretFile = $envFile; WritablePaths = @(); ReadFiles = @($Config.File)
        Image = $Config.IMAGE; ComposeArguments = @(); ComposeDown = @(); ComposeText = ''; Schedule = $schedule; JobTimeout = $jobTimeout; StopTimeout = $stopTimeout
        RestartDelay = Get-Number $Config 'RESTART_DELAY' 5; NoRestartExitCode = $noRestart
        HealthUrl = $Config.HEALTH_URL; HealthTimeout = Get-Number $Config 'HEALTH_TIMEOUT' 60
    }
    if ($envFile) { $plan.ReadFiles += $envFile }

    switch ($type) {
        'program' {
            if (-not $Config.COMMAND) { Stop-Check 'TYPE=program needs COMMAND.' }
            $plan.Program = if ($Config.COMMAND -match '[\\/]') { Resolve-ConfigPath $Config $Config.COMMAND } else { Find-Program $Config.COMMAND }
            if (-not $plan.Program) {
                Stop-Check "COMMAND $($Config.COMMAND) was not found in the PATH of the machine. For a program next to service.conf write COMMAND=./$($Config.COMMAND)"
            }
            if (-not (Test-Path -LiteralPath $plan.Program -PathType Leaf)) { Stop-Check "COMMAND $($plan.Program) does not exist." }
            if ($plan.Program -notmatch '\.(exe|com)$') {
                Stop-Check "COMMAND $($plan.Program) is not an .exe file. Name the program that runs it, for example COMMAND=powershell.exe, ARGUMENT=-File, ARGUMENT=script.ps1"
            }
            $plan.Arguments = @($Config.ARGUMENT)
            $plan.EnvFile = $envFile
            $plan.ReadFiles += $plan.Program
            if (-not $plan.Account) { $plan.Account = if ($native) { "NT SERVICE\$name" } else { 'LOCAL SERVICE' } }
            foreach ($entry in $Config.WRITABLE_PATH) {
                $path = Resolve-ConfigPath $Config $entry
                # With write access there, the service could replace its own program or settings.
                foreach ($file in $Config.File, $plan.Program) {
                    if ("$file\".StartsWith("$path\", [StringComparison]::OrdinalIgnoreCase)) {
                        Stop-Check "WRITABLE_PATH $path contains the program or service.conf. Name a folder that holds only data, such as WRITABLE_PATH=./data"
                    }
                }
                $plan.WritablePaths += $path
            }
        }
        'docker' {
            $plan.Arguments = @(Get-DockerArgument $Config $name $stopTimeout $envFile ($hardening -and $DockerHardening))
            # They are in the arguments. The docker command itself must not get them.
            $plan.Environment = @()
        }
        'compose' {
            $file = Resolve-ConfigPath $Config $(if ($Config.COMPOSE_FILE) { $Config.COMPOSE_FILE } else { 'compose.yaml' })
            if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { Stop-Check "COMPOSE_FILE $file does not exist." }
            $plan.ReadFiles += $file
            # Compose reads this file by itself when no other one is named.
            $implicit = Join-Path (Split-Path $file -Parent) '.env'
            if (-not $envFile -and (Test-Path -LiteralPath $implicit)) { $plan.ReadFiles += $implicit; $plan.SecretFile = $implicit }
            # The service runs with a copy, and not with a file that somebody edits: going back needs the old one. Paths in it
            # stay relative to the folder of the original.
            $plan.ComposeText = [System.IO.File]::ReadAllText($file)
            $start = @('compose', '--project-name', $name, '--project-directory', (Split-Path $file -Parent))
            if ($envFile) { $start += '--env-file', $envFile }
            $plan.ComposeArguments = $start + @('--file', $file)
            $start += '--file', (Join-Path (Get-InstallFolder $name) 'compose.yaml')
            $plan.Arguments = $start + @('up', '--remove-orphans', '--timeout', "$stopTimeout")
            $plan.ComposeDown = $start + @('down', '--timeout', "$stopTimeout")
        }
    }
    if ($type -ne 'program') { $plan.Account = 'SYSTEM' }
    return $plan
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

function Start-Installed($Plan) {
    if ($Plan.Native) { Start-Service -Name $Plan.Name; return }
    [System.IO.File]::WriteAllText((Get-RequestFile $Plan.Name), 'start')
    Start-ScheduledTask -TaskPath $PtkTaskPath -TaskName $Plan.Name
}

# Asks run.ps1 to stop the program properly. Stop-ScheduledTask alone would cut it off, and leave a container running.
function Stop-Installed($Plan) {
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
