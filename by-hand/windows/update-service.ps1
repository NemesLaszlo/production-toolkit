<#
.SYNOPSIS
Starts another version of a Windows service, and goes back when it does not answer.

.DESCRIPTION
Run it as an administrator. Copy the new version into its own folder below "releases" first. This stops the service, puts the new
folder into the path of its program, starts it, and asks the address until it answers. Otherwise the old version comes back.
Everything else about the service stays as it is. Guide: docs/by-hand/windows-service.md

Exit codes: 0 = the version runs, 1 = it did not and the old one is back, 2 = nothing was changed.

.PARAMETER Name
The name of the service.

.PARAMETER Version
The name of the folder below "releases".

.PARAMETER Address
An address that answers without an error, and without a sign-in, when the service works.

.PARAMETER Seconds
How long it may take until it answers.

.EXAMPLE
.\by-hand\windows\update-service.ps1 my-app 1.1.0 http://127.0.0.1:8080/health
#>
[CmdletBinding()]
param([string]$Name, [string]$Version, [string]$Address, [int]$Seconds = 60)

. (Join-Path $PSScriptRoot 'shared.ps1')

function Get-ServiceEntry([string]$Name) { return Get-CimInstance Win32_Service -Filter "Name='$Name'" }

# A service that does not stop in time is ended. One that starts at this moment cannot be stopped yet, so this asks again.
function Stop-App([string]$Name) {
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

$code = 2
try {
    Assert-Update $Name $Version $Address $Seconds
    $service = Get-ServiceEntry $Name
    if (-not $service) { Stop-Check "There is no service $Name." }
    Assert-ByHand $Name
    $path = $service.PathName
    $release = Get-ServiceRelease $path
    if (-not $release) { Stop-Check "$Name runs $path`nThis needs a folder for each version, such as C:\Program Files\$Name\releases\1.0.0\MyApp.exe" }
    if (Test-MissingQuote $path) { Stop-Check "The path of $Name has a space and no quotes, so Windows can start another program: $path" }
    $getPath = { param($Text, $To) [regex]::Replace($Text, [regex]::Escape($release.Text), "$($release.Releases)\$To\".Replace('$', '$$'), 'IgnoreCase') }
    $new = & $getPath (Get-ServiceProgram $path) $Version
    if ((Test-Path -LiteralPath (Split-Path $new -Parent)) -and -not (Test-Path -LiteralPath $new -PathType Leaf)) { Stop-Check "There is no program $new" }
    $others = @((Get-Service -Name $Name).DependentServices | Where-Object { "$($_.Status)" -ne 'Stopped' })
    if ($others) { Stop-Check "These services need $Name. Stop them first: $($others.Name -join ', ')" }

    $plan = [pscustomobject]@{ Type = 'program'; HealthUrl = $Address }
    $app = [pscustomobject]@{
        Name = $Name
        Old = $release.Version
        Releases = $release.Releases
        Stop = { Stop-App $Name }
        Set = {
            param($To)
            $text = & $getPath $path $To
            $result = Get-ServiceEntry $Name | Invoke-CimMethod -MethodName Change -Arguments @{ PathName = $text }
            if ($result.ReturnValue -ne 0) { throw "Windows did not accept the path $text (error $($result.ReturnValue) of Win32_Service.Change)" }
        }
        Start = { Start-Service -Name $Name }
        Ask = { Test-Answer $plan }
        # Windows only writes down that a service stopped. .NET writes there why.
        Log = {
            param($Since)
            $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2, 3; StartTime = $Since } -MaxEvents 5 -ErrorAction SilentlyContinue)
            if ($events) { 'Errors in the event log since the start of this update, also of other programs:' }
            foreach ($entry in $events) { Format-SiteEvent $entry }
        }
    }
    $code = Invoke-Update $app $Version $Address $Seconds (Get-CommandText 'update-service.ps1')
} catch { Write-Host "ERROR: $($_.Exception.Message)" }
exit $code
