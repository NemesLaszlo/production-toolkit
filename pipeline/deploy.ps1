#Requires -RunAsAdministrator
# Puts another version of one service into operation. For a pipeline that may do this and nothing else: it can only choose
# the version. How to set it up: docs/production/windows.md, "Update from a pipeline"
#
# Copy this file next to service.conf and change the defaults of the parameters Before and Toolkit.
# Usage, as administrator:  .\deploy.ps1 1.4.0
[CmdletBinding()]
param(
    # When SSH starts this script as the only allowed command, this variable holds what the other side has asked for.
    [string]$Version = $env:SSH_ORIGINAL_COMMAND,
    # What stands in front of the version, in service.conf or compose.yaml. For an image: ghcr.io/me/my-app:
    [string]$Before = 'releases/',
    [string]$Toolkit = 'C:\Program Files\ServiceToolkit',
    # The script starts itself with this, see below.
    [switch]$Worker
)
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

if ($Version -notmatch '\A[0-9]+\.[0-9]+\.[0-9]+\z') {
    Write-Host "ERROR: '$Version' is not a version such as 1.4.0"
    exit 2
}
$exe = (Get-Process -Id $PID).Path
$log = Join-Path $PSScriptRoot 'deploy.log'

# When a connection is lost, the SSH server of Windows ends everything that runs in it, and an update would stay half done.
# So a second process, which Windows starts outside of the connection, does the work. This one only shows its log.
if (-not $Worker) {
    # The other process keeps the file open while it works.
    try { [System.IO.File]::Delete($log) } catch [System.IO.IOException] {
        Write-Host 'ERROR: another deployment runs at the moment'
        exit 2
    }
    # A backslash in front of a quote has to be doubled.
    $values = foreach ($value in $exe, $PSCommandPath, $Version, $Before, $Toolkit) { '"' + ($value -replace '(\\+)$', '$1$1') + '"' }
    $line = '{0} -NoProfile -NonInteractive -ExecutionPolicy Bypass -File {1} -Version {2} -Before {3} -Toolkit {4} -Worker' -f $values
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
$old = @{}
$code = 2
try {
    foreach ($file in 'service.conf', 'compose.yaml' | ForEach-Object { Join-Path $PSScriptRoot $_ } | Where-Object { Test-Path $_ }) {
        $old[$file] = [System.IO.File]::ReadAllText($file)
    }
    # Every place needs a plain version. In v1.4.0, 1.4 or 1.4.0@sha256:... nothing or only a part would be replaced, and the
    # old version would be installed again without an error.
    $pattern = "($([regex]::Escape($Before)))[0-9]+\.[0-9]+\.[0-9]+(?![\w.+@-])"
    $places = @($old.Values | ForEach-Object { $_ -split '\r?\n' } | Where-Object { $_ -notmatch '^\s*#' -and $_.Contains($Before) })
    if (-not $places) { throw "'$Before' is not in $(@($old.Keys) -join ', '). Correct the parameter Before." }
    if (@($places | Where-Object { [regex]::Replace($_, $pattern, '').Contains($Before) })) {
        throw "Behind '$Before' there has to be a version such as 1.4.0 and nothing else, in every place. Correct $(@($old.Keys) -join ', ')"
    }
    $code = 1
    foreach ($file in @($old.Keys)) { [System.IO.File]::WriteAllText($file, [regex]::Replace($old[$file], $pattern, "`${1}$Version")) }
    # An error text of the installer belongs into the log and must not end this script.
    $ErrorActionPreference = 'Continue'
    & $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$Toolkit\windows\install.ps1" -Config "$PSScriptRoot\service.conf" 2>&1 |
        ForEach-Object { $writer.WriteLine("$_") }
    $code = $LASTEXITCODE
} catch {
    $writer.WriteLine("ERROR: $($_.Exception.Message)")
} finally {
    # The previous version runs, so the files name it again.
    if ($code -ne 0) { foreach ($file in @($old.Keys)) { [System.IO.File]::WriteAllText($file, $old[$file]) } }
    $writer.WriteLine("Deployment $PID ended with exit code $code")
    $writer.Dispose()
}
exit $code
