# Reads service.conf, checks every value in it, and turns it into a plan: what run.ps1 or IIS has to know, with full paths.
# Changes nothing. Needs lib.ps1. The keys: docs/configuration.md

$SingleKeys = 'NAME', 'DESCRIPTION', 'TYPE', 'COMMAND', 'WORKING_FOLDER', 'ACCOUNT', 'NATIVE_SERVICE', 'ALLOW_LOW_PORTS', 'IMAGE',
    'COMPOSE_FILE', 'SITE_FOLDER', 'HOST_NAME', 'CERTIFICATE', 'ENV_FILE', 'SCHEDULE', 'JOB_TIMEOUT', 'STOP_TIMEOUT', 'RESTART_DELAY', 'NO_RESTART_EXIT_CODE', 'HEALTH_URL', 'HEALTH_TIMEOUT', 'HARDENING'
$ListKeys = 'ARGUMENT', 'ENV', 'WRITABLE_PATH', 'PORT', 'VOLUME', 'DOCKER_OPTION'

# Reads the file as text. WINDOWS_<key> replaces <key> here, LINUX_<key> is only checked for typing errors.
function Read-ServiceConfig([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Stop-Check "The configuration file $Path does not exist. Create one with: $ToolkitCommand new NAME, or name another file with -Config."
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
    if ($Schedule -cmatch "^daily $time$") { return [ordered]@{ Kind = 'daily'; Time = $Matches[1] } }
    if ($Schedule -cmatch "^weekly ($day(?:,$day)*) $time$") {
        $names = @{ Mon = 'Monday'; Tue = 'Tuesday'; Wed = 'Wednesday'; Thu = 'Thursday'; Fri = 'Friday'; Sat = 'Saturday'; Sun = 'Sunday' }
        return [ordered]@{ Kind = 'weekly'; Time = $Matches[2]; Days = @($Matches[1] -split ',' | ForEach-Object { $names[$_] }) }
    }
    if ($Schedule -cmatch '^every ([1-9]\d{0,2}(?=m)|[1-9]\d?(?=h))(m|h)$') {
        return [ordered]@{ Kind = 'every'; Minutes = [int]$Matches[1] * $(if ($Matches[2] -ceq 'h') { 60 } else { 1 }) }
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

# The images that a Compose file names.
function Get-ComposeImage([string]$File) {
    foreach ($line in [System.IO.File]::ReadAllLines($File)) {
        if ($line -match '^\s*(?:-\s+)?image:\s*["'']?([^"''#\s]+)') { $Matches[1] }
    }
}

# What "status" and "history" show: the image, or the folder of the version. No other argument, because it can be a password.
function Get-RunText($Config) {
    switch -CaseSensitive ($Config.TYPE) {
        'docker' { return $Config.IMAGE }
        'compose' {
            $file = Resolve-ConfigPath $Config $(if ($Config.COMPOSE_FILE) { $Config.COMPOSE_FILE } else { 'compose.yaml' })
            if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return '' }
            return @(Get-ComposeImage $file | Sort-Object -Unique) -join ', '
        }
        'iis' { return $Config.SITE_FOLDER }
    }
    foreach ($text in @($Config.WORKING_FOLDER, $Config.COMMAND) + $Config.ARGUMENT) { if ($text -match 'releases[\\/]') { return $text } }
    return $Config.COMMAND
}

# The part of the plan for TYPE=iis.
function Set-SitePlan($Plan, $Config) {
    $name = $Config.NAME
    if (-not $Config.SITE_FOLDER) { Stop-Check 'TYPE=iis needs SITE_FOLDER, for example SITE_FOLDER=./releases/1.0.0' }
    $Plan.SiteFolder = Resolve-ConfigPath $Config $Config.SITE_FOLDER
    if (-not (Test-Path -LiteralPath $Plan.SiteFolder -PathType Container)) { Stop-Check "SITE_FOLDER $($Plan.SiteFolder) does not exist." }
    if ($Config.HOST_NAME -notmatch '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$') {
        Stop-Check "TYPE=iis needs HOST_NAME, the name in the address of the site, such as app.example.com. It is '$($Config.HOST_NAME)'."
    }
    $Plan.HostName = $Config.HOST_NAME.ToLowerInvariant()
    if ($Config.CERTIFICATE -and $Config.CERTIFICATE -notmatch '^[0-9A-Fa-f]{40}$') {
        Stop-Check 'CERTIFICATE must be the thumbprint of a certificate, 40 characters without spaces. This lists them: Get-ChildItem Cert:\LocalMachine\My'
    }
    $Plan.Certificate = $Config.CERTIFICATE.ToUpperInvariant()
    if ($Plan.StopTimeout -lt 1) { Stop-Check 'STOP_TIMEOUT must be at least 1 with TYPE=iis.' }
    if (-not $Config.ACCOUNT) { $Plan.Account = "IIS AppPool\$name" }
    elseif (-not $Config.ACCOUNT.EndsWith('$')) {
        Stop-Check ("ACCOUNT can only be a managed service account with TYPE=iis, such as DOMAIN\$name`$. The password of another one would be in the`n" +
            "  configuration of IIS. Without ACCOUNT, the site runs as IIS AppPool\$name, an account that nothing else uses.")
    }

    # IIS sends the files of this folder to everybody who asks for them.
    foreach ($file in $Plan.ReadFiles) {
        if ("$file\".StartsWith("$($Plan.SiteFolder)\", [StringComparison]::OrdinalIgnoreCase)) {
            Stop-Check "$file is in SITE_FOLDER, where the whole world could read it. Put each version into a folder of its own, such as SITE_FOLDER=./releases/1.0.0"
        }
    }
    foreach ($entry in $Config.WRITABLE_PATH) {
        $path = Resolve-ConfigPath $Config $entry
        foreach ($file in @($Config.File, $Plan.SiteFolder)) {
            if ("$file\".StartsWith("$path\", [StringComparison]::OrdinalIgnoreCase)) {
                Stop-Check "WRITABLE_PATH $path contains the site or service.conf. Name a folder that holds only data, such as WRITABLE_PATH=./data"
            }
        }
        if ("$path\".StartsWith("$($Plan.SiteFolder)\", [StringComparison]::OrdinalIgnoreCase)) {
            Stop-Check ("WRITABLE_PATH $path is in SITE_FOLDER. IIS would send what the application writes there to everybody, and the next version`n" +
                '  would not find it. Name a folder next to it, such as WRITABLE_PATH=./data')
        }
        $Plan.WritablePaths += $path
    }

    $webConfig = Join-Path $Plan.SiteFolder 'web.config'
    if (Test-Path -LiteralPath $webConfig -PathType Leaf) {
        $Plan.ReadFiles += $webConfig
        $xml = New-Object System.Xml.XmlDocument
        $xml.XmlResolver = $null
        try { $xml.Load($webConfig) } catch { Stop-Check "IIS cannot read ${webConfig}: $($_.Exception.InnerException.Message)" }
        $Plan.AspNetCore = $null -ne $xml.SelectSingleNode('//*[local-name()="aspNetCore"]')
        $Plan.Rewrite = $null -ne $xml.SelectSingleNode('//*[local-name()="rewrite"]')
        $Plan.ErrorPages = $null -ne $xml.SelectSingleNode('//*[local-name()="httpErrors"]/*[local-name()="error"]')
    } elseif (Get-ChildItem -LiteralPath $Plan.SiteFolder -Filter '*.runtimeconfig.json') {
        Stop-Check "$($Plan.SiteFolder) holds a .NET application without its web.config, so IIS would send its files to everybody. Copy everything that `"dotnet publish`" writes."
    }

    if ($Plan.HealthUrl) {
        $start = "$(if ($Plan.Certificate) { 'https' } else { 'http' })://$($Plan.HostName)"
        if (-not "$($Plan.HealthUrl)/".StartsWith("$start/", [StringComparison]::OrdinalIgnoreCase)) {
            Stop-Check "HEALTH_URL has to start with $start/ here, the address of the site. The installer asks this server for it, whatever DNS says."
        }
    }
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
        'program' { 'IMAGE', 'COMPOSE_FILE', 'PORT', 'VOLUME', 'DOCKER_OPTION', 'SITE_FOLDER', 'HOST_NAME', 'CERTIFICATE' }
        'docker' { 'COMMAND', 'WORKING_FOLDER', 'COMPOSE_FILE', 'ACCOUNT', 'WRITABLE_PATH', 'NATIVE_SERVICE', 'ALLOW_LOW_PORTS', 'SITE_FOLDER', 'HOST_NAME', 'CERTIFICATE' }
        'compose' {
            'COMMAND', 'WORKING_FOLDER', 'IMAGE', 'ACCOUNT', 'WRITABLE_PATH', 'NATIVE_SERVICE', 'ALLOW_LOW_PORTS', 'PORT', 'VOLUME', 'DOCKER_OPTION', 'ARGUMENT',
            'ENV', 'SCHEDULE', 'HARDENING', 'SITE_FOLDER', 'HOST_NAME', 'CERTIFICATE'
        }
        'iis' {
            'COMMAND', 'WORKING_FOLDER', 'ARGUMENT', 'IMAGE', 'COMPOSE_FILE', 'PORT', 'VOLUME', 'DOCKER_OPTION', 'NATIVE_SERVICE', 'ALLOW_LOW_PORTS', 'SCHEDULE',
            'JOB_TIMEOUT', 'RESTART_DELAY', 'NO_RESTART_EXIT_CODE', 'HARDENING'
        }
        default { Stop-Check "TYPE must be program, docker, compose or iis, not '$type'." }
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
        WorkingFolder = $Config.Folder; SiteFolder = ''; HostName = ''; Certificate = ''; AspNetCore = $false; Rewrite = $false; ErrorPages = $false; Runs = Get-RunText $Config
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
            if ($Config.WORKING_FOLDER) {
                if ($native) { Stop-Check 'WORKING_FOLDER cannot be used with NATIVE_SERVICE=yes on Windows, which starts every service in C:\Windows\System32.' }
                $plan.WorkingFolder = Resolve-ConfigPath $Config $Config.WORKING_FOLDER
                if (-not (Test-Path -LiteralPath $plan.WorkingFolder -PathType Container)) { Stop-Check "WORKING_FOLDER $($plan.WorkingFolder) does not exist." }
            }
            $plan.Arguments = @($Config.ARGUMENT)
            $plan.EnvFile = $envFile
            $plan.ReadFiles += $plan.Program
            if (-not $plan.Account) { $plan.Account = if ($native) { "NT SERVICE\$name" } else { 'LOCAL SERVICE' } }
            foreach ($entry in $Config.WRITABLE_PATH) {
                $path = Resolve-ConfigPath $Config $entry
                # With write access there, the service could replace its own program or settings.
                foreach ($file in $Config.File, $plan.Program, $plan.WorkingFolder) {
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
        'iis' { Set-SitePlan $plan $Config }
    }
    if ('docker', 'compose' -ccontains $type) { $plan.Account = 'SYSTEM' }
    return $plan
}

# A value as text, with the keys in the order of the alphabet, so that two of them can be compared.
function ConvertTo-SortedText($Value) {
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [array]) { return '[' + (@($Value | ForEach-Object { ConvertTo-SortedText $_ }) -join ',') + ']' }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        return '{' + (@($Value.PSObject.Properties | Sort-Object Name | ForEach-Object { "$($_.Name)=$(ConvertTo-SortedText $_.Value)" }) -join ',') + '}'
    }
    return ConvertTo-Json -InputObject $Value -Compress
}

# Whether an installed service is what service.conf says now. Of a Compose project, both plans hold the whole file.
function Test-SamePlan($Installed, $Now) {
    $Now = $Now | ConvertTo-Json -Depth 5 | ConvertFrom-Json
    foreach ($property in $Now.PSObject.Properties) {
        # The installer looks these up on this server.
        if ($Installed.Type -ne 'program' -and 'Program', 'DockerHost' -contains $property.Name) { continue }
        $value = $Installed.PSObject.Properties[$property.Name]
        if (-not $value -or (ConvertTo-SortedText $value.Value) -cne (ConvertTo-SortedText $property.Value)) { return $false }
    }
    return $true
}

# ----------------------------------------------------------------------------------------------------------------------
# Finding service.conf
# ----------------------------------------------------------------------------------------------------------------------

function Assert-Name([string]$Name) {
    if ($Name -cnotmatch '^[a-z][a-z0-9-]{0,30}$') { Stop-Check "'$Name' is not a name: 1 to 31 lower-case letters, digits or hyphens, starting with a letter." }
}

function Test-ConfigPath([string]$Text) { return $Text -match '[\\/]' -or $Text -like '*.conf' }

# From a name or a path to service.conf. A name is looked up in the installed services first, and then below C:\Program Files.
function Find-ServiceConfig([string]$Text) {
    if (Test-ConfigPath $Text) {
        $file = if (Test-Path -LiteralPath $Text -PathType Container) { Join-Path $Text 'service.conf' } else { $Text }
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { Stop-Check "$file does not exist." }
        return (Resolve-Path -LiteralPath $file).ProviderPath
    }
    Assert-Name $Text
    if ([System.IO.Directory]::Exists((Get-InstallFolder $Text))) {
        # Only administrators can read what is in there.
        if (-not (Test-Administrator)) { Stop-Check "$Text is installed, so this needs administrator rights. Open PowerShell with `"Run as administrator`"." }
        $plan = Get-InstalledPlan $Text
        if ($plan) {
            if (Test-Path -LiteralPath $plan.ConfigFile -PathType Leaf) { return $plan.ConfigFile }
            Stop-Check "$Text was installed from $($plan.ConfigFile), which does not exist any more. Bring the file back, or name another one: a path in the place of $Text."
        }
    }
    $file = Join-Path $env:ProgramFiles "$Text\service.conf"
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { Stop-Check "$Text is not installed, and there is no $file. Create it with: $ToolkitCommand new $Text" }
    return $file
}

# ----------------------------------------------------------------------------------------------------------------------
# Another version
# ----------------------------------------------------------------------------------------------------------------------

# A pipeline hands over what somebody has sent, so nothing but a version gets past this. "latest" has no digit.
function Test-Version([string]$Version) { return $Version -cmatch '\A(?=[^0-9]*[0-9])[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z' }

# The name of an image without its version. A colon in front of a slash belongs to the port of a registry: registry:5000/my-app
function Get-ImageName([string]$Image) { return $Image -replace '@.*$' -replace ':[^/]*$' }

# What stands in front of the version, from the settings.
function Get-VersionPrefix($Config, [string]$ComposeFile) {
    switch -CaseSensitive ($Config.TYPE) {
        'docker' { return "$(Get-ImageName $Config.IMAGE):" }
        'compose' {
            $images = @(Get-ComposeImage $ComposeFile | ForEach-Object { Get-ImageName $_ } | Sort-Object -Unique)
            if ($images.Count -eq 0) { Stop-Check "$ComposeFile names no image, so there is no version to change." }
            if ($images.Count -gt 1) {
                Stop-Check ("$ComposeFile names several images. Which one gets the new version? Add one of these to the command:`n" + (($images | ForEach-Object { "  -Image $_" }) -join "`n"))
            }
            return "$($images[0]):"
        }
    }
    return 'releases/'
}

# Puts the version behind $Before in the lines that say what runs, and with which settings. $Texts holds the content of the files,
# by their names. Returns the new content. $AnyLine is for a text that somebody has given: every line that is no comment.
function Get-VersionedText([hashtable]$Texts, [string]$Before, [string]$Version, [switch]$AnyLine) {
    $files = @($Texts.Keys | Sort-Object)
    # What stands in front must not be the end of a longer name: nginx: is not in me/nginx:
    # A text that somebody has given counts as it is: whoever has written it down knows where it stands.
    $left = if ($AnyLine) { '' } elseif ($Before.EndsWith(':')) { '(?<![A-Za-z0-9_./:-])' } else { '(?<![A-Za-z0-9_.-])' }
    # A path on Windows can also be written with backslashes.
    $start = "$left(" + $(if ($Before -eq 'releases/') { 'releases[\\/]' } else { [regex]::Escape($Before) }) + ')'
    $whole = [regex]"$start(?=[A-Za-z0-9._-]*[0-9])[A-Za-z0-9][A-Za-z0-9._-]*(?![A-Za-z0-9._+@-])"
    # "releases/app-1.0.0.jar" is a file and no version. A folder for each version is what makes the way back possible.
    $program = if ($Before -eq 'releases/') { "$start[^\s\\/]*\.(?i:jar|war|dll|exe|js|mjs|cjs|py|sh|php|rb|zip|tar|gz|tgz)(?![A-Za-z0-9])" } else { '(?!)' }
    # nginx: can also be the name of a service or a volume, and a value in ENV that contains releases/ means something else.
    # The first characters are a byte order mark.
    $first = '^(?>[\uFEFF\u00EF\u00BB\u00BF]*\s*)'
    $line = $first + $(
        if ($AnyLine) { '(?!#)' }
        elseif ($Before.EndsWith(':')) { '((-\s+)?["'']?image["'']?\s*:|(WINDOWS_)?IMAGE\s*=)' }
        else { '(LINUX_|WINDOWS_)?(COMMAND|ARGUMENT|WORKING_FOLDER|SITE_FOLDER|ENV_FILE)\s*=' })
    $found = $false
    $wrong = @()
    $old = @()
    $others = @()
    $changed = @{}
    foreach ($file in $files) {
        # With the line ends in between, which stay as they are.
        $parts = $Texts[$file] -split '(\r\n|\r|\n)'
        for ($i = 0; $i -lt $parts.Length; $i += 2) {
            if ($parts[$i] -cnotmatch $start) { continue }
            $versions = @($whole.Matches($parts[$i]) | ForEach-Object { $_.Value.Replace('\', '/') } | Select-Object -Unique)
            if ($parts[$i] -cnotmatch $line) {
                if ($parts[$i] -cnotmatch "$first#") { foreach ($name in $versions) { $others += [pscustomobject]@{ Place = "$file, line $($i / 2 + 1)"; Name = $name } } }
                continue
            }
            $found = $true
            $old += $versions
            # Otherwise nothing or only a part would be replaced, and the old version would be installed again without an error.
            if ($whole.Replace($parts[$i], '') -cmatch $start -or $parts[$i] -cmatch $program) { $wrong += "$file, line $($i / 2 + 1)" }
            $parts[$i] = $whole.Replace($parts[$i], "`${1}$Version")
        }
        $changed[$file] = $parts -join ''
    }
    if ($wrong) { Stop-Check ("behind '$Before' there has to be a version such as 1.4.0 and nothing else. Correct:`n  " + ($wrong -join "`n  ")) }
    if (-not $found) {
        Stop-Check ("'$Before' is not in $($files -join ' '), so there is no version to change.`n" +
            '  A program needs a folder for each version, such as releases/1.4.0. An image needs a version, such as my-app:1.4.0')
    }
    # The version that goes, in a line that does not count, such as ENV=LIBRARY=./releases/1.4.0/lib
    $others = @($others | Where-Object { $old -ccontains $_.Name })
    if ($others) {
        Write-Host 'NOTE: these lines name the version from before as well, and stay as they are:'
        foreach ($other in $others) { Write-Host "  $($other.Place): $($other.Name)" }
    }
    return $changed
}

# Reads and writes files without a change in the bytes that are not meant: the encoding, the byte order mark, the line ends.
# Latin-1 gives every byte a character of its own, whatever the file really is. Only UTF-16 needs its own name.
function Get-FileEncoding([byte[]]$Bytes) {
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) { return [System.Text.Encoding]::Unicode }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF) { return [System.Text.Encoding]::BigEndianUnicode }
    return [System.Text.Encoding]::GetEncoding(28591)
}
