# Installs, updates, breaks and removes real services and tasks. Needs administrator rights, and for the tag Docker an
# engine with Windows containers. Run it on a machine for tests, such as a CI runner.
#   Invoke-Pester tests\windows\Services.Tests.ps1 -TagFilter Task     (or Job, Native, Docker)
# The tags do not depend on each other.
BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    . (Join-Path $repo 'windows\lib.ps1')
    if (-not (Test-Administrator)) { throw 'These tests need administrator rights.' }
    # The scripts run in the edition of PowerShell that runs the tests. run.ps1 always runs in Windows PowerShell.
    $exe = (Get-Process -Id $PID).Path
    $env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
    # Below C:\Program Files only administrators can write, which the installer insists on.
    $root = Join-Path $env:ProgramFiles 'sdt tests'

    function New-App([string]$Name, [string[]]$Lines, [string]$Code) {
        $folder = Join-Path $root $Name
        $null = New-Item -ItemType Directory $folder -Force
        if ($Code) {
            [System.IO.File]::WriteAllText("$folder\app.ps1", $Code)
            $Lines += 'TYPE=program', 'COMMAND=powershell.exe', 'ARGUMENT=-NoProfile', 'ARGUMENT=-ExecutionPolicy', 'ARGUMENT=Bypass', 'ARGUMENT=-File', "ARGUMENT=$folder\app.ps1"
        }
        [System.IO.File]::WriteAllLines("$folder\service.conf", [string[]](@("NAME=$Name") + $Lines))
        return $folder
    }
    # Runs one of the scripts as a user would, and returns its exit code and output.
    function Invoke-Script([string]$Script, [string[]]$Arguments) {
        return Invoke-Tool $exe (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "$repo\windows\$Script.ps1") + $Arguments)
    }
    function Install-App([string]$Name, [int]$Code = 0) {
        $result = Invoke-Script 'install' '-Config', "$root\$Name\service.conf"
        $result.Code | Should -Be $Code -Because "$($result.Output) $($result.Error)"
        return $result.Output
    }
    function Remove-App([string]$Name) {
        $null = Invoke-Script 'uninstall' '-Name', $Name
        Remove-Item "$root\$Name" -Recurse -Force -ErrorAction SilentlyContinue
    }
    function Wait-Until([scriptblock]$Condition, [int]$Seconds = 20) {
        $end = [DateTime]::Now.AddSeconds($Seconds)
        while (-not (& $Condition)) {
            if ([DateTime]::Now -gt $end) { throw "still not true: $Condition" }
            Start-Sleep -Milliseconds 500
        }
    }
    function Test-Running([string]$Name) { $state = Get-RunState $Name; return $state -and $state.State -eq 'running' }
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
    It 'runs with few rights, stops cleanly and keeps its data' {
        try {
            $folder = New-App 'sdt-web' 'ENV=PORT=18080', 'WRITABLE_PATH=./data', 'HEALTH_URL=http://127.0.0.1:18080/' $script:web
            Install-App 'sdt-web' | Should -BeLike '*sdt-web is running*'
            Get-Log 'sdt-web' | Should -BeLike '*user: S-1-5-19*'
            (Invoke-Script 'service' 'status', 'sdt-web').Output | Should -BeLike '*running*'
            (Invoke-Script 'service' 'restart', 'sdt-web').Code | Should -Be 0
            Wait-Until { try { (Invoke-WebRequest http://127.0.0.1:18080/ -UseBasicParsing).Content -eq 'Hello!' } catch { $false } }
            Get-Log 'sdt-web' | Should -BeLike '*stopped cleanly*'
            [int](Get-Content "$folder\data\visits") | Should -BeGreaterOrEqual 2
            (Invoke-Script 'uninstall' '-Config', "$folder\service.conf").Output | Should -BeLike '*was removed*'
            Get-ServiceTask 'sdt-web' | Should -BeNullOrEmpty
            Test-Path (Get-InstallFolder 'sdt-web') | Should -BeFalse
            Test-Path "$folder\data\visits" | Should -BeTrue
        } finally { Remove-App 'sdt-web' }
    }

    It 'asks HEALTH_URL past the proxy of a company network' {
        $before = $env:http_proxy, $env:no_proxy
        try {
            $env:http_proxy = 'http://127.0.0.1:9'
            $env:no_proxy = $null
            $folder = New-App 'sdt-proxy' 'ENV=PORT=18081', 'WRITABLE_PATH=./data', 'HEALTH_URL=http://127.0.0.1:18081/', 'HEALTH_TIMEOUT=30' $script:web
            $null = Install-App 'sdt-proxy'
            [int](Get-Content "$folder\data\visits") | Should -BeGreaterOrEqual 1
        } finally {
            $env:http_proxy, $env:no_proxy = $before
            Remove-App 'sdt-proxy'
        }
    }

    It 'cannot change itself, and other users cannot read its settings' {
        try {
            $null = New-App 'sdt-write' 'WRITABLE_PATH=./data', 'ENV=SECRET=x' @'
foreach ($file in "$PSScriptRoot\app.ps1", "$env:ProgramFiles\service-deployment-toolkit\sdt-write\service.json", "$env:ProgramFiles\service-deployment-toolkit\sdt-write\run.ps1", "$PSScriptRoot\data\file") {
    try { Add-Content $file '#' -ErrorAction Stop; "writable: $file" } catch { "protected: $file" }
}
Start-Sleep 1000
'@
            $null = Install-App 'sdt-write'
            $log = Get-Log 'sdt-write'
            $log | Should -BeLike '*protected: *app.ps1*protected: *service.json*protected: *run.ps1*writable: *data\file*'
            (Get-Acl (Get-InstallFolder 'sdt-write')).Access.IdentityReference.Value | Should -Not -Contain 'BUILTIN\Users'
        } finally { Remove-App 'sdt-write' }
    }

    It 'puts the old version back when the new one does not start' {
        try {
            $folder = New-App 'sdt-rollback' 'ENV=VERSION=1' '"version $env:VERSION"; if ($env:VERSION -ne 1) { exit 3 }; Start-Sleep 1000'
            $null = Install-App 'sdt-rollback'
            (Get-Content "$folder\service.conf") -replace 'VERSION=1', 'VERSION=2' | Set-Content "$folder\service.conf"
            Install-App 'sdt-rollback' 1 | Should -BeLike '*version 2*Putting the previous version back*'
            Wait-Until { Test-Running 'sdt-rollback' }
            (Get-InstalledPlan 'sdt-rollback').Environment | Should -Be 'VERSION=1'
        } finally { Remove-App 'sdt-rollback' }
    }

    It 'is updated by a pipeline that can only choose the version' {
        $command = $sshd = $null
        try {
            $folder = New-App 'sdt-deploy' 'ENV=VERSION=releases/1.0.0' '"version $env:VERSION"; if ($env:VERSION -like "*1.2.0") { exit 3 }; Start-Sleep 1000'
            Copy-Item "$repo\pipeline\deploy.ps1" $folder
            $deploy = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "$folder\deploy.ps1", '-Toolkit', $repo)
            foreach ($step in @('1.0.0', 0, '1.0.0'), @('1.1.0', 0, '1.1.0'), @('1.2.0', 1, '1.1.0'), @('1.3.0; calc', 2, '1.1.0')) {
                $result = Invoke-Tool $exe ($deploy + $step[0])
                $result.Code | Should -Be $step[1] -Because "$($step[0]): $($result.Output) $($result.Error)"
                Get-Content "$folder\service.conf" | Should -Contain "ENV=VERSION=releases/$($step[2])"
            }
            Wait-Until { Test-Running 'sdt-deploy' }
            (Get-InstalledPlan 'sdt-deploy').Environment | Should -Be 'VERSION=releases/1.1.0'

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
            Get-Content "$folder\service.conf" | Should -Contain 'ENV=VERSION=releases/1.0.0'
            $result = Invoke-Tool (Get-Command ssh.exe).Source ($ssh + 'whoami')
            $result.Output | Should -BeLike "*'whoami' is not a version*"
            $result.Code | Should -Be 2

            # The connection is lost in the middle. The update goes on, and a second one has to wait.
            $quoted = ($ssh + '1.1.0' | ForEach-Object { "`"$_`"" }) -join ' '
            $client = Start-Process (Get-Command ssh.exe).Source -ArgumentList $quoted -PassThru -WindowStyle Hidden
            Wait-Until { (Get-Content "$folder\service.conf") -contains 'ENV=VERSION=releases/1.1.0' } 60
            $client.Kill()
            $result = Invoke-Tool $exe ($deploy + '1.0.0')
            $result.Output | Should -BeLike '*another deployment runs*'
            $result.Code | Should -Be 2
            Wait-Until { (Get-Content "$folder\deploy.log" -Raw) -like '*ended with exit code 0*' } 90
            Get-Content "$folder\service.conf" | Should -Contain 'ENV=VERSION=releases/1.1.0'
            (Get-InstalledPlan 'sdt-deploy').Environment | Should -Be 'VERSION=releases/1.1.0'
            Wait-Until { Test-Running 'sdt-deploy' }

            # Nothing would be replaced, and the old version would be reported as the new one.
            foreach ($version in 'v1.0.0', '1.0', '1.0.0-rc.1', '1.0.0@sha256:0') {
                (Get-Content "$folder\service.conf") -replace '^ENV=VERSION=.*', "ENV=VERSION=releases/$version" | Set-Content "$folder\service.conf"
                $result = Invoke-Tool $exe ($deploy + '1.1.0')
                $result.Output | Should -BeLike '*has to be a version*'
                $result.Code | Should -Be 2
                Get-Content "$folder\service.conf" | Should -Contain "ENV=VERSION=releases/$version"
            }
        } finally {
            # Only what this test has created.
            if ($command) { Remove-Item $keys -Force -ErrorAction SilentlyContinue }
            if ($sshd -and $sshd.Status -ne 'Running') { Stop-Service sshd }
            if ($sshd) { Set-Service sshd -StartupType $sshd.StartType }
            Remove-App 'sdt-deploy'
        }
    }

    It 'leaves nothing behind when the first installation fails' {
        try {
            $null = New-App 'sdt-first' @() '"I am broken"; exit 5'
            Install-App 'sdt-first' 1 | Should -BeLike '*I am broken*It was removed again*'
            Get-ServiceTask 'sdt-first' | Should -BeNullOrEmpty
            Test-Path (Get-InstallFolder 'sdt-first') | Should -BeFalse
        } finally { Remove-App 'sdt-first' }
    }

    It 'refuses a folder that other users can change, and lets the old version run' {
        try {
            $folder = New-App 'sdt-check' @() 'Start-Sleep 1000'
            $null = Install-App 'sdt-check'
            $id = (Get-RunState 'sdt-check').ProcessId
            $null = icacls.exe $folder /grant '*S-1-5-32-545:(OI)(CI)M'
            Install-App 'sdt-check' 2 | Should -BeLike '*Other users can change what this service runs*'
            (Get-RunState 'sdt-check').ProcessId | Should -Be $id
            Get-Process -Id $id | Should -Not -BeNullOrEmpty
        } finally { Remove-App 'sdt-check' }
    }

    It 'stays stopped until it is started again' {
        try {
            $null = New-App 'sdt-stop' @() 'Start-Sleep 1000'
            $null = Install-App 'sdt-stop'
            (Invoke-Script 'service' 'stop', 'sdt-stop').Code | Should -Be 0
            # Longer than the interval in which the task looks after run.ps1
            Start-Sleep 70
            (Get-RunState 'sdt-stop').State | Should -Be 'stopped'
            (Invoke-Script 'service' 'start', 'sdt-stop').Code | Should -Be 0
            Wait-Until { Test-Running 'sdt-stop' }
        } finally { Remove-App 'sdt-stop' }
    }

    It 'does not follow a link that the service put in the place of its folders' {
        $victim = "$root\victim"
        try {
            $null = New-Item -ItemType Directory $victim -Force
            Set-Content "$victim\keep.txt" 'x'
            $before = (Get-Acl $victim).Sddl
            $folder = New-App 'sdt-link' 'WRITABLE_PATH=./data' 'Start-Sleep 1000'
            $null = Install-App 'sdt-link'
            $null = Invoke-Script 'service' 'stop', 'sdt-link'
            $logs = Get-LogFolder 'sdt-link'
            foreach ($path in "$folder\data", $logs) {
                Remove-Item $path -Recurse -Force
                $null = cmd.exe /c mklink /J $path $victim
                Install-App 'sdt-link' 2 | Should -BeLike '*is a link to another folder*'
                if ($path -ne $logs) { cmd.exe /c rd $path; $null = New-Item -ItemType Directory $path }
            }
            (Invoke-Script 'uninstall' '-Name', 'sdt-link').Code | Should -Be 0
            Test-Path (Get-InstallFolder 'sdt-link') | Should -BeFalse
            Get-ChildItem $victim | ForEach-Object Name | Should -Be 'keep.txt'
            (Get-Acl $victim).Sddl | Should -Be $before
        } finally { Remove-App 'sdt-link' }
    }

    It 'runs as a user with a password, and checks the password before it stops anything' {
        $password = 'Aa1!' + [guid]::NewGuid().ToString('N').Substring(0, 10) # net.exe asks questions about longer ones
        try {
            $null = net.exe user sdt-user $password /add
            # A script with a credential needs a PowerShell of its own.
            function Install-WithLogin([string]$Text) {
                $code = "`$p = ConvertTo-SecureString '$Text' -AsPlainText -Force; " +
                    "& '$repo\windows\install.ps1' -Config '$root\sdt-user\service.conf' -Credential (New-Object pscredential 'sdt-user', `$p); exit `$LASTEXITCODE"
                return Invoke-Tool $exe '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', $code
            }
            $folder = New-App 'sdt-user' 'WRITABLE_PATH=./data' '"user: $env:USERNAME"; Start-Sleep 1000'
            $null = Install-App 'sdt-user'
            $id = (Get-RunState 'sdt-user').ProcessId
            Add-Content "$folder\service.conf" 'ACCOUNT=sdt-user'
            Install-App 'sdt-user' 2 | Should -BeLike '*needs its password*'
            $result = Install-WithLogin 'wrong'
            $result.Code | Should -Be 2 -Because $result.Output
            $result.Output | Should -BeLike '*does not accept the password*'
            $result = Install-WithLogin $password
            $result.Code | Should -Be 2 -Because $result.Output
            $result.Output | Should -BeLike "*lacks the right 'Log on as a batch job'*"
            (Get-RunState 'sdt-user').ProcessId | Should -Be $id
            # This group has the right on every Windows.
            $null = net.exe localgroup ((Get-LocalGroup -SID 'S-1-5-32-559').Name) sdt-user /add
            $result = Install-WithLogin $password
            $result.Code | Should -Be 0 -Because "$($result.Output) $($result.Error)"
            Get-Log 'sdt-user' | Should -BeLike '*user: sdt-user*'
            # LOCAL SERVICE, the account before, has lost its rights.
            foreach ($path in (Get-InstallFolder 'sdt-user'), "$folder\data") {
                (Get-Acl $path).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]).IdentityReference.Value | Should -Not -Contain 'S-1-5-19'
            }
        } finally {
            Remove-App 'sdt-user'
            $null = net.exe user sdt-user /delete
        }
    }

    It 'comes back when run.ps1 itself is killed' {
        try {
            $null = New-App 'sdt-kill' @() 'Start-Sleep 1000'
            $null = Install-App 'sdt-kill'
            $id = (Get-RunState 'sdt-kill').ProcessId
            $runner = (Get-CimInstance Win32_Process -Filter "ProcessId=$id").ParentProcessId
            Stop-Process -Id $runner -Force
            Start-Sleep 2
            Get-Process -Id $id -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
            Wait-Until { (Test-Running 'sdt-kill') -and (Get-RunState 'sdt-kill').ProcessId -ne $id } 100
        } finally { Remove-App 'sdt-kill' }
    }
}

