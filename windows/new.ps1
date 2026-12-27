<#
.SYNOPSIS
Creates the folder of an application with a service.conf that is strict and explained, and a file for its secrets.

.DESCRIPTION
Installs nothing, and never overwrites a file. Without -Image, -Program, -Compose or -Site it asks what it needs to know.

.PARAMETER Image
A Docker image with its version, such as ghcr.io/me/my-app:1.2.3

.PARAMETER Program
What starts the program, seen from the folder: releases\1.0.0\my-app.exe. A .dll, .jar, .js or .py works too.

.PARAMETER Compose
Several containers, described in a compose.yaml.

.PARAMETER Site
A folder that IIS hosts itself, seen from the folder of the application: releases\1.0.0. An ASP.NET Core application, or files.

.PARAMETER Port
The port on this server and the one of the application, such as 8080:80. One number is both. "none" for no port. Without it: 8080

.PARAMETER Health
The address that answers when the application works, such as /health. "none" for no check. Without it: /

.PARAMETER Data
The folder in the container that has to survive an update, such as /data. For a program and a site: ./data

.PARAMETER HostName
For -Site: the name in the address of the site, such as app.example.com

.PARAMETER Certificate
For -Site: the thumbprint of its certificate. This lists them: Get-ChildItem Cert:\LocalMachine\My

.PARAMETER Folder
Without it: C:\Program Files\NAME

.EXAMPLE
.\windows\new.ps1 my-app -Image ghcr.io/me/my-app:1.2.3 -Port 8080:80 -Health /health

.EXAMPLE
.\windows\new.ps1 my-app -Site releases\1.0.0 -HostName app.example.com -Certificate 1A2B...
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Name,
    [string]$Image,
    [string]$Program,
    [switch]$Compose,
    [string]$Site,
    [string]$Port,
    [string]$Health,
    [string]$Data,
    [string]$HostName,
    [string]$Certificate,
    [string]$Folder
)

. (Join-Path $PSScriptRoot 'lib.ps1')
. (Join-Path $PSScriptRoot 'config.ps1')

# ----------------------------------------------------------------------------------------------------------------------
# Questions and answers
# ----------------------------------------------------------------------------------------------------------------------

function Read-Answer([string]$Question, [string]$Default) {
    try { $answer = Read-Host $(if ($Default) { "$Question [$Default]" } else { $Question }) } catch { $answer = $null }
    if ($null -eq $answer) { Stop-Check 'No answer.' }
    return $(if ($answer.Trim()) { $answer.Trim() } else { $Default })
}

# $Given: what is known already. Returns it together with the answers.
function Read-Everything($Given) {
    $answer = $Given.PSObject.Copy()
    Write-Host "What is $($answer.Name)?"
    Write-Host '  1  a Docker image'
    Write-Host '  2  a program, such as a published .NET, Node.js, Python or Java application'
    Write-Host '  3  several containers, described in a compose.yaml'
    Write-Host '  4  a site in IIS: an ASP.NET Core application, or files such as a built React or Angular application'
    switch (Read-Answer '1, 2, 3 or 4' '1') {
        '1' { $answer.Type = 'docker'; $answer.What = Read-Answer "Image with its version, such as ghcr.io/me/$($answer.Name):1.2.3" '' }
        '2' { $answer.Type = 'program'; $answer.What = Read-Answer "What starts it, seen from $($answer.Folder)" "releases\1.0.0\$($answer.Name).exe" }
        '3' { $answer.Type = 'compose' }
        '4' { $answer.Type = 'iis'; $answer.What = Read-Answer "Its folder, seen from $($answer.Folder)" 'releases\1.0.0' }
        default { Stop-Check "'$_' is not 1, 2, 3 or 4." }
    }
    if ($answer.Type -eq 'iis') {
        $answer.HostName = Read-Answer 'The name in its address, such as app.example.com' ''
        $answer.Certificate = Read-Answer 'Thumbprint of its certificate, or none for HTTP only' 'none'
        if ($answer.Certificate -eq 'none') { $answer.Certificate = '' }
    } else {
        $answer.Port = Read-Answer 'Port on this server, or SERVER:APPLICATION such as 8080:80, or none' '8080'
    }
    if ($answer.Port -ne 'none') { $answer.Health = Read-Answer 'Address that answers when it works, or none' '/' }
    if ($answer.Type -ne 'compose') {
        $answer.Data = Read-Answer 'Folder with its data, or none' 'none'
        if ($answer.Data -eq 'none') { $answer.Data = '' }
    }
    return $answer
}

