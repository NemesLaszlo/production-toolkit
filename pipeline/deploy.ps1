#Requires -RunAsAdministrator
# Puts another version of one service into operation. For a pipeline that may do this and nothing else: it can only choose
# the version. How to set it up: docs/production/windows.md, "Update from a pipeline"
#
# Copy this file next to service.conf and look at the defaults of the parameters Before and Toolkit.
# Usage, as administrator:  .\deploy.ps1 1.4.0
[CmdletBinding()]
param(
    # When SSH starts this script as the only allowed command, this variable holds what the other side has asked for.
    [string]$Version = $env:SSH_ORIGINAL_COMMAND,
    # Empty: the version of the image, or the folder below releases/ that the program or the site runs from. A text, such as
    # ghcr.io/me/my-app: or releases/, stands in front of the version, and counts in every line of service.conf and compose.yaml.
    # A Compose file with several images needs it.
    [string]$Before = '',
    [string]$Toolkit = 'C:\Program Files\ToolkitScripts',
    # The script starts itself with this, see below.
    [switch]$Worker
)
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

# The same rule as in update.ps1. It is here too, because the version ends up in a command line below. "latest" has no digit.
if ($Version -cnotmatch '\A(?=[^0-9]*[0-9])[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z') {
    Write-Host "ERROR: '$Version' is not a version such as 1.4.0"
    exit 2
}
$exe = (Get-Process -Id $PID).Path
$log = Join-Path $PSScriptRoot 'deploy.log'

# When a connection is lost, the SSH server of Windows ends everything that runs in it, and an update would stay half done.
# So a second process, which Windows starts outside of the connection, does the work. This one only shows its log.
if (-not $Worker) {
    if (-not (Test-Path -LiteralPath "$Toolkit\windows\update.ps1")) {
        Write-Host "ERROR: $Toolkit\windows\update.ps1 does not exist. Correct the parameter Toolkit in $PSCommandPath"
        exit 2
    }
    # The other process keeps the file open while it works.
    try { [System.IO.File]::Delete($log) } catch [System.IO.IOException] {
        Write-Host 'ERROR: another deployment runs at the moment'
        exit 2
    }
    # A backslash in front of a quote has to be doubled.
    $values = foreach ($value in $exe, $PSCommandPath, $Version, $Toolkit, $Before) { '"' + ($value -replace '(\\+)$', '$1$1') + '"' }
    $line = '{0} -NoProfile -NonInteractive -ExecutionPolicy Bypass -File {1} -Version {2} -Toolkit {3} -Worker' -f $values
    if ($Before) { $line += " -Before $($values[4])" }
    $started = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $line; CurrentDirectory = $PSScriptRoot }
    if ($started.ReturnValue -ne 0) {
        Write-Host "ERROR: Windows could not start the deployment (error $($started.ReturnValue))"
        exit 2
    }
    $output = ''
    do {
        $running = Get-Process -Id $started.ProcessId -ErrorAction SilentlyContinue
        if ($running) { Start-Sleep -Milliseconds 500 }
        if (Test-Path -LiteralPath $log) {
            $reader = New-Object System.IO.StreamReader([System.IO.File]::Open($log, 'Open', 'Read', 'ReadWrite, Delete'))
            $text = $reader.ReadToEnd()
            $reader.Dispose()
            if ($text.Length -gt $output.Length) { [Console]::Out.Write($text.Substring($output.Length)) }
            $output = $text
        }
    } while ($running)
    if ($output -match "Deployment $($started.ProcessId) ended with exit code (-?[0-9]+)") { exit [int]$Matches[1] }
    Write-Host 'ERROR: the deployment ended without a result. Perhaps another one started at the same moment. Look at the service before you try again.'
    exit 1
}

# Nobody else can write to the file, so a second deployment stops here.
try { $stream = [System.IO.File]::Open($log, 'Create', 'Write', 'Read') } catch { exit 2 }
$writer = New-Object System.IO.StreamWriter($stream)
$writer.AutoFlush = $true
$code = 1
try {
    $arguments = @('-Config', "$PSScriptRoot\service.conf", '-Version', $Version)
    if ($Before) { $arguments += '-Before', $Before }
    # An error text of the installer belongs into the log and must not end this script.
    $ErrorActionPreference = 'Continue'
    # update.ps1 changes the files, and brings the old ones back when the installation fails.
    & $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$Toolkit\windows\update.ps1" @arguments 2>&1 | ForEach-Object { $writer.WriteLine("$_") }
    $code = $LASTEXITCODE
} catch {
    $writer.WriteLine("ERROR: $($_.Exception.Message)")
} finally {
    $writer.WriteLine("Deployment $PID ended with exit code $code")
    $writer.Dispose()
}
exit $code