Describe 'A scheduled job' -Tag Job {
    It 'runs on schedule and on demand' {
        try {
            $folder = New-App 'sdt-job' 'SCHEDULE=every 1m', 'WRITABLE_PATH=./data' 'Add-Content "$PSScriptRoot\data\runs" x'
            Install-App 'sdt-job' | Should -BeLike '*Next run*'
            Test-Path "$folder\data\runs" | Should -BeFalse
            (Invoke-Script 'service' 'start', 'sdt-job').Code | Should -Be 0
            Wait-Until { Test-Path "$folder\data\runs" }
            Wait-Until { @(Get-Content "$folder\data\runs").Count -ge 2 } 80
        } finally { Remove-App 'sdt-job' }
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
            $result = Invoke-Script 'install' '-Config', "$root\files-backup\service.conf"
            $result.Code | Should -Be 0 -Because "$($result.Output) $($result.Error)"
            $result.Output | Should -BeLike '*can read *restic.env*'
            # The command that the note prints
            $null = icacls.exe "$root\files-backup\restic.env" /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F'
            (Invoke-Script 'install' '-Config', "$root\files-backup\service.conf", '-Check').Output | Should -Not -BeLike '*NOTE*'
            $null = Invoke-Script 'service' 'start', 'example-files-backup'
            Wait-Until { (Get-Log 'example-files-backup') -like '*Ended with exit code*' } 90
            Get-Log 'example-files-backup' | Should -BeLike '*no errors were found*Ended with exit code 0*'
            $variables = @{ RESTIC_PASSWORD = 'test'; RESTIC_REPOSITORY = "$root\repo" }
            $result = Invoke-Tool "$restic\restic.exe" @('restore', 'latest', '--target', "$root\restored") $variables
            $result.Code | Should -Be 0 -Because $result.Error
            Get-ChildItem "$root\restored" -Recurse -Filter visits.txt | Get-Content | Should -Be '42'
        } finally { $null = Invoke-Script 'uninstall' '-Name', 'example-files-backup' }
    }

    It 'has the triggers of its schedule' {
        try {
            $folder = New-App 'sdt-plan' 'SCHEDULE=weekly Mon,Thu 03:00' 'exit 0'
            $null = Install-App 'sdt-plan'
            $trigger = (Get-ServiceTask 'sdt-plan').Triggers[0]
            $trigger.DaysOfWeek | Should -Be 18 # Monday 2, Thursday 16
            $trigger.StartBoundary | Should -BeLike '*T03:00:00*'
            (Get-Content "$folder\service.conf") -replace 'weekly.*', 'daily 04:30' | Set-Content "$folder\service.conf"
            $null = Install-App 'sdt-plan'
            (Get-ServiceTask 'sdt-plan').Triggers[0].StartBoundary | Should -BeLike '*T04:30:00*'
        } finally { Remove-App 'sdt-plan' }
    }
}

