# Installs, updates, breaks and removes real services and tasks. Needs administrator rights, and for the tag Docker an
# engine with Windows containers. Run it on a machine for tests, such as a CI runner.
#   Invoke-Pester tests\windows\Services.Tests.ps1 -TagFilter Task     (or Job, Native, Docker)
# The tags do not depend on each other.
BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    . (Join-Path $repo 'windows\lib.ps1')
    . (Join-Path $PSScriptRoot 'helpers.ps1')
    if (-not (Test-Administrator)) { throw 'These tests need administrator rights.' }
    $windows = Join-Path $repo 'windows'
    $env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
    # Below C:\Program Files only administrators can write, which the installer insists on.
    $root = Join-Path $env:ProgramFiles 'ptk tests'

    function New-App([string]$Name, [string[]]$Lines, [string]$Code) {
        $folder = Join-Path $root $Name
        $null = New-Item -ItemType Directory $folder -Force
        if ($Code) {
            Write-File "$folder\app.ps1" $Code
            $Lines += 'TYPE=program', 'COMMAND=powershell.exe', 'ARGUMENT=-NoProfile', 'ARGUMENT=-ExecutionPolicy', 'ARGUMENT=Bypass', 'ARGUMENT=-File', "ARGUMENT=$folder\app.ps1"
        }
        [System.IO.File]::WriteAllLines("$folder\service.conf", [string[]](@("NAME=$Name") + $Lines))
        return $folder
    }
    function Invoke-Toolkit([string[]]$Arguments, [int]$Code = 0) { return Invoke-Checked "$repo\toolkit.ps1" $Arguments $Code }
    function Install-App([string]$Name, [int]$Code = 0) { return Invoke-Checked "$windows\install.ps1" @('-Config', "$root\$Name\service.conf") $Code }
    function Remove-App([string]$Name) {
        $null = Invoke-Script "$windows\uninstall.ps1" '-Name', $Name
        Remove-Item "$root\$Name" -Recurse -Force -ErrorAction SilentlyContinue
    }
    # What a test has installed with New-App is gone after it, also when it failed.
    function Remove-TestApp { foreach ($folder in Get-ChildItem $root -Directory -Filter ptk-* -ErrorAction SilentlyContinue) { Remove-App $folder.Name } }
    function Wait-Until([scriptblock]$Condition, [int]$Seconds = 20) {
        $end = [DateTime]::Now.AddSeconds($Seconds)
        while (-not (& $Condition)) {
            if ([DateTime]::Now -gt $end) { throw "still not true: $Condition" }
            Start-Sleep -Milliseconds 500
        }
    }
    function Test-Running([string]$Name) { $state = Get-RunState $Name; return $state -and $state.State -eq 'running' }
    # The account that the installer has created for a service, or nothing
    function Get-OwnSid([string]$Name) { return "$(Get-LocalUser $Name -ErrorAction SilentlyContinue | ForEach-Object { $_.SID })" }
    # The accounts with the right "Log on as a batch job", by name or by number
    function Get-BatchRight {
        $null = secedit.exe /export /areas USER_RIGHTS /cfg "$TestDrive\rights.inf"
        return "$(Get-Content "$TestDrive\rights.inf" | Where-Object { $_ -like 'SeBatchLogonRight*' })"
    }
    function Get-Log([string]$Name) { return (Get-LogTail $Name 200) -join "`n" }

    # A web server that counts its visits, in few lines. HttpListener would need a reservation for the account.
    $script:web = @'
$listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, [int]$env:PORT)
$listener.Start()
"user: $([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)"
try {
    while ($true) {
        if (-not $listener.Pending()) { Start-Sleep -Milliseconds 100; continue }
        $client = $listener.AcceptTcpClient()
        $file = "$PSScriptRoot\data\visits"
        $visits = 1 + $(if (Test-Path $file) { [int](Get-Content $file) } else { 0 })
        Set-Content $file $visits
        $stream = $client.GetStream()
        $null = $stream.Read((New-Object byte[] 4096), 0, 4096)
        $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/plain`r`nContent-Length: 6`r`nConnection: close`r`n`r`nHello!")
        $stream.Write($bytes, 0, $bytes.Length)
        $client.Close()
    }
} finally { [Console]::Out.WriteLine('stopped cleanly') }
'@
}

