# Runs a copy of the scripts from the first to the last command, with stubs.ps1 in the place of Task Scheduler, IIS and Docker.
# Needs no administrator rights and changes nothing outside of a temporary folder. That Windows does what the scripts ask for is
# proven by Services.Tests.ps1 and IisApp.Tests.ps1.
BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    . (Join-Path $repo 'windows\lib.ps1')
    $env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
    $exe = (Get-Process -Id $PID).Path
    # Not the TestDrive, because a program that still runs in it would keep Pester from deleting it.
    # Not $env:TEMP either: it can hold a short name such as RUNNER~1, and the scripts name the same folder in full.
    $root = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) "Temp\ptk scripts $PID"
    $copy = Join-Path $root 'toolkit'
    $stubs = Join-Path $root 'stubs'
    $apps = Join-Path $root 'Program Files'
    $null = New-Item -ItemType Directory $copy, $stubs, "$apps\production-toolkit" -Force
    Copy-Item "$repo\windows", "$repo\by-hand", "$repo\toolkit.ps1" $copy -Recurse
    # Windows sets the variable ProgramFiles anew for every process. So the copy of lib.ps1 changes it, before it does anything else.
    $lib = "`$env:ProgramFiles = '$apps'`n" + [System.IO.File]::ReadAllText("$copy\windows\lib.ps1") + "`n" + [System.IO.File]::ReadAllText("$PSScriptRoot\stubs.ps1")
    [System.IO.File]::WriteAllText("$copy\windows\lib.ps1", $lib)
    # shared.ps1 has its own functions after those. These two would change the accounts of this computer.
    Add-Content "$copy\by-hand\windows\shared.ps1" @(
        'function New-ProgramAccount([string]$Name) { [System.IO.File]::WriteAllText((Get-StubFile ''account''), $AccountMarker) }'
        'function Add-BatchRight([string]$Sid) { [System.IO.File]::AppendAllText((Get-StubFile ''rights''), "$Sid ") }'
    )
    $env:PTK_STUBS = $stubs
    # The tests stop and name the same processes as the stubs, so they take these functions from there.
    $script = [System.Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot\stubs.ps1", [ref]$null, [ref]$null)
    foreach ($function in $script.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -match '-Stub(File|Process)$' }, $false)) {
        . ([scriptblock]::Create($function.Extent.Text))
    }
    # A free one, so that two versions of PowerShell can run these tests at the same time.
    $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $script:port = $listener.LocalEndpoint.Port
    $listener.Stop()

    function Start-Toolkit([string[]]$Arguments) {
        return Invoke-Tool $exe (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "$copy\toolkit.ps1") + $Arguments)
    }
    # A script of by-hand\windows
    function Invoke-ByHand([string]$Script, [string[]]$Arguments, [int]$Code = 0) {
        $result = Invoke-Tool $exe (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "$copy\by-hand\windows\$Script") + $Arguments)
        $result.Code | Should -Be $Code -Because "$Script $Arguments`: $($result.Output) $($result.Error)"
        $result.Error | Should -BeNullOrEmpty
        return $result.Output
    }
    function Invoke-Toolkit([string[]]$Arguments, [int]$Code = 0) {
        $result = Start-Toolkit $Arguments
        $result.Code | Should -Be $Code -Because "$Arguments`: $($result.Output) $($result.Error)"
        $result.Error | Should -BeNullOrEmpty
        return $result.Output
    }
    # Whether the server passes depends on the computer, so the exit code does not count.
    function Get-Audit([string]$Name) {
        $result = Start-Toolkit 'audit', $Name
        $result.Error | Should -BeNullOrEmpty
        return $result.Output
    }
    function Get-Lock([string]$Name) {
        return New-Object System.IO.FileStream("$apps\production-toolkit\$Name.lock", [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    }
    # Asks until it gets the answer, for at most 30 seconds. Returns the last one.
    function Wait-Answer([scriptblock]$Ask, [string]$Answer) {
        $end = [DateTime]::UtcNow.AddSeconds(30)
        do {
            $now = try { "$(& $Ask)" } catch { "$_" }
            if ($now -eq $Answer) { break }
            Start-Sleep -Milliseconds 200
        } while ([DateTime]::UtcNow -lt $end)
        return $now
    }
    function Edit-File([string]$File, [string]$Old, [string]$New) { [System.IO.File]::WriteAllText($File, [System.IO.File]::ReadAllText($File).Replace($Old, $New)) }
}

AfterAll {
    foreach ($file in Get-ChildItem "$stubs\*.pid") { Stop-StubProcess $file.BaseName }
    # A program that was just stopped can hold its folder for a moment.
    $null = Wait-Answer { Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue; Test-Path $root } 'False'
    $env:PTK_STUBS = $null
}

Describe 'A program' {
    BeforeAll {
        $script:folder = "$apps\kit"
        $script:config = "$folder\service.conf"
        foreach ($version in '1.0.0', '1.1.0', '1.2.0') {
            $release = "$folder\releases\$version"
            $null = New-Item -ItemType Directory $release -Force
            Set-Content "$release\version.txt" $version
            $null = & "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$release\app.exe" "$PSScriptRoot\app.cs"
        }
        function Get-Answer { return (Invoke-WebRequest http://127.0.0.1:$port/ -UseBasicParsing -TimeoutSec 5).Content }
        function Get-Reader([string]$Path) { return @((Get-Acl $Path).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | ForEach-Object { $_.IdentityReference.Value }) }
    }

    It 'is created, checked and installed' {
        Invoke-Toolkit 'new', 'kit', '-Program', 'releases\1.0.0\app.exe', '-Port', "$port", '-Data', 'data' | Should -BeLike "*toolkit.ps1' install kit*"
        Invoke-Toolkit 'check', 'kit' | Should -BeLike '*All checks passed*'
        Test-Path "$apps\production-toolkit\kit" | Should -BeFalse
        $null = icacls.exe $folder /grant '*S-1-5-32-545:(OI)(CI)RX'
        Invoke-Toolkit 'install', 'kit' | Should -BeLike "*Closing $folder`: from now on, only administrators and the service can read it*kit is running*"
        Get-Reader $folder | Should -Not -Contain 'S-1-5-32-545'
        Get-Reader $folder | Should -Contain 'S-1-5-19'
        Get-Answer | Should -Be '1.0.0'
        Test-Path "$apps\production-toolkit\kit\unfinished" | Should -BeFalse
        Get-ChildItem "$apps\production-toolkit\*.lock" | Should -BeNullOrEmpty
    }

    It 'is updated, and a broken version is taken back' {
        $null = Invoke-Toolkit 'update', 'kit', '1.1.0'
        Get-Answer | Should -Be '1.1.0'
        $before = [System.IO.File]::ReadAllText($config)
        # As long as service.conf names the version that does not run, nobody else may install from it.
        $watch = [hashtable]::Synchronized(@{ Go = $true; Seen = 0; Open = 0 })
        $shell = [powershell]::Create().AddScript({
                param($Watch, $Config, $Lock)
                function Test-New {
                    $stream = New-Object System.IO.FileStream($Config, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
                    try { return (New-Object System.IO.StreamReader($stream)).ReadToEnd().Contains('1.2.0') } finally { $stream.Dispose() }
                }
                while ($Watch.Go) {
                    if (-not (Test-New)) { Start-Sleep -Milliseconds 5; continue }
                    $Watch.Seen++
                    # Asked again afterwards, because the update could have ended in between.
                    if (-not [System.IO.File]::Exists($Lock) -and (Test-New)) { $Watch.Open++ }
                }
            }).AddArgument($watch).AddArgument($config).AddArgument("$apps\production-toolkit\kit.install.lock")
        $running = $shell.BeginInvoke()
        try { Invoke-Toolkit @('update', 'kit', '1.2.0') 1 | Should -BeLike '*Putting the previous version back*the version from before is there again*' } finally {
            $watch.Go = $false
            $null = $shell.EndInvoke($running)
            $shell.Dispose()
        }
        $watch.Seen | Should -BeGreaterThan 0
        $watch.Open | Should -Be 0
        # A file is no version. Refused before anything stops.
        Edit-File $config 'releases/1.1.0' 'releases/app-1.1.0.exe'
        Invoke-Toolkit @('update', 'kit', '1.2.0') 2 | Should -BeLike '*has to be a version*service.conf, line *'
        Get-Answer | Should -Be '1.1.0'
        [System.IO.File]::WriteAllText($config, $before)
        Invoke-Toolkit @('update', 'kit', '9.9.9') 2 | Should -BeLike '*releases\9.9.9*does not exist*'
        [System.IO.File]::ReadAllText($config) | Should -BeExactly $before
        Wait-Answer { Get-Answer } '1.1.0' | Should -Be '1.1.0'
    }

    It 'keeps its folder as it is at an update, and the audit says when every user can read it' {
        Get-Audit 'kit' | Should -BeLike '*ok    Ordinary users of this server cannot read the program*'
        $null = icacls.exe $folder /grant '*S-1-5-32-545:(OI)(CI)RX'
        try {
            $output = Invoke-Toolkit 'install', 'kit'
            $output | Should -Not -BeLike '*Closing *'
            Get-Reader $folder | Should -Contain 'S-1-5-32-545'
            Get-Audit 'kit' | Should -BeLike "*FIX   Every user of this server can read the program: *Run: icacls `"$folder`" /inheritance:r /remove:g `"*S-1-5-32-545`" /grant:r `"*S-1-5-32-544:(OI)(CI)F`" `"*S-1-5-18:(OI)(CI)F`"*"
        } finally { $null = icacls.exe $folder /remove:g '*S-1-5-32-545' }
    }

    It 'comes back also when its log cannot be shown' {
        Set-Content "$stubs\unreadable" ''
        try { Invoke-Toolkit @('update', 'kit', '1.2.0') 1 | Should -BeLike '*could not be read: this log is broken*Putting the previous version back*' } finally { Remove-Item "$stubs\unreadable" }
        Wait-Answer { Get-Answer } '1.1.0' | Should -Be '1.1.0'
    }

    It 'is not installed with a lock that nobody holds' {
        $call = "& '$copy\windows\install.ps1' -Config '$config' -HeldLock"
        foreach ($lock in '$null', '$true', "([System.IO.File]::OpenRead('$config'))") {
            $result = Invoke-Tool $exe @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', "$call $lock; exit `$LASTEXITCODE")
            $result.Code | Should -Be 2 -Because "$lock`: $($result.Output) $($result.Error)"
            $result.Output | Should -BeLike '*this is not the open lock of kit*'
        }
    }

    It 'says that nothing was changed when service.conf cannot be written' {
        $before = [System.IO.File]::ReadAllText($config)
        Set-ItemProperty $config IsReadOnly $true
        try { Invoke-Toolkit @('update', 'kit', '1.0.0') 2 | Should -Not -BeLike '*version from before*' } finally { Set-ItemProperty $config IsReadOnly $false }
        [System.IO.File]::ReadAllText($config) | Should -BeExactly $before
        Get-ChildItem "$apps\production-toolkit\*.lock" | Should -BeNullOrEmpty
    }

    It 'lets nobody else in between: <Command> during <Lock>' -ForEach @(
        @{ Command = 'install'; Lock = 'kit.install'; Message = '*Another installation of kit runs*' }
        @{ Command = 'update'; Lock = 'kit.install'; Message = '*Another installation of kit runs*' }
        @{ Command = 'uninstall'; Lock = 'kit.install'; Message = '*An installation of kit runs*' }
        @{ Command = 'update'; Lock = 'kit.update'; Message = '*another deployment runs*' }
    ) {
        $stream = Get-Lock $Lock
        try { Invoke-Toolkit (@($Command, 'kit') + @(if ($Command -eq 'update') { '1.0.0' })) 2 | Should -BeLike $Message } finally { $stream.Dispose() }
    }

    It 'is started, stopped and looked at' {
        Invoke-Toolkit 'status', 'kit' | Should -BeLike "*running*releases/1.1.0*:$port/ answers*"
        Invoke-Toolkit 'status' | Should -BeLike '*kit*running*./releases/1.1.0*'
        Invoke-Toolkit 'stop', 'kit' | Should -BeLike '*kit is not running*'
        $null = Invoke-Toolkit @('status', 'kit') 1
        Get-Audit 'kit' | Should -BeLike '*FIX   It does not run*'
        Invoke-Toolkit 'start', 'kit' | Should -BeLike '*kit is running*'
        Invoke-Toolkit 'restart', 'kit' | Should -BeLike '*kit is running*'
        Invoke-Toolkit 'logs', 'kit', '-Lines', '5' | Should -Not -BeNullOrEmpty
        Get-Audit 'kit' | Should -BeLike '*ok    What is installed is what service.conf says*ok    It runs*ok    */ answers*Each version has a folder*This server*to look at*'
    }

    It 'stops when its account cannot read the secrets, with the command that helps' {
        $null = icacls.exe "$folder\kit.env" /remove:g '*S-1-5-19'
        $output = Invoke-Toolkit @('check', 'kit') 2
        $output | Should -BeLike '*cannot read*kit.env*icacls*'
        $null = cmd.exe /c ($output -split '\r?\n')[-1].Trim()
        $null = Invoke-Toolkit 'check', 'kit'
    }

    It 'is removed, and its data and history stay' {
        Invoke-Toolkit 'uninstall', 'kit' | Should -BeLike '*kit was removed*'
        Test-Path "$apps\production-toolkit\kit" | Should -BeFalse
        Test-Path "$folder\data" | Should -BeTrue
        { Get-Answer } | Should -Throw
        Invoke-Toolkit 'history', 'kit' |
            Should -BeLike '*  installed  ./releases/1.0.0  by *  installed  ./releases/1.1.0*  failed, the previous version is back  ./releases/1.2.0*  removed  *'
    }

    It 'leaves nothing behind when the first installation fails' {
        Edit-File $config '1.1.0' '1.2.0'
        Invoke-Toolkit @('install', 'kit') 1 | Should -BeLike '*It was removed again*'
        Test-Path "$apps\production-toolkit\kit" | Should -BeFalse
    }
}

Describe 'Without administrator rights' {
    BeforeAll { Set-Content "$stubs\user" '' }
    AfterAll { Remove-Item "$stubs\user" }

    It 'nothing is created in Program Files' {
        Invoke-Toolkit @('new', 'mine', '-Program', 'app.exe') 2 | Should -BeLike '*mine needs administrator rights*Run as administrator*'
        Test-Path "$apps\mine" | Should -BeFalse
    }

    It 'a folder of the user works, and only the user can also read the secrets' {
        $folder = "$root\own\mine"
        Invoke-Toolkit 'new', 'mine', '-Program', 'app.exe', '-Folder', $folder | Should -BeLike "*Created $folder\service.conf*"
        Get-ChildItem $folder -Name | Should -Be 'mine.env', 'service.conf'
        $acl = Get-Acl "$folder\mine.env"
        $acl.AreAccessRulesProtected | Should -BeTrue
        $rules = foreach ($rule in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) { "$($rule.IdentityReference) $($rule.FileSystemRights)" }
        $rules | Sort-Object | Should -Be (@('S-1-5-18 FullControl', 'S-1-5-19 Read, Synchronize', 'S-1-5-32-544 FullControl',
                "$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value) Modify, Synchronize") | Sort-Object)
    }
}

Describe 'A job' {
    It 'is the same for the audit, however its schedule is sorted' {
        $null = New-Item -ItemType Directory "$apps\job\releases\1.0.0" -Force
        Copy-Item "$env:SystemRoot\System32\whoami.exe" "$apps\job\releases\1.0.0\app.exe"
        [System.IO.File]::WriteAllLines("$apps\job\service.conf", [string[]]('NAME=job', 'TYPE=program', 'COMMAND=./releases/1.0.0/app.exe', 'SCHEDULE=weekly Mon,Thu 03:00'))
        Invoke-Toolkit 'install', 'job' | Should -BeLike '*Next run: tomorrow*'
        Invoke-Toolkit 'start', 'job' | Should -BeLike '*job runs now*'
        Wait-Answer { $null -eq (Get-StubProcess 'job') } 'True' | Should -Be 'True'
        $plan = "$apps\production-toolkit\job\service.json"
        $json = [System.IO.File]::ReadAllText($plan) | ConvertFrom-Json
        $json.Schedule = [pscustomobject]@{ Days = $json.Schedule.Days; Time = $json.Schedule.Time; Kind = $json.Schedule.Kind }
        [System.IO.File]::WriteAllText($plan, ($json | ConvertTo-Json -Depth 5))
        $audit = Get-Audit 'job'
        $audit | Should -BeLike '*ok    What is installed is what service.conf says*ok    The job ran without an error the last time*'
        $audit | Should -Not -BeLike '*Only a person*'
        Invoke-Toolkit 'stop', 'job' | Should -BeLike '*Its next run: tomorrow*'
        $null = Invoke-Toolkit 'uninstall', 'job'
    }
}

Describe 'A site in IIS' {
    BeforeAll {
        $script:folder = "$apps\site"
        foreach ($version in '1.0.0', '1.2.0') {
            $null = New-Item -ItemType Directory "$folder\releases\$version" -Force
            Set-Content "$folder\releases\$version\index.html" $version
        }
    }

    It 'can be removed with a second try, and an unfinished one is no version to go back to' {
        $null = Invoke-Toolkit 'new', 'site', '-Site', 'releases\1.2.0', '-HostName', 'app.example.test', '-Data', 'data'
        Edit-File "$folder\service.conf" 'HEALTH_TIMEOUT=60' 'HEALTH_TIMEOUT=4'
        Set-Content "$stubs\broken" ''
        Invoke-Toolkit @('install', 'site') 1 | Should -BeLike "*could not be removed completely*toolkit.ps1' uninstall site*"
        Invoke-Toolkit @('install', 'site') 2 | Should -BeLike "*did not come to its end*toolkit.ps1' uninstall site*"
        Invoke-Toolkit @('uninstall', 'site') 1 | Should -BeLike "*was not removed completely*toolkit.ps1' uninstall site*"
        Remove-Item "$stubs\broken"
        Invoke-Toolkit 'uninstall', 'site' | Should -BeLike '*a note of this stub*site was removed*'
        Invoke-Toolkit 'history', 'site' | Should -BeLike '*failed, and it was not removed completely*not removed completely*removed  *'
    }

    It 'is installed, updated and taken back, with its variables' {
        Edit-File "$folder\service.conf" '1.2.0' '1.0.0'
        Add-Content "$folder\site.env" 'SECRET=old'
        # Everybody can see the files of a site without a program anyway, so its folder stays open.
        $null = icacls.exe $folder /grant '*S-1-5-32-545:(OI)(CI)RX'
        # Another program can have a certificate for this name. Without one of its own, the site does not come near it.
        Set-Content "$stubs\certificate" ''
        try { Invoke-Toolkit 'check', 'site' | Should -BeLike '*All checks passed*' } finally { Remove-Item "$stubs\certificate" }
        $output = Invoke-Toolkit 'install', 'site'
        $output | Should -BeLike '*site is running at http://app.example.test*'
        $output | Should -Not -BeLike '*Closing *'
        Set-Content "$folder\site.env" 'SECRET=new'
        Invoke-Toolkit @('update', 'site', '1.2.0') 1 | Should -BeLike '*answers with the error 500*Putting the previous version back*'
        Get-Content "$stubs\site" | Should -Be "$folder\releases\1.0.0"
        Get-Content "$apps\production-toolkit\site\variables.env" | Should -Be "DATA_FOLDER=$folder\data", 'SECRET=old'
        [System.IO.File]::ReadAllText("$apps\production-toolkit\site\service.json") | Should -Not -BeLike '*SECRET=*'
        Invoke-Toolkit 'stop', 'site' | Should -BeLike '*site is stopped*'
        $null = Invoke-Toolkit @('status', 'site') 1
        Invoke-Toolkit 'start', 'site' | Should -BeLike '*site is running*'
        $null = Invoke-Toolkit 'status', 'site'
        $null = Invoke-Toolkit 'logs', 'site'
        Get-Audit 'site' | Should -BeLike '*FIX   service.conf, its secrets*ok    It runs as IIS AppPool\site*FIX   It uses plain HTTP*'
        $null = Invoke-Toolkit 'uninstall', 'site'
    }
}

Describe 'Containers' {
    BeforeAll {
        # What install.ps1 would have written. It would also start a container.
        function Set-Installed([string]$Name) {
            $null = New-Item -ItemType Directory "$apps\production-toolkit\$Name\logs" -Force
            $plan = Invoke-Toolkit 'show', $Name | ConvertFrom-Json
            if ($plan.ComposeText) { $plan.ComposeText = [System.IO.File]::ReadAllText("$apps\$Name\compose.yaml") }
            [System.IO.File]::WriteAllText("$apps\production-toolkit\$Name\service.json", ($plan | ConvertTo-Json -Depth 5))
            Set-Content "$stubs\$Name.task" ''
            Set-StubProcess $Name (Get-Process -Id $PID)
            Set-Content "$apps\production-toolkit\$Name\logs\state.json" '{"State":"running","Starts":1,"ProcessId":1,"ExitCode":0,"Time":"now"}'
        }
    }
    # They name the process of this test.
    AfterAll { Remove-Item "$stubs\*.pid" }

    It 'are checked before an installation' {
        $null = Invoke-Toolkit 'new', 'box', '-Image', 'ghcr.io/me/box:1.0', '-Health', 'none'
        Invoke-Toolkit 'check', 'box' | Should -BeLike '*All checks passed*'
        $null = Invoke-Toolkit 'new', 'boxes', '-Compose', '-Health', 'none'
        Set-Content "$apps\boxes\compose.yaml" 'services:', '  a:', '    image: me/a:1.0'
        Invoke-Toolkit 'check', 'boxes' | Should -BeLike '*All checks passed*'
    }

    It 'are audited, and silence is no good news' {
        Set-Installed 'box'
        Get-Audit 'box' | Should -BeLike '*What is installed is what service.conf says*FIX   None of its containers runs*'
        Set-Content "$stubs\container" ('{"Name":"/box","User":"","Caps":null,"ReadOnly":false,"Memory":0,"Processes":null,"Privileged":false,"Network":"bridge",' +
            '"Mounts":[{"Source":"/var/run/docker.sock"}],"Ports":{"80/tcp":[{"HostIp":"0.0.0.0","HostPort":"8080"}],"81/tcp":null}}')
        Get-Audit 'box' |
            Should -BeLike '*box runs as root*--user*rights of root*--cap-drop=ALL*own files*--read-only*processes*--pids-limit=500*memory*--memory=1g*control Docker*port 8080*'
        Set-Content "$stubs\container" ('{"Name":"/box","User":"10001","Caps":["ALL"],"ReadOnly":true,"Memory":1073741824,"Processes":500,"Privileged":false,"Network":"bridge",' +
            '"Mounts":[],"Ports":{"80/tcp":[{"HostIp":"127.0.0.1","HostPort":"8080"}]}}')
        Get-Audit 'box' |
            Should -BeLike '*ok    box runs as the user 10001*ok    box has no*ok    box cannot*ok    box can start at most 500*ok    box can use at most 1024 MB*ok    box can only be reached from this server*'
    }

    It 'of a Compose project are compared with the installed file' {
        Set-Installed 'boxes'
        Get-Audit 'boxes' | Should -BeLike '*ok    What is installed is what service.conf says*'
        Add-Content "$apps\boxes\compose.yaml" '    read_only: true'
        Get-Audit 'boxes' | Should -BeLike '*FIX   service.conf, its secrets, or the toolkit have changed*'
    }
}

Describe 'By hand' {
    BeforeAll {
        $script:folder = "$apps\tool"
        $script:address = "http://127.0.0.1:$port/"
        $null = New-Item -ItemType Directory "$folder\logs", "$folder\data", "$folder\releases\empty0" -Force
        foreach ($version in '1.0.0', '1.1.0', '1.2.0') {
            $release = "$folder\releases\$version"
            $null = New-Item -ItemType Directory $release -Force
            Set-Content "$release\version.txt" $version
            $null = & "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$release\app.exe" "$PSScriptRoot\app.cs"
        }
        # With what the guide says about it: another last line
        Copy-Item "$copy\by-hand\windows\start.cmd", "$copy\by-hand\windows\backup.ps1" $folder
        Edit-File "$folder\start.cmd" '"C:\Program Files\nodejs\node.exe" server.js' '.\app.exe'
        Set-Content "$folder\settings.env" '# a comment', "PORT=$port"
        # The task runs as LOCAL SERVICE.
        $null = icacls.exe $folder /grant '*S-1-5-19:(OI)(CI)RX'
        function Get-Answer { return (Invoke-WebRequest $address -UseBasicParsing -TimeoutSec 5).Content }
    }
    AfterAll { Remove-Item "$stubs\web", "$stubs\stopped", "$stubs\*.service" -ErrorAction SilentlyContinue }

    It 'an account is created for one program, and only where that is possible' {
        $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        try {
            Invoke-ByHand 'new-account.ps1' $env:USERNAME | Should -BeLike "*The account $env:COMPUTERNAME\$env:USERNAME was created*"
            Invoke-ByHand 'new-account.ps1' $env:USERNAME | Should -BeLike '*is there already*'
            [System.IO.File]::ReadAllText("$stubs\rights") | Should -Be "$me $me "
            Set-Content "$stubs\account" 'the account of a person'
            Invoke-ByHand 'new-account.ps1' $env:USERNAME 2 | Should -BeLike '*this script did not create it*'
            Remove-Item "$stubs\account"
            Invoke-ByHand 'new-account.ps1' 'a-name-of-21-characte' 2 | Should -BeLike '*Windows allows 20 characters*'
            Set-Content "$stubs\controller" ''
            Invoke-ByHand 'new-account.ps1' $env:USERNAME 2 | Should -BeLike '*domain controller*managed account*'
            Test-Path "$stubs\account" | Should -BeFalse
        } finally { Remove-Item "$stubs\account", "$stubs\rights", "$stubs\controller" -ErrorAction SilentlyContinue }
    }

    It 'a task runs with the account of its program, and nobody sees the password' {
        $account = "$env:COMPUTERNAME\$env:USERNAME"
        function Get-Registered { return [System.IO.File]::ReadAllText("$stubs\own.account") }
        function Get-PasswordSet { return ([System.IO.File]::ReadAllText("$stubs\password") -split ' ')[1] }
        try {
            Invoke-ByHand 'register-task.ps1' @('own', "$folder\start.cmd", "$env:COMPUTERNAME\nobody-here") 2 | Should -BeLike '*does not know the account*new-account.ps1*'
            Set-Content "$stubs\account" 'the account of a person'
            Invoke-ByHand 'register-task.ps1' @('own', "$folder\start.cmd", $account) 2 | Should -BeLike '*was not created by new-account.ps1*'
            Set-Content "$stubs\account" 'production-toolkit: runs one program', 'off'
            Invoke-ByHand 'register-task.ps1' @('own', "$folder\start.cmd", $account) 2 | Should -BeLike '*is switched off*Enable-LocalUser*'
            Test-Path "$stubs\own.task", "$stubs\password" | Should -Be $false, $false

            Set-Content "$stubs\account" 'production-toolkit: runs one program'
            $output = Invoke-ByHand 'register-task.ps1' 'own', "$folder\start.cmd", $account
            $output | Should -BeLike "*The task own runs*as $account*"
            $first = Get-PasswordSet
            $first.Length | Should -Be 48
            $output.Contains($first) | Should -BeFalse
            Get-Registered | Should -BeExactly "$account $first"

            # Without a name, the account stays, and gets a new password.
            Invoke-ByHand 'register-task.ps1' 'own', "$folder\start.cmd" | Should -BeLike "*as $account*"
            Get-PasswordSet | Should -Not -BeExactly $first
            Get-Registered | Should -BeExactly "$account $(Get-PasswordSet)"

            # What else runs with this account would not start any more after a new password.
            $before = Get-PasswordSet
            Set-Content "$stubs\other.task" ''
            Set-Content "$stubs\other.account" "$account x"
            Invoke-ByHand 'register-task.ps1' @('own', "$folder\start.cmd") 2 | Should -BeLike "*$account also runs the task \other.*new-account.ps1*"
            Remove-Item "$stubs\other.*"
            Set-Content "$stubs\other.service" 'C:\ptk nothing\app.exe'
            [System.IO.File]::WriteAllText("$stubs\other.look", (ConvertTo-Json @{ StartName = ".\$env:USERNAME" }))
            Invoke-ByHand 'register-task.ps1' @('own', "$folder\start.cmd") 2 | Should -BeLike "*$account also runs the service other.*"
            Remove-Item "$stubs\other.*"
            Get-PasswordSet | Should -BeExactly $before
            Wait-Answer { Get-Answer } '1.0.0' | Should -Be '1.0.0'

            # The old program was stopped already, and comes back.
            Set-Content "$stubs\refuse" ''
            Invoke-ByHand 'register-task.ps1' @('own', "$folder\start.cmd") 1 | Should -BeLike '*ERROR: Windows refuses this task*was told to start again*run this script again*'
            Remove-Item "$stubs\refuse"
            Wait-Answer { Get-Answer } '1.0.0' | Should -Be '1.0.0'

            # An account that somebody has given to the task by hand is not exchanged without a word.
            Set-Content "$stubs\account" 'the account of a person'
            Invoke-ByHand 'register-task.ps1' @('own', "$folder\start.cmd") 2 | Should -BeLike '*was not created by new-account.ps1*'
            Invoke-ByHand 'register-task.ps1' 'own', "$folder\start.cmd", 'LOCAL SERVICE' | Should -BeLike '*as LOCAL SERVICE*'
            Get-Registered | Should -Be 'S-1-5-19 ServiceAccount'
        } finally {
            $null = Invoke-ByHand 'stop-task.ps1' 'own'
            Stop-StubProcess 'own'
            Remove-Item "$stubs\own.*", "$stubs\other.*", "$stubs\refuse", "$stubs\account", "$stubs\password" -ErrorAction SilentlyContinue
        }
    }

    It 'a task runs a program with start.cmd, also when it is registered a second time' {
        foreach ($i in 1, 2) {
            Invoke-ByHand 'register-task.ps1' 'tool', "$folder\start.cmd" | Should -BeLike '*The task tool runs*as LOCAL SERVICE*'
            Wait-Answer { Get-Answer } '1.0.0' | Should -Be '1.0.0'
        }
        [System.IO.File]::ReadAllText("$stubs\tool.task") | Should -BeExactly "/d /c `"`"$folder\start.cmd`"`""
    }

    It 'a program is updated, and a broken version is taken back' {
        $before = [System.IO.File]::ReadAllText("$folder\start.cmd")
        Invoke-ByHand 'update-task.ps1' 'tool', '1.1.0', $address | Should -BeLike "*tool: from 1.0.0 to 1.1.0*tool 1.1.0 runs*To go back: & '*update-task.ps1' tool 1.0.0 $address"
        Get-Answer | Should -Be '1.1.0'
        # Nothing else in the file has changed, not even the ends of the lines.
        [System.IO.File]::ReadAllText("$folder\start.cmd") | Should -BeExactly $before.Replace('VERSION=1.0.0', 'VERSION=1.1.0')
        Invoke-ByHand 'update-task.ps1' @('tool', '1.2.0', $address, '3') 1 | Should -BeLike '*The change to 1.2.0 failed*does not answer (asked for 3 seconds)*Putting 1.1.0 back*1.1.0 runs again*'
        Get-Answer | Should -Be '1.1.0'
        Test-Path "$folder\releases\update.lock" | Should -BeFalse
    }

    It 'a broken version is taken back also when nobody reads the output any more: <Lines>' -ForEach @{ Lines = 1 }, @{ Lines = 2 }, @{ Lines = 3 } {
        $before = Get-Process -Id (Get-Content "$stubs\tool.pid").Split(' ')[0]
        $command = "& '$copy\by-hand\windows\update-task.ps1' tool 1.2.0 $address 3 6>&1 | Select-Object -First $Lines; exit `$LASTEXITCODE"
        $result = Invoke-Tool $exe @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', $command)
        $result.Output | Should -BeLike 'tool: from 1.1.0 to 1.2.0*'
        [System.IO.File]::ReadAllText("$folder\start.cmd") | Should -BeLike '*VERSION=1.1.0*'
        Wait-Answer { Get-Answer } '1.1.0' | Should -Be '1.1.0'
        # It ends before the first change, or goes the whole way back.
        $before.HasExited | Should -Be ($Lines -gt 1)
        if ($Lines -gt 1) { $result.Code | Should -Be 1 }
        Test-Path "$folder\releases\update.lock" | Should -BeFalse
    }

    It 'does not say that the old version runs again when a step of the way back failed' {
        Set-ItemProperty "$folder\start.cmd" IsReadOnly $true
        try { $output = Invoke-ByHand 'update-task.ps1' @('tool', '1.0.0', $address, '3') 1 } finally { Set-ItemProperty "$folder\start.cmd" IsReadOnly $false }
        $output | Should -BeLike '*The change to 1.0.0 failed*Putting 1.1.0 back*1.1.0 did not come back completely*can be 1.0.0*'
        $output | Should -Not -BeLike '*runs*'
        Wait-Answer { Get-Answer } '1.1.0' | Should -Be '1.1.0'
    }

    It 'the last line of start.cmd names <Program>: <Message>' -ForEach @(
        @{ Program = 'node server.js'; Message = "names 'node' without its path*where.exe node*" }
        @{ Program = '@call "npm" start'; Message = "names 'npm' without its path*where.exe npm*" }
        @{ Program = '..\app.exe'; Message = "names '..\app.exe' without its path*" }
        @{ Program = '"%PTK_NOTHING%\bin\java.exe" -jar x.jar'; Message = "names '%PTK_NOTHING%\bin\java.exe' without its path*" }
        @{ Program = '"%ProgramFiles%\ptk-nothing\node.exe" server.js'; Message = 'names a program that is not there: ?:\*\ptk-nothing\node.exe*' }
        @{ Program = '"FOLDER\releases\%VERSION%\other.exe"'; Message = 'names a program that is not there: *\releases\1.1.0\other.exe*' }
    ) {
        Edit-File "$folder\start.cmd" '.\app.exe' $Program.Replace('FOLDER', $folder)
        try { Invoke-ByHand 'register-task.ps1' @('tool', "$folder\start.cmd") 2 | Should -BeLike "ERROR: The last line of *start.cmd $Message" } finally {
            Edit-File "$folder\start.cmd" $Program.Replace('FOLDER', $folder) '.\app.exe'
        }
        Get-Answer | Should -Be '1.1.0'
    }

    It 'the answer of another program does not count as a success' {
        $other = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
        $other.Start()
        $url = "http://127.0.0.1:$($other.LocalEndpoint.Port)/"
        $other.Stop()
        $listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add($url)
        $listener.Start()
        $shell = [powershell]::Create().AddScript({ param($Listener) while ($Listener.IsListening) { $Listener.GetContext().Response.Close() } }).AddArgument($listener)
        $null = $shell.BeginInvoke()
        try { Invoke-ByHand 'update-task.ps1' @('tool', '1.0.0', $url, '3') 1 | Should -BeLike '*answers, although tool is stopped*Putting 1.1.0 back*' } finally { $listener.Close() }
        Wait-Answer { Get-Answer } '1.1.0' | Should -Be '1.1.0'
    }

    It 'nothing is changed when a check of an update fails: <Because>' -ForEach @(
        @{ Because = 'the version has no folder'; Arguments = 'tool', '9.9.9', 'URL'; Message = '*There is no folder *9.9.9*' }
        @{ Because = 'the folder is empty'; Arguments = 'tool', 'empty0', 'URL'; Message = '*empty0 is empty*' }
        @{ Because = 'it runs already'; Arguments = 'tool', '1.1.0', 'URL'; Message = '*runs 1.1.0 already*' }
        @{ Because = 'it is no version'; Arguments = 'tool', '..\1.0.0', 'URL'; Message = '*is not a version*' }
        @{ Because = 'there is no such task'; Arguments = 'other', '1.0.0', 'URL'; Message = '*There is no task other*' }
        @{ Because = 'it is no name'; Arguments = 'to*l', '1.0.0', 'URL'; Message = '*is not a name*' }
        @{ Because = 'it is no address'; Arguments = 'tool', '1.0.0', '127.0.0.1:8080'; Message = '*is not an address*' }
        @{ Because = 'the address is missing'; Arguments = 'tool', '1.0.0'; Message = '*is not an address*' }
        @{ Because = 'the time makes no sense'; Arguments = 'tool', '1.0.0', 'URL', '0'; Message = '*not a number of seconds*' }
    ) {
        Invoke-ByHand 'update-task.ps1' ($Arguments -replace '^URL$', $address) 2 | Should -BeLike $Message
        Get-Answer | Should -Be '1.1.0'
    }

    It 'two updates do not run at the same time' {
        $stream = New-Object System.IO.FileStream("$folder\releases\update.lock", [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try { Invoke-ByHand 'update-task.ps1' @('tool', '1.0.0', $address) 2 | Should -BeLike '*Another update of tool*' } finally {
            $stream.Dispose()
            Remove-Item "$folder\releases\update.lock"
        }
        Get-Answer | Should -Be '1.1.0'
    }

    It 'nobody but an administrator can use <Script>' -ForEach @(
        @{ Script = 'update-task.ps1'; Arguments = 'tool', '1.0.0', 'http://127.0.0.1/' }
        @{ Script = 'update-service.ps1'; Arguments = 'tool', '1.0.0', 'http://127.0.0.1/' }
        @{ Script = 'update-site.ps1'; Arguments = 'web', '1.0.0', 'http://127.0.0.1/' }
        @{ Script = 'stop-task.ps1'; Arguments = 'tool' }
        @{ Script = 'register-task.ps1'; Arguments = 'tool', 'FOLDER\start.cmd' }
        @{ Script = 'new-account.ps1'; Arguments = 'tool' }
        @{ Script = 'register-backup.ps1'; Arguments = 'tool', 'FOLDER\data', '\\backup.example.test\tool' }
        @{ Script = 'set-pool-variable.ps1'; Arguments = 'web', 'A', 'b' }
        @{ Script = 'production-check.ps1'; Arguments = 'tool', 'https://app.example.test/' }
    ) {
        Set-Content "$stubs\user" ''
        try { Invoke-ByHand $Script @($Arguments | ForEach-Object { $_.Replace('FOLDER', $folder) }) 2 | Should -BeLike '*needs administrator rights*' } finally { Remove-Item "$stubs\user" }
        Get-Answer | Should -Be '1.1.0'
    }

    It 'a version that others can change is refused' {
        $null = icacls.exe "$folder\releases\1.0.0" /grant '*S-1-5-32-545:(OI)(CI)M'
        try {
            $output = Invoke-ByHand 'update-task.ps1' @('tool', '1.0.0', $address) 2
            $output | Should -BeLike '*Other users can change what this service runs*1.0.0*'
            # This would also take the rights of the application away.
            $output | Should -Not -BeLike '*/inheritance:r*'
        } finally { $null = icacls.exe "$folder\releases\1.0.0" /remove:g '*S-1-5-32-545' }
        Get-Answer | Should -Be '1.1.0'
    }

    It 'a task that somebody else has created stays as it is' {
        foreach ($name in 'foreign', 'foreign-backup') { Set-Content "$stubs\$name.task" 'something else' }
        Invoke-ByHand 'register-task.ps1' @('foreign', "$folder\start.cmd") 2 | Should -BeLike '*was not created by register-task.ps1*'
        Invoke-ByHand 'stop-task.ps1' @('foreign') 2 | Should -BeLike '*was not created by register-task.ps1*'
        Invoke-ByHand 'register-backup.ps1' @('foreign', "$folder\data", '\\backup.example.test\tool') 2 | Should -BeLike '*does something else*'
        foreach ($name in 'foreign', 'foreign-backup') { Get-Content "$stubs\$name.task" | Should -Be 'something else' }
    }

    It 'a program is stopped, together with what cmd.exe has started' {
        Invoke-ByHand 'stop-task.ps1' 'tool' | Should -BeLike '*tool is stopped*Start-ScheduledTask tool*'
        { Get-Answer } | Should -Throw
        $null = Invoke-ByHand 'stop-task.ps1' 'tool'
    }

    It 'start.cmd says in the log what is missing, and puts a large log aside' {
        function Invoke-Start { return (Invoke-Tool "$env:SystemRoot\System32\cmd.exe" @('/d', '/c', "$folder\start.cmd")).Code }
        Rename-Item "$folder\settings.env" 'other.env'
        try { Invoke-Start | Should -Be 1 } finally { Rename-Item "$folder\other.env" 'settings.env' }
        [System.IO.File]::ReadAllText("$folder\logs\output.log") | Should -BeLike '*There is no settings.env*'
        Edit-File "$folder\start.cmd" 'VERSION=1.1.0' 'VERSION=1.2.0' # ends at once
        foreach ($size in 9MB, 11MB) {
            [System.IO.File]::WriteAllBytes("$folder\logs\output.log", (New-Object byte[] $size))
            Invoke-Start | Should -Be 3
            Test-Path "$folder\logs\output.old.log" | Should -Be ($size -gt 10MB)
        }
        (Get-Item "$folder\logs\output.log").Length | Should -Be 0
        Edit-File "$folder\start.cmd" 'VERSION=1.2.0' 'VERSION=1.1.0'
    }

    It 'a service is updated, and a broken version is taken back' {
        $path = "`"$folder\releases\{0}\app.exe`""
        $file = "$stubs\serve.service"
        [System.IO.File]::WriteAllText($file, ($path -f '1.0.0'))
        $env:PORT = "$port"
        try {
            Invoke-ByHand 'update-service.ps1' 'serve', '1.1.0', $address | Should -BeLike '*serve: from 1.0.0 to 1.1.0*serve 1.1.0 runs*'
            Get-Answer | Should -Be '1.1.0'
            [System.IO.File]::ReadAllText($file) | Should -Be ($path -f '1.1.0')
            Invoke-ByHand 'update-service.ps1' @('serve', '1.2.0', $address, '3') 1 | Should -BeLike '*Putting 1.1.0 back*1.1.0 runs again*'
            Get-Answer | Should -Be '1.1.0'
            [System.IO.File]::ReadAllText($file) | Should -Be ($path -f '1.1.0')
            Rename-Item "$folder\releases\1.0.0\app.exe" 'new.exe'
            Invoke-ByHand 'update-service.ps1' @('serve', '1.0.0', $address) 2 | Should -BeLike '*There is no program *1.0.0\app.exe*'
            Rename-Item "$folder\releases\1.0.0\new.exe" 'app.exe'
        } finally {
            $env:PORT = $null
            Stop-StubProcess 'serve'
        }
        Invoke-ByHand 'update-service.ps1' @('nothing', '1.0.0', $address) 2 | Should -BeLike '*There is no service nothing*'
        foreach ($case in @(
                @{ Path = 'C:\apps\tool\app.exe'; Message = '*needs a folder for each version*' }
                @{ Path = "$folder\releases\1.0.0\app.exe"; Message = '*has a space and no quotes*' }
                @{ Path = "`"$folder\releases\1.0.0\app.exe`" `"$folder\releases\1.1.0\x.dll`""; Message = '*needs a folder for each version*' }
            )) {
            [System.IO.File]::WriteAllText($file, $case.Path)
            Invoke-ByHand 'update-service.ps1' @('serve', '1.2.0', $address) 2 | Should -BeLike $case.Message
        }
    }

    It 'a site is updated, and a broken version is taken back' {
        $url = 'https://app.example.test/health'
        $file = "$stubs\web"
        [System.IO.File]::WriteAllText($file, "$folder\releases\1.0.0")
        Invoke-ByHand 'update-site.ps1' 'web', '1.1.0', $url | Should -BeLike '*web: from 1.0.0 to 1.1.0*web 1.1.0 runs*'
        [System.IO.File]::ReadAllText($file) | Should -Be "$folder\releases\1.1.0"
        Invoke-ByHand 'update-site.ps1' @('web', '1.2.0', $url, '3') 1 | Should -BeLike '*answers with the error 500*Putting 1.1.0 back*1.1.0 runs again*'
        [System.IO.File]::ReadAllText($file) | Should -Be "$folder\releases\1.1.0"
        Test-Path "$stubs\stopped" | Should -BeFalse
        Invoke-ByHand 'update-site.ps1' @('web', '1.0.0', 'https://other.example.test/health') 2 | Should -BeLike '*does not listen at https://other.example.test*'
        Invoke-ByHand 'update-site.ps1' @('nothing', '1.0.0', $url) 2 | Should -BeLike '*There is no site nothing*'
        Invoke-ByHand 'update-site.ps1' @('both', '1.0.0', $url) 2 | Should -BeLike '*pool shared also runs others*both/, other/*'
        [System.IO.File]::WriteAllText($file, 'C:\inetpub\web')
        Invoke-ByHand 'update-site.ps1' @('web', '1.0.0', $url) 2 | Should -BeLike '*needs a folder for each version*'
    }

    It 'what was installed with service.conf is left to service.conf' {
        $null = New-Item -ItemType Directory "$apps\production-toolkit\web" -Force
        Set-Content "$apps\production-toolkit\web\service.json" '{}'
        try {
            foreach ($call in @{ Script = 'update-site.ps1'; Arguments = 'web', '1.0.0', 'https://app.example.test/' }, @{ Script = 'set-pool-variable.ps1'; Arguments = 'web', 'A', 'b' }) {
                Invoke-ByHand $call.Script $call.Arguments 2 | Should -BeLike "*was installed with a service.conf*toolkit.ps1'*"
            }
        } finally { Remove-Item "$apps\production-toolkit\web" -Recurse }
    }

    It 'a password for a pool of IIS needs a pool, a name and a value' {
        Invoke-ByHand 'set-pool-variable.ps1' @('nothing', 'A', 'b') 2 | Should -BeLike '*There is no application pool nothing*'
        Invoke-ByHand 'set-pool-variable.ps1' @('web', 'A B', 'b') 2 | Should -BeLike '*is not the name of a variable*'
        Invoke-ByHand 'set-pool-variable.ps1' @('web', 'A', '-FromEnvironment') 2 | Should -BeLike '*A got no value*'
    }

    It 'a backup keeps the newest files, and deletes nothing when it fails' {
        $target = "$root\share"
        $null = New-Item -ItemType Directory $target, "$root\restored" -Force
        Set-Content "$folder\data\file.txt" 'the data'
        foreach ($day in 10..13) { Set-Content "$target\2020-01-$day-033000.zip" '' }
        # Not from this script, so not deleted either
        Set-Content "$target\2020-report.zip" ''
        function Invoke-Backup([string[]]$Arguments) {
            return (Invoke-Tool $exe (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "$folder\backup.ps1") + $Arguments)).Code
        }
        $open = [System.IO.File]::Open("$folder\data\file.txt", 'Open', 'ReadWrite', 'None')
        try { Invoke-Backup "$folder\data", $target, '3' | Should -Be 1 } finally { $open.Dispose() }
        (Get-ChildItem $target).Count | Should -Be 5
        Invoke-Backup "$folder\data\", "$target\", '3' | Should -Be 0
        $names = @(Get-ChildItem $target -Name | Sort-Object)
        $names.Count | Should -Be 4
        $names[0..1] | Should -Be '2020-01-12-033000.zip', '2020-01-13-033000.zip'
        $names | Should -Contain '2020-report.zip'
        & "$env:SystemRoot\System32\tar.exe" -x -f (Get-ChildItem $target | Where-Object Length -gt 50).FullName -C "$root\restored"
        Get-Content "$root\restored\data\file.txt" | Should -Be 'the data'
        Invoke-Backup "$folder\nothing", $target | Should -Be 2
        Invoke-Backup "$folder\data", "$root\nothing" | Should -Be 2
    }

    It 'a backup takes only for a link what leads elsewhere: <Kind>' -ForEach @(
        @{ Kind = 'a junction'; Tag = 'A0000003'; Link = $true }
        @{ Kind = 'a symbolic link'; Tag = 'A000000C'; Link = $true }
        @{ Kind = 'a kind that nobody here knows'; Tag = '80001234'; Link = $true }
        @{ Kind = 'a deduplicated file'; Tag = '80000013'; Link = $false }
        @{ Kind = 'a file in a cloud'; Tag = '9000601A'; Link = $false }
        @{ Kind = 'one that cannot be read'; Tag = ''; Link = $null }
    ) {
        $script = [System.Management.Automation.Language.Parser]::ParseFile("$folder\backup.ps1", [ref]$null, [ref]$null)
        foreach ($function in $script.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) { . ([scriptblock]::Create($function.Extent.Text)) }
        $entry = [pscustomobject]@{ Attributes = [System.IO.FileAttributes]'Archive, ReparsePoint'; FullName = "$root\nothing" }
        if ($null -eq $Link) { { Test-Link $entry } | Should -Throw; return }
        function Get-ReparseTag { return $Tag }
        Test-Link $entry | Should -Be $Link
    }

    It 'a backup does not follow a link out of the data, whenever the program creates it' {
        $target = "$root\share2"
        $null = New-Item -ItemType Directory $target, "$root\foreign\deep", "$folder\data\sub", "$root\tool2" -Force
        Set-Content "$root\foreign\secret.txt" 'of somebody else'
        function Invoke-Backup([string]$Script, [string]$Data) { return Invoke-Tool $exe @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $Script, $Data, $target) }
        function New-Link([string]$Path) { $null = cmd.exe /d /c "mklink /J `"$Path`" `"$root\foreign`"" }
        # Next to it, below it, and the folder itself
        foreach ($case in @{ Data = "$folder\data"; Link = "$folder\data\sub\link" }, @{ Data = "$root\tool2\data"; Link = "$root\tool2\data" }) {
            New-Link $case.Link
            try {
                $result = Invoke-Backup "$folder\backup.ps1" $case.Data
                $result.Code | Should -Be 1 -Because $result.Output
                $result.Output | Should -BeLike "ERROR: $($case.Link) is a link*"
            } finally { [System.IO.Directory]::Delete($case.Link) }
            Get-ChildItem $target | Should -BeNullOrEmpty
        }
        # While tar.exe runs: this one creates the link after its work.
        Set-Content "$root\tar.cmd" "@`"%SystemRoot%\System32\tar.exe`" %*", "@mklink /J `"$folder\data\late`" `"$root\foreign`" > nul"
        [System.IO.File]::WriteAllText("$root\backup.ps1", [System.IO.File]::ReadAllText("$folder\backup.ps1").Replace('"$env:SystemRoot\System32\tar.exe"', "'$root\tar.cmd'"))
        $result = Invoke-Backup "$root\backup.ps1" "$folder\data"
        $result.Code | Should -Be 1 -Because $result.Output
        $result.Output | Should -BeLike '*late is a link*'
        Get-ChildItem $target | Should -BeNullOrEmpty
        [System.IO.Directory]::Delete("$folder\data\late")
        (Invoke-Backup "$folder\backup.ps1" "$folder\data").Code | Should -Be 0
        Test-Path "$root\foreign\secret.txt" | Should -BeTrue
    }

    It 'a backup reports a success, and only that' {
        $target = "$root\share3"
        $null = New-Item -ItemType Directory $target -Force
        # Without the long wait between two tries
        $script = "$root\report.ps1"
        [System.IO.File]::WriteAllText($script, [System.IO.File]::ReadAllText("$folder\backup.ps1").Replace('Start-Sleep -Seconds 5', 'Start-Sleep -Milliseconds 50'))
        [System.IO.File]::ReadAllText($script) | Should -BeLike '*-Milliseconds 50*'
        $free = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
        $free.Start()
        $server = "http://127.0.0.1:$($free.LocalEndpoint.Port)/"
        $free.Stop()
        $listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add($server)
        $calls = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
        $shell = [powershell]::Create().AddScript({
                param($Listener, $Calls)
                while ($Listener.IsListening) {
                    $context = $Listener.GetContext()
                    $null = $Calls.Add($context.Request.RawUrl)
                    # The first one fails, as a monitoring does that is just being updated.
                    if ($Calls.Count -eq 1) { $context.Response.StatusCode = 503 }
                    $context.Response.Close()
                }
            }).AddArgument($listener).AddArgument($calls)
        function Invoke-Backup([string]$Data, [string]$Report) {
            return Invoke-Tool $exe @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $script, $Data, $target, '-Report', $Report)
        }
        $listener.Start()
        $null = $shell.BeginInvoke()
        try {
            $open = [System.IO.File]::Open("$folder\data\file.txt", 'Open', 'ReadWrite', 'None')
            try { (Invoke-Backup "$folder\data" "${server}ping/hidden?status=up&msg=OK").Code | Should -Be 1 } finally { $open.Dispose() }
            (Invoke-Backup "$folder\nothing" "${server}ping/hidden?status=up&msg=OK").Code | Should -Be 2
            $calls.Count | Should -Be 0
            $result = Invoke-Backup "$folder\data" "${server}ping/hidden?status=up&msg=OK"
            $result.Code | Should -Be 0 -Because $result.Output
            $result.Output | Should -BeLike '*.zip, * KB*Reported to 127.0.0.1*'
            $result.Output | Should -Not -BeLike '*hidden*'
            $calls -join ' ' | Should -Be '/ping/hidden?status=up&msg=OK /ping/hidden?status=up&msg=OK'
        } finally { $listener.Close() }
        # Nobody answers any more. The backup is complete all the same. And it gets another name, also within the same second.
        $before = @(Get-ChildItem $target).Count
        $result = Invoke-Backup "$folder\data" "${server}ping/hidden"
        $result.Code | Should -Be 0 -Because $result.Output
        $result.Output | Should -BeLike '*.zip, * KB*NOTE: The backup is complete, but 127.0.0.1 was not told*'
        $result.Output | Should -Not -BeLike '*hidden*'
        @(Get-ChildItem $target).Count | Should -Be ($before + 1)
        $result = Invoke-Backup "$folder\data" 'https://monitoring.example.test:99999/hidden'
        $result.Code | Should -Be 2
        $result.Output | Should -BeLike 'ERROR: *is not an address that can be called*'
        $result.Output | Should -Not -BeLike '*hidden*'
        @(Get-ChildItem $target).Count | Should -Be ($before + 1)
    }

    It 'knows a managed account by the end of its name, also where Windows lists the accounts of the domain as its own' {
        $script = [System.Management.Automation.Language.Parser]::ParseFile("$copy\by-hand\windows\shared.ps1", [ref]$null, [ref]$null)
        . ([scriptblock]::Create($script.Find({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Get-TaskAccount' }, $false).Extent.Text))
        function Get-CommandText { return 'new-account.ps1' }
        function Get-LocalUser { return [pscustomobject]@{ Name = 'my-app$'; Description = ''; Enabled = $true } }
        function Get-AccountName { return $fullName }
        $script:AccountMarker = 'production-toolkit: runs one program' # which the function reads
        $fullName = 'EXAMPLE\my-app$'
        (Get-TaskAccount 'S-1-5-21-1-2-3-1104').Kind | Should -Be 'managed'
        foreach ($fullName in 'EXAMPLE\somebody', "$env:COMPUTERNAME\my-app`$") { { Get-TaskAccount 'S-1-5-21-1-2-3-1104' } | Should -Throw '*was not created by new-account.ps1*' }
    }

    It 'knows an address that can be called, in <_>' -ForEach 'backup.ps1', 'shared.ps1' {
        $script = [System.Management.Automation.Language.Parser]::ParseFile("$copy\by-hand\windows\$_", [ref]$null, [ref]$null)
        . ([scriptblock]::Create($script.Find({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Test-ReportAddress' }, $false).Extent.Text))
        foreach ($good in 'https://monitoring.example.test/ping/x', 'http://127.0.0.1:3001/api/push/x?status=up&msg=OK&ping=', 'https://monitoring.example.test') { Test-ReportAddress $good | Should -BeTrue -Because $good }
        foreach ($wrong in 'ftp://monitoring.example.test/x', 'monitoring.example.test/x', 'https://', 'https:///x', 'https://monitoring.example.test/a b', "https://monitoring.example.test/a'b", 'https://monitoring.example.test/a"b',
            'https://monitoring.example.test:99999/x', 'http://[::1/x', '-Keep') { Test-ReportAddress $wrong | Should -BeFalse -Because $wrong }
    }

    It 'a report leaves the choice of TLS to Windows, and only repairs an old one' {
        $script = [System.Management.Automation.Language.Parser]::ParseFile("$copy\by-hand\windows\backup.ps1", [ref]$null, [ref]$null)
        . ([scriptblock]::Create($script.Find({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Send-Report' }, $false).Extent.Text))
        ${function:Invoke-WebRequest} = { return }
        $before = [Net.ServicePointManager]::SecurityProtocol
        try {
            [Net.ServicePointManager]::SecurityProtocol = 0
            Send-Report 'https://monitoring.example.test/x'
            [int][Net.ServicePointManager]::SecurityProtocol | Should -Be 0
            [Net.ServicePointManager]::SecurityProtocol = 'Tls11'
            Send-Report 'https://monitoring.example.test/x'
            "$([Net.ServicePointManager]::SecurityProtocol)" | Should -Be 'Tls11, Tls12'
        } finally { [Net.ServicePointManager]::SecurityProtocol = $before }
    }

    It 'the task of a backup gets the address of the monitoring' {
        $target = '\\backup.example.test\tool'
        try {
            Invoke-ByHand 'register-backup.ps1' 'tool', "$folder\data", $target | Should -Not -BeLike '*it calls*'
            [System.IO.File]::ReadAllText("$stubs\tool-backup.task") | Should -Not -BeLike '*-Report*'
            $output = Invoke-ByHand 'register-backup.ps1' 'tool', "$folder\data", $target, '-Report', 'https://monitoring.example.test/hidden'
            $output | Should -BeLike '*After each success, it calls monitoring.example.test.*'
            $output | Should -Not -BeLike '*hidden*'
            $before = [System.IO.File]::ReadAllText("$stubs\tool-backup.task")
            $before | Should -BeLike '*-Keep 14 -Report https://monitoring.example.test/hidden'
            Invoke-ByHand 'register-backup.ps1' @('tool', "$folder\data", $target, '-Report', 'https://monitoring.example.test:99999/hidden') 2 | Should -BeLike 'ERROR: What follows -Report is not an address that can be called.*'
            # A copy from before this parameter would fail every night.
            Edit-File "$folder\backup.ps1" '[string]$Report' '[string]$Other'
            Invoke-ByHand 'register-backup.ps1' @('tool', "$folder\data", $target, '-Report', 'https://monitoring.example.test/hidden') 2 | Should -BeLike '*is older than -Report*Copy-Item*'
            [System.IO.File]::ReadAllText("$stubs\tool-backup.task") | Should -BeExactly $before
        } finally {
            Copy-Item "$copy\by-hand\windows\backup.ps1" $folder
            Remove-Item "$stubs\tool-backup.task" -ErrorAction SilentlyContinue
        }
    }

    Context 'the check for production' {
        BeforeAll {
            $script:visitors = 'https://app.example.test/health'
            # It would ask a real server. By hand, this file is loaded after the stubs.
            Add-Content "$copy\by-hand\windows\shared.ps1" 'function Get-CertificateEnd { return [DateTime]::Now.AddDays([System.IO.File]::ReadAllText((Get-StubFile ''days''))) }'
            # One runspace for most of them, because each new process loads the same modules again. It gets the folders of this copy, so the
            # variables of this process come back at the end.
            $script:before = @{ ProgramFiles = $env:ProgramFiles; PSModulePath = $env:PSModulePath }
            if ($PSVersionTable.PSVersion.Major -ne 5) { $env:PSModulePath = "$PSHOME\Modules;$env:PSModulePath" }
            $script:window = [powershell]::Create()
            Set-Content "$stubs\server" ''
            function Invoke-Check([string]$Name, [string]$Address, [string]$Port) {
                $window.Commands.Clear()
                $window.Streams.ClearStreams()
                $null = $window.AddScript('param($File, $Name, $Address, $Port) & $File $Name $Address $Port', $true).AddArgument("$copy\by-hand\windows\production-check.ps1").AddArgument($Name).AddArgument($Address).AddArgument($Port).Invoke()
                return [pscustomobject]@{
                    Code = $window.Runspace.SessionStateProxy.GetVariable('LASTEXITCODE')
                    Output = @($window.Streams.Information | ForEach-Object { "$_" }) -join "`n"
                    Error = @($window.Streams.Error | ForEach-Object { "$_" }) -join "`n"
                }
            }
            # How much of the disk is free depends on the computer, so the exit code only has to fit to what is printed.
            function Get-Check([string]$Name, [string]$Port, [switch]$Process) {
                $result = if ($Process) {
                    Invoke-Tool $exe @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "$copy\by-hand\windows\production-check.ps1", $Name, $visitors, '-Port', $Port)
                } else { Invoke-Check $Name $visitors $Port }
                $result.Error | Should -BeNullOrEmpty
                $fixes = @($result.Output -split '\r?\n' | Where-Object { $_ -like '  FIX   *' }).Count
                $result.Code | Should -Be ([int]($fixes -gt 0)) -Because $result.Output
                $result.Output | Should -BeLike '*This server*free*Only a person can tell*to look at*'
                return $result.Output
            }
            # Without the part about the server, which depends on this computer
            function Get-Fix([string]$Output) { return @(($Output -csplit 'This server')[0] -split '\r?\n' | Where-Object { $_ -like '  FIX   *' }) }
            function Set-Look([string]$Name, [hashtable]$Look) { [System.IO.File]::WriteAllText("$stubs\$Name.look", ($Look | ConvertTo-Json)) }
            function Set-Public([string]$Who = 'everybody', [string]$Days = '90') {
                [System.IO.File]::WriteAllText("$stubs\public", $Who)
                [System.IO.File]::WriteAllText("$stubs\days", $Days)
            }
        }
        AfterAll {
            $window.Dispose()
            foreach ($name in $before.Keys) { Set-Item "env:$name" $before[$name] }
            Remove-Item "$stubs\server"
        }
        BeforeEach {
            Set-Public
            [System.IO.File]::WriteAllLines("$stubs\listen", [string[]]"127.0.0.1 $port")
            [System.IO.File]::WriteAllText("$stubs\serve.service", "`"$folder\releases\1.1.0\app.exe`"")
            [System.IO.File]::WriteAllText("$stubs\tool.task", "/d /c `"`"$folder\start.cmd`"`"")
            # They only have to be there, so they name the process of this test.
            foreach ($name in 'serve', 'tool') { Set-StubProcess $name (Get-Process -Id $PID) }
        }
        AfterEach { Remove-Item "$stubs\*.look", "$stubs\*.pid", "$stubs\*.service", "$stubs\*.result", "$stubs\*-backup.task", "$stubs\web", "$stubs\listen", "$stubs\stopped", "$stubs\members" -ErrorAction SilentlyContinue }

        It 'finds nothing at a task that is as in the guide' {
            [System.IO.File]::WriteAllText("$stubs\tool-backup.task", "-File `"$folder\backup.ps1`" -Keep 14 -Report https://monitoring.example.test/hidden")
            $output = Get-Check 'tool' "$port" -Process
            Get-Fix $output | Should -BeNullOrEmpty
            $output | Should -BeLike ('tool, a scheduled task*ok    It runs*ok    It starts with the server*ok    Windows starts it again*ok    It runs as *It runs 1.1.0*ok    Only administrators can change its files*' +
                "ok    Only administrators and the application can read $folder\settings.env*ok    It listens only on this server*What visitors see*ok    $visitors answers, with*good until*" +
                'ok    http://app.example.test leads to HTTPS*The backup*ok    The backup ran without an error the last time, 2020-01-02 03:30*ok    The backup reports*This server*')
            $output | Should -Not -BeLike '*hidden*'
        }

        It 'finds what is wrong with a task' {
            Set-Look 'tool' @{ State = 'Ready'; UserId = 'S-1-5-18'; Boot = $false; Interval = $null }
            Set-Content "$stubs\listen" "0.0.0.0 $port"
            $null = icacls.exe "$folder\settings.env" /grant '*S-1-5-32-545:R'
            $null = icacls.exe "$folder\releases\1.1.0" /grant '*S-1-5-32-545:(OI)(CI)M'
            try { $output = Get-Check 'tool' "$port" -Process } finally {
                $null = icacls.exe "$folder\settings.env" /remove:g '*S-1-5-32-545'
                $null = icacls.exe "$folder\releases\1.1.0" /remove:g '*S-1-5-32-545'
            }
            $output | Should -BeLike ('*FIX   It does not run*output.log*FIX   It does not start with the server*register-task.ps1*FIX   Windows does not start it again*FIX   It runs as the system*' +
                "*FIX   Other users can change*releases\1.1.0*FIX   Other accounts can read *settings.env*icacls*FIX   Other computers can reach the application directly*port $port listens on 0.0.0.0*127.0.0.1 only*")
            $output | Should -BeLike '*LOOK  There is no task named tool-backup*'
            # Whoever can change the program can read it too.
            $output | Should -BeLike '*FIX   Every user of this server can read the program: *'
            Set-Look 'tool' @{ State = 'Disabled' }
            Get-Check 'tool' | Should -BeLike '*FIX   It is switched off*Enable-ScheduledTask tool*LOOK  It is not known on which port*-Port 8080*'
            Get-Check 'tool' '1' | Should -BeLike '*FIX   Nothing listens on port 1*'
            Edit-File "$folder\start.cmd" '.\app.exe' 'node server.js'
            try { Get-Check 'tool' | Should -BeLike "*FIX   The last line of *names 'node' without its path*" } finally { Edit-File "$folder\start.cmd" 'node server.js' '.\app.exe' }
        }

        It 'says when a task shares its account with other programs' {
            Get-Check 'tool' "$port" | Should -BeLike '*LOOK  Other programs can run as LOCAL SERVICE too*Its account, folders and rights*'
            Set-Look 'tool' @{ UserId = $env:USERNAME }
            Get-Check 'tool' "$port" | Should -Not -BeLike '*Other programs can run as*'
        }

        It 'finds a program that every user can read, with commands that close it: <Name>' -ForEach @(@{ Name = 'tool' }, @{ Name = 'serve' }, @{ Name = 'web' }) {
            $release = "$folder\releases\1.1.0"
            $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            if ($Name -eq 'web') {
                [System.IO.File]::WriteAllText("$stubs\web", $release)
                Set-Content "$release\web.config" '<configuration><system.webServer><aspNetCore processPath=".\app.exe" /></system.webServer></configuration>'
            }
            $null = icacls.exe $folder /remove:g '*S-1-5-19'
            $null = icacls.exe $folder /grant '*S-1-5-32-545:(OI)(CI)RX'
            $null = icacls.exe $release /grant '*S-1-5-11:(OI)(CI)RX'
            try {
                $output = Get-Check $Name "$port"
                $output | Should -BeLike '*FIX   Every user of this server can read the program: *, *'
                $commands = @($output -split '\r?\n' | Where-Object { $_ -match '\A\s+Run: icacls .*(1\.1\.0|tool)" /(inheritance|remove)' } | ForEach-Object { $_.Trim() -replace '\ARun: ' })
                # The person who runs them is an administrator. These tests run without that, so they give themselves a right too.
                foreach ($command in $commands) { $null = cmd.exe /d /c $(if ($command -like '*/grant:r*') { "$command *${me}:(OI)(CI)F" } else { $command }) }
                $commands.Count | Should -Be 2 -Because $output
                Get-Check $Name "$port" | Should -BeLike '*ok    Ordinary users of this server cannot read the program*'
                $rules = (Get-Acl $folder).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
                $account = if ($Name -eq 'web') { 'S-1-5-82-*' } else { 'S-1-5-19' }
                @($rules | Where-Object { $_.IdentityReference.Value -like $account }).Count | Should -Be 1
                @($rules | Where-Object { $_.IdentityReference.Value -match '\AS-1-5-(11|32-545)\z' }) | Should -BeNullOrEmpty
            } finally {
                $null = icacls.exe $folder /inheritance:e
                $null = icacls.exe $folder /remove:g '*S-1-5-32-545'
                $null = icacls.exe $release /remove:g '*S-1-5-11'
                $null = icacls.exe $folder /grant '*S-1-5-19:(OI)(CI)RX'
                Remove-Item "$release\web.config" -ErrorAction SilentlyContinue
            }
        }

        It 'finds nothing at a service that is as in the guide, and its port by itself' {
            Set-Look 'serve' @{ Environment = 'ASPNETCORE_URLS=http://127.0.0.1:8080', 'SECRETS_FILE=C:\secrets.json' }
            $output = Get-Check 'serve'
            Get-Fix $output | Should -BeNullOrEmpty
            $output | Should -BeLike '*ok    Only administrators can change its files*ok    Ordinary users of this server cannot read the program*'
            $output | Should -BeLike ('serve, a Windows service*ok    It runs*ok    It starts with the server*ok    Windows starts it again after a crash*ok    It runs as NT AUTHORITY\LocalService*It runs 1.1.0*' +
                'ok    Only administrators can change its files*ok    No secret in its environment*ok    It listens only on this server*')
            Remove-Item "$stubs\listen"
            Get-Check 'serve' | Should -BeLike '*LOOK  It is not known on which port*'
        }

        It 'finds what is wrong with a service, and never shows a secret' {
            Set-Content "$folder\secrets.json" '{ "Password": "hidden" }'
            $null = icacls.exe "$folder\secrets.json" /grant '*S-1-5-32-545:R'
            Remove-Item "$stubs\serve.pid"
            Set-Look 'serve' @{ StartMode = 'Manual'; StartName = 'LocalSystem'; FailureActions = @(); Environment = 'DB_PASSWORD=hidden', 'Main=Server=db;Password=hidden', 'PORT=1' }
            try { $output = Get-Check 'serve' } finally { Remove-Item "$folder\secrets.json" }
            $output | Should -BeLike ('*FIX   It does not run*FIX   It does not start with the server*Set-Service serve*FIX   Windows does not start it again*sc.exe failure serve*FIX   It runs as the system*' +
                '*FIX   These look like secrets*: DB_PASSWORD, Main*FIX   Other accounts can read *secrets.json*')
            $output | Should -Not -BeLike '*hidden*'
        }

        It 'knows a service that gives up after some crashes, or stays down after an error' {
            # restart, restart, nothing: the default in the window of Windows
            Set-Look 'serve' @{ FailureActions = @(0) * 12 + 3, 0, 0, 0, 20, 0, 0, 0 + @(1, 0, 0, 0, 136, 19, 0, 0) * 2 + @(0) * 8 }
            Get-Check 'serve' | Should -BeLike '*FIX   Windows does not start it again after every crash*'
            # The second case of the account in the same run
            Set-Content "$stubs\members" 'S-1-5-19'
            Set-Look 'serve' @{ FailureActionsOnNonCrashFailures = 0 }
            Get-Check 'serve' | Should -BeLike '*FIX   Windows starts it again after a crash, but not when it ends with an error*sc.exe failureflag serve 1*FIX   It runs as *LocalService, an administrator*'
        }

        It 'knows a service without a folder for each version, and one without quotes' {
            [System.IO.File]::WriteAllText("$stubs\serve.service", "`"$folder\backup.ps1`"")
            Get-Check 'serve' | Should -BeLike '*FIX   There is no folder for each version*'
            [System.IO.File]::WriteAllText("$stubs\serve.service", "$folder\releases\1.1.0\app.exe")
            Get-Check 'serve' | Should -BeLike '*FIX   Its path has a space and no quotes*'
            # Neither its folder nor its program is known, so nothing is said about them. Nor does it say that the account is fine when
            # Windows cannot list the administrators.
            [System.IO.File]::WriteAllText("$stubs\serve.service", 'C:\ptk nothing\app.exe')
            Set-Content "$stubs\members" 'broken'
            $output = Get-Check 'serve'
            $output | Should -BeLike '*LOOK  It runs as *LocalService. Who is an administrator could not be read*net.exe localgroup*'
            $output | Should -Not -BeLike '*can change its files*'
            $output | Should -Not -BeLike '*ok    It runs as*'
        }

        It 'finds nothing at a site that is as in the guide' {
            [System.IO.File]::WriteAllText("$stubs\web", "$apps\files\releases\1.0.0")
            $null = New-Item -ItemType Directory "$apps\files\releases\1.0.0" -Force
            $output = Get-Check 'web'
            Get-Fix $output | Should -BeNullOrEmpty
            $output | Should -BeLike ('web, a site in IIS*ok    It runs, and IIS starts it again*ok    It starts with the server*ok    It runs as IIS AppPool\web, an account that no other site uses*It runs 1.0.0*' +
                'ok    Only administrators can change its files*What visitors see*')
            $output | Should -Not -BeLike '*port*'
            Set-Look 'web' @{ Identity = 'SpecificUser'; User = 'EXAMPLE\web$' }
            Get-Check 'web' | Should -BeLike '*ok    It runs as EXAMPLE\web$*'
        }

        It 'finds what is wrong with a site' {
            [System.IO.File]::WriteAllText("$stubs\web", 'C:\inetpub\ptk-nothing')
            Set-Look 'web' @{ State = 'Stopped'; AutoStart = 'false'; Identity = 'LocalSystem' }
            Get-Check 'web' | Should -BeLike ('*FIX   The site is stopped*start site web*FIX   It does not start with the server*apppool web /autoStart:true*' +
                '*FIX   Its application pool runs as LocalSystem*identityType:ApplicationPoolIdentity*FIX   The site leads to C:\inetpub\ptk-nothing*')
            Remove-Item "$stubs\web.look"
            Set-Content "$stubs\stopped" ''
            # The settings of the task are for LOCAL SERVICE, and not for a site.
            [System.IO.File]::WriteAllText("$stubs\web", "$folder\releases\1.1.0")
            Get-Check 'web' | Should -BeLike '*FIX   Its application pool web is stopped*FIX   Other accounts can read *settings.env*'
            Remove-Item "$stubs\stopped"
            Get-Check 'both' | Should -BeLike '*FIX   Its application pool also runs others*: other/*'
        }

        It 'looks at the address as a visitor does: <Who>, <Days> days' -ForEach @(
            @{ Who = 'nobody'; Days = '90'; Message = '*FIX   https://app.example.test/health does not work*error of this stub*' }
            @{ Who = 'here'; Days = '90'; Message = '*ok    https://app.example.test/health answers on this server, with*LOOK  https://app.example.test/health does not work from here: curl: (7) the error of this stub*ask from another computer*ok    The certificate is good*leads to HTTPS*' }
            @{ Who = 'everybody'; Days = '13'; Message = '*answers, with*FIX   The certificate ends on *Import a new one*' }
            @{ Who = 'everybody plain'; Days = '15'; Message = '*ok    The certificate is good*FIX   http://app.example.test does not lead to HTTPS*' }
        ) {
            Set-Public $Who $Days
            Get-Check 'serve' | Should -BeLike $Message
        }

        It 'looks at the last backup: <Result>' -ForEach @(
            @{ Result = '1'; Message = '*FIX   The backup failed the last time, with the result 1*LOOK  Nobody gets a message*' }
            @{ Result = '267011'; Message = '*LOOK  The backup has not run yet*' }
            @{ Result = '267009'; Message = '*ok    The backup runs at this moment*' }
        ) {
            Set-Content "$stubs\serve-backup.task" '-File backup.ps1 -Keep 14'
            [System.IO.File]::WriteAllText("$stubs\serve-backup.result", $Result)
            Get-Check 'serve' | Should -BeLike $Message
        }

        It 'does not take the address of the guide for a monitoring: <Address>' -ForEach @(
            @{ Address = 'https://monitoring.example.com/ping/my-app'; Real = $false }
            @{ Address = 'http://example.com:3001/x'; Real = $false }
            @{ Address = '"https://monitoring.example.com/ping/my-app"'; Real = $false }
            @{ Address = 'https://monitoring.example.community/x'; Real = $true }
            @{ Address = 'https://hc.example.test/monitoring.example.com'; Real = $true }
        ) {
            Set-Content "$stubs\serve-backup.task" "-File backup.ps1 -Keep 14 -Report $Address"
            $output = Get-Check 'serve'
            $output -clike '*ok    The backup reports to your monitoring*' | Should -Be $Real
            $output -clike '*LOOK  Nobody gets a message*' | Should -Be (-not $Real)
        }

        It 'says that it could not check, and never "something to fix": <Because>' -ForEach @(
            @{ Because = 'there is no such name'; Arguments = 'nothing', 'https://app.example.test/'; Message = '*There is no service, no scheduled task and no site*nothing*' }
            @{ Because = 'it is no name'; Arguments = "to'ol", 'https://app.example.test/'; Message = '*is not a name*' }
            @{ Because = 'it is no HTTPS'; Arguments = 'tool', 'http://app.example.test/'; Message = '*is not an address that starts with https://*' }
            @{ Because = 'the address is missing'; Arguments = 'tool'; Message = '*is not an address that starts with https://*' }
            @{ Because = 'the address has a space'; Arguments = 'tool', 'https://app.example.test/a b'; Message = '*is not an address that starts with https://*' }
            @{ Because = 'there is no such port in the address'; Arguments = 'tool', 'https://app.example.test:99999/'; Message = '*is not an address that starts with https://*' }
            @{ Because = 'it is no port'; Arguments = 'tool', 'https://app.example.test/', 'http'; Message = '*is not a port*' }
            @{ Because = 'there is no such port'; Arguments = 'tool', 'https://app.example.test/', '65536'; Message = '*is not a port*' }
        ) {
            $result = Invoke-Check @Arguments
            $result.Output | Should -BeLike "ERROR: $Message"
            $result.Code | Should -Be 2
        }

        It 'says that it could not check for a user, a foreign task, a service.conf, two of the same name, and an error of its own' {
            Set-Content "$stubs\user" ''
            try { Invoke-ByHand 'production-check.ps1' @('tool', $visitors) 2 | Should -BeLike '*needs administrator rights*' } finally { Remove-Item "$stubs\user" }
            Set-Content "$stubs\foreign.task" 'something else'
            Invoke-ByHand 'production-check.ps1' @('foreign', $visitors) 2 | Should -BeLike '*was not created by register-task.ps1*'
            $null = New-Item -ItemType Directory "$apps\production-toolkit\serve" -Force
            Set-Content "$apps\production-toolkit\serve\service.json" '{}'
            try { Invoke-ByHand 'production-check.ps1' @('serve', $visitors) 2 | Should -BeLike "*was installed with a service.conf*toolkit.ps1' audit serve*" } finally { Remove-Item "$apps\production-toolkit\serve" -Recurse }
            [System.IO.File]::WriteAllText("$stubs\web.service", "`"$folder\releases\1.1.0\app.exe`"")
            Invoke-ByHand 'production-check.ps1' @('web', $visitors) 2 | Should -BeLike '*a service web and a site web*'
            [System.IO.File]::WriteAllText("$stubs\days", 'no number')
            Invoke-ByHand 'production-check.ps1' @('serve', $visitors) 2 | Should -BeLike '*ERROR: *'
            Rename-Item "$copy\windows\audit-checks.ps1" 'gone.ps1'
            try { Invoke-ByHand 'production-check.ps1' @('serve', $visitors) 2 | Should -BeLike '*ERROR: *audit-checks.ps1*' } finally { Rename-Item "$copy\windows\gone.ps1" 'audit-checks.ps1' }
        }
    }

    It 'a runtime that others can change is refused, and one that is not there' {
        $file = "$folder\start.cmd"
        $before = [System.IO.File]::ReadAllText($file)
        $runtime = "$root\open\node.exe"
        $null = New-Item -ItemType Directory "$root\open" -Force
        try {
            Edit-File $file '.\app.exe' "`"$runtime`" server.js"
            Invoke-ByHand 'register-task.ps1' @('tool', $file) 2 | Should -BeLike "*names a program that is not there: $runtime*"
            Set-Content $runtime ''
            Invoke-ByHand 'register-task.ps1' @('tool', $file) 2 | Should -BeLike "*LOCAL SERVICE cannot read $runtime*"
            $null = icacls.exe "$root\open" /grant '*S-1-5-32-545:(OI)(CI)M'
            Invoke-ByHand 'register-task.ps1' @('tool', $file) 2 | Should -BeLike "*Other users can change what this service runs*node.exe*"
        } finally { [System.IO.File]::WriteAllText($file, $before) }
    }

    It 'a backup is registered with paths that have spaces, and only when backup.ps1 is there' {
        $task = "$stubs\tool-backup.task"
        Invoke-ByHand 'register-backup.ps1' 'tool', "$folder\data\", '\\backup.example.test\my tool\', '04:15', '7' | Should -BeLike '*tool-backup writes*every day at 04:15, and keeps 7 files*'
        [System.IO.File]::ReadAllText($task) |
            Should -BeExactly "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$folder\backup.ps1`" -Folder `"$folder\data`" -Target `"\\backup.example.test\my tool`" -Keep 7"
        $null = Invoke-ByHand 'register-backup.ps1' 'tool', "$folder\data", '\\backup.example.test\tool'
        [System.IO.File]::ReadAllText($task) | Should -BeLike '*-Target \\backup.example.test\tool -Keep 14'
        # The same task again, from a folder without a space, which needs no quotes
        Set-Content $task '-File C:\apps\tool\backup.ps1 -Folder C:\apps\tool\data'
        $null = Invoke-ByHand 'register-backup.ps1' 'tool', "$folder\data", '\\backup.example.test\tool'
        Invoke-ByHand 'register-backup.ps1' @('tool', "$folder\data", '\\backup.example.test\tool', '25:00') 2 | Should -BeLike '*is not a time*'
        Invoke-ByHand 'register-backup.ps1' @('tool', "$folder\data", 'share') 2 | Should -BeLike '*is not the whole path*'
        Remove-Item "$folder\backup.ps1"
        Invoke-ByHand 'register-backup.ps1' @('tool', "$folder\data", '\\backup.example.test\tool') 2 | Should -BeLike "*There is no *backup.ps1*Copy-Item '*"
    }
}
