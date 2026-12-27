<#
.SYNOPSIS
Starts another version of an application, and goes back when it does not answer.

.DESCRIPTION
Run it as an administrator. Copy the new version into its own folder below "releases" first. The script finds out by itself whether the
name belongs to a Windows service, to a scheduled task of register-task.ps1, or to a site in IIS. It stops the old version, starts the new
one, and asks the address until it answers. Otherwise the old version comes back. Everything else stays as it is.
Guides: docs/by-hand/windows-service.md and docs/by-hand/iis.md

Exit codes: 0 = the version runs, 1 = it did not and the old one is back, 2 = nothing was changed.

.PARAMETER Name
The name of the service, the task or the site.

.PARAMETER Version
The name of the folder below "releases".

.PARAMETER Address
An address that answers without an error, and without a sign-in, when the application works. For a site, this server is asked, whatever DNS
says about the name.

.PARAMETER Seconds
How long it may take until it answers.

.EXAMPLE
.\by-hand\windows\update.ps1 my-app 1.1.0 http://127.0.0.1:8080/health
#>
[CmdletBinding()]
param([string]$Name, [string]$Version, [string]$Address, [int]$Seconds = 60)

. (Join-Path $PSScriptRoot 'shared.ps1')

# ---- What is different for each kind of application. All three functions return the same:
#   Old, Releases: the version that runs, and the folder with a folder for each version
#   Plan: what Test-Answer needs to ask the address
#   Stop, Start: script blocks. Set: gets the version. Log: shows why it does not answer.

# The path of a service with another version in it, in the program and in its arguments
function Get-VersionPath([string]$Path, $Release, [string]$Version) {
    return [regex]::Replace($Path, [regex]::Escape($Release.Text), "$($Release.Releases)\$Version\".Replace('$', '$$'), 'IgnoreCase')
}

# A service that does not stop in time is ended. One that starts at this moment cannot be stopped yet, so this asks again.
function Stop-ServiceProgram([string]$Name) {
    $id = (Get-ServiceEntry $Name).ProcessId
    $end = [DateTime]::UtcNow.AddSeconds(60)
    while ("$((Get-Service -Name $Name).Status)" -ne 'Stopped') {
        if ([DateTime]::UtcNow -gt $end) {
            "$Name did not stop within 60 seconds and was ended."
            $id = (Get-ServiceEntry $Name).ProcessId
            if ($id) { Stop-Process -Id $id -Force }
            break
        }
        try { Stop-Service -Name $Name -NoWait -ErrorAction Stop -WarningAction SilentlyContinue } catch { Write-Verbose "$_" }
        Start-Sleep -Milliseconds 500
    }
    # The service is "stopped" a moment before its process is gone, which still holds the port.
    if ($id) { Wait-Process -Id $id -Timeout 30 -ErrorAction SilentlyContinue }
}

function Get-ServiceApp([string]$Name, [string]$Path, [string]$Version, [string]$Address) {
    $release = Get-ServiceRelease $Path
    if (-not $release) { Stop-Check "$Name runs $Path`nThis needs a folder for each version, such as C:\Program Files\$Name\releases\1.0.0\MyApp.exe" }
    if (Test-MissingQuote $Path) { Stop-Check "The path of $Name has a space and no quotes, so Windows can start another program: $Path" }
    $new = Get-VersionPath (Get-ServiceProgram $Path) $release $Version
    if ((Test-Path -LiteralPath (Split-Path $new -Parent)) -and -not (Test-Path -LiteralPath $new -PathType Leaf)) { Stop-Check "There is no program $new" }
    $others = @((Get-Service -Name $Name).DependentServices | Where-Object { "$($_.Status)" -ne 'Stopped' })
    if ($others) { Stop-Check "These services need $Name. Stop them first: $($others.Name -join ', ')" }
    return @{
        Name = $Name; Old = $release.Version; Releases = $release.Releases; Path = $Path; Release = $release
        Plan = [pscustomobject]@{ Type = 'program'; HealthUrl = $Address }
        Stop = { param($App) Stop-ServiceProgram $App.Name }
        Set = {
            param($App, $To)
            $text = Get-VersionPath $App.Path $App.Release $To
            $result = Get-ServiceEntry $App.Name | Invoke-CimMethod -MethodName Change -Arguments @{ PathName = $text }
            if ($result.ReturnValue -ne 0) { throw "Windows did not accept the path $text (error $($result.ReturnValue) of Win32_Service.Change)" }
        }
        Start = { param($App) Start-Service -Name $App.Name }
        # Windows only writes down that a service stopped. .NET writes there why.
        Log = {
            param($App, $Since)
            $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2, 3; StartTime = $Since } -MaxEvents 5 -ErrorAction SilentlyContinue)
            if ($events) { "Errors in the event log since the update of $($App.Name) started, also of other programs:" }
            foreach ($entry in $events) { Format-SiteEvent $entry }
        }
    }
}

