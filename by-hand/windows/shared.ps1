# Shared by the scripts in this folder. You do not run this one.
# NOTE: ASCII only, as in windows/. Everything here works with Windows PowerShell 5.1 and PowerShell 7.
$windows = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'windows'
. (Join-Path $windows 'lib.ps1')
. (Join-Path $windows 'config.ps1')
. (Join-Path $windows 'checks.ps1')

$AppCmd = Join-Path $env:SystemRoot 'System32\inetsrv\appcmd.exe'

# How a person calls a script of this folder, for the messages. A path with spaces needs the quotes and the &.
function Get-CommandText([string]$Script) {
    $file = Join-Path $PSScriptRoot $Script
    return $(if ($file -match '\s') { "& '$file'" } else { $file })
}

function Assert-Administrator {
    if (-not (Test-Administrator)) { Stop-Check 'This needs administrator rights. Open PowerShell with "Run as administrator".' }
}

# Not every name that Windows allows: these cannot mean something else in a command or a filter.
function Assert-AppName([string]$Name) {
    if ($Name -cnotmatch '\A[A-Za-z][A-Za-z0-9._-]{0,62}\z') { Stop-Check "'$Name' is not a name: up to 63 letters, digits, dots, underscores and hyphens, starting with a letter." }
}

# The whole path of a file or folder that is there.
function Resolve-Existing([string]$Path, [string]$Kind) {
    if (-not $Path -or $Path -notmatch '\A(?:[A-Za-z]:\\|\\\\)[^"%*?<>|]+\z') { Stop-Check "'$Path' is not the whole path of a $Kind, such as C:\Program Files\my-app" }
    if (-not (Test-Path -LiteralPath $Path -PathType $(if ($Kind -eq 'file') { 'Leaf' } else { 'Container' }))) { Stop-Check "There is no $Kind $Path" }
    return $Path.TrimEnd('\')
}

# The same as in backup.ps1, which needs no other file. Whether it can be called. Nobody prints it: whoever knows this
# address can report a success, so it is as good as a password.
function Test-ReportAddress([string]$Address) {
    if ($Address -notmatch '\Ahttps?://[^\s"'']+\z' -or -not [uri]::IsWellFormedUriString($Address, [UriKind]::Absolute)) { return $false }
    try { return [bool]([uri]$Address).Host } catch { return $false }
}

# Whoever can change these files and folders decides what the server runs. Assert-FolderSafety expects a plan, as install.ps1 has
# one. Without its Folder, it does not offer a command that would also take away the rights of the application.
function Assert-SafePath([string[]]$Paths) {
    Assert-FolderSafety ([pscustomobject]@{ Folder = ''; WorkingFolder = ''; SiteFolder = ''; ReadFiles = $Paths; Program = '' })
}

# What install.ps1 has set up follows its service.conf. A change by hand would be gone at the next installation. $Command is what
# toolkit.ps1 does in the place of the script.
function Assert-ByHand([string]$Name, [string]$Command = "update $Name VERSION") {
    if (Test-Path -LiteralPath (Join-Path (Get-InstallFolder $Name) 'service.json')) {
        Stop-Check "$Name was installed with a service.conf. Use: $ToolkitCommand $Command"
    }
}

function Invoke-AppCmd([string[]]$Arguments) {
    $result = Invoke-Tool $AppCmd $Arguments
    if ($result.Code -ne 0) { throw "appcmd.exe $($Arguments -join ' ') failed: $("$($result.Output) $($result.Error)".Trim())" }
    return $result.Output
}

# ----------------------------------------------------------------------------------------------------------------------
# A Windows service
# ----------------------------------------------------------------------------------------------------------------------

# The version in the command line of a service. It can be in the program and in each of its arguments, with or without quotes, behind
# a folder "releases". Nothing when there is none, or more than one.
function Get-ServiceRelease([string]$Path) {
    $found = @([regex]::Matches($Path, '(?i)([A-Z]:\\[^"]*?\\releases)\\([^\\" ]+)\\'))
    if (@($found | ForEach-Object { "$($_.Groups[1].Value)|$($_.Groups[2].Value)" } | Sort-Object -Unique).Count -ne 1) { return }
    return [pscustomobject]@{ Text = $found[0].Value; Releases = $found[0].Groups[1].Value; Version = $found[0].Groups[2].Value }
}

function Get-ServiceProgram([string]$Path) { return $(if ($Path -match '\A"([^"]+)"') { $Matches[1] } else { ($Path -split ' ')[0] }) }

# Windows tries C:\Program.exe first when the path C:\Program Files\... has no quotes.
function Test-MissingQuote([string]$Path) { return $Path -notmatch '\A"[^"]+"' -and $Path -match '\A[^"]*? [^"]*?\.exe' }

# ----------------------------------------------------------------------------------------------------------------------
# A program that a scheduled task runs with start.cmd
# ----------------------------------------------------------------------------------------------------------------------

# The task of register-task.ps1, or nothing. Returns the path of its start.cmd.
function Get-StartFile([string]$Name) {
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $Name -ErrorAction SilentlyContinue
    if (-not $task) { return }
    $actions = @($task.Actions)
    if ($actions.Count -eq 1 -and $actions[0].Arguments -match '\A/d /c ""([^"]+\.cmd)""\z') { return $Matches[1] }
    Stop-Check "The task $Name was not created by register-task.ps1, so it stays as it is."
}

# The line with the version, in the text of start.cmd. Exactly one, otherwise an update would change something else.
function Get-StartVersion([string]$File) {
    $found = @([regex]::Matches([System.IO.File]::ReadAllText($File), '(?im)^set VERSION=([^\r\n]*)'))
    if ($found.Count -ne 1) { Stop-Check "$File needs one line such as: set VERSION=1.0.0" }
    return $found[0].Groups[1].Value
}

# The program that the last line of start.cmd names with its whole path. Nothing for one in the folder of the application, which has
# its own check. A bare name is refused: Windows would look for it in every folder of PATH, and nobody has checked those.
function Get-Runtime([string]$File) {
    $line = @([System.IO.File]::ReadAllLines($File) | Where-Object { $_.Trim() -and $_ -notmatch '\A\s*(rem\b|::)' })[-1]
    $name = if ($line -match '\A\s*@?(?:call\s+)?(?:"([^"]+)"|([^\s"]+))') { if ($Matches[1]) { $Matches[1] } else { $Matches[2] } } else { $line.Trim() }
    if ($name -match '\A(\.\\|%~dp0)') { return }
    $path = [Environment]::ExpandEnvironmentVariables(($name -replace '%VERSION%', (Get-StartVersion $File)))
    if ($path -match '\A([A-Za-z]:|\\)\\[^%]+\z') { return $path }
    Stop-Check "The last line of $File names '$name' without its path. Write the whole path there.$(if ($name -match '\A[\w.-]+\z') { " This prints it: where.exe $name" })"
}

# "End" in Task Scheduler leaves the program alone that cmd.exe has started, and the task would start again within a minute.
function Stop-Program([string]$Name, [string]$File) {
    $null = Disable-ScheduledTask -TaskPath '\' -TaskName $Name
    $end = [DateTime]::UtcNow.AddSeconds(30)
    while ($shells = @(Get-CimInstance Win32_Process -Filter "Name='cmd.exe'" | Where-Object { "$($_.CommandLine)".IndexOf("`"$File`"", [StringComparison]::OrdinalIgnoreCase) -ge 0 })) {
        if ([DateTime]::UtcNow -gt $end) { throw "$Name could not be stopped. It still runs as the process $($shells[0].ProcessId)." }
        foreach ($shell in $shells) { $null = Invoke-Tool (Join-Path $env:SystemRoot 'System32\taskkill.exe') @('/PID', "$($shell.ProcessId)", '/T', '/F') }
        Start-Sleep -Milliseconds 300
    }
}

function Start-Program([string]$Name) {
    $null = Enable-ScheduledTask -TaskPath '\' -TaskName $Name
    Start-ScheduledTask -TaskPath '\' -TaskName $Name
}

# ----------------------------------------------------------------------------------------------------------------------
# A certificate
# ----------------------------------------------------------------------------------------------------------------------

# When the certificate ends that a server shows for a name. Fails when Windows does not accept it. $Server can be this computer.
function Get-CertificateEnd([string]$HostName, [string]$Server, [int]$Port) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        if (-not $client.ConnectAsync($Server, $Port).Wait(10000)) { throw "$Server does not answer on port $Port." }
        $stream = $client.GetStream()
        $stream.ReadTimeout = 10000
        $secure = New-Object System.Net.Security.SslStream $stream
        # None leaves the choice of TLS to Windows.
        $secure.AuthenticateAsClient($HostName, $null, [System.Security.Authentication.SslProtocols]::None, $false)
        return ([System.Security.Cryptography.X509Certificates.X509Certificate2]$secure.RemoteCertificate).NotAfter
    } finally { $client.Dispose() }
}

# ----------------------------------------------------------------------------------------------------------------------
# Update
# ----------------------------------------------------------------------------------------------------------------------

function Assert-Update([string]$Name, [string]$Version, [string]$Address, [int]$Seconds) {
    Assert-AppName $Name
    if (-not (Test-Version $Version)) { Stop-Check "'$Version' is not a version such as 1.4.0" }
    $url = $null
    if (-not [uri]::TryCreate($Address, [UriKind]::Absolute, [ref]$url) -or 'http', 'https' -notcontains $url.Scheme) {
        Stop-Check "'$Address' is not an address such as http://127.0.0.1:8080/health"
    }
    if ($Seconds -lt 1 -or $Seconds -gt 9999) { Stop-Check "$Seconds is not a number of seconds between 1 and 9999." }
    Assert-Administrator
}

# Changes over from one version to another, and back when nobody answers. $App says how, for each kind of application:
#   Name, Old, Releases (the folder with a folder for each version)
#   Stop, Start: script blocks. Set: gets the version. Ask: returns nothing when it answers, or what is wrong. Log: shows why.
# Returns the exit code: 0 the version runs, 1 it did not and the old one is back, 2 nothing was changed.
function Invoke-Update($App, [string]$Version, [string]$Address, [int]$Seconds, [string]$Command) {
    $folder = Join-Path $App.Releases $Version
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { Stop-Check "There is no folder $folder. Copy the version there first." }
    if (-not (Get-ChildItem -LiteralPath $folder -Force | Select-Object -First 1)) { Stop-Check "The folder $folder is empty." }
    if ($App.Old -eq $Version) { Stop-Check "$($App.Name) runs $Version already." }
    Assert-SafePath $folder

    # Only one update at a time. Windows lets go of the file when this process ends, however it ends.
    $lock = $null
    try {
        $lock = New-Object System.IO.FileStream((Join-Path $App.Releases 'update.lock'), [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::None, 1, [System.IO.FileOptions]::DeleteOnClose)
    } catch [System.IO.IOException] { Stop-Check "Another update of $($App.Name) is running." }

    $wait = {
        $end = [DateTime]::UtcNow.AddSeconds($Seconds)
        do {
            Start-Sleep -Seconds 1
            $problem = & $App.Ask
        } while ($problem -and [DateTime]::UtcNow -lt $end)
        $problem
    }
    $open = $false # an update that has begun and is not at its end
    $began = [DateTime]::Now
    try {
        Write-Host "$($App.Name): from $($App.Old) to $Version"
        try {
            $open = $true
            foreach ($line in & $App.Stop) { Write-Host $line }
            # Otherwise an answer would say nothing about the new version.
            if (-not (& $App.Ask)) { throw "$Address answers, although $($App.Name) is stopped. Does it belong to another program, or to one that was left over?" }
            $null = & $App.Set $Version
            $null = & $App.Start
            $problem = & $wait
            if ($problem) { throw "$problem (asked for $Seconds seconds)" }
            $open = $false
        } catch { Write-Host "ERROR: The change to $Version failed: $($_.Exception.Message)" }
    } finally {
        # Also after Ctrl+C
        try {
            if ($open) {
                try {
                    try { & $App.Log $began | ForEach-Object { Write-Host "  $_" } } catch { Write-Host "Its log could not be read: $($_.Exception.Message)" }
                    Write-Host "Putting $($App.Old) back ..."
                } finally {
                    # In a "finally", and without a word until the end: when nobody reads the output any more, as after
                    # "| Select-Object -First 5", Write-Host ends everything around it, and no "catch" gets that.
                    # Each step on its own: the old version has to come back also when the broken one could not be stopped.
                    $failed = @(foreach ($step in $App.Stop, { & $App.Set $App.Old }, $App.Start) {
                            try { $null = & $step } catch { "ERROR: $($_.Exception.Message)" }
                        })
                    $problem = & $wait
                    $global:LASTEXITCODE = 1 # for a caller that has cut the output: "exit" is never reached then
                    foreach ($line in $failed) { Write-Host $line }
                    if ($problem) { Write-Host "ERROR: $($App.Old) was started again, but does not work either: $problem" }
                    elseif ($failed) { Write-Host "ERROR: $($App.Old) did not come back completely. $Address answers, but that can be $Version." }
                    else { Write-Host "$($App.Old) runs again." }
                }
            }
        } finally { $lock.Dispose() }
    }
    if ($open) { return 1 }
    Write-Host "$($App.Name) $Version runs."
    Write-Host "To go back: $Command $($App.Name) $($App.Old) $Address"
    return 0
}
