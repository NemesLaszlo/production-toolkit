<#
.SYNOPSIS
Stops a program that register-task.ps1 has set up, until somebody starts it again.

.DESCRIPTION
Run it as an administrator. It switches the task off, because it would start again within a minute, and then ends the program with
everything that it has started. The program gets no time to finish its work. Guide: docs/by-hand/windows-service.md

Exit codes: 0 = it is stopped, 1 = it could not be stopped, 2 = nothing was changed.

.PARAMETER Name
The name of the task.

.EXAMPLE
.\by-hand\windows\stop-task.ps1 my-app
#>
[CmdletBinding()]
param([string]$Name)

. (Join-Path $PSScriptRoot 'shared.ps1')

$code = 2
try {
    Assert-AppName $Name
    Assert-Administrator
    $file = Get-StartFile $Name
    if (-not $file) { Stop-Check "There is no task $Name." }
    $code = 1
    Stop-Program $Name $file
    $code = 0
    Write-Host "$Name is stopped, also after a restart of the server. To start it: Enable-ScheduledTask $Name; Start-ScheduledTask $Name"
} catch { Write-Host "ERROR: $($_.Exception.Message)" }
exit $code
