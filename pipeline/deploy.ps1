# Puts another version of one service into operation. For a pipeline that may do this and nothing else: it can only choose
# the version. How to set it up: docs/production/windows.md, "Update from a pipeline"
#
# Copy this file next to service.conf and change the defaults of the two parameters below.
# Usage, as administrator:  .\deploy.ps1 1.4.0
[CmdletBinding()]
param(
    # When SSH starts this script as the only allowed command, this variable holds what the other side has asked for.
    [string]$Version = $env:SSH_ORIGINAL_COMMAND,
    # What stands in front of the version, in service.conf or compose.yaml. For an image: ghcr.io/me/my-app:
    [string]$Before = 'releases/',
    [string]$Toolkit = 'C:\Program Files\ServiceToolkit'
)
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

if ($Version -notmatch '\A[0-9]+\.[0-9]+\.[0-9]+\z') {
    Write-Host "ERROR: '$Version' is not a version such as 1.4.0"
    exit 2
}
$files = @('service.conf', 'compose.yaml' | ForEach-Object { Join-Path $PSScriptRoot $_ } | Where-Object { Test-Path $_ })
$old = @{}
foreach ($file in $files) { $old[$file] = [System.IO.File]::ReadAllText($file) }
if (-not @($old.Values | Where-Object { $_.Contains($Before) })) {
    Write-Host "ERROR: '$Before' is not in $($files -join ', '). Correct the parameter Before."
    exit 2
}
$code = 1
try {
    foreach ($file in $files) {
        $text = [regex]::Replace($old[$file], "($([regex]::Escape($Before)))[0-9]+\.[0-9]+\.[0-9]+", "`${1}$Version")
        [System.IO.File]::WriteAllText($file, $text)
    }
    & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$Toolkit\windows\install.ps1" -Config "$PSScriptRoot\service.conf"
    $code = $LASTEXITCODE
} finally {
    # The previous version runs, so the files name it again.
    if ($code -ne 0) { foreach ($file in $files) { [System.IO.File]::WriteAllText($file, $old[$file]) } }
}
exit $code
