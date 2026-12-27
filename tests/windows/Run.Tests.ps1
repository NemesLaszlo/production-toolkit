# What run.ps1 does with a program, without installing anything. Needs no administrator rights and no Docker.
BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    . (Join-Path $repo 'windows\lib.ps1')
    $exe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    # When the tests run in PowerShell 7, Windows PowerShell would inherit module folders that it cannot use.
    $env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')

    # Writes a plan for a small program, and starts run.ps1 with a console of its own, as Task Scheduler does.
    function Start-Run([string]$Name, [string]$Code, [hashtable]$Change = @{}) {
        $folder = Join-Path $TestDrive $Name
        $null = New-Item -ItemType Directory "$folder\logs" -Force
        Set-Content "$folder\app.ps1" $Code
        $plan = @{
            Name = $Name; Type = 'program'; Program = $exe; Folder = $folder; DockerHost = ''; Environment = @('TEXT=50% "x" $y'); EnvFile = ''
            Arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "$folder\app.ps1"); Schedule = $null; JobTimeout = 0
            StopTimeout = 5; RestartDelay = 1; NoRestartExitCode = 78
        }
        foreach ($key in $Change.Keys) { $plan[$key] = $Change[$key] }
        [System.IO.File]::WriteAllText("$folder\service.json", ($plan | ConvertTo-Json -Depth 5))
        $process = Start-Process $exe -WindowStyle Hidden -PassThru -ArgumentList (ConvertTo-CommandLine @(
                '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "$repo\windows\run.ps1", '-PlanFile', "$folder\service.json"))
        $null = $process.Handle # otherwise ExitCode stays empty
        return [pscustomobject]@{ Process = $process; Folder = $folder; Log = "$folder\logs\service.log" }
    }
    # run.ps1 writes at the same time, which ReadAllText does not allow.
    function Get-LogText($Run) {
        if (-not (Test-Path $Run.Log)) { return '' }
        $stream = New-Object System.IO.FileStream($Run.Log, 'Open', 'Read', ([System.IO.FileShare]'ReadWrite, Delete'))
        $reader = New-Object System.IO.StreamReader($stream)
        try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
    }
    function Wait-Log($Run, [string]$Text, [int]$Seconds = 20) {
        $end = [DateTime]::Now.AddSeconds($Seconds)
        while ((Get-LogText $Run) -notlike "*$Text*") {
            if ([DateTime]::Now -gt $end) { throw "'$Text' is not in the log:`n$(Get-LogText $Run)" }
            Start-Sleep -Milliseconds 200
        }
    }
    function Stop-Run($Run) {
        [System.IO.File]::WriteAllText("$($Run.Folder)\request.txt", 'stop')
        $Run.Process.WaitForExit(20000) | Should -BeTrue
    }
}

Describe 'Get-LogTail' {
    BeforeEach {
        $script:log = Join-Path $TestDrive 'tail.log'
        Mock Get-LogFile { return $log }
    }

    It 'returns the last lines' {
        Get-LogTail 'a' 3 | Should -BeNullOrEmpty -Because 'there is no file'
        [System.IO.File]::WriteAllText($log, '')
        Get-LogTail 'a' 3 | Should -BeNullOrEmpty
        [System.IO.File]::WriteAllText($log, "a`r`nb")
        Get-LogTail 'a' 3 | Should -Be @('a', 'b')
        [System.IO.File]::WriteAllText($log, "a`r`nb`r`n`r`n$([char]0xe1)`r`n")
        Get-LogTail 'a' 3 | Should -Be @('b', '', "$([char]0xe1)")
    }

    # install.ps1 shows these lines before it goes back to the old version, so an error here would stop that.
    It 'does not fail while somebody writes the log' {
        $ErrorActionPreference = 'Stop'
        Set-Content "$TestDrive\writer.ps1" @'
param([string]$File)
$end = [DateTime]::Now.AddSeconds(8)
while ([DateTime]::Now -lt $end) {
    $out = New-Object System.IO.StreamWriter (New-Object System.IO.FileStream $File, 'Create', 'Write', 'ReadWrite, Delete')
    $out.AutoFlush = $true
    foreach ($i in 1..60) { $out.WriteLine("line $i " + ('x' * ($i * 7 % 90))) }
    $out.Dispose()
}
'@
        $writer = Start-Process $exe -WindowStyle Hidden -PassThru -ArgumentList (ConvertTo-CommandLine @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "$TestDrive\writer.ps1", $log))
        while (-not (Test-Path $log)) { Start-Sleep -Milliseconds 100 }
        while (-not $writer.HasExited) { $null = Get-LogTail 'a' 20 }
        $lines = @(Get-LogTail 'a' 20)
        $lines | Should -HaveCount 20
        $lines[-1] | Should -BeLike 'line 60 *'
    }
}

