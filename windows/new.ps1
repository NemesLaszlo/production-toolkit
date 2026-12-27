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

function Read-Everything {
    Write-Host "What is ${Name}?"
    Write-Host '  1  a Docker image'
    Write-Host '  2  a program, such as a published .NET, Node.js, Python or Java application'
    Write-Host '  3  several containers, described in a compose.yaml'
    Write-Host '  4  a site in IIS: an ASP.NET Core application, or files such as a built React or Angular application'
    switch (Read-Answer '1, 2, 3 or 4' '1') {
        '1' { $script:Type = 'docker'; $script:What = Read-Answer "Image with its version, such as ghcr.io/me/${Name}:1.2.3" '' }
        '2' { $script:Type = 'program'; $script:What = Read-Answer "What starts it, seen from $Folder" "releases\1.0.0\$Name.exe" }
        '3' { $script:Type = 'compose' }
        '4' { $script:Type = 'iis'; $script:What = Read-Answer "Its folder, seen from $Folder" 'releases\1.0.0' }
        default { Stop-Check "'$_' is not 1, 2, 3 or 4." }
    }
    if ($Type -eq 'iis') {
        $script:HostName = Read-Answer 'The name in its address, such as app.example.com' ''
        $script:Certificate = Read-Answer 'Thumbprint of its certificate, or none for HTTP only' 'none'
        if ($Certificate -eq 'none') { $script:Certificate = '' }
    } else {
        $script:Port = Read-Answer 'Port on this server, or SERVER:APPLICATION such as 8080:80, or none' '8080'
    }
    if ($Port -ne 'none') { $script:Health = Read-Answer 'Address that answers when it works, or none' '/' }
    if ($Type -ne 'compose') {
        $script:Data = Read-Answer 'Folder with its data, or none' 'none'
        if ($Data -eq 'none') { $script:Data = '' }
    }
}

