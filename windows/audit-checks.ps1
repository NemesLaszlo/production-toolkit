# What audit.ps1, for a service with a service.conf, and by-hand\windows\production-check.ps1, for one that was set up step by step, look
# at in the same way. Changes nothing. Needs lib.ps1.

$script:Fixes = 0
$script:Looks = 0
function Write-Ok([string]$Text) { Write-Host "  ok    $Text" }
function Write-Fix([string]$Text, [string[]]$Todo) {
    $script:Fixes++
    Write-Host "  FIX   $Text"
    foreach ($line in $Todo) { Write-Host "        $line" }
}
function Write-Look([string]$Text, [string[]]$Todo) {
    $script:Looks++
    Write-Host "  LOOK  $Text"
    foreach ($line in $Todo) { Write-Host "        $line" }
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

# Whoever reaches one of these ports from outside goes past HTTPS.
function Test-Port([int[]]$Ports, [string]$Todo) {
    $open = @(Get-NetTCPConnection -State Listen -LocalPort $Ports -ErrorAction SilentlyContinue | Where-Object { $_.LocalAddress -notmatch '^(127\.|::1$|::ffff:127\.)' })
    if ($open) {
        $numbers = @($open | ForEach-Object { $_.LocalPort } | Sort-Object -Unique) -join ', '
        $addresses = @($open | ForEach-Object { $_.LocalAddress } | Sort-Object -Unique) -join ', '
        Write-Fix "Other computers can reach the application directly, without HTTPS: port $numbers listens on $addresses" $Todo
    } else { Write-Ok 'It listens only on this server' }
}

function Test-Server {
    $off = @(Get-NetFirewallProfile -PolicyStore ActiveStore | Where-Object { "$($_.Enabled)" -ne 'True' } | ForEach-Object { $_.Name })
    if ($off) {
        Write-Fix "The firewall is off for: $($off -join ', ')" @(
            'First, every port that other computers use needs a rule: Remote Desktop, SSH, HTTPS, databases, monitoring. This lists the rules:'
            '  Get-NetFirewallRule -Direction Inbound -Action Allow -Enabled True | Get-NetFirewallPortFilter'
            'Then run: Set-NetFirewallProfile -All -Enabled True -DefaultInboundAction Block'
            'When it stays off, a group policy decides about it: ask whoever manages that')
    } else { Write-Ok 'The firewall is on' }

    $disk = New-Object System.IO.DriveInfo $env:SystemDrive
    $free = [int](100 * $disk.AvailableFreeSpace / $disk.TotalSize)
    if ($free -gt 20) { Write-Ok "$free % of the disk $env:SystemDrive is free" }
    else { Write-Fix "Only $free % of the disk $env:SystemDrive is free" 'Run: Dism.exe /Online /Cleanup-Image /StartComponentCleanup, and look for old versions, logs and images: docker system df' }

    $time = Get-Service -Name W32Time -ErrorAction SilentlyContinue
    if ($time -and "$($time.Status)" -eq 'Running') { Write-Ok 'The time service runs' }
    else { Write-Fix 'The time service does not run: sign-ins and certificates can fail' 'Run: Set-Service W32Time -StartupType Automatic; Start-Service W32Time' }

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

# The last line, and the exit code. $Exception says what to do about something that is that way on purpose.
function Complete-Audit([string]$Exception) {
    Write-Host ''
    if ($script:Fixes -eq 0) { Write-Host "Nothing to fix. $script:Looks to look at."; exit 0 }
    Write-Host "$script:Fixes to fix, $script:Looks to look at. When one is that way on purpose, $Exception."
    exit 1
}
