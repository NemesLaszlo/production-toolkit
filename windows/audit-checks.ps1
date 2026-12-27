# What audit.ps1, for a service with a service.conf, and by-hand\windows\production-check.ps1, for one that was set up step by step, look
# at in the same way. Changes nothing. Needs lib.ps1.

# The checks print nothing themselves. Each one writes what it finds to its output, one object for each line, and Show-Finding at the end
# of the pipeline prints and counts them, each as soon as it is known.
function Write-Ok([string]$Text) { return [pscustomobject]@{ Kind = 'ok'; Text = $Text; Todo = @() } }
function Write-Fix([string]$Text, [string[]]$Todo) { return [pscustomobject]@{ Kind = 'FIX'; Text = $Text; Todo = $Todo } }
function Write-Look([string]$Text, [string[]]$Todo) { return [pscustomobject]@{ Kind = 'LOOK'; Text = $Text; Todo = $Todo } }

# Write-Ok when it is $Good, and Write-Fix otherwise
function Write-Check($Good, [string]$Ok, [string]$Wrong, [string[]]$Todo) { if ($Good) { Write-Ok $Ok } else { Write-Fix $Wrong $Todo } }

# Returns how many there were to fix, and to look at.
function Show-Finding {
    param([Parameter(ValueFromPipeline)]$Finding)
    begin { $count = [pscustomobject]@{ Fixes = 0; Looks = 0 } }
    process {
        if ($Finding.Kind -eq 'FIX') { $count.Fixes++ } elseif ($Finding.Kind -eq 'LOOK') { $count.Looks++ }
        Write-Host "  $($Finding.Kind.PadRight(6))$($Finding.Text)"
        foreach ($line in $Finding.Todo) { Write-Host "        $line" }
    }
    end { return $count }
}

# The names of variables that look like secrets. Never with the value.
function Get-SecretName([string[]]$Variables) {
    foreach ($variable in $Variables) {
        $key, $value = $variable -split '=', 2
        # An empty value, or the path of a file with the secret, is fine.
        if (-not $value -or $key -match '_FILE$') { continue }
        if ($key -match 'PASSWORD|PASSWD|SECRET|TOKEN|API_?KEY|(^|_)KEY(_|$)|(ACCESS|PRIVATE|ACCOUNT)_?KEY|CREDENTIAL' -or $value -match '(password|pwd|accountkey|sharedaccesskey)\s*=') { $key }
    }
}

# $Readers: who can read it besides administrators, when all is well
function Test-SecretReader($Plan, [string]$Readers) {
    $others = Get-SecretReader $Plan
    if ($others) { Write-Fix "Other accounts can read $($Plan.SecretFile): $($others.Names)" @($others.Commands | ForEach-Object { "Run: $_" }) }
    else { Write-Ok "Only administrators$Readers can read $($Plan.SecretFile)" }
}

# Whoever reaches one of these ports from outside goes past HTTPS.
function Test-Port([int[]]$Ports, [string]$Todo) {
    $open = @(Get-NetTCPConnection -State Listen -LocalPort $Ports -ErrorAction SilentlyContinue | Where-Object { $_.LocalAddress -notmatch '^(127\.|::1$|::ffff:127\.)' })
    if ($open) {
        $numbers = @($open | ForEach-Object { $_.LocalPort } | Sort-Object -Unique) -join ', '
        $addresses = @($open | ForEach-Object { $_.LocalAddress } | Sort-Object -Unique) -join ', '
        Write-Fix "Other computers can reach the application directly, without HTTPS: port $numbers listens on $addresses" $Todo
    } else { Write-Ok 'It listens only on this server' }
}

