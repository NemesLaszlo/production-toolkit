<#
.SYNOPSIS
Leads a site in IIS to another version, and goes back when it does not answer.

.DESCRIPTION
Run it as an administrator. Copy the new version into its own folder below "releases" first. This stops the application pool, leads the
site to the new folder, starts the pool, and asks the address until it answers. Otherwise the old version comes back. Visitors get
the error 503 for some seconds. Guide: docs/by-hand/iis.md

Exit codes: 0 = the version runs, 1 = it did not and the old one is back, 2 = nothing was changed.

.PARAMETER Name
The name of the site.

.PARAMETER Version
The name of the folder below "releases".

.PARAMETER Address
An address of the site that answers without an error, and without a sign-in. This server is asked, whatever DNS says about the name.

.PARAMETER Seconds
How long it may take until it answers.

.EXAMPLE
.\by-hand\windows\update-site.ps1 my-app 1.1.0 https://app.example.com/health
#>
[CmdletBinding()]
param([string]$Name, [string]$Version, [string]$Address, [int]$Seconds = 60)

. (Join-Path $PSScriptRoot 'shared.ps1')

$code = 2
try {
    Assert-Update $Name $Version $Address $Seconds
    if (-not (Test-Path -LiteralPath $AppCmd)) { Stop-Check 'IIS is not installed.' }
    # appcmd.exe ends with an error when it finds nothing.
    $id = (Invoke-Tool $AppCmd @('list', 'site', "/name:$Name", '/text:id')).Output
    if (-not $id) { Stop-Check "There is no site $Name." }
    Assert-ByHand $Name
    $folder = Invoke-AppCmd 'list', 'vdir', "/vdir.name:$Name/", '/text:physicalPath'
    if ($folder -notmatch '\A([A-Za-z]:\\.+\\releases)\\([^\\]+)\\?\z') {
        Stop-Check "The site $Name leads to $folder`nThis needs a folder for each version, such as C:\Program Files\$Name\releases\1.0.0"
    }
    $releases = $Matches[1]
    $old = $Matches[2]
    $pool = Invoke-AppCmd 'list', 'app', "/app.name:$Name/", '/text:applicationPool'
    $apps = @((Invoke-AppCmd 'list', 'app', "/apppool.name:$pool", '/text:app.name') -split '\r?\n' | Where-Object { $_ })
    if ($apps.Count -ne 1) { Stop-Check "The application pool $pool also runs others, which would stop too: $($apps -join ', '). Give $Name a pool of its own." }
    $url = [uri]$Address
    $bindings = (Invoke-AppCmd 'list', 'site', "/name:$Name", '/text:bindings') -split ','
    if (-not ($bindings -match "\A$($url.Scheme)/.*:$($url.Port):($([regex]::Escape($url.Host)))?\z")) {
        Stop-Check "The site $Name does not listen at $($url.GetLeftPart([UriPartial]::Authority)). Its bindings: $($bindings -join ', ')"
    }

    $plan = [pscustomobject]@{
        Type = 'iis'; Name = $Name; Folder = $releases; SiteId = $id; HostName = $url.Host; HealthUrl = $Address
        Certificate = [bool]($bindings -like 'https/*')
    }
    $getState = { (Invoke-Tool $AppCmd @('list', 'apppool', "/name:$pool", '/text:state')).Output }
    $app = [pscustomobject]@{
        Name = $Name
        Old = $old
        Releases = $releases
        # Not only a recycle: the old version would go on answering until the new one is there, and hide that it does not come.
        Stop = {
            if ((& $getState) -eq 'Started') { $null = Invoke-AppCmd 'stop', 'apppool', "/apppool.name:$pool" }
            $end = [DateTime]::UtcNow.AddSeconds(120)
            while ((& $getState) -ne 'Stopped') {
                if ([DateTime]::UtcNow -gt $end) { throw "the application pool $pool did not stop within 120 seconds" }
                Start-Sleep -Milliseconds 500
            }
        }
        Set = {
            param($To)
            $null = Invoke-AppCmd 'set', 'vdir', "/vdir.name:$Name/", "/physicalPath:$releases\$To"
        }
        Start = { if ((& $getState) -ne 'Started') { $null = Invoke-AppCmd 'start', 'apppool', "/apppool.name:$pool" } }
        Ask = { Test-Answer $plan }
        Log = { param($Since) foreach ($entry in Get-SiteEvent $plan 5 $Since) { Format-SiteEvent $entry } }
    }
    $code = Invoke-Update $app $Version $Address $Seconds (Get-CommandText 'update-site.ps1')
} catch { Write-Host "ERROR: $($_.Exception.Message)" }
exit $code
