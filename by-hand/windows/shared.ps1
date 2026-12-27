# Shared by the scripts in this folder. You do not run this one.
# NOTE: ASCII only, as in windows/. Everything here works with Windows PowerShell 5.1 and PowerShell 7.
$windows = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'windows'
. (Join-Path $windows 'lib.ps1')
. (Join-Path $windows 'config.ps1')
. (Join-Path $windows 'checks.ps1')
. (Join-Path $windows 'accounts.ps1')

$AppCmd = "$System32\inetsrv\appcmd.exe"

# How a person calls a script of this folder, for the messages. A path with spaces needs the quotes and the &.
function Get-CommandText([string]$Script) {
    $file = Join-Path $PSScriptRoot $Script
    return $(if ($file -match '\s') { "& '$file'" } else { $file })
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

# What install.ps1 has set up follows its service.conf. A change by hand would be gone at the next installation. $Command is what
# toolkit.ps1 does in the place of the script.
function Assert-ByHand([string]$Name, [string]$Command = "install $Name") {
    if (Test-Path -LiteralPath (Join-Path (Get-InstallFolder $Name) 'service.json')) {
        Stop-Check "$Name was installed with a service.conf. Use: $ToolkitCommand $Command"
    }
}

function Invoke-AppCmd([string[]]$Arguments) { return Invoke-RequiredTool $AppCmd $Arguments }

function Get-ServiceEntry([string]$Name) { return Get-CimInstance Win32_Service -Filter "Name='$Name'" }

# What has this name. Kind is service, site or task, and the value next to it says more.
function Find-App([string]$Name) {
    $service = Get-ServiceEntry $Name
    # appcmd.exe ends with an error when it finds nothing.
    $site = if (Test-Path -LiteralPath $AppCmd) { (Invoke-Tool $AppCmd @('list', 'site', "/name:$Name", '/text:id')).Output }
    # A task that is not from register-task.ps1 only matters when nothing else has the name.
    $start = try { Get-StartFile $Name } catch [InvalidOperationException] { if (-not $service -and -not $site) { throw } }
    $found = @(
        if ($service) { "a service $Name" }
        if ($site) { "a site $Name" }
        if ($start) { "a task $Name" }
    )
    if ($found.Count -gt 1) { Stop-Check "There is $($found -join ' and '), and this script cannot know which one you mean. Remove the one that nobody needs." }
    if ($service) { return [pscustomobject]@{ Kind = 'service'; Service = $service } }
    if ($site) { return [pscustomobject]@{ Kind = 'site'; SiteId = $site } }
    if ($start) { return [pscustomobject]@{ Kind = 'task'; Start = $start } }
    Stop-Check "There is no service, no scheduled task and no site in IIS with the name $Name. The guides: docs/by-hand/windows-service.md and docs/by-hand/iis.md"
}

# ---- A Windows service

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

# ---- A program that a scheduled task runs with start.cmd

# The task of register-task.ps1, or nothing. Returns the path of its start.cmd.
function Get-StartFile([string]$Name) {
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $Name -ErrorAction SilentlyContinue
    if (-not $task) { return }
    $actions = @($task.Actions)
    if ($actions.Count -eq 1 -and $actions[0].Arguments -match '\A/d /c ""([^"]+\.cmd)""\z') { return $Matches[1] }
    Stop-Check "The task $Name was not created by register-task.ps1, so it stays as it is."
}

# What new-account.ps1 writes into the description of an account. Only such an account gets a new password.
$AccountMarker = 'production-toolkit: runs one program'

# Which account a task gets, and what kind it is: service (LOCAL SERVICE), local (from new-account.ps1) or managed (of the domain).
# $Account is a name, or the number that Task Scheduler can have in its place.
function Get-TaskAccount([string]$Account) {
    $sid = if ($Account -match '\AS-1-') { $Account } else {
        try { Get-AccountSid $Account } catch { Stop-Check "Windows does not know the account $Account. This creates one: $(Get-CommandText 'new-account.ps1') NAME" }
    }
    if ($sid -eq 'S-1-5-19') { return [pscustomobject]@{ Kind = 'service'; Name = 'LOCAL SERVICE'; Sid = $sid } }
    $user = Get-LocalUser -SID $sid -ErrorAction SilentlyContinue
    if ($user -and $user.Description -ceq $AccountMarker) {
        if (-not $user.Enabled) { Stop-Check "The account $($user.Name) is switched off. To use it again: Enable-LocalUser '$($user.Name)'" }
        return [pscustomobject]@{ Kind = 'local'; Name = "$env:COMPUTERNAME\$($user.Name)"; Sid = $sid }
    }
    $name = Get-AccountName $sid
    # On a domain controller, Get-LocalUser finds the accounts of the domain, so $user says nothing about it.
    if ($name.EndsWith('$') -and $name -notlike "$env:COMPUTERNAME\*") { return [pscustomobject]@{ Kind = 'managed'; Name = $name; Sid = $sid } }
    Stop-Check ("$name was not created by new-account.ps1, and is no managed account of a domain, whose name ends in `$. Nobody here knows its password, so the task stays as it is.`n" +
        "Name another account at the end of the command. This creates one: $(Get-CommandText 'new-account.ps1') NAME")
}

# The account that a task has now. A new task, and one that runs as the system or as NETWORK SERVICE, gets LOCAL SERVICE.
function Get-CurrentAccount([string]$Name) {
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $Name -ErrorAction SilentlyContinue
    $sid = if ($task) {
        $account = $task.Principal.UserId
        if ($account -match '\AS-1-') { $account } else { try { Get-AccountSid $account } catch { $account } }
    }
    return Get-TaskAccount $(if (-not $sid -or 'S-1-5-18', 'S-1-5-20' -contains $sid) { 'S-1-5-19' } else { $sid })
}

# The line with the version, in the text of start.cmd. Exactly one, otherwise an update would change something else.
function Get-StartVersion([string]$File) {
    $found = @([regex]::Matches([IO.File]::ReadAllText($File), '(?im)^set VERSION=([^\r\n]*)'))
    if ($found.Count -ne 1) { Stop-Check "$File needs one line such as: set VERSION=1.0.0" }
    return $found[0].Groups[1].Value
}

# The program that the last line of start.cmd names with its whole path. Nothing for one in the folder of the application, which has
# its own check. A bare name is refused: Windows would look for it in every folder of PATH, and nobody has checked those.
function Get-Runtime([string]$File) {
    $line = @([IO.File]::ReadAllLines($File) | Where-Object { $_.Trim() -and $_ -notmatch '\A\s*(rem\b|::)' })[-1]
    $name = if ($line -match '\A\s*@?(?:call\s+)?(?:"([^"]+)"|([^\s"]+))') { if ($Matches[1]) { $Matches[1] } else { $Matches[2] } } else { $line.Trim() }
    if ($name -match '\A(\.\\|%~dp0)') { return }
    $path = [Environment]::ExpandEnvironmentVariables(($name -replace '%VERSION%', (Get-StartVersion $File)))
    if ($path -match '\A([A-Za-z]:|\\)\\[^%]+\z') { return $path }
    Stop-Check "The last line of $File names '$name' without its path. Write the whole path there.$(if ($name -match '\A[\w.-]+\z') { " This prints it: where.exe $name" })"
}

# What else runs with an account of this server. It would not start any more after a new password.
function Get-OtherUse($User, [string]$TaskName) {
    $short = $User.Name.Split('\')[1]
    $names = $User.Sid, $User.Name, $short, ".\$short"
    Get-ScheduledTask | Where-Object { $names -contains $_.Principal.UserId } | ForEach-Object { "$($_.TaskPath)$($_.TaskName)" } |
        Where-Object { $_ -ne "\$TaskName" } | ForEach-Object { "the task $_" }
    Get-CimInstance Win32_Service | Where-Object { $names -contains $_.StartName } | ForEach-Object { "the service $($_.Name)" }
    if (Test-Path -LiteralPath $AppCmd) {
        foreach ($name in $User.Name, $short, ".\$short") {
            # appcmd.exe ends with an error when it finds nothing.
            $pools = (Invoke-Tool $AppCmd @('list', 'apppool', '/processModel.identityType:SpecificUser', "/processModel.userName:$name", '/text:name')).Output
            $pools -split '\r?\n' | Where-Object { $_ } | ForEach-Object { "the application pool $_" }
        }
    }
}

# "End" in Task Scheduler leaves the program alone that cmd.exe has started, and the task would start again within a minute.
function Stop-Program([string]$Name, [string]$File) {
    $null = Disable-ScheduledTask -TaskPath '\' -TaskName $Name
    $end = [DateTime]::UtcNow.AddSeconds(30)
    while ($shells = @(Get-CimInstance Win32_Process -Filter "Name='cmd.exe'" | Where-Object { "$($_.CommandLine)".IndexOf("`"$File`"", [StringComparison]::OrdinalIgnoreCase) -ge 0 })) {
        if ([DateTime]::UtcNow -gt $end) { throw "$Name could not be stopped. It still runs as the process $($shells[0].ProcessId)." }
        foreach ($shell in $shells) { $null = Invoke-Tool "$System32\taskkill.exe" @('/PID', "$($shell.ProcessId)", '/T', '/F') }
        Start-Sleep -Milliseconds 300
    }
}

function Start-Program([string]$Name) {
    $null = Enable-ScheduledTask -TaskPath '\' -TaskName $Name
    Start-ScheduledTask -TaskPath '\' -TaskName $Name
}

# ---- A certificate

# When the certificate ends that a server shows for a name. Fails when Windows does not accept it. $Server can be this computer.
function Get-CertificateEnd([string]$HostName, [string]$Server, [int]$Port) {
    $client = New-Object Net.Sockets.TcpClient
    try {
        if (-not $client.ConnectAsync($Server, $Port).Wait(10000)) { throw "$Server does not answer on port $Port." }
        $stream = $client.GetStream()
        $stream.ReadTimeout = 10000
        $secure = New-Object Net.Security.SslStream $stream
        # None leaves the choice of TLS to Windows.
        $secure.AuthenticateAsClient($HostName, $null, [Security.Authentication.SslProtocols]::None, $false)
        return ([Security.Cryptography.X509Certificates.X509Certificate2]$secure.RemoteCertificate).NotAfter
    } finally { $client.Dispose() }
}
