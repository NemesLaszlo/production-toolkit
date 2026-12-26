<#
.SYNOPSIS
Puts another version of a service into operation.

.DESCRIPTION
Run it as an administrator. It writes the version into service.conf, or into the Compose file, and installs. When that does not
work, the files name the old version again, which install.ps1 has put back. To go back later, name the old version. The data
does not go back with it.

Exit codes: 0 = done, 1 = the new version did not come up, 2 = a check failed and nothing was changed.

.PARAMETER Config
The configuration file. The default is service.conf in the current folder.

.PARAMETER Version
Letters, digits, dots, underscores and hyphens, with at least one digit: 1.4.0, v1.4.0, 1355, 2026.12.1-rc.1

.PARAMETER Image
For a Compose file with several images: the one that gets the new version, such as ghcr.io/me/my-app

.PARAMETER Before
Another text in front of the version. It counts as it is, in every line that is no comment. Without it, that is the image, or
releases/ for a program and for IIS, and only the lines count that say what runs.

.PARAMETER Credential
Name and password of the account in ACCOUNT, as for install.ps1.

.EXAMPLE
.\windows\update.ps1 -Config 'C:\Program Files\my-app\service.conf' -Version 1.4.0
#>
[CmdletBinding()]
param(
    [string]$Config = 'service.conf',
    [string]$Version,
    [string]$Before,
    [string]$Image,
    [pscredential]$Credential
)

. (Join-Path $PSScriptRoot 'lib.ps1')
. (Join-Path $PSScriptRoot 'config.ps1')

$bytes = @{}
$changed = @()
$code = 2
$lock = $busy = $null
try {
    if (-not (Test-Version $Version)) { Stop-Check "'$Version' is not a version such as 1.4.0" }
    if (-not (Test-Administrator)) { Stop-Check 'This needs administrator rights. Open PowerShell with "Run as administrator".' }
    $settings = Read-ServiceConfig $Config
    Assert-Name $settings.NAME
    $lock = Lock-Service $settings.NAME 'update'
    if (-not $lock) { Stop-Check 'another deployment runs at the moment' }
    # Nobody may install from the files until they name the version that runs. So install.ps1 gets this one instead of taking it.
    $busy = Lock-Service $settings.NAME
    if (-not $busy) { Stop-Check "Another installation of $($settings.NAME) runs at the moment. Try again when it is done." }

    $files = @($settings.File)
    $compose = ''
    if ($settings.TYPE -ceq 'compose') {
        $compose = Resolve-ConfigPath $settings $(if ($settings.COMPOSE_FILE) { $settings.COMPOSE_FILE } else { 'compose.yaml' })
        if (-not (Test-Path -LiteralPath $compose -PathType Leaf)) { Stop-Check "COMPOSE_FILE $compose does not exist." }
        $files += $compose
    }
    $given = $Before -and -not $Image
    if ($Image) { $Before = "$(Get-ImageName $Image):" } elseif (-not $given) { $Before = Get-VersionPrefix $settings $compose }
    $texts = @{}
    foreach ($file in $files) {
        $bytes[$file] = [System.IO.File]::ReadAllBytes($file)
        $texts[$file] = (Get-FileEncoding $bytes[$file]).GetString($bytes[$file])
    }
    $texts = Get-VersionedText $texts $Before $Version -AnyLine:$given

    foreach ($file in $files) {
        $changed += $file # before the change, which can stop in the middle
        [System.IO.File]::WriteAllBytes($file, (Get-FileEncoding $bytes[$file]).GetBytes($texts[$file]))
    }
    $login = @{}
    if ($Credential) { $login.Credential = $Credential }
    $code = 1 # from here on, also when install.ps1 does not come to its end
    & (Join-Path $PSScriptRoot 'install.ps1') -Config $settings.File -HeldLock $busy @login
    $code = $LASTEXITCODE
} catch {
    Write-Host "ERROR: $($_.Exception.Message)"
} finally {
    # The files name the version that runs, whatever happens: after a rollback, that is the previous one again. This also runs
    # after Ctrl+C.
    try {
        if ($code -ne 0) {
            foreach ($file in $changed) {
                try {
                    $same = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($file)) -ceq [Convert]::ToBase64String($bytes[$file])
                    if ($same) { continue } # it could not be written at all
                    [System.IO.File]::WriteAllBytes($file, $bytes[$file])
                    Write-Host "${file}: the version from before is there again."
                } catch { Write-Host "ERROR: $file could not be changed back, so it names $Version now: $($_.Exception.Message)" }
            }
        }
    } finally {
        foreach ($stream in $busy, $lock) { if ($stream) { $stream.Dispose() } }
    }
}
exit $code
