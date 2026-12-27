<#
.SYNOPSIS
Gives an application in IIS a setting or a password, as an environment variable of its application pool.

.DESCRIPTION
Run it as an administrator. Without -Value, it asks for the value and shows nothing of it, so that a password is neither on the
screen nor in the history of PowerShell. Run it again to change the value. IIS then starts the application again.
Guide: docs/by-hand/iis.md

Exit codes: 0 = done, 1 = IIS did not accept it, 2 = nothing was changed.

.PARAMETER Pool
The name of the application pool.

.PARAMETER Name
The name of the variable. ASP.NET Core reads __ as : so that ConnectionStrings__Default is ConnectionStrings:Default

.PARAMETER Value
The value, when it is no secret.

.PARAMETER FromEnvironment
Takes the value from the variable PTK_VALUE of this session, for a script that knows a secret.

.EXAMPLE
.\by-hand\windows\set-pool-variable.ps1 my-app Data__Folder 'C:\Program Files\my-app\data'

.EXAMPLE
.\by-hand\windows\set-pool-variable.ps1 my-app ConnectionStrings__Default
#>
[CmdletBinding()]
param([string]$Pool, [string]$Name, [string]$Value, [switch]$FromEnvironment)

. (Join-Path $PSScriptRoot 'shared.ps1')

$code = 2
try {
    Assert-AppName $Pool
    if ($Name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_.:-]{0,254}\z') { Stop-Check "'$Name' is not the name of a variable, such as ConnectionStrings__Default" }
    Assert-Administrator
    $library = Join-Path $env:SystemRoot 'System32\inetsrv\Microsoft.Web.Administration.dll'
    if (-not (Test-Path -LiteralPath $library)) { Stop-Check 'IIS is not installed.' }
    if (-not (Invoke-Tool $AppCmd @('list', 'apppool', "/name:$Pool")).Output) { Stop-Check "There is no application pool $Pool." }
    Assert-ByHand $Pool
    if ($FromEnvironment) { $Value = $env:PTK_VALUE }
    elseif (-not $PSBoundParameters.ContainsKey('Value')) {
        $Value = (New-Object Net.NetworkCredential '', (Read-Host "Value of $Name" -AsSecureString)).Password
    }
    if (-not $Value) { Stop-Check "$Name got no value." }

    $code = 1
    if ($PSVersionTable.PSVersion.Major -ne 5) {
        # PowerShell 7 does not load the library of IIS reliably. Not as an argument, because every user can see those of a process.
        $result = Invoke-Tool $PowerShellExe @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, $Pool, $Name, '-FromEnvironment') @{
            PTK_VALUE = $Value; PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
        }
        Write-Host "$($result.Output) $($result.Error)".Trim()
        $code = $result.Code
    } else {
        Add-Type -Path $library
        $iis = New-Object Microsoft.Web.Administration.ServerManager
        $variables = $iis.ApplicationPools[$Pool].GetCollection('environmentVariables')
        $entry = $variables | Where-Object { $_['name'] -eq $Name }
        if ($entry) { $entry['value'] = $Value } else {
            $entry = $variables.CreateElement('add')
            $entry['name'] = $Name
            $entry['value'] = $Value
            $null = $variables.Add($entry)
        }
        $iis.CommitChanges()
        $code = 0
        Write-Host "$Name is set for the application pool $Pool."
    }
} catch { Write-Host "ERROR: $($_.Exception.Message)" }
exit $code