function Get-TaskApp([string]$Name, [string]$Start, [string]$Address) {
    $file = Resolve-Existing $Start 'file'
    return @{
        Name = $Name; Old = Get-StartVersion $file; Releases = Join-Path (Split-Path $file -Parent) 'releases'; File = $file
        Plan = [pscustomobject]@{ Type = 'program'; HealthUrl = $Address }
        Stop = { param($App) Stop-Program $App.Name $App.File }
        # Only while the program is stopped: cmd.exe reads the file line by line, and would go on in the wrong place.
        Set = {
            param($App, $To)
            $bytes = [IO.File]::ReadAllBytes($App.File)
            $encoding = Get-FileEncoding $bytes
            [IO.File]::WriteAllBytes($App.File, $encoding.GetBytes(($encoding.GetString($bytes) -replace '(?im)^(set VERSION=)[^\r\n]*', "`${1}$To")))
        }
        Start = { param($App) Start-Program $App.Name }
        Log = {
            param($App)
            $log = Get-ChildItem (Join-Path (Split-Path $App.File -Parent) 'logs') -Filter *.log -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
            if ($log) { "The last lines of $($log.FullName):"; Get-Content -LiteralPath $log.FullName -Tail 20 }
        }
    }
}

function Get-PoolState([string]$Pool) { return (Invoke-Tool $AppCmd @('list', 'apppool', "/name:$Pool", '/text:state')).Output }

function Get-SiteApp([string]$Name, [string]$Id, [string]$Address) {
    $folder = Invoke-AppCmd 'list', 'vdir', "/vdir.name:$Name/", '/text:physicalPath'
    if ($folder -notmatch '\A([A-Za-z]:\\.+\\releases)\\([^\\]+)\\?\z') {
        Stop-Check "The site $Name leads to $folder`nThis needs a folder for each version, such as C:\Program Files\$Name\releases\1.0.0"
    }
    $releases, $old = $Matches[1], $Matches[2]
    $pool = Invoke-AppCmd 'list', 'app', "/app.name:$Name/", '/text:applicationPool'
    $apps = @((Invoke-AppCmd 'list', 'app', "/apppool.name:$pool", '/text:app.name') -split '\r?\n' | Where-Object { $_ })
    if ($apps.Count -ne 1) { Stop-Check "The application pool $pool also runs others, which would stop too: $($apps -join ', '). Give $Name a pool of its own." }
    $url = [uri]$Address
    $bindings = (Invoke-AppCmd 'list', 'site', "/name:$Name", '/text:bindings') -split ','
    if (-not ($bindings -match "\A$($url.Scheme)/.*:$($url.Port):($([regex]::Escape($url.Host)))?\z")) {
        Stop-Check "The site $Name does not listen at $($url.GetLeftPart([UriPartial]::Authority)). Its bindings: $($bindings -join ', ')"
    }
    return @{
        Name = $Name; Old = $old; Releases = $releases; Pool = $pool
        Plan = [pscustomobject]@{
            Type = 'iis'; Name = $Name; Folder = $releases; SiteId = $Id; HostName = $url.Host; HealthUrl = $Address
            Certificate = [bool]($bindings -like 'https/*')
        }
        # Not only a recycle: the old version would go on answering until the new one is there, and hide that it does not come.
        Stop = {
            param($App)
            if ((Get-PoolState $App.Pool) -eq 'Started') { $null = Invoke-AppCmd 'stop', 'apppool', "/apppool.name:$($App.Pool)" }
            $end = [DateTime]::UtcNow.AddSeconds(120)
            while ((Get-PoolState $App.Pool) -ne 'Stopped') {
                if ([DateTime]::UtcNow -gt $end) { throw "the application pool $($App.Pool) did not stop within 120 seconds" }
                Start-Sleep -Milliseconds 500
            }
        }
        Set = { param($App, $To) $null = Invoke-AppCmd 'set', 'vdir', "/vdir.name:$($App.Name)/", "/physicalPath:$($App.Releases)\$To" }
        Start = { param($App) if ((Get-PoolState $App.Pool) -ne 'Started') { $null = Invoke-AppCmd 'start', 'apppool', "/apppool.name:$($App.Pool)" } }
        Log = { param($App, $Since) foreach ($entry in Get-SiteEvent $App.Plan 5 $Since) { Format-SiteEvent $entry } }
    }
}