AfterAll { Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'A program as a scheduled task' -Tag Task {
    AfterEach { Remove-TestApp }

    It 'runs with few rights, stops cleanly and keeps its data' {
        $folder = New-App 'ptk-web' 'ENV=PORT=18080', 'WRITABLE_PATH=./data', 'HEALTH_URL=http://127.0.0.1:18080/' $script:web
        Install-App 'ptk-web' | Should -BeLike '*ptk-web is running*'
        $sid = Get-OwnSid 'ptk-web'
        $sid | Should -BeLike 'S-1-5-21-*'
        Get-Log 'ptk-web' | Should -BeLike "*user: $sid*"
        Get-BatchRight | Should -Match "ptk-web|$sid"
        # The line below this one always names "None", in which every account is.
        @(net.exe user ptk-web) -match '^Local Group Memberships\s*$' | Should -Not -BeNullOrEmpty
        (Invoke-Script "$windows\service.ps1" 'status', 'ptk-web').Output | Should -BeLike '*running*'
        $null = Invoke-Checked "$windows\service.ps1" 'restart', 'ptk-web'
        Wait-Until { try { (Invoke-WebRequest http://127.0.0.1:18080/ -UseBasicParsing).Content -eq 'Hello!' } catch { $false } }
        Get-Log 'ptk-web' | Should -BeLike '*stopped cleanly*'
        [int](Get-Content "$folder\data\visits") | Should -BeGreaterOrEqual 2
        (Invoke-Script "$windows\uninstall.ps1" '-Config', "$folder\service.conf").Output | Should -BeLike '*was removed*'
        Get-ServiceTask 'ptk-web' | Should -BeNullOrEmpty
        Test-Path (Get-InstallFolder 'ptk-web') | Should -BeFalse
        Test-Path "$folder\data\visits" | Should -BeTrue
        Get-OwnSid 'ptk-web' | Should -BeNullOrEmpty
        Get-BatchRight | Should -Not -Match "ptk-web|$sid"
        foreach ($path in $folder, "$folder\data") { Get-Reader $path | Should -Not -Contain $sid }
    }

    It 'reads after an update what it has encrypted before' {
        $folder = New-App 'ptk-keys' 'ENV=VERSION=1', 'WRITABLE_PATH=./data' @'
Add-Type -AssemblyName System.Security
$file = "$PSScriptRoot\data\key"
if (-not (Test-Path $file)) { [IO.File]::WriteAllBytes($file, [Security.Cryptography.ProtectedData]::Protect([byte[]](1, 2, 3), $null, 'CurrentUser')) }
try { "version $env:VERSION reads: $([Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($file), $null, 'CurrentUser') -join ',')" } catch { "version $env:VERSION fails: $_" }
Start-Sleep 1000
'@
        $null = Install-App 'ptk-keys'
        Wait-Until { (Get-Log 'ptk-keys') -like '*version 1 reads: 1,2,3*' }
        (Get-Content "$folder\service.conf") -replace 'VERSION=1', 'VERSION=2' | Set-Content "$folder\service.conf"
        $null = Install-App 'ptk-keys'
        Wait-Until { (Get-Log 'ptk-keys') -like '*version 2 *' }
        Get-Log 'ptk-keys' | Should -BeLike '*version 2 reads: 1,2,3*'
    }

    It 'reads its own passwords, and not those of another application' {
        foreach ($name in 'ptk-one', 'ptk-two') {
            $folder = New-App $name "ENV_FILE=./$name.env" @'
"mine: $env:SECRET"
foreach ($name in 'ptk-one', 'ptk-two') {
    foreach ($file in "$name.env", 'app.ps1') { try { $null = Get-Content "$PSScriptRoot\..\$name\$file" -ErrorAction Stop; "open: $name $file." } catch { "closed: $name $file." } }
}
'done'
Start-Sleep 1000
'@
            Set-Content "$folder\$name.env" "SECRET=of $name"
            # As "new" leaves it: the account is not there yet.
            $null = icacls.exe "$folder\$name.env" /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F'
            $null = Install-App $name
        }
        # The first one has looked before the second one was there.
        $null = Invoke-Checked "$windows\service.ps1" 'restart', 'ptk-one'
        foreach ($name in 'ptk-one', 'ptk-two') {
            $other = if ($name -eq 'ptk-one') { 'ptk-two' } else { 'ptk-one' }
            Wait-Until { (Get-LogTail $name 1) -like '*done*' }
            $log = (Get-LogTail $name 6) -join "`n"
            foreach ($line in "mine: of $name", "open: $name $name.env.", "open: $name app.ps1.", "closed: $other $other.env.", "closed: $other app.ps1.") { $log | Should -BeLike "*$line*" }
        }
    }

    It 'asks HEALTH_URL past the proxy of a company network' {
        $before = $env:http_proxy, $env:no_proxy
        try {
            $env:http_proxy = 'http://127.0.0.1:9'
            $env:no_proxy = $null
            $folder = New-App 'ptk-proxy' 'ENV=PORT=18081', 'WRITABLE_PATH=./data', 'HEALTH_URL=http://127.0.0.1:18081/', 'HEALTH_TIMEOUT=30' $script:web
            $null = Install-App 'ptk-proxy'
            [int](Get-Content "$folder\data\visits") | Should -BeGreaterOrEqual 1
        } finally {
            $env:http_proxy, $env:no_proxy = $before
        }
    }

    It 'cannot change itself, and other users cannot read its settings' {
        $null = New-App 'ptk-write' 'WRITABLE_PATH=./data', 'ENV=SECRET=x' @'
foreach ($file in "$PSScriptRoot\app.ps1", "$env:ProgramFiles\production-toolkit\ptk-write\service.json", "$env:ProgramFiles\production-toolkit\ptk-write\run.ps1", "$PSScriptRoot\data\file") {
    try { Add-Content $file '#' -ErrorAction Stop; "writable: $file" } catch { "protected: $file" }
}
Start-Sleep 1000
'@
        $null = Install-App 'ptk-write'
        $log = Get-Log 'ptk-write'
        $log | Should -BeLike '*protected: *app.ps1*protected: *service.json*protected: *run.ps1*writable: *data\file*'
        (Get-Acl (Get-InstallFolder 'ptk-write')).Access.IdentityReference.Value | Should -Not -Contain 'BUILTIN\Users'
    }

    It 'puts the old version back when the new one does not start' {
        $folder = New-App 'ptk-rollback' 'ENV=VERSION=1' '"version $env:VERSION"; if ($env:VERSION -ne 1) { exit 3 }; Start-Sleep 1000'
        $null = Install-App 'ptk-rollback'
        (Get-Content "$folder\service.conf") -replace 'VERSION=1', 'VERSION=2' | Set-Content "$folder\service.conf"
        Install-App 'ptk-rollback' 1 | Should -BeLike '*version 2*Putting the previous version back*'
        Wait-Until { Test-Running 'ptk-rollback' }
        (Get-InstalledPlan 'ptk-rollback').Environment | Should -Be 'VERSION=1'
    }

    It 'is updated by a pipeline that can only choose the version' {
        $command = $sshd = $null
        try {
            $folder = New-App 'ptk-deploy' 'WORKING_FOLDER=./releases/1.0.0' '"version $pwd"; if ("$pwd" -like "*1.2.0") { exit 3 }; Start-Sleep 1000'
            $null = New-Item -ItemType Directory "$folder\releases\1.0.0", "$folder\releases\1.1.0", "$folder\releases\1.2.0"
            Copy-Item "$repo\pipeline\deploy.ps1" $folder
            # Asks for a version, and looks at the one that service.conf names afterwards.
            function Assert-Deploy([string]$Version, [int]$Code, [string]$Expected) {
                $output = Invoke-Checked "$folder\deploy.ps1" @('-Toolkit', $repo, $Version) $Code
                Get-Content "$folder\service.conf" | Should -Contain "WORKING_FOLDER=./releases/$Expected"
                return $output
            }
            foreach ($step in @('1.0.0', 0, '1.0.0'), @('1.1.0', 0, '1.1.0'), @('1.2.0', 1, '1.1.0'), @('1.3.0; calc', 2, '1.1.0')) { $null = Assert-Deploy @step }
            Wait-Until { Test-Running 'ptk-deploy' }
            (Get-InstalledPlan 'ptk-deploy').WorkingFolder | Should -Be "$folder\releases\1.1.0"

            # Over SSH, with a key that may only run this script. The steps of docs/production/windows.md
            $sshd = Get-Service sshd
            Set-Service sshd -StartupType Manual
            Start-Service sshd
            $key = "$root\pipeline"
            cmd.exe /c "ssh-keygen -q -t ed25519 -N `"`" -f `"$key`""
            $null = icacls.exe $key /inheritance:r /grant "${env:USERNAME}:F"
            $keys = "$env:ProgramData\ssh\administrators_authorized_keys"
            if (Test-Path $keys) { throw "$keys exists. This test would replace it, so run it on a machine for tests." }
            $command = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \`"$folder\deploy.ps1\`" -Toolkit \`"$repo\`""
            [System.IO.File]::WriteAllText($keys, "restrict,command=`"$command`" $(Get-Content "$key.pub")`n")
            $null = icacls.exe $keys /inheritance:r /grant '*S-1-5-32-544:F' '*S-1-5-18:F'
            $ssh = @('-i', $key, '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=accept-new', '-o', "UserKnownHostsFile=$root\known_hosts", "$env:USERNAME@127.0.0.1")
            $result = Invoke-Tool (Get-Command ssh.exe).Source ($ssh + '1.0.0')
            $result.Code | Should -Be 0 -Because "$($result.Output) $($result.Error)"
            Get-Content "$folder\service.conf" | Should -Contain 'WORKING_FOLDER=./releases/1.0.0'
            $result = Invoke-Tool (Get-Command ssh.exe).Source ($ssh + 'whoami')
            $result.Output | Should -BeLike "*'whoami' is not a version*"
            $result.Code | Should -Be 2

            # The connection is lost in the middle. The update goes on, and a second one has to wait.
            $quoted = ($ssh + '1.1.0' | ForEach-Object { "`"$_`"" }) -join ' '
            $client = Start-Process (Get-Command ssh.exe).Source -ArgumentList $quoted -PassThru -WindowStyle Hidden
            Wait-Until { (Get-Content "$folder\service.conf") -contains 'WORKING_FOLDER=./releases/1.1.0' } 60
            $client.Kill()
            Invoke-Checked "$folder\deploy.ps1" @('-Toolkit', $repo, '1.0.0') 2 | Should -BeLike '*another deployment runs*'
            Wait-Until { (Get-Content "$folder\deploy.log" -Raw) -like '*ended with exit code 0*' } 90
            Get-Content "$folder\service.conf" | Should -Contain 'WORKING_FOLDER=./releases/1.1.0'
            (Get-InstalledPlan 'ptk-deploy').WorkingFolder | Should -Be "$folder\releases\1.1.0"
            Wait-Until { Test-Running 'ptk-deploy' }

            # Every kind of version is replaced. With a digest, the old version would be reported as the new one.
            foreach ($step in @('v1.0.0-rc.1', 0, '1.1.0'), @('1.0', 0, '1.1.0'), @('1.0.0@sha256:0', 2, '1.0.0@sha256:0')) {
                (Get-Content "$folder\service.conf") -replace '^WORKING_FOLDER=.*', "WORKING_FOLDER=./releases/$($step[0])" | Set-Content "$folder\service.conf"
                $output = Assert-Deploy '1.1.0' $step[1] $step[2]
            }
            $output | Should -BeLike '*has to be a version*'
        } finally {
            # Only what this test has created.
            if ($command) { Remove-Item $keys -Force -ErrorAction SilentlyContinue }
            if ($sshd -and $sshd.Status -ne 'Running') { Stop-Service sshd }
            if ($sshd) { Set-Service sshd -StartupType $sshd.StartType }
        }
    }

    It 'goes through its whole life with toolkit.ps1' {
        $folder = Join-Path $env:ProgramFiles 'ptk-kit'
        $lock = $null
        try {
            Invoke-Toolkit 'new', 'ptk-kit', '-Program', 'releases\1.0.0\app.exe', '-Port', '18085', '-Data', '/data' | Should -BeLike "*Copy the program to*$folder\releases\1.0.0*toolkit.ps1 install ptk-kit*"
            Invoke-Toolkit @('check', 'ptk-kit') 2 | Should -BeLike '*does not exist*'

            New-ProgramRelease $folder
            $ask = { (Invoke-WebRequest http://127.0.0.1:18085/ -UseBasicParsing).Content }

            Invoke-Toolkit 'check', 'ptk-kit' | Should -BeLike '*All checks passed*'
            Get-ServiceTask 'ptk-kit' | Should -BeNullOrEmpty
            # Below C:\Program Files, every user can read. The first installation ends that.
            Get-Reader "$folder\releases\1.0.0" | Should -Contain 'S-1-5-32-545'
            Invoke-Toolkit 'install', 'ptk-kit' | Should -BeLike "*Closing $folder`:*ptk-kit is running*"
            $readers = 'S-1-5-18', 'S-1-5-32-544', (Get-OwnSid 'ptk-kit') | Sort-Object
            foreach ($path in $folder, "$folder\releases\1.0.0\version.txt") { Get-Reader $path | Should -Be $readers }
            & $ask | Should -Be '1.0.0'
            $null = Invoke-Toolkit 'update', 'ptk-kit', '1.1.0'
            & $ask | Should -Be '1.1.0'

            # Neither a broken version nor one that is not there leaves a trace in service.conf.
            $before = Read-File "$folder\service.conf"
            Invoke-Toolkit @('update', 'ptk-kit', '1.2.0') 1 | Should -BeLike '*Putting the previous version back*the version from before is there again*'
            Invoke-Toolkit @('update', 'ptk-kit', '9.9.9') 2 | Should -BeLike '*releases\9.9.9* does not exist*'
            Read-File "$folder\service.conf" | Should -BeExactly $before
            Wait-Until { try { (& $ask) -eq '1.1.0' } catch { $false } }

            # Two at the same time
            $lock = Lock-Service 'ptk-kit'
            Invoke-Toolkit @('install', 'ptk-kit') 2 | Should -BeLike '*Another installation of ptk-kit runs*'
            Invoke-Toolkit @('uninstall', 'ptk-kit') 2 | Should -BeLike '*An installation of ptk-kit runs*'
            $lock.Dispose()
            $lock = Lock-Service 'ptk-kit' 'update'
            Invoke-Toolkit @('update', 'ptk-kit', '1.0.0') 2 | Should -BeLike '*another deployment runs*'
            $lock.Dispose()

            Invoke-Toolkit 'status', 'ptk-kit' | Should -BeLike '*running*releases/1.1.0*18085/ answers*'
            Invoke-Toolkit 'status' | Should -BeLike '*ptk-kit*running*./releases/1.1.0*'
            Invoke-Toolkit 'stop', 'ptk-kit' | Should -BeLike '*ptk-kit is not running*'
            $null = Invoke-Toolkit @('status', 'ptk-kit') 1
            Invoke-Toolkit 'start', 'ptk-kit' | Should -BeLike '*ptk-kit is running*'
            Invoke-Toolkit 'restart', $folder | Should -BeLike '*ptk-kit is running*'
            $null = Invoke-Toolkit 'logs', 'ptk-kit', '-Lines', '5'

            # Whether the server passes depends on the machine, so only the lines about the service count.
            $audit = Invoke-Script "$repo\toolkit.ps1" 'audit', 'ptk-kit'
            0, 1 | Should -Contain $audit.Code -Because "$($audit.Output) $($audit.Error)"
            foreach ($line in 'What is installed is what service.conf says', 'It runs and starts*', '*18085/ answers', 'Each version has a folder*', 'No secret in ENV*', 'Only administrators and the service can read*',
                'It runs as ptk-kit', 'Ordinary users of this server cannot read the program', 'It listens only on this server') { $audit.Output | Should -BeLike "*  ok    $line*" }
            $audit.Output | Should -BeLike '*LOOK  There is no job named ptk-kit-backup*This server*Only a person can tell*'
            Add-Content "$folder\service.conf" 'ENV=API_TOKEN=hidden-value'
            Invoke-Toolkit @('audit', 'ptk-kit') 1 | Should -BeLike '*FIX   service.conf, its secrets, or the toolkit have changed*'
            $null = Invoke-Toolkit 'install', 'ptk-kit'
            $null = icacls.exe "$folder\ptk-kit.env" /grant '*S-1-5-32-545:R'
            $audit = Invoke-Toolkit @('audit', 'ptk-kit') 1
            $audit | Should -BeLike '*FIX   These look like secrets*API_TOKEN*FIX   Other accounts can read*icacls*'
            $audit | Should -Not -BeLike '*hidden-value*'

            # A folder that is open after the first installation stays open. The audit says so, and its command closes it.
            $null = icacls.exe $folder /grant '*S-1-5-32-545:(OI)(CI)RX'
            Invoke-Toolkit 'install', 'ptk-kit' | Should -Not -BeLike '*Closing *'
            Get-Reader $folder | Should -Contain 'S-1-5-32-545'
            Assert-ClosedByAudit 'ptk-kit'
            Get-Reader "$folder\releases\1.1.0\version.txt" | Should -Be $readers
            $null = Invoke-Toolkit 'restart', 'ptk-kit'
            & $ask | Should -Be '1.1.0'

            Invoke-Toolkit 'uninstall', 'ptk-kit' | Should -BeLike '*was removed*'
            Test-Path "$folder\data" | Should -BeTrue
            $history = Invoke-Toolkit 'history', 'ptk-kit'
            $history | Should -BeLike '*  installed  ./releases/1.0.0  by *  installed  ./releases/1.1.0*  failed, the previous version is back  ./releases/1.2.0*  removed  *'
            $history | Should -BeLike "*by $([Security.Principal.WindowsIdentity]::GetCurrent().Name)*"
            (Get-Rule (Get-HistoryFile)).IdentityReference.Value | Sort-Object | Should -Be 'S-1-5-18', 'S-1-5-32-544'
        } finally {
            if ($lock) { $lock.Dispose() }
            Remove-App 'ptk-kit'
            Remove-Item $folder -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'removes everything when the first installation fails, and says how the profile goes' {
        $null = New-App 'ptk-first' @() '"I am broken"; exit 5'
        Install-App 'ptk-first' 1 | Should -BeLike "*I am broken*LocalPath -eq 'C:\Users\ptk-first*' | Remove-CimInstance*after the next restart*It was removed again*"
        Get-ServiceTask 'ptk-first' | Should -BeNullOrEmpty
        Test-Path (Get-InstallFolder 'ptk-first') | Should -BeFalse
        Get-OwnSid 'ptk-first' | Should -BeNullOrEmpty
    }

    It 'refuses a folder that other users can change, and lets the old version run' {
        $folder = New-App 'ptk-check' @() 'Start-Sleep 1000'
        $null = Install-App 'ptk-check'
        $id = (Get-RunState 'ptk-check').ProcessId
        $null = icacls.exe $folder /grant '*S-1-5-32-545:(OI)(CI)M'
        Install-App 'ptk-check' 2 | Should -BeLike '*Other users can change what this service runs*'
        (Get-RunState 'ptk-check').ProcessId | Should -Be $id
        Get-Process -Id $id | Should -Not -BeNullOrEmpty
    }

    It 'stays stopped until it is started again' {
        $null = New-App 'ptk-stop' @() 'Start-Sleep 1000'
        $null = Install-App 'ptk-stop'
        $null = Invoke-Checked "$windows\service.ps1" 'stop', 'ptk-stop'
        # Longer than the interval in which the task looks after run.ps1
        Start-Sleep 70
        (Get-RunState 'ptk-stop').State | Should -Be 'stopped'
        $null = Invoke-Checked "$windows\service.ps1" 'start', 'ptk-stop'
        Wait-Until { Test-Running 'ptk-stop' }
    }

    It 'does not follow a link that the service put in the place of its folders' {
        $victim = "$root\victim"
        $null = New-Item -ItemType Directory $victim -Force
        Set-Content "$victim\keep.txt" 'x'
        $before = (Get-Acl $victim).Sddl
        $folder = New-App 'ptk-link' 'WRITABLE_PATH=./data' 'Start-Sleep 1000'
        $null = Install-App 'ptk-link'
        $null = Invoke-Script "$windows\service.ps1" 'stop', 'ptk-link'
        $logs = Get-LogFolder 'ptk-link'
        foreach ($path in "$folder\data", $logs) {
            Remove-Item $path -Recurse -Force
            $null = cmd.exe /c mklink /J $path $victim
            Install-App 'ptk-link' 2 | Should -BeLike '*is a link to another folder*'
            if ($path -ne $logs) { cmd.exe /c rd $path; $null = New-Item -ItemType Directory $path }
        }
        $null = Invoke-Checked "$windows\uninstall.ps1" '-Name', 'ptk-link'
        Test-Path (Get-InstallFolder 'ptk-link') | Should -BeFalse
        Get-ChildItem $victim | ForEach-Object Name | Should -Be 'keep.txt'
        (Get-Acl $victim).Sddl | Should -Be $before
    }

    It 'runs as a user with a password, and checks the password before it stops anything' {
        $password = 'Aa1!' + [guid]::NewGuid().ToString('N').Substring(0, 10) # net.exe asks questions about longer ones
        try {
            $null = net.exe user ptk-user $password /add
            # A script with a credential needs a PowerShell of its own.
            function Install-WithLogin([string]$Text) {
                $code = "`$p = ConvertTo-SecureString '$Text' -AsPlainText -Force; " +
                    "& '$repo\windows\install.ps1' -Config '$root\ptk-login\service.conf' -Credential (New-Object pscredential 'ptk-user', `$p); exit `$LASTEXITCODE"
                return Invoke-Code $code
            }
            $folder = New-App 'ptk-login' 'WRITABLE_PATH=./data' '"user: $env:USERNAME"; Start-Sleep 1000'
            $null = Install-App 'ptk-login'
            $id = (Get-RunState 'ptk-login').ProcessId
            $before = Get-OwnSid 'ptk-login'
            Add-Content "$folder\service.conf" 'ACCOUNT=ptk-user'
            Install-App 'ptk-login' 2 | Should -BeLike '*needs its password*'
            $result = Install-WithLogin 'wrong'
            $result.Code | Should -Be 2 -Because $result.Output
            $result.Output | Should -BeLike '*does not accept the password*'
            $result = Install-WithLogin $password
            $result.Code | Should -Be 2 -Because $result.Output
            $result.Output | Should -BeLike "*lacks the right 'Log on as a batch job'*"
            (Get-RunState 'ptk-login').ProcessId | Should -Be $id
            # This group has the right on every Windows.
            $null = net.exe localgroup ((Get-LocalGroup -SID 'S-1-5-32-559').Name) ptk-user /add
            $result = Install-WithLogin $password
            $result.Code | Should -Be 0 -Because "$($result.Output) $($result.Error)"
            Get-Log 'ptk-login' | Should -BeLike '*user: ptk-user*'
            # The account of its own is gone, with its rights.
            $before | Should -Not -BeNullOrEmpty
            Get-OwnSid 'ptk-login' | Should -BeNullOrEmpty
            foreach ($path in (Get-InstallFolder 'ptk-login'), "$folder\data") {
                Get-Reader $path | Should -Not -Contain $before
            }
        } finally {
            Remove-App 'ptk-login'
            $null = net.exe user ptk-user /delete
        }
    }

    It 'comes back when run.ps1 itself is killed' {
        $null = New-App 'ptk-kill' @() 'Start-Sleep 1000'
        $null = Install-App 'ptk-kill'
        $id = (Get-RunState 'ptk-kill').ProcessId
        $runner = (Get-CimInstance Win32_Process -Filter "ProcessId=$id").ParentProcessId
        Stop-Process -Id $runner -Force
        Start-Sleep 2
        Get-Process -Id $id -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Wait-Until { (Test-Running 'ptk-kill') -and (Get-RunState 'ptk-kill').ProcessId -ne $id } 100
    }
}

Describe 'A scheduled job' -Tag Job {
    AfterEach { Remove-TestApp }

    It 'runs on schedule and on demand' {
        $folder = New-App 'ptk-job' 'SCHEDULE=every 1m', 'WRITABLE_PATH=./data' 'Add-Content "$PSScriptRoot\data\runs" x'
        Install-App 'ptk-job' | Should -BeLike '*Next run*'
        Test-Path "$folder\data\runs" | Should -BeFalse
        $null = Invoke-Checked "$windows\service.ps1" 'start', 'ptk-job'
        # The first start of a new account: Windows creates its profile, which took up to 26 seconds on a runner.
        Wait-Until { Test-Path "$folder\data\runs" } 60
        Wait-Until { @(Get-Content "$folder\data\runs").Count -ge 2 } 80
        Invoke-Toolkit 'stop', 'ptk-job' | Should -BeLike '*Its next run: *'
        Invoke-Toolkit 'status', 'ptk-job' | Should -BeLike '*NextRun*'
        $audit = Invoke-Script "$repo\toolkit.ps1" 'audit', 'ptk-job'
        $audit.Output | Should -BeLike '*ok    What is installed is what service.conf says*ok    The job ran without an error the last time*This server*' -Because $audit.Error
        $audit.Output | Should -Not -BeLike '*Only a person can tell*'
    }

    It 'backs up files in the example, and gets them back' {
        try {
            $restic = "$env:ProgramFiles\restic"
            $null = New-Item -ItemType Directory $restic, "$root\repo" -Force
            curl.exe --fail --silent --show-error --location --retry 3 --output "$restic\restic.zip" https://github.com/restic/restic/releases/download/v0.20.0/restic_0.20.0_windows_amd64.zip
            Expand-Archive "$restic\restic.zip" $restic -Force
            Move-Item "$restic\restic_*.exe" "$restic\restic.exe" -Force
            [Environment]::SetEnvironmentVariable('Path', "$restic;" + [Environment]::GetEnvironmentVariable('Path', 'Machine'), 'Machine')
            Copy-Item "$repo\examples\files-backup", "$repo\examples\program" $root -Recurse -Force
            $null = New-Item -ItemType Directory "$root\program\data" -Force
            Set-Content "$root\program\data\visits.txt" '42'
            Set-Content "$root\files-backup\restic.env" 'RESTIC_PASSWORD=test', "RESTIC_REPOSITORY=$root\repo"
            Install-App 'files-backup' | Should -BeLike '*can read *restic.env*'
            # The command that the note prints
            $null = icacls.exe "$root\files-backup\restic.env" /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F'
            (Invoke-Script "$windows\install.ps1" '-Config', "$root\files-backup\service.conf", '-Check').Output | Should -Not -BeLike '*NOTE*'
            $null = Invoke-Script "$windows\service.ps1" 'start', 'example-files-backup'
            Wait-Until { (Get-Log 'example-files-backup') -like '*Ended with exit code*' } 90
            Get-Log 'example-files-backup' | Should -BeLike '*no errors were found*Ended with exit code 0*'
            $variables = @{ RESTIC_PASSWORD = 'test'; RESTIC_REPOSITORY = "$root\repo" }
            $result = Invoke-Tool "$restic\restic.exe" @('restore', 'latest', '--target', "$root\restored") $variables
            $result.Code | Should -Be 0 -Because $result.Error
            Get-ChildItem "$root\restored" -Recurse -Filter visits.txt | Get-Content | Should -Be '42'
        } finally { $null = Invoke-Script "$windows\uninstall.ps1" '-Name', 'example-files-backup' }
    }

    It 'has the triggers of its schedule' {
        $folder = New-App 'ptk-plan' 'SCHEDULE=weekly Mon,Thu 03:00' 'exit 0'
        $null = Install-App 'ptk-plan'
        $trigger = (Get-ServiceTask 'ptk-plan').Triggers[0]
        $trigger.DaysOfWeek | Should -Be 18 # Monday 2, Thursday 16
        $trigger.StartBoundary | Should -BeLike '*T03:00:00*'
        (Get-Content "$folder\service.conf") -replace 'weekly.*', 'daily 04:30' | Set-Content "$folder\service.conf"
        $null = Install-App 'ptk-plan'
        (Get-ServiceTask 'ptk-plan').Triggers[0].StartBoundary | Should -BeLike '*T04:30:00*'
    }
}

Describe 'A native Windows service' -Tag Native {
    AfterEach { Remove-TestApp }

    BeforeAll {
        # A real service, compiled with what every Windows brings along. It logs what it sees.
        $source = "$env:TEMP\ptk-service.cs"
        Set-Content $source @'
using System; using System.IO; using System.ServiceProcess;
class App : ServiceBase {
    static string[] arguments;
    static void Main(string[] args) { arguments = args; ServiceBase.Run(new App()); }
    protected override void OnStart(string[] args) {
        if (Environment.GetEnvironmentVariable("BROKEN") == "1") throw new Exception("broken");
        string folder = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "data");
        File.WriteAllText(Path.Combine(folder, "seen"), System.Security.Principal.WindowsIdentity.GetCurrent().Name + "|" + string.Join("|", arguments) + "|" + Environment.GetEnvironmentVariable("TEXT"));
    }
}
'@
        function New-NativeApp([string]$Name, [string[]]$Lines) {
            $folder = New-App $Name (@('TYPE=program', 'COMMAND=./app.exe', 'NATIVE_SERVICE=yes', 'WRITABLE_PATH=./data') + $Lines) ''
            New-Program $source "$folder\app.exe"
            return $folder
        }
    }

    It 'runs under its own account, with a quoted path, arguments and variables' {
        $folder = New-NativeApp 'ptk-native' 'ARGUMENT=a b', 'ARGUMENT=say "hi"', 'ENV=TEXT=50% x'
        Install-App 'ptk-native' | Should -BeLike '*ptk-native is running*'
        Get-Content "$folder\data\seen" | Should -Be 'NT SERVICE\ptk-native|a b|say "hi"|50% x'
        $service = Get-CimInstance Win32_Service -Filter "Name='ptk-native'"
        $service.PathName | Should -BeLike "`"$folder\app.exe`" *"
        $service.StartMode | Should -Be 'Auto'
        Stop-Process -Id $service.ProcessId -Force
        Wait-Until { $new = Get-CimInstance Win32_Service -Filter "Name='ptk-native'"; $new.State -eq 'Running' -and $new.ProcessId -ne $service.ProcessId } 30
        (Invoke-Script "$windows\uninstall.ps1" '-Name', 'ptk-native').Output | Should -BeLike '*was removed*'
        Get-Service 'ptk-native' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Test-Path "$folder\data\seen" | Should -BeTrue
    }

    It 'puts the old version back when the new one does not start' {
        $folder = New-NativeApp 'ptk-nback' 'ENV=TEXT=1'
        $null = Install-App 'ptk-nback'
        Add-Content "$folder\service.conf" 'ENV=BROKEN=1'
        Install-App 'ptk-nback' 1 | Should -BeLike '*Putting the previous version back*'
        (Get-Service 'ptk-nback').Status | Should -Be 'Running'
    }

    It 'leaves the service of somebody else alone' {
        try {
            $null = New-Service 'ptk-foreign' "$env:SystemRoot\System32\svchost.exe"
            $null = New-NativeApp 'ptk-foreign' @()
            Install-App 'ptk-foreign' 2 | Should -BeLike '*did not create it*'
            $null = Invoke-Checked "$windows\uninstall.ps1" @('-Name', 'ptk-foreign') 2
            Get-Service 'ptk-foreign' | Should -Not -BeNullOrEmpty
        } finally { $null = sc.exe delete ptk-foreign }
    }
}

Describe 'Docker as a scheduled task' -Tag Docker {
    AfterEach { Remove-TestApp }

    BeforeAll {
        if (Get-Service docker -ErrorAction SilentlyContinue) { Start-Service docker } # not always running on a new build machine
        $build = [Environment]::OSVersion.Version.Build
        $image = "mcr.microsoft.com/windows/nanoserver:$(if ($build -ge 26100) { 'ltsc2025' } else { 'ltsc2022' })"
        $null = docker pull --quiet $image
    }

    It 'runs a container, brings it back and keeps its volume' {
        try {
            $null = New-App 'ptk-docker' 'TYPE=docker', "IMAGE=$image", 'VOLUME=ptk-docker-data:C:\data', 'DOCKER_OPTION=--user=ContainerAdministrator',
                'ARGUMENT=cmd', 'ARGUMENT=/c', 'ARGUMENT=echo started>>C:\data\starts & echo hello from the container & ping -t 127.0.0.1 >nul' ''
            Install-App 'ptk-docker' | Should -BeLike '*ptk-docker is running*'
            Get-Log 'ptk-docker' | Should -BeLike '*hello from the container*'
            $first = docker ps -q --filter name=ptk-docker
            $audit = Invoke-Toolkit @('audit', 'ptk-docker') 1
            $audit | Should -BeLike '*HEALTH_URL is not set*FIX   ptk-docker runs as ContainerAdministrator*DOCKER_OPTION=--user=ContainerUser*FIX   ptk-docker can use all the memory*DOCKER_OPTION=--memory=1g*ok    ptk-docker can only be reached from this server*'
            # Windows containers do not know these.
            $audit | Should -Not -Match 'read-only|cap-drop|pids-limit'
            # The death of the docker command must not leave a container behind that blocks the restart.
            Stop-Process -Id (Get-RunState 'ptk-docker').ProcessId -Force
            Wait-Until { $id = docker ps -q --filter name=ptk-docker; $id -and $id -ne $first } 60
            (Invoke-Script "$windows\uninstall.ps1" '-Name', 'ptk-docker').Output | Should -BeLike '*docker volume rm ptk-docker-data*'
            docker ps -aq --filter name=ptk-docker | Should -BeNullOrEmpty
            docker volume ls -q | Should -Contain 'ptk-docker-data'
        } finally {
            Remove-App 'ptk-docker'
            $null = docker volume rm ptk-docker-data
        }
    }

    It 'leaves the container of somebody else alone' {
        try {
            $null = docker run -d --name ptk-other $image ping -t 127.0.0.1
            $null = New-App 'ptk-other' 'TYPE=docker', "IMAGE=$image" ''
            Install-App 'ptk-other' 2 | Should -BeLike '*this toolkit did not create it*'
            docker inspect -f '{{.State.Running}}' ptk-other | Should -Be 'true'
        } finally { $null = docker rm -f ptk-other }
    }

    It 'runs a Compose project' {
        $folder = New-App 'ptk-compose' 'TYPE=compose', 'ENV_FILE=./project.env' ''
        Set-Content "$folder\project.env" 'TEXT=from the file'
        Set-Content "$folder\compose.yaml" "services:`n  app:`n    image: $image`n    command: cmd /c `"echo text `${TEXT} & ping -t 127.0.0.1 >nul`""
        Install-App 'ptk-compose' | Should -BeLike '*ptk-compose is running*'
        Get-Log 'ptk-compose' | Should -BeLike '*text from the file*'
        # An update that fails brings the old file back, although the one on the disk still holds the mistake.
        Set-Content "$folder\compose.yaml" "services:`n  app:`n    image: $image`n    command: cmd /c exit 3"
        Install-App 'ptk-compose' 1 | Should -BeLike '*Putting the previous version back*'
        Wait-Until { Test-Running 'ptk-compose' }
        Wait-Until { docker ps -q --filter label=com.docker.compose.project=ptk-compose } 60
        Get-Content "$(Get-InstallFolder 'ptk-compose')\compose.yaml" -Raw | Should -BeLike '*ping -t*'
        # The files of the application are gone, also the one with the settings. The containers still have to stop.
        Remove-Item "$folder\compose.yaml", "$folder\project.env"
        $null = Invoke-Checked "$windows\uninstall.ps1" '-Name', 'ptk-compose'
        docker ps -aq --filter label=com.docker.compose.project=ptk-compose | Should -BeNullOrEmpty
    }
}