# The commands of Test-ProgramReader. $Folder is the folder of the application and $Release the one with the version that runs, below it.
# Without -Installed, the account can have its right only as one of all users until now. Then it needs one of its own.
function Get-CloseCommand([string]$Folder, [string]$Release, [string]$Account, [switch]$Installed) {
    $arguments = @(Get-CloseArgument $Folder)
    $sid = if (-not $Installed) { try { Get-AccountSid $Account } catch { '' } }
    if ($sid -and 'S-1-5-18', 'S-1-5-32-544' -notcontains $sid) {
        $own = foreach ($path in @($Folder) + @(if ($Release -ne $Folder) { Split-Path $Release -Parent })) {
            Get-AccessRule $path -Own | Where-Object { $_.IdentityReference.Value -eq $sid }
        }
        if (-not $own) { $arguments += "*${sid}:(OI)(CI)RX" }
    }
    # Quotes, because a path can have spaces, and because PowerShell does not take a bracket without them.
    'icacls ' + (@($arguments | ForEach-Object { if ($_ -match '\A/') { $_ } else { '"' + $_ + '"' } }) -join ' ')
    # A right that somebody has given on a folder below does not go away with the one above.
    for ($path = $Release; $path.Length -gt $Folder.Length; $path = Split-Path $path -Parent) {
        $wide = @(Get-WideReader $path -Own)
        if ($wide) { "icacls `"$path`" /remove:g " + (@($wide | ForEach-Object { '"*' + $_ + '"' }) -join ' ') }
    }
}

# Whether every user of the server can read the program, and with it its settings and its mistakes. -Installed: with a service.conf, where
# install.ps1 has given the account its rights.
function Test-ProgramReader([string]$Folder, [string]$Release, [string]$Account, [switch]$Installed) {
    if (-not $Release -or -not (Test-Path -LiteralPath $Release)) { return }
    if (-not (Test-Inside $Release $Folder)) { $Folder = $Release }
    $readers = @(Get-WideReader $Release)
    if (-not $readers) { Write-Ok 'Ordinary users of this server cannot read the program'; return }
    $who = if ($readers | Where-Object { $ProgramGroups -notcontains $_ }) { 'Every user' } else { 'Other programs' }
    Write-Fix "$who of this server can read the program: $(@($readers | ForEach-Object { Get-AccountName $_ }) -join ', ')" (@(Get-CloseCommand $Folder $Release $Account -Installed:$Installed | ForEach-Object { "Run: $_" }) +
        "Then only administrators and accounts with a right of their own can open $Folder. If another program reads files in there, move those out first")
}

# $Folders: what belongs to the application. The disks that they are on count too, and not only the one of Windows.
function Test-Server([string[]]$Folders) {
    $off = @(Get-NetFirewallProfile -PolicyStore ActiveStore | Where-Object { "$($_.Enabled)" -ne 'True' } | ForEach-Object { $_.Name })
    if ($off) {
        Write-Fix "The firewall is off for: $($off -join ', ')" @(
            'First, every port that other computers use needs a rule: Remote Desktop, SSH, HTTPS, databases, monitoring. This lists the rules:'
            '  Get-NetFirewallRule -Direction Inbound -Action Allow -Enabled True | Get-NetFirewallPortFilter'
            'Then run: Set-NetFirewallProfile -All -Enabled True -DefaultInboundAction Block'
            'When it stays off, a group policy decides about it: ask whoever manages that')
    } else { Write-Ok 'The firewall is on' }

    $drives = @($env:SystemDrive) + @($Folders | Where-Object { $_ -match '\A[A-Za-z]:' } | ForEach-Object { $_.Substring(0, 2) })
    foreach ($drive in $drives | ForEach-Object { $_.ToUpperInvariant() } | Select-Object -Unique) {
        $disk = New-Object IO.DriveInfo $drive
        if (-not $disk.IsReady) { continue }
        $free = [int](100 * $disk.AvailableFreeSpace / $disk.TotalSize)
        $todo = if ($drive -eq $env:SystemDrive) { 'Run: Dism.exe /Online /Cleanup-Image /StartComponentCleanup, and look for old versions, logs and images: docker system df' }
        else { 'Look for old versions, logs and backups, or make the disk larger' }
        Write-Check ($free -gt 20) "$free % of the disk $drive is free" "Only $free % of the disk $drive is free" $todo
    }

    $time = Get-Service -Name W32Time -ErrorAction SilentlyContinue
    Write-Check ($time -and "$($time.Status)" -eq 'Running') 'The time service runs' `
        'The time service does not run: sign-ins and certificates can fail' 'Run: Set-Service W32Time -StartupType Automatic; Start-Service W32Time'

    # Docker brings this group along. Not every server has it.
    $members = @(try { Get-LocalGroupMember -Name 'docker-users' -ErrorAction Stop | ForEach-Object { $_.Name } } catch { Write-Verbose "$_" })
    if ($members) { Write-Look "These accounts control Docker, and with it the whole server: $($members -join ', ')" 'Run for each that is no administrator: Remove-LocalGroupMember docker-users ACCOUNT' }
}

function Write-PersonPart {
    Write-Host ''
    Write-Host 'Only a person can tell'
    Write-Look 'From another computer, https://YOUR-NAME works, and http:// leads there'
    Write-Look 'A backup was restored, and the application worked with it'
    Write-Look 'Somebody gets a message when the application is down, tried by stopping it'
    Write-Look 'The next version was tried on another server first'
}

# The last line, and the exit code. $Count comes from Show-Finding. $Exception says what to do about something that is that way on purpose.
function Complete-Audit($Count, [string]$Exception) {
    Write-Host ''
    if ($Count.Fixes -eq 0) { Write-Host "Nothing to fix. $($Count.Looks) to look at."; exit 0 }
    Write-Host "$($Count.Fixes) to fix, $($Count.Looks) to look at. When one is that way on purpose, $Exception."
    exit 1
}