# Returns the answers in the form that they get in service.conf, or stops at one that cannot work.
function Get-CheckedAnswer($Given) {
    $answer = $Given.PSObject.Copy()
    foreach ($value in $answer.What, $answer.Port, $answer.Health, $answer.Data, $answer.HostName, $answer.Certificate) { if ($value -match '[\x00-\x1f\x7f]') { Stop-Check 'Control characters are not allowed.' } }
    if ($answer.Type -ne 'iis') {
        if ($answer.HostName -or $answer.Certificate) { Stop-Check '-HostName and -Certificate are only for -Site. For the other types a reverse proxy has the name and the certificate: docs/reverse-proxy.md' }
        if ($answer.Port -eq 'none') { $answer.Health = 'none' } else {
            if ($answer.Port -match '^\d+$') { $answer.Port = "$($answer.Port):$($answer.Port)" }
            if ($answer.Port -notmatch '^\d{1,5}:\d{1,5}$') { Stop-Check "'$($answer.Port)' is not a port such as 8080 or 8080:80." }
            $answer.Port = "$([int]$answer.Port.Split(':')[0]):$([int]$answer.Port.Split(':')[1])" # 08080 is 8080
            foreach ($number in $answer.Port -split ':') { if ([int]$number -lt 1 -or [int]$number -gt 65535) { Stop-Check "$number is not a port: 1 to 65535." } }
            $answer.ServerPort, $answer.AppPort = $answer.Port -split ':'
            if ($answer.Type -eq 'program' -and $answer.ServerPort -ne $answer.AppPort) { Stop-Check "A program listens on the port of the server itself. Give one number: -Port $($answer.ServerPort)" }
        }
    }
    if ($answer.Health -ne 'none' -and $answer.Health -notmatch '^/\S*$') { Stop-Check "'$($answer.Health)' is not an address on this server such as /health." }
    switch ($answer.Type) {
        'docker' {
            if ($answer.What -notmatch '^[A-Za-z0-9][A-Za-z0-9._/:@-]*$') { Stop-Check "'$($answer.What)' is not the name of an image such as ghcr.io/me/$($answer.Name):1.2.3" }
            if ($answer.What -notmatch '[:@][^/]*[0-9][^/]*$') {
                Stop-Check "$($answer.What) names no fixed version. Give one, such as $(Get-ImageName $answer.What):1.2.3. With `"latest`" nobody can say what runs, and going back is not possible."
            }
            if ($answer.Data -and $answer.Data -notmatch '^(/|[A-Za-z]:\\)[^:,\s]+$') { Stop-Check "'$($answer.Data)' is not a folder in the container such as /data." }
        }
        'compose' { if ($answer.Data) { Stop-Check '-Data cannot be used with -Compose: compose.yaml names the volumes.' } }
        default {
            if (-not $answer.What) { Stop-Check "Name what runs, such as releases\1.0.0$(if ($answer.Type -eq 'program') { "\$($answer.Name).exe" })" }
            $answer.What = Get-LocalPath $answer.What $answer.Folder
            # /data is the way to write it for a container. Here it would be a folder directly below C:\.
            if ($answer.Data) { $answer.Data = Get-LocalPath ($answer.Data -replace '^[\\/]+') $answer.Folder }
        }
    }
    if ($answer.Type -eq 'iis') {
        if ($answer.HostName -notmatch '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$') { Stop-Check 'Give the name in the address of the site, such as -HostName app.example.com' }
        if ($answer.Certificate -and $answer.Certificate -notmatch '^[0-9A-Fa-f]{40}$') {
            Stop-Check 'A thumbprint has 40 characters and no spaces. This lists the certificates: Get-ChildItem Cert:\LocalMachine\My'
        }
        if ($answer.What -notmatch '[A-Za-z0-9]') { Stop-Check 'IIS would send service.conf and the secrets to everybody. Put the site into a folder of its own, such as -Site releases\1.0.0' }
    }
    return $answer
}

# A path below the folder of service.conf starts with ./ and has slashes, because the same file can work on Linux.
function Get-LocalPath([string]$Path, [string]$Folder) {
    if ([System.IO.Path]::IsPathRooted($Path)) {
        if (-not $Path.StartsWith("$Folder\", [StringComparison]::OrdinalIgnoreCase)) { return $Path }
        $Path = $Path.Substring($Folder.Length + 1)
    }
    return './' + (($Path -replace '\\', '/') -replace '^(\./)+' -replace '/+$')
}

# ----------------------------------------------------------------------------------------------------------------------
# service.conf
# ----------------------------------------------------------------------------------------------------------------------

function Write-Section([string]$Title) { ''; "# ---- $Title" }

# Tells the application where its data folder is.
function Write-DataVariable([string]$Path) {
    '# Where the application finds this folder. Another name is fine, if your code reads another one.'
    "ENV=DATA_FOLDER=$Path"
}
function Write-DataFolder($App) {
    if (-not $App.Data) { return '#WRITABLE_PATH=./data' }
    "WRITABLE_PATH=$($App.Data)"
    Write-DataVariable $(if ($App.Data.StartsWith('./')) { Join-Path $App.Folder $App.Data.Substring(2).Replace('/', '\') } else { $App.Data })
}

function Write-Docker($App) {
    Write-Section 'What runs'
    "# Always a fixed version. `"toolkit.ps1 update $($App.Name) 1.2.4`" changes it here."
    "IMAGE=$($App.What)"
    if ($App.Port -ne 'none') {
        Write-Section 'Network'
        if ($App.WindowsContainers) {
            "# Port $($App.ServerPort) of this server leads to port $($App.AppPort) of the application. Windows containers cannot limit that to this server,"
            '# so the firewall of Windows has to keep others away. A reverse proxy with HTTPS makes it public, see docs/reverse-proxy.md'
            "PORT=$($App.Port)"
        } else {
            "# Port $($App.ServerPort) of this server leads to port $($App.AppPort) of the application. 127.0.0.1: only this server can reach it."
            '# A reverse proxy with HTTPS makes it public, see docs/reverse-proxy.md'
            "PORT=127.0.0.1:$($App.Port)"
        }
    }
    Write-Section 'Data'
    '# NAME:FOLDER keeps a folder of the container in a Docker volume. Everything else is gone after an update.'
    if ($App.Data) { "VOLUME=$($App.Name)-data:$($App.Data)" } else { "#VOLUME=$($App.Name)-data:$(if ($App.WindowsContainers) { 'C:\data' } else { '/data' })" }
    if ($App.Data) { Write-DataVariable $App.Data }
    if (-not $App.WindowsContainers) {
        '# A file from here, which the application can only read'
        '#VOLUME=./settings.json:/app/settings.json:ro'
    }
    Write-Section 'Protection. Each line, and what to do when the application needs more: docs/hardening.md'
    if ($App.WindowsContainers) {
        '# The most memory that it may use. "docker stats" shows what it needs.'
        'DOCKER_OPTION=--memory=1g'
        '# When the image starts as ContainerAdministrator: an account with few rights, which every Windows image has'
        '#DOCKER_OPTION=--user=ContainerUser'
        return
    }
    '# No special rights of root'
    'DOCKER_OPTION=--cap-drop=ALL'
    '# It can only write to its volumes and to /tmp'
    'DOCKER_OPTION=--read-only'
    'DOCKER_OPTION=--tmpfs=/tmp'
    '# The most memory and processes that it may use. "docker stats" shows what it needs.'
    'DOCKER_OPTION=--memory=1g'
    'DOCKER_OPTION=--pids-limit=500'
    '# When the image starts as root: a user and group of its own'
    '#DOCKER_OPTION=--user=10001:10001'
}

function Write-Program($App) {
    $folder, $file = if ($App.What -match '^(.*)[\\/]([^\\/]+)$') { $Matches[1], $Matches[2] } else { '.', $App.What }
    $line = "ENV=PORT=$($App.ServerPort)"
    Write-Section 'What runs'
    "# Each version has a folder of its own. `"toolkit.ps1 update $($App.Name) 1.1.0`" changes releases/... here."
    if ($folder -ne '.') { "WORKING_FOLDER=$folder" }
    switch -Regex ($file) {
        '\.dll$' { 'COMMAND=dotnet.exe'; "ARGUMENT=$file"; $line = "ENV=ASPNETCORE_URLS=http://127.0.0.1:$($App.ServerPort)"; break }
        '\.jar$' { 'COMMAND=java.exe'; 'ARGUMENT=-jar'; "ARGUMENT=$file"; $line = "ENV=SERVER_PORT=$($App.ServerPort)", 'ENV=SERVER_ADDRESS=127.0.0.1'; break }
        '\.[mc]?js$' { 'COMMAND=node.exe'; "ARGUMENT=$file"; break }
        '\.py$' { 'COMMAND=python.exe'; "ARGUMENT=$file"; break }
        default { "COMMAND=$($App.What)" }
    }
    '# More arguments, one in each line, without quotes'
    '#ARGUMENT=--verbose'
    if ($App.Port -ne 'none') {
        Write-Section 'Network'
        '# How the application learns its port. Many read PORT, ASP.NET Core reads ASPNETCORE_URLS, Spring Boot SERVER_PORT.'
        '# It should listen on 127.0.0.1 only: a reverse proxy with HTTPS makes it public, see docs/reverse-proxy.md'
        $line
    }
    Write-Section 'Data'
    '# It runs as LOCAL SERVICE, an account with few rights, and can write only to these folders.'
    Write-DataFolder $App
}

function Write-Project {
    Write-Section 'What runs'
    '# The containers, their ports, volumes and limits are in this file. A strict one to start from:'
    '# examples/production/compose.yaml'
    'COMPOSE_FILE=compose.yaml'
}

function Write-Site($App) {
    Write-Section 'What runs'
    '# IIS hosts this folder itself: what "dotnet publish" wrote, or files. Each version has a folder of its own.'
    "# `"toolkit.ps1 update $($App.Name) 1.1.0`" changes releases/... here."
    "SITE_FOLDER=$($App.What)"
    Write-Section 'Network'
    '# The name in the address of the site. DNS has to lead it to this server.'
    "HOST_NAME=$($App.HostName)"
    '# The thumbprint of its certificate. With it, IIS uses HTTPS and sends visitors of http:// there. This lists them:'
    '# Get-ChildItem Cert:\LocalMachine\My'
    if ($App.Certificate) { "CERTIFICATE=$($App.Certificate)" } else { '#CERTIFICATE=' }
    Write-Section 'Data'
    "# It runs as IIS AppPool\$($App.Name), an account that nothing else uses, and can write only to these folders."
    Write-DataFolder $App
}

function Write-Config($App) {
    "# How $($App.Name) runs on this server. After a change: toolkit.ps1 install $($App.Name)"
    '# All keys: docs/configuration.md'
    ''
    "NAME=$($App.Name)"
    "DESCRIPTION=$($App.Name)"
    "TYPE=$($App.Type)"
    switch ($App.Type) {
        'docker' { Write-Docker $App }
        'program' { Write-Program $App }
        'compose' { Write-Project }
        'iis' { Write-Site $App }
    }
    Write-Section 'Settings'
    if ($App.Type -ne 'compose') {
        '# Not secret, one in each line'
        '#ENV=LOG_LEVEL=info'
    }
    if ($App.Type -eq 'program') { '# Secret, such as passwords. Only administrators and the account of the service can read this file.' }
    else { '# Secret, such as passwords. Only administrators can read this file.' }
    "ENV_FILE=./$($App.Name).env"
    Write-Section 'Start and stop'
    if ($App.Health -ne 'none') {
        '# The installer waits for an answer here. When none comes, it puts the previous version back.'
        if ($App.Type -eq 'iis') { "HEALTH_URL=$(if ($App.Certificate) { 'https' } else { 'http' })://$($App.HostName)$($App.Health)" } else { "HEALTH_URL=http://127.0.0.1:$($App.ServerPort)$($App.Health)" }
    } else {
        '# With an address that answers when the application works, an update that fails is noticed and taken back.'
        if ($App.Type -eq 'iis') { "#HEALTH_URL=$(if ($App.Certificate) { 'https' } else { 'http' })://$($App.HostName)/health" } else { '#HEALTH_URL=http://127.0.0.1:8080/health' }
    }
    '# The most seconds until it answers, and the most that it gets to finish its work when it stops'
    'HEALTH_TIMEOUT=60'
    'STOP_TIMEOUT=30'
}

# Before the questions, and not after them. Without administrator rights, it works only in a place of the user, for a look at
# what comes out.
function Assert-Writable([string]$Name, [string]$Folder) {
    if (Test-Administrator) { return }
    $advice = "Open PowerShell with `"Run as administrator`"."
    if ($Folder -eq (Join-Path $env:ProgramFiles $Name)) { Stop-Check "$Folder needs administrator rights. $advice" }
    $parent = $Folder
    while ($parent -and -not (Test-Path -LiteralPath $parent -PathType Container)) { $parent = Split-Path $parent -Parent }
    if (-not $parent) { Stop-Check "$Folder is not a folder that can be created." }
    $try = Join-Path $parent ([System.IO.Path]::GetRandomFileName())
    try {
        [System.IO.File]::WriteAllText($try, '')
        [System.IO.File]::Delete($try)
    } catch { Stop-Check "$Folder cannot be written. $advice" }
}

# A new file, and an error when there is one already.
function Write-NewFile([string]$File, [string[]]$Lines) {
    $stream = New-Object System.IO.FileStream($File, 'CreateNew', 'Write')
    $writer = New-Object System.IO.StreamWriter($stream) # UTF-8 without a byte order mark
    try { $writer.Write(($Lines -join "`n") + "`n") } finally { $writer.Dispose() }
}

# ----------------------------------------------------------------------------------------------------------------------

try {
    if (-not $Name) { Stop-Check "Give the service a name: $ToolkitCommand new my-app" }
    Assert-Name $Name
    if (-not $Folder) { $Folder = Join-Path $env:ProgramFiles $Name }
    # .NET has a current folder of its own, which is not the one of PowerShell.
    $Folder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Folder).TrimEnd('\')
    $file = Join-Path $Folder 'service.conf'
    # The name is enough when the file is where the toolkit looks for it.
    $target = if ($Folder -eq (Join-Path $env:ProgramFiles $Name)) { $Name } else { "`"$Folder`"" }
    if (Test-Path -LiteralPath $file) { Stop-Check "$file exists already. It was not changed. Edit it, and then run: $ToolkitCommand install $target" }

    Assert-Writable $Name $Folder

    $given = @(@(if ($Image) { 'docker' }) + @(if ($Program) { 'program' }) + @(if ($Compose) { 'compose' }) + @(if ($Site) { 'iis' }))
    if ($given.Count -gt 1) { Stop-Check 'Give only one of -Image, -Program, -Compose and -Site.' }
    $app = [pscustomobject]@{
        Name = $Name; Folder = $Folder; Type = "$given"; What = "$Image$Program$Site"; HostName = $HostName; Certificate = $Certificate
        Port = $Port; ServerPort = ''; AppPort = ''; Health = $Health; Data = $Data; WindowsContainers = $false
    }
    if (-not $app.Type) {
        if (-not [Environment]::UserInteractive -or [Console]::IsInputRedirected -or [Environment]::GetCommandLineArgs() -contains '-NonInteractive') {
            Stop-Check "Say what $Name is: -Image IMAGE, -Program FILE, -Compose or -Site FOLDER.`n  For example: $ToolkitCommand new $Name -Image ghcr.io/me/${Name}:1.2.3 -Port 8080:80"
        }
        $app = Read-Everything $app
    }
    if (-not $app.Port) { $app.Port = '8080' }
    if (-not $PSBoundParameters.ContainsKey('Health') -and -not $app.Health) { $app.Health = '/' }
    if (-not $app.Health) { $app.Health = 'none' }
    $app = Get-CheckedAnswer $app

    if ($app.Type -eq 'docker') {
        $docker = Find-Program 'docker'
        $engine = if ($docker) { (Invoke-Tool $docker @('version', '--format', '{{.Server.Os}}')).Output }
        # Without an answer: Docker Desktop runs Linux containers, and Windows Server can only run its own.
        $app.WindowsContainers = if ($engine) { $engine -eq 'windows' } else { (Get-CimInstance Win32_OperatingSystem).ProductType -ne 1 }
    }

    $secrets = Join-Path $Folder "$Name.env"
    try {
        $null = New-Item -ItemType Directory -Path $Folder -Force
        if (Test-Path -LiteralPath $secrets) { Write-Host "$secrets exists already. It was not changed." } else {
            Write-NewFile $secrets "# Secrets of $Name, one NAME=value in each line, without quotes. Never put this file into Git."
            $rights = @('*S-1-5-32-544:F', '*S-1-5-18:F') + @(if ($app.Type -eq 'program') { '*S-1-5-19:R' }) # LOCAL SERVICE
            # Without administrator rights, the user could not even fill in the file any more.
            if (-not (Test-Administrator)) { $rights += "*$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value):M" }
            # In a folder that does not pass on its rights, Windows writes those of whoever creates the file into the file itself.
            # "/inheritance:r" leaves them there, so "/reset" comes first.
            $icacls = Join-Path $env:SystemRoot 'System32\icacls.exe'
            $result = Invoke-Tool $icacls @($secrets, '/reset')
            if ($result.Code -eq 0) { $result = Invoke-Tool $icacls (@($secrets, '/inheritance:r', '/grant:r') + $rights) }
            if ($result.Code -ne 0) { Stop-Check "The rights of $secrets could not be set: $($result.Error)" }
        }
        Write-NewFile $file (Write-Config $app)
    } catch [System.UnauthorizedAccessException] {
        Stop-Check "$Folder cannot be written. Open PowerShell with `"Run as administrator`"."
    }
} catch [System.InvalidOperationException] {
    Write-Host "ERROR: $($_.Exception.Message)"
    exit 2
}

$source = switch ($app.Type) {
    'program' { if ($app.What -match '^(.*)[\\/][^\\/]+$') { $Matches[1] } }
    'iis' { $app.What }
}
Write-Host "Created $file"
Write-Host "    and $secrets for its passwords"
Write-Host ''
Write-Host 'Next:'
if ($source) {
    $source = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($Folder, $source))
    if (-not (Test-Path -LiteralPath $source)) { Write-Host "  Copy the $(if ($app.Type -eq 'iis') { 'site' } else { 'program' }) to   $source" }
}
if ($app.Type -eq 'compose') { Write-Host "  Copy your compose.yaml to  $Folder" }
Write-Host "  Look at it:           notepad `"$file`""
Write-Host "  Check, no change:     $ToolkitCommand check $target"
Write-Host "  Start it:             $ToolkitCommand install $target"
exit 0
