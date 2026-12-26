<#
.SYNOPSIS
Starts another version of a program that register-task.ps1 has set up, and goes back when it does not answer.

.DESCRIPTION
Run it as an administrator. Copy the new version into its own folder below "releases" first. This stops the program, writes the
version into start.cmd, starts it, and asks the address until it answers. Otherwise the old version comes back.
Guide: docs/by-hand/windows-service.md

Exit codes: 0 = the version runs, 1 = it did not and the old one is back, 2 = nothing was changed.

.PARAMETER Name
The name of the task.

.PARAMETER Version
The name of the folder below "releases".

.PARAMETER Address
An address that answers without an error, and without a sign-in, when the program works.

.PARAMETER Seconds
How long it may take until it answers.

.EXAMPLE
.\by-hand\windows\update-task.ps1 my-app 1.1.0 http://127.0.0.1:8080/health
#>
[CmdletBinding()]
param([string]$Name, [string]$Version, [string]$Address, [int]$Seconds = 60)

. (Join-Path $PSScriptRoot 'shared.ps1')

$code = 2
try {
    Assert-Update $Name $Version $Address $Seconds
    $file = Get-StartFile $Name
    if (-not $file) { Stop-Check "There is no task $Name. Create it with register-task.ps1" }
    $file = Resolve-Existing $file 'file'
    $base = Split-Path $file -Parent
    $plan = [pscustomobject]@{ Type = 'program'; HealthUrl = $Address }
    $app = [pscustomobject]@{
        Name = $Name
        Old = Get-StartVersion $file
        Releases = Join-Path $base 'releases'
        Stop = { Stop-Program $Name $file }
        # Only while the program is stopped: cmd.exe reads the file line by line, and would go on in the wrong place.
        Set = {
            param($To)
            $bytes = [System.IO.File]::ReadAllBytes($file)
            $encoding = Get-FileEncoding $bytes
            [System.IO.File]::WriteAllBytes($file, $encoding.GetBytes(($encoding.GetString($bytes) -replace '(?im)^(set VERSION=)[^\r\n]*', "`${1}$To")))
        }
        Start = { Start-Program $Name }
        Ask = { Test-Answer $plan }
        Log = {
            $log = Get-ChildItem (Join-Path $base 'logs') -Filter *.log -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
            if ($log) { "The last lines of $($log.FullName):"; Get-Content -LiteralPath $log.FullName -Tail 20 }
        }
    }
    $code = Invoke-Update $app $Version $Address $Seconds (Get-CommandText 'update-task.ps1')
} catch { Write-Host "ERROR: $($_.Exception.Message)" }
exit $code
