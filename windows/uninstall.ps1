<#
.SYNOPSIS
Removes a service, a scheduled job or a site in IIS that install.ps1 created.

.DESCRIPTION
Run it as an administrator. Data is never deleted: volumes, data folders and images stay, and the script prints the
commands that remove them. The log files of the toolkit are deleted with it.

.PARAMETER Name
The name of the service. Without it, the script reads NAME from the configuration file.

.PARAMETER Config
The configuration file. The default is service.conf in the current folder.
#>
[CmdletBinding()]
param([string]$Name, [string]$Config = 'service.conf')

. (Join-Path $PSScriptRoot 'lib.ps1')
. (Join-Path $PSScriptRoot 'config.ps1')

$lock = $null
try {
    if (-not $Name) { $Name = (Read-ServiceConfig $Config).NAME }
    if ($Name -cnotmatch '^[a-z][a-z0-9-]{0,30}$') { Stop-Check "'$Name' is not the name of a service of this toolkit." }
    if (-not (Test-Administrator)) { Stop-Check 'This needs administrator rights. Open PowerShell with "Run as administrator".' }
    $plan = Get-InstalledPlan $Name
    if (-not $plan -and (Get-Service -Name $Name -ErrorAction SilentlyContinue)) {
        Stop-Check "The service $Name was not created by this toolkit, so it is left alone."
    }
    if ($plan) {
        $lock = Lock-Service $Name
        if (-not $lock) { Stop-Check "An installation of $Name runs at the moment. Try again when it is done." }
    }
} catch [System.InvalidOperationException] {
    Write-Host "ERROR: $($_.Exception.Message)"
    exit 2
}
if (-not $plan) {
    Write-Host "$Name is not installed."
    exit 0
}

try {
    # Only a running container still knows its volumes. After the stop it is gone.
    $volumes = @()
    if ($plan.Type -eq 'docker') {
        foreach ($id in @(Get-OwnContainer $plan)) {
            $mounts = Invoke-Tool $plan.Program @('container', 'inspect', '--format', '{{range .Mounts}}{{if eq .Type `volume`}}{{println .Name}}{{end}}{{end}}', $id) (Get-DockerEnvironment $plan)
            $volumes += $mounts.Output -split '\s+' | Where-Object { $_ }
        }
    } elseif ($plan.Type -eq 'compose') {
        $list = Invoke-Tool $plan.Program @('volume', 'ls', '--quiet', '--filter', "label=com.docker.compose.project=$Name") (Get-DockerEnvironment $plan)
        $volumes += $list.Output -split '\s+' | Where-Object { $_ }
    }

    Write-Host "Stopping $Name"
    try { Stop-Installed $plan } catch { Write-Warning "It did not stop properly: $($_.Exception.Message)" }
    try {
        if ($plan.Type -eq 'iis') { Remove-Site $Name }
        elseif ($plan.Native) {
            $result = Invoke-Tool (Join-Path $env:SystemRoot 'System32\sc.exe') @('delete', $Name)
            if ($result.Code -ne 0) { throw "sc.exe: $($result.Output)" }
        } elseif (Get-ServiceTask $Name) {
            Unregister-ScheduledTask -TaskPath $PtkTaskPath -TaskName $Name -Confirm:$false
        }
    } catch {
        # Its folder stays, because the next try needs what is in there.
        Write-Host "ERROR: $Name was not removed completely: $($_.Exception.Message)"
        Write-Host "  Try it again with: $ToolkitCommand uninstall $Name"
        Write-History $plan 'not removed completely'
        exit 1
    }
    Remove-InstallFolder $Name
    Write-History $plan 'removed'

    Write-Host "$Name was removed. Its data was not deleted. When you are sure, delete what is left with:"
    foreach ($path in $plan.WritablePaths) { Write-Host "  Remove-Item -Recurse `"$path`"" }
    if ($volumes) { Write-Host "  docker volume rm $($volumes -join ' ')" }
    if ($plan.Image) { Write-Host "  docker rmi $($plan.Image)" }
    if (Test-Path -LiteralPath (Get-InstallFolder $Name)) {
        Write-Host "ERROR: $Name no longer runs, but its folder is still there. Close the programs that use it, and delete it: $(Get-InstallFolder $Name)"
        exit 1
    }
    exit 0
} finally {
    # The PowerShell window goes on after this script, and would keep the lock.
    $lock.Dispose()
}