Describe 'A native Windows service' -Tag Native {
    BeforeAll {
        # A real service, compiled with what every Windows brings along. It logs what it sees.
        $source = "$env:TEMP\sdt-service.cs"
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
            $null = & "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$folder\app.exe" /r:System.ServiceProcess.dll $source
            return $folder
        }
    }

    It 'runs under its own account, with a quoted path, arguments and variables' {
        try {
            $folder = New-NativeApp 'sdt-native' 'ARGUMENT=a b', 'ARGUMENT=say "hi"', 'ENV=TEXT=50% x'
            Install-App 'sdt-native' | Should -BeLike '*sdt-native is running*'
            Get-Content "$folder\data\seen" | Should -Be 'NT SERVICE\sdt-native|a b|say "hi"|50% x'
            $service = Get-CimInstance Win32_Service -Filter "Name='sdt-native'"
            $service.PathName | Should -BeLike "`"$folder\app.exe`" *"
            $service.StartMode | Should -Be 'Auto'
            Stop-Process -Id $service.ProcessId -Force
            Wait-Until { $new = Get-CimInstance Win32_Service -Filter "Name='sdt-native'"; $new.State -eq 'Running' -and $new.ProcessId -ne $service.ProcessId } 30
            (Invoke-Script 'uninstall' '-Name', 'sdt-native').Output | Should -BeLike '*was removed*'
            Get-Service 'sdt-native' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
            Test-Path "$folder\data\seen" | Should -BeTrue
        } finally { Remove-App 'sdt-native' }
    }

    It 'puts the old version back when the new one does not start' {
        try {
            $folder = New-NativeApp 'sdt-nback' 'ENV=TEXT=1'
            $null = Install-App 'sdt-nback'
            Add-Content "$folder\service.conf" 'ENV=BROKEN=1'
            Install-App 'sdt-nback' 1 | Should -BeLike '*Putting the previous version back*'
            (Get-Service 'sdt-nback').Status | Should -Be 'Running'
        } finally { Remove-App 'sdt-nback' }
    }

    It 'leaves the service of somebody else alone' {
        try {
            $null = New-Service 'sdt-foreign' "$env:SystemRoot\System32\svchost.exe"
            $null = New-NativeApp 'sdt-foreign' @()
            Install-App 'sdt-foreign' 2 | Should -BeLike '*did not create it*'
            (Invoke-Script 'uninstall' '-Name', 'sdt-foreign').Code | Should -Be 2
            Get-Service 'sdt-foreign' | Should -Not -BeNullOrEmpty
        } finally {
            $null = sc.exe delete sdt-foreign
            Remove-App 'sdt-foreign'
        }
    }
}

Describe 'Docker as a scheduled task' -Tag Docker {
    BeforeAll {
        if (Get-Service docker -ErrorAction SilentlyContinue) { Start-Service docker } # not always running on a new build machine
        $build = [Environment]::OSVersion.Version.Build
        $image = "mcr.microsoft.com/windows/nanoserver:$(if ($build -ge 26100) { 'ltsc2025' } else { 'ltsc2022' })"
        $null = docker pull --quiet $image
    }

    It 'runs a container, brings it back and keeps its volume' {
        try {
            $null = New-App 'sdt-docker' 'TYPE=docker', "IMAGE=$image", 'VOLUME=sdt-docker-data:C:\data', 'DOCKER_OPTION=--user=ContainerAdministrator',
                'ARGUMENT=cmd', 'ARGUMENT=/c', 'ARGUMENT=echo started>>C:\data\starts & echo hello from the container & ping -t 127.0.0.1 >nul' ''
            Install-App 'sdt-docker' | Should -BeLike '*sdt-docker is running*'
            Get-Log 'sdt-docker' | Should -BeLike '*hello from the container*'
            $first = docker ps -q --filter name=sdt-docker
            # The death of the docker command must not leave a container behind that blocks the restart.
            Stop-Process -Id (Get-RunState 'sdt-docker').ProcessId -Force
            Wait-Until { $id = docker ps -q --filter name=sdt-docker; $id -and $id -ne $first } 60
            (Invoke-Script 'uninstall' '-Name', 'sdt-docker').Output | Should -BeLike '*docker volume rm sdt-docker-data*'
            docker ps -aq --filter name=sdt-docker | Should -BeNullOrEmpty
            docker volume ls -q | Should -Contain 'sdt-docker-data'
        } finally {
            Remove-App 'sdt-docker'
            $null = docker volume rm sdt-docker-data
        }
    }

    It 'leaves the container of somebody else alone' {
        try {
            $null = docker run -d --name sdt-other $image ping -t 127.0.0.1
            $null = New-App 'sdt-other' 'TYPE=docker', "IMAGE=$image" ''
            Install-App 'sdt-other' 2 | Should -BeLike '*this toolkit did not create it*'
            docker inspect -f '{{.State.Running}}' sdt-other | Should -Be 'true'
        } finally {
            $null = docker rm -f sdt-other
            Remove-App 'sdt-other'
        }
    }

    It 'runs a Compose project' {
        try {
            $folder = New-App 'sdt-compose' 'TYPE=compose', 'ENV_FILE=./project.env' ''
            Set-Content "$folder\project.env" 'TEXT=from the file'
            Set-Content "$folder\compose.yaml" "services:`n  app:`n    image: $image`n    command: cmd /c `"echo text `${TEXT} & ping -t 127.0.0.1 >nul`""
            Install-App 'sdt-compose' | Should -BeLike '*sdt-compose is running*'
            Get-Log 'sdt-compose' | Should -BeLike '*text from the file*'
            # An update that fails brings the old file back, although the one on the disk still holds the mistake.
            Set-Content "$folder\compose.yaml" "services:`n  app:`n    image: $image`n    command: cmd /c exit 3"
            Install-App 'sdt-compose' 1 | Should -BeLike '*Putting the previous version back*'
            Wait-Until { Test-Running 'sdt-compose' }
            Wait-Until { docker ps -q --filter label=com.docker.compose.project=sdt-compose } 60
            Get-Content "$(Get-InstallFolder 'sdt-compose')\compose.yaml" -Raw | Should -BeLike '*ping -t*'
            # The files of the application are gone, also the one with the settings. The containers still have to stop.
            Remove-Item "$folder\compose.yaml", "$folder\project.env"
            (Invoke-Script 'uninstall' '-Name', 'sdt-compose').Code | Should -Be 0
            docker ps -aq --filter label=com.docker.compose.project=sdt-compose | Should -BeNullOrEmpty
        } finally { Remove-App 'sdt-compose' }
    }
}