function Assert-Answer {
    foreach ($value in $What, $Port, $Health, $Data, $HostName, $Certificate) { if ($value -match '[\x00-\x1f\x7f]') { Stop-Check 'Control characters are not allowed.' } }
    if ($Type -ne 'iis') {
        if ($HostName -or $Certificate) { Stop-Check '-HostName and -Certificate are only for -Site. For the other types a reverse proxy has the name and the certificate: docs/reverse-proxy.md' }
        if ($Port -eq 'none') { $script:Health = 'none' } else {
            if ($Port -match '^\d+$') { $script:Port = "${Port}:$Port" }
            if ($Port -notmatch '^\d{1,5}:\d{1,5}$') { Stop-Check "'$Port' is not a port such as 8080 or 8080:80." }
            $script:Port = "$([int]$Port.Split(':')[0]):$([int]$Port.Split(':')[1])" # 08080 is 8080
            foreach ($number in $Port -split ':') { if ([int]$number -lt 1 -or [int]$number -gt 65535) { Stop-Check "$number is not a port: 1 to 65535." } }
            $script:ServerPort, $script:AppPort = $Port -split ':'
            if ($Type -eq 'program' -and $ServerPort -ne $AppPort) { Stop-Check "A program listens on the port of the server itself. Give one number: -Port $ServerPort" }
        }
    }
    if ($Health -ne 'none' -and $Health -notmatch '^/\S*$') { Stop-Check "'$Health' is not an address on this server such as /health." }
    switch ($Type) {
        'docker' {
            if ($What -notmatch '^[A-Za-z0-9][A-Za-z0-9._/:@-]*$') { Stop-Check "'$What' is not the name of an image such as ghcr.io/me/${Name}:1.2.3" }
            if ($What -notmatch '[:@][^/]*[0-9][^/]*$') {
                Stop-Check "$What names no fixed version. Give one, such as $(Get-ImageName $What):1.2.3. With `"latest`" nobody can say what runs, and going back is not possible."
            }
            if ($Data -and $Data -notmatch '^(/|[A-Za-z]:\\)[^:,\s]+$') { Stop-Check "'$Data' is not a folder in the container such as /data." }
        }
        'compose' { if ($Data) { Stop-Check '-Data cannot be used with -Compose: compose.yaml names the volumes.' } }
        default {
            if (-not $What) { Stop-Check "Name what runs, such as releases\1.0.0$(if ($Type -eq 'program') { "\$Name.exe" })" }
            $script:What = Get-LocalPath $What
            # /data is the way to write it for a container. Here it would be a folder directly below C:\.
            if ($Data) { $script:Data = Get-LocalPath ($Data -replace '^[\\/]+') }
        }
    }
    if ($Type -eq 'iis') {
        if ($HostName -notmatch '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$') { Stop-Check 'Give the name in the address of the site, such as -HostName app.example.com' }
        if ($Certificate -and $Certificate -notmatch '^[0-9A-Fa-f]{40}$') {
            Stop-Check 'A thumbprint has 40 characters and no spaces. This lists the certificates: Get-ChildItem Cert:\LocalMachine\My'
        }
        if ($What -notmatch '[A-Za-z0-9]') { Stop-Check 'IIS would send service.conf and the secrets to everybody. Put the site into a folder of its own, such as -Site releases\1.0.0' }
    }
}

# A path below the folder of service.conf starts with ./ and has slashes, because the same file can work on Linux.
function Get-LocalPath([string]$Path) {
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
function Write-DataFolder {
    if (-not $Data) { return '#WRITABLE_PATH=./data' }
    "WRITABLE_PATH=$Data"
    Write-DataVariable $(if ($Data.StartsWith('./')) { Join-Path $script:Folder $Data.Substring(2).Replace('/', '\') } else { $Data })
}

function Write-Docker {
    Write-Section 'What runs'
    "# Always a fixed version. `"toolkit.ps1 update $Name 1.2.4`" changes it here."
    "IMAGE=$What"
    if ($Port -ne 'none') {
        Write-Section 'Network'
        if ($WindowsContainers) {
            "# Port $ServerPort of this server leads to port $AppPort of the application. Windows containers cannot limit that to this server,"
            '# so the firewall of Windows has to keep others away. A reverse proxy with HTTPS makes it public, see docs/reverse-proxy.md'
            "PORT=$Port"
        } else {
            "# Port $ServerPort of this server leads to port $AppPort of the application. 127.0.0.1: only this server can reach it."
            '# A reverse proxy with HTTPS makes it public, see docs/reverse-proxy.md'
            "PORT=127.0.0.1:$Port"
        }
    }
    Write-Section 'Data'
    '# NAME:FOLDER keeps a folder of the container in a Docker volume. Everything else is gone after an update.'
    if ($Data) { "VOLUME=$Name-data:$Data" } else { "#VOLUME=$Name-data:$(if ($WindowsContainers) { 'C:\data' } else { '/data' })" }
    if ($Data) { Write-DataVariable $Data }
    if (-not $WindowsContainers) {
        '# A file from here, which the application can only read'
        '#VOLUME=./settings.json:/app/settings.json:ro'
    }
    Write-Section 'Protection. Each line, and what to do when the application needs more: docs/hardening.md'
    if ($WindowsContainers) {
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

function Write-Program {
    $folder, $file = if ($What -match '^(.*)[\\/]([^\\/]+)$') { $Matches[1], $Matches[2] } else { '.', $What }
    $line = "ENV=PORT=$ServerPort"
    Write-Section 'What runs'
    "# Each version has a folder of its own. `"toolkit.ps1 update $Name 1.1.0`" changes releases/... here."
    if ($folder -ne '.') { "WORKING_FOLDER=$folder" }
    switch -Regex ($file) {
        '\.dll$' { 'COMMAND=dotnet.exe'; "ARGUMENT=$file"; $line = "ENV=ASPNETCORE_URLS=http://127.0.0.1:$ServerPort"; break }
        '\.jar$' { 'COMMAND=java.exe'; 'ARGUMENT=-jar'; "ARGUMENT=$file"; $line = "ENV=SERVER_PORT=$ServerPort", 'ENV=SERVER_ADDRESS=127.0.0.1'; break }
        '\.[mc]?js$' { 'COMMAND=node.exe'; "ARGUMENT=$file"; break }
        '\.py$' { 'COMMAND=python.exe'; "ARGUMENT=$file"; break }
        default { "COMMAND=$What" }
    }
    '# More arguments, one in each line, without quotes'
    '#ARGUMENT=--verbose'
    if ($Port -ne 'none') {
        Write-Section 'Network'
        '# How the application learns its port. Many read PORT, ASP.NET Core reads ASPNETCORE_URLS, Spring Boot SERVER_PORT.'
        '# It should listen on 127.0.0.1 only: a reverse proxy with HTTPS makes it public, see docs/reverse-proxy.md'
        $line
    }
    Write-Section 'Data'
    '# It runs as LOCAL SERVICE, an account with few rights, and can write only to these folders.'
    Write-DataFolder
}

function Write-Project {
    Write-Section 'What runs'
    '# The containers, their ports, volumes and limits are in this file. A strict one to start from:'
    '# examples/production/compose.yaml'
    'COMPOSE_FILE=compose.yaml'
}

function Write-Site {
    Write-Section 'What runs'
    '# IIS hosts this folder itself: what "dotnet publish" wrote, or files. Each version has a folder of its own.'
    "# `"toolkit.ps1 update $Name 1.1.0`" changes releases/... here."
    "SITE_FOLDER=$What"
    Write-Section 'Network'
    '# The name in the address of the site. DNS has to lead it to this server.'
    "HOST_NAME=$HostName"
    '# The thumbprint of its certificate. With it, IIS uses HTTPS and sends visitors of http:// there. This lists them:'
    '# Get-ChildItem Cert:\LocalMachine\My'
    if ($Certificate) { "CERTIFICATE=$Certificate" } else { '#CERTIFICATE=' }
    Write-Section 'Data'
    "# It runs as IIS AppPool\$Name, an account that nothing else uses, and can write only to these folders."
    Write-DataFolder
}

function Write-Config {
    "# How $Name runs on this server. After a change: toolkit.ps1 install $Name"
    '# All keys: docs/configuration.md'
    ''
    "NAME=$Name"
    "DESCRIPTION=$Name"
    "TYPE=$Type"
    switch ($Type) {
        'docker' { Write-Docker }
        'program' { Write-Program }
        'compose' { Write-Project }
        'iis' { Write-Site }
    }
    Write-Section 'Settings'
    if ($Type -ne 'compose') {
        '# Not secret, one in each line'
        '#ENV=LOG_LEVEL=info'
    }
    if ($Type -eq 'program') { '# Secret, such as passwords. Only administrators and the account of the service can read this file.' }
    else { '# Secret, such as passwords. Only administrators can read this file.' }
    "ENV_FILE=./$Name.env"
    Write-Section 'Start and stop'
    if ($Health -ne 'none') {
        '# The installer waits for an answer here. When none comes, it puts the previous version back.'
        if ($Type -eq 'iis') { "HEALTH_URL=$(if ($Certificate) { 'https' } else { 'http' })://$HostName$Health" } else { "HEALTH_URL=http://127.0.0.1:$ServerPort$Health" }
    } else {
        '# With an address that answers when the application works, an update that fails is noticed and taken back.'
        if ($Type -eq 'iis') { "#HEALTH_URL=$(if ($Certificate) { 'https' } else { 'http' })://$HostName/health" } else { '#HEALTH_URL=http://127.0.0.1:8080/health' }
    }
    '# The most seconds until it answers, and the most that it gets to finish its work when it stops'
    'HEALTH_TIMEOUT=60'
    'STOP_TIMEOUT=30'
}

# Before the questions, and not after them. Without administrator rights, it works only in a place of the user, for a look at
# what comes out.
function Assert-Writable {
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

    Assert-Writable

    $given = @(@(if ($Image) { 'docker' }) + @(if ($Program) { 'program' }) + @(if ($Compose) { 'compose' }) + @(if ($Site) { 'iis' }))
    if ($given.Count -gt 1) { Stop-Check 'Give only one of -Image, -Program, -Compose and -Site.' }
    $Type = "$given"
    $What = "$Image$Program$Site"
    $ServerPort = $AppPort = ''
    if (-not $Type) {
        if (-not [Environment]::UserInteractive -or [Console]::IsInputRedirected -or [Environment]::GetCommandLineArgs() -contains '-NonInteractive') {
            Stop-Check "Say what $Name is: -Image IMAGE, -Program FILE, -Compose or -Site FOLDER.`n  For example: $ToolkitCommand new $Name -Image ghcr.io/me/${Name}:1.2.3 -Port 8080:80"
        }
        Read-Everything
    }
    if (-not $Port) { $Port = '8080' }
    if (-not $PSBoundParameters.ContainsKey('Health') -and -not $Health) { $Health = '/' }
    if (-not $Health) { $Health = 'none' }
    Assert-Answer

    $WindowsContainers = $false
    if ($Type -eq 'docker') {
        $docker = Find-Program 'docker'
        $engine = if ($docker) { (Invoke-Tool $docker @('version', '--format', '{{.Server.Os}}')).Output }
        # Without an answer: Docker Desktop runs Linux containers, and Windows Server can only run its own.
        $WindowsContainers = if ($engine) { $engine -eq 'windows' } else { (Get-CimInstance Win32_OperatingSystem).ProductType -ne 1 }
    }

    $secrets = Join-Path $Folder "$Name.env"
    try {
        $null = New-Item -ItemType Directory -Path $Folder -Force
        if (Test-Path -LiteralPath $secrets) { Write-Host "$secrets exists already. It was not changed." } else {
            Write-NewFile $secrets "# Secrets of $Name, one NAME=value in each line, without quotes. Never put this file into Git."
            $rights = @('*S-1-5-32-544:F', '*S-1-5-18:F') + @(if ($Type -eq 'program') { '*S-1-5-19:R' }) # LOCAL SERVICE
            # Without administrator rights, the user could not even fill in the file any more.
            if (-not (Test-Administrator)) { $rights += "*$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value):M" }
            # In a folder that does not pass on its rights, Windows writes those of whoever creates the file into the file itself.
            # "/inheritance:r" leaves them there, so "/reset" comes first.
            $icacls = Join-Path $env:SystemRoot 'System32\icacls.exe'
            $result = Invoke-Tool $icacls @($secrets, '/reset')
            if ($result.Code -eq 0) { $result = Invoke-Tool $icacls (@($secrets, '/inheritance:r', '/grant:r') + $rights) }
            if ($result.Code -ne 0) { Stop-Check "The rights of $secrets could not be set: $($result.Error)" }
        }
        Write-NewFile $file (Write-Config)
    } catch [System.UnauthorizedAccessException] {
        Stop-Check "$Folder cannot be written. Open PowerShell with `"Run as administrator`"."
    }
} catch [System.InvalidOperationException] {
    Write-Host "ERROR: $($_.Exception.Message)"
    exit 2
}

$source = switch ($Type) {
    'program' { if ($What -match '^(.*)[\\/][^\\/]+$') { $Matches[1] } }
    'iis' { $What }
}
Write-Host "Created $file"
Write-Host "    and $secrets for its passwords"
Write-Host ''
Write-Host 'Next:'
if ($source) {
    $source = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($Folder, $source))
    if (-not (Test-Path -LiteralPath $source)) { Write-Host "  Copy the $(if ($Type -eq 'iis') { 'site' } else { 'program' }) to   $source" }
}
if ($Type -eq 'compose') { Write-Host "  Copy your compose.yaml to  $Folder" }
Write-Host "  Look at it:           notepad `"$file`""
Write-Host "  Check, no change:     $ToolkitCommand check $target"
Write-Host "  Start it:             $ToolkitCommand install $target"
exit 0