# ---- What is the same for all of them

function Wait-Answer($Plan, [int]$Seconds) {
    $end = [DateTime]::UtcNow.AddSeconds($Seconds)
    do {
        Start-Sleep -Seconds 1
        $problem = Test-Answer $Plan
    } while ($problem -and [DateTime]::UtcNow -lt $end)
    return $problem
}

# Changes over from one version to another, and back when nobody answers. Returns the exit code.
function Invoke-Update($App, [string]$Version, [int]$Seconds) {
    $address = $App.Plan.HealthUrl
    $folder = Join-Path $App.Releases $Version
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { Stop-Check "There is no folder $folder. Copy the version there first." }
    if (-not (Get-ChildItem -LiteralPath $folder -Force | Select-Object -First 1)) { Stop-Check "The folder $folder is empty." }
    if ($App.Old -eq $Version) { Stop-Check "$($App.Name) runs $Version already." }
    Assert-FolderSafety $folder

    try { $lock = Open-Lock (Join-Path $App.Releases 'update.lock') } catch [IO.IOException] { Stop-Check "Another update of $($App.Name) is running." }

    $open = $false # an update that has begun and is not at its end
    $began = [DateTime]::Now
    try {
        Write-Host "$($App.Name): from $($App.Old) to $Version"
        try {
            $open = $true
            foreach ($line in & $App.Stop $App) { Write-Host $line }
            # Otherwise an answer would say nothing about the new version.
            if (-not (Test-Answer $App.Plan)) { throw "$address answers, although $($App.Name) is stopped. Does it belong to another program, or to one that was left over?" }
            $null = & $App.Set $App $Version
            $null = & $App.Start $App
            $problem = Wait-Answer $App.Plan $Seconds
            if ($problem) { throw "$problem (asked for $Seconds seconds)" }
            $open = $false
        } catch { Write-Host "ERROR: The change to $Version failed: $($_.Exception.Message)" }
    } finally {
        # Also after Ctrl+C
        try {
            if ($open) {
                try {
                    try { & $App.Log $App $began | ForEach-Object { Write-Host "  $_" } } catch { Write-Host "Its log could not be read: $($_.Exception.Message)" }
                    Write-Host "Putting $($App.Old) back ..."
                } finally {
                    # In a "finally", and without a word until the end: when nobody reads the output any more, as after
                    # "| Select-Object -First 5", Write-Host ends everything around it, and no "catch" gets that.
                    # Each step on its own: the old version has to come back also when the broken one could not be stopped.
                    $failed = @(foreach ($step in 'Stop', 'Set', 'Start') {
                            try { $null = & $App[$step] $App $App.Old } catch { "ERROR: $($_.Exception.Message)" }
                        })
                    $problem = Wait-Answer $App.Plan $Seconds
                    $global:LASTEXITCODE = 1 # for a caller that has cut the output: "exit" is never reached then
                    foreach ($line in $failed) { Write-Host $line }
                    if ($problem) { Write-Host "ERROR: $($App.Old) was started again, but does not work either: $problem" }
                    elseif ($failed) { Write-Host "ERROR: $($App.Old) did not come back completely. $address answers, but that can be $Version." }
                    else { Write-Host "$($App.Old) runs again." }
                }
            }
        } finally { $lock.Dispose() }
    }
    if ($open) { return 1 }
    Write-Host "$($App.Name) $Version runs."
    Write-Host "To go back: $(Get-CommandText 'update.ps1') $($App.Name) $($App.Old) $address"
    return 0
}

# ---- The script starts here

$code = 2
try {
    Assert-AppName $Name
    if (-not (Test-Version $Version)) { Stop-Check "'$Version' is not a version such as 1.4.0" }
    $url = $null
    if (-not [uri]::TryCreate($Address, [UriKind]::Absolute, [ref]$url) -or 'http', 'https' -notcontains $url.Scheme) {
        Stop-Check "'$Address' is not an address such as http://127.0.0.1:8080/health"
    }
    if ($Seconds -lt 1 -or $Seconds -gt 9999) { Stop-Check "$Seconds is not a number of seconds between 1 and 9999." }
    Assert-Administrator
    Assert-ByHand $Name "update $Name VERSION"
    $found = Find-App $Name
    $app = switch ($found.Kind) {
        'service' { Get-ServiceApp $Name $found.Service.PathName $Version $Address }
        'site' { Get-SiteApp $Name $found.SiteId $Address }
        'task' { Get-TaskApp $Name $found.Start $Address }
    }
    $code = Invoke-Update $app $Version $Seconds
} catch { Write-Host "ERROR: $($_.Exception.Message)" }
exit $code
