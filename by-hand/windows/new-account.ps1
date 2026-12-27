<#
.SYNOPSIS
Creates an account that runs one program, so that no other program can read its files and passwords.

.DESCRIPTION
Run it as an administrator. The account belongs to this server and is in no group. Its password is random, and nobody ever sees it:
register-task.ps1 gives it a new one and hands that to Task Scheduler. The account gets one right, "Log on as a batch job", which a
scheduled task needs. Run it again to give it this right again: an account that is there keeps everything else.

A domain controller has no accounts of its own. There, and best everywhere in a domain, take a managed account:
docs/production/windows.md#4-the-application-and-its-account
Guide: docs/by-hand/windows-service.md

Exit codes: 0 = done, 1 = Windows did not accept it, 2 = nothing was changed.

.PARAMETER Name
The name of the account. Take the name of the application. Windows allows 20 characters.

.EXAMPLE
.\by-hand\windows\new-account.ps1 my-app
#>
[CmdletBinding()]
param([string]$Name)

. (Join-Path $PSScriptRoot 'shared.ps1')

$code = 2
try {
    Assert-AppName $Name
    if ($Name.Length -gt 20 -or $Name.EndsWith('.')) { Stop-Check "Windows allows 20 characters in the name of an account, and no dot at its end: '$Name'. Take a shorter one. It does not have to be the name of the task." }
    Assert-Administrator
    # 4 and 5 are the two kinds of a domain controller.
    if ((Get-CimInstance Win32_ComputerSystem).DomainRole -ge 4) {
        Stop-Check 'This is a domain controller, which has no accounts of its own. Take a managed account: docs/production/windows.md#4-the-application-and-its-account'
    }
    $user = Get-LocalUser -Name $Name -ErrorAction SilentlyContinue
    if ($user -and $user.Description -cne $AccountMarker) { Stop-Check "There is an account $Name on this server already, and this script did not create it. Take another name." }
    $code = 1
    if (-not $user) { New-ProgramAccount $Name $AccountMarker }
    $account = "$env:COMPUTERNAME\$Name"
    Set-BatchRight (Get-AccountSid $account) $true
    $code = 0
    Write-Host "The account $account $(if ($user) { 'is there already' } else { 'was created' }). It can run a scheduled task, and nobody knows its password."
} catch { Write-Host "ERROR: $($_.Exception.Message)" }
exit $code