Describe 'run.ps1' {
    It 'writes its state also when somebody reads the old one at this moment' {
        $state = Join-Path $TestDrive 'read\logs\state.json'
        $null = New-Item -ItemType Directory (Split-Path $state -Parent) -Force
        Set-Content $state '{"State":"stopped"}'
        $reader = New-Object System.IO.FileStream($state, 'Open', 'Read', 'Read')
        try {
            $run = Start-Run 'read' 'Start-Sleep 60'
            Wait-Log $run 'Started'
        } finally { $reader.Dispose() }
        $end = [DateTime]::Now.AddSeconds(5)
        do {
            Start-Sleep -Milliseconds 200
            $now = try { ([System.IO.File]::ReadAllText($state) | ConvertFrom-Json).State } catch { "$_" }
        } while ($now -ne 'running' -and [DateTime]::Now -lt $end)
        Stop-Run $run
        $now | Should -Be 'running'
    }

    It 'logs the output, passes variables and stops a program with Ctrl+C' {
        $run = Start-Run 'polite' @'
[Console]::Error.WriteLine("error output")
"variable: $env:TEXT"
try { while ($true) { Start-Sleep -Milliseconds 100 } } finally { [Console]::Out.WriteLine("cleaned up") }
'@
        Wait-Log $run 'variable: 50% "x" $y'
        Wait-Log $run 'error output'
        Stop-Run $run
        $run.Process.ExitCode | Should -Be 0
        Get-LogText $run | Should -BeLike '*cleaned up*Stopped*'
        Get-LogText $run | Should -Not -BeLike '*did not stop in time*'
    }

    It 'stays stopped when the task tries again, until somebody starts it' {
        $run = Start-Run 'again' '"I run"; Start-Sleep 1000'
        Wait-Log $run 'I run'
        Stop-Run $run
        $length = (Get-LogText $run).Length
        $second = Start-Run 'again' '"I run"; Start-Sleep 1000'
        $second.Process.WaitForExit(20000) | Should -BeTrue
        (Get-LogText $run).Length | Should -Be $length
        [System.IO.File]::WriteAllText("$($run.Folder)\request.txt", 'start')
        $third = Start-Run 'again' '"third run"; Start-Sleep 1000'
        Wait-Log $third 'third run'
        Stop-Run $third
    }

    It 'runs a job on time although an earlier run was stopped' {
        $null = New-Item -ItemType Directory "$TestDrive\stopped" -Force
        [System.IO.File]::WriteAllText("$TestDrive\stopped\request.txt", 'stop')
        Start-Sleep 1
        $run = Start-Run 'stopped' '"on time"' @{ Schedule = @{ Kind = 'daily'; Time = '03:00' } }
        $run.Process.WaitForExit(20000) | Should -BeTrue
        Get-LogText $run | Should -BeLike '*on time*'
    }

    It 'ends a program that does not listen, with everything it started' {
        $run = Start-Run 'stubborn' @'
[Console]::TreatControlCAsInput = $false
Add-Type -Name Native -Namespace Test -MemberDefinition '[DllImport("kernel32.dll")] public static extern bool SetConsoleCtrlHandler(System.IntPtr handler, bool add);'
$null = [Test.Native]::SetConsoleCtrlHandler([IntPtr]::Zero, $true)
$child = Start-Process ping.exe -ArgumentList '-n 1000 127.0.0.1' -PassThru -NoNewWindow
"child=$($child.Id)."
Start-Sleep 1000
'@ @{ StopTimeout = 2 }
        Wait-Log $run 'child='
        $child = [int][regex]::Match((Get-LogText $run), 'child=(\d+)\.').Groups[1].Value
        Stop-Run $run
        Get-LogText $run | Should -BeLike '*did not stop in time*'
        Get-Process -Id $child -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'starts a program again that ends, but not after exit code 78' {
        $run = Start-Run 'crash' @'
$n = 1 + [int](Get-Content "$PSScriptRoot\count" -ErrorAction SilentlyContinue)
Set-Content "$PSScriptRoot\count" $n
"run $n"
exit $(if ($n -lt 3) { 1 } else { 78 })
'@
        $run.Process.WaitForExit(30000) | Should -BeTrue
        $run.Process.ExitCode | Should -Be 0
        Get-LogText $run | Should -BeLike '*run 1*exit code 1*run 2*run 3*exit code 78*not started again*'
        (Get-Content "$($run.Folder)\logs\state.json" -Raw | ConvertFrom-Json).State | Should -Be 'failed'
        # The task tries again every minute, which must not change that.
        $again = Start-Run 'crash' '"run again"'
        $again.Process.WaitForExit(20000) | Should -BeTrue
        Get-LogText $run | Should -Not -BeLike '*run again*'
    }

    It 'takes the program with it when it is killed' {
        $run = Start-Run 'orphan' '"pid=$PID."; Start-Sleep 1000'
        Wait-Log $run 'pid='
        $child = [int][regex]::Match((Get-LogText $run), 'pid=(\d+)\.').Groups[1].Value
        Stop-Process -Id $run.Process.Id -Force
        Start-Sleep 1
        Get-Process -Id $child -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'returns the exit code of a job and runs it once' {
        $run = Start-Run 'job' '"once"; exit 7' @{ Schedule = @{ Kind = 'daily'; Time = '03:00' } }
        $run.Process.WaitForExit(20000) | Should -BeTrue
        $run.Process.ExitCode | Should -Be 7
        [regex]::Matches((Get-LogText $run), 'once').Count | Should -Be 1
    }

    It 'reads variables from a file as Docker does' {
        $file = Join-Path $TestDrive 'secrets.env'
        Set-Content $file '# comment', '', 'SECRET="quotes stay" = x'
        $run = Start-Run 'envfile' '"secret: $env:SECRET"' @{ EnvFile = $file; Schedule = @{ Kind = 'daily'; Time = '03:00' } }
        $run.Process.WaitForExit(20000) | Should -BeTrue
        Get-LogText $run | Should -BeLike '*secret: "quotes stay" = x*'
    }

    It 'keeps up with a lot of output and starts a new log file' {
        # 24 MB, so the log is rotated twice
        $run = Start-Run 'loud' '$line = "x" * 1023; $text = ($line + "`n") * 1024; foreach ($i in 1..24) { [Console]::Out.Write($text) }' @{ Schedule = @{ Kind = 'daily'; Time = '03:00' } }
        $run.Process.WaitForExit(40000) | Should -BeTrue
        $size = (Get-ChildItem "$($run.Folder)\logs\service*.log" | Measure-Object Length -Sum).Sum
        $size | Should -BeGreaterOrEqual 24MB
        Test-Path "$($run.Folder)\logs\service.2.log" | Should -BeTrue
    }
}
