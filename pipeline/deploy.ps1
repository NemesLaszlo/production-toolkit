# Puts another version of one service into operation. For a pipeline that may do this and nothing else: it can only choose
# the version. How to set it up: docs/production/windows.md, "Update from a pipeline"
#
# Copy this file next to service.conf and change the defaults of the two parameters below.
# Usage, as administrator:  .\deploy.ps1 1.4.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9]+\.[0-9]+\.[0-9]+$')][string]$Version,
    # What stands in front of the version, in service.conf or compose.yaml. For an image: ghcr.io/me/my-app:
    [string]$Before = 'releases/',
    [string]$Toolkit = 'C:\Program Files\ServiceToolkit'
)
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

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
