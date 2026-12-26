<#
.SYNOPSIS
Runs applications as services on this server. NAME is the name of your application, such as my-app.

.DESCRIPTION
Run it in a PowerShell that you opened with "Run as administrator".

The first time:
  .\toolkit.ps1 new NAME               create C:\Program Files\NAME\service.conf, which says what runs and how
  .\toolkit.ps1 check NAME             look for problems and change nothing
  .\toolkit.ps1 install NAME           start it, now and after every restart of the server
  .\toolkit.ps1 audit NAME             show what is still missing for production

Later:
  .\toolkit.ps1 update NAME VERSION    run another version. When it does not work, the old one comes back
  .\toolkit.ps1 install NAME           apply a change of service.conf
  .\toolkit.ps1 status [NAME]          one service, or all of them
  .\toolkit.ps1 logs NAME [-Follow]    the last lines of its log; -Follow goes on with it
  .\toolkit.ps1 history [NAME]         who installed which version, and when
  .\toolkit.ps1 start|stop|restart NAME
  .\toolkit.ps1 show NAME              the settings that "install" would use
  .\toolkit.ps1 uninstall NAME         remove the service and keep its data

In the place of NAME, the path of a service.conf or its folder works too.
The options of "new": Get-Help .\windows\new.ps1 -Detailed
The guide: docs/first-app.md
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Command = 'help',
    [Parameter(Position = 1)][string]$Name,
    [Parameter(Position = 2)][string]$Version,
    # new
    [string]$Image, # also for update
    [string]$Program,
    [switch]$Compose,
    [string]$Site,
    [string]$Port,
    [string]$Health,
    [string]$Data,
    [string]$HostName,
    [string]$Certificate,
    [string]$Folder,
    # update
    [string]$Before,
    # install and update: name and password of an ordinary account in ACCOUNT
    [pscredential]$Credential,
    # logs
    [switch]$Follow,
    [int]$Lines,
    # Without this one, -h would be the beginning of -Health or -HostName.
    [Alias('h')][switch]$Help
)

. (Join-Path $PSScriptRoot 'windows\lib.ps1')
. (Join-Path $PSScriptRoot 'windows\config.ps1')

# Each command, and the options that it knows
$Commands = @{
    new = 'Image', 'Program', 'Compose', 'Site', 'Port', 'Health', 'Data', 'HostName', 'Certificate', 'Folder'
    check = @('Credential'); install = @('Credential'); show = @()
    update = 'Version', 'Image', 'Before', 'Credential'
    status = @(); list = @(); logs = 'Follow', 'Lines'; history = @(); audit = @()
    start = @(); stop = @(); restart = @(); uninstall = @()
}

function Show-Help {
    # The text at the top of this file
    $text = [System.IO.File]::ReadAllText($PSCommandPath)
    $text = $text.Substring(0, $text.IndexOf('#>')) -replace '(?s)^<#\s*\.SYNOPSIS\s*', '' -replace '\.DESCRIPTION\r?\n', ''
    Write-Host $text.TrimEnd()
}

# A service that is installed, from a name or a path.
function Get-ServiceName([string]$Text) {
    if (-not (Test-ConfigPath $Text)) { Assert-Name $Text; return $Text }
    $found = (Read-ServiceConfig (Find-ServiceConfig $Text)).NAME
    Assert-Name $found
    return $found
}

try {
    if ($Help -or 'help', '--help', '/?' -contains $Command) { Show-Help; exit 0 }
    if (-not $Commands.ContainsKey($Command)) { Stop-Check "Unknown command '$Command'. See: $ToolkitCommand help" }
    $options = @{}
    foreach ($key in $PSBoundParameters.Keys) {
        if ('Command', 'Name' -contains $key -or [System.Management.Automation.Cmdlet]::CommonParameters -contains $key) { continue }
        if ($Commands[$Command] -notcontains $key) { Stop-Check "$(if ($key -eq 'Version') { "'$Version'" } else { "-$key" }) cannot be used with `"$Command`". See: $ToolkitCommand help" }
        $options[$key] = $PSBoundParameters[$key]
    }
    if (-not $Name -and 'new', 'status', 'list', 'history' -notcontains $Command) { Stop-Check "Which one? For example: $ToolkitCommand $Command my-app" }

    $script = 'service.ps1'
    switch ($Command) {
        'new' { $script = 'new.ps1'; if ($Name) { $options.Name = $Name } }
        'uninstall' { $script = 'uninstall.ps1'; $options.Name = Get-ServiceName $Name }
        'audit' { $script = 'audit.ps1'; $options.Name = Get-ServiceName $Name }
        'list' { $options.Action = 'list' }
        'history' { $options.Action = 'history'; if ($Name) { $options.Name = Get-ServiceName $Name } }
        'status' { if ($Name) { $options += @{ Action = 'status'; Name = Get-ServiceName $Name; Strict = $true } } else { $options.Action = 'list' } }
        'logs' { $options += @{ Action = 'log'; Name = Get-ServiceName $Name } }
        { 'start', 'stop', 'restart' -contains $_ } { $options += @{ Action = $Command; Name = Get-ServiceName $Name } }
        { 'check', 'install', 'show', 'update' -contains $_ } {
            $script = if ($Command -eq 'update') { 'update.ps1' } else { 'install.ps1' }
            if ($Command -eq 'update' -and -not $Version) { Stop-Check "Which version? For example: $ToolkitCommand update $Name 1.4.0" }
            $options.Config = Find-ServiceConfig $Name
            if ($Command -eq 'check') { $options.Check = $true }
            if ($Command -eq 'show') { $options.Print = $true }
        }
    }
} catch [System.InvalidOperationException] {
    Write-Host "ERROR: $($_.Exception.Message)"
    exit 2
}

& (Join-Path $PSScriptRoot "windows\$script") @options
exit $LASTEXITCODE
