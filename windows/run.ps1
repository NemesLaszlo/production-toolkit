# Runs one installed service or job. The scheduled task starts this script; you never have to.
# The task of a service tries to start it again every minute, in case that this script itself was ended. Windows ignores
# that while it runs, and it ends at once when the service is meant to be stopped.
#
# Task Scheduler starts programs but does not look after them. This script does what systemd does on Linux: it writes the
# output to a log file, restarts a program that ends, waits for Docker, and stops the program properly when it is asked to.
# It follows service.json, which install.ps1 wrote from service.conf, and it changes nothing outside of the logs folder.
param([string]$PlanFile = (Join-Path $PSScriptRoot 'service.json'))

. (Join-Path $PSScriptRoot 'lib.ps1')

$Plan = Read-Plan $PlanFile
$LogFolder = Join-Path (Split-Path $PlanFile -Parent) 'logs'
$LogFile = Join-Path $LogFolder 'service.log'
$StateFile = Join-Path $LogFolder 'state.json'
$RequestFile = Join-Path (Split-Path $PlanFile -Parent) 'request.txt'
$MaxLogSize = 10MB
$OldLogs = 5
$Starts = 0

# Ctrl+C is the only polite way to stop a console program on Windows. The job object makes Windows end the program when
# this script ends for any reason, so that no second copy runs after the next start.
$NativeCode = @'
using System;
using System.Runtime.InteropServices;
public static class SdtNative {
    [StructLayout(LayoutKind.Sequential)]
    struct BasicLimits {
        public long ProcessTime, JobTime; public uint Flags; public UIntPtr MinimumSet, MaximumSet;
        public uint ActiveProcesses; public UIntPtr Affinity; public uint Priority, Scheduling;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct ExtendedLimits {
        public BasicLimits Basic;
        public ulong IoRead, IoWrite, IoOther, IoReadBytes, IoWriteBytes, IoOtherBytes;
        public UIntPtr ProcessMemory, JobMemory, PeakProcessMemory, PeakJobMemory;
    }
    [DllImport("kernel32.dll")] static extern bool GenerateConsoleCtrlEvent(uint type, uint group);
    [DllImport("kernel32.dll")] static extern bool SetConsoleCtrlHandler(IntPtr handler, bool add);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr security, string name);
    [DllImport("kernel32.dll")] static extern bool SetInformationJobObject(IntPtr job, int type, ref ExtendedLimits limits, int size);
    [DllImport("kernel32.dll")] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);

    // A program inherits whether it hears Ctrl+C, so this comes before it is started.
    public static void HearCtrlC() { SetConsoleCtrlHandler(IntPtr.Zero, false); }

    // Goes to every program in this console. This script itself must not hear it.
    public static bool SendCtrlC() {
        SetConsoleCtrlHandler(IntPtr.Zero, true);
        return GenerateConsoleCtrlEvent(0, 0);
    }

    public static IntPtr CreateJob() {
        IntPtr job = CreateJobObject(IntPtr.Zero, null);
        ExtendedLimits limits = new ExtendedLimits();
        limits.Basic.Flags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        SetInformationJobObject(job, 9, ref limits, Marshal.SizeOf(typeof(ExtendedLimits)));
        return job;
    }

    public static bool AddToJob(IntPtr job, IntPtr process) { return AssignProcessToJobObject(job, process); }
}
'@

function Write-LogByte([byte[]]$Bytes, [int]$Count) {
    if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt $MaxLogSize) {
        for ($i = $OldLogs; $i -ge 1; $i--) {
            $from = if ($i -eq 1) { $LogFile } else { Join-Path $LogFolder "service.$($i - 1).log" }
            if (Test-Path -LiteralPath $from) { Move-Item -LiteralPath $from -Destination (Join-Path $LogFolder "service.$i.log") -Force }
        }
    }
    # Opened for every write, so that an administrator can look at the file, copy it or delete it at any time.
    $stream = New-Object System.IO.FileStream($LogFile, 'Append', 'Write', ([System.IO.FileShare]'ReadWrite, Delete'))
    try { $stream.Write($Bytes, 0, $Count) } finally { $stream.Dispose() }
}

function Write-Note([string]$Text) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes("$([DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss')) [toolkit] $Text`r`n")
    Write-LogByte $bytes $bytes.Length
}

function Write-State([string]$State, [int]$ProcessId = 0, $ExitCode = $null) {
    $text = [ordered]@{ State = $State; Starts = $script:Starts; ProcessId = $ProcessId; ExitCode = $ExitCode; Time = [DateTime]::Now.ToString('s') } | ConvertTo-Json
    # Somebody can be reading the file at this moment. The next state replaces a missed one.
    try { [System.IO.File]::WriteAllText($StateFile, $text) } catch { Write-Verbose "$_" }
}

# A stop counts until the next start or the next restart of the computer, and for a job only for the run that it
# interrupts. $Since is that moment.
function Test-StopRequest {
    try {
        return [System.IO.File]::GetLastWriteTimeUtc($RequestFile) -ge $Since -and [System.IO.File]::ReadAllText($RequestFile) -eq 'stop'
    } catch { return $false } # no request, or somebody writes it at this moment
}

# After NO_RESTART_EXIT_CODE, the service waits until somebody starts it or the computer again.
function Test-GivenUp {
    try {
        $time = [System.IO.File]::GetLastWriteTimeUtc($StateFile)
        if ($time -lt $Since -or $time -lt [System.IO.File]::GetLastWriteTimeUtc($RequestFile)) { return $false }
        return ([System.IO.File]::ReadAllText($StateFile) | ConvertFrom-Json).State -eq 'failed'
    } catch { return $false }
}

# Sleeps, but notices a request to stop.
function Wait-Second([int]$Seconds) {
    for ($i = 0; $i -lt $Seconds * 2 -and -not (Test-StopRequest); $i++) { Start-Sleep -Milliseconds 500 }
}

# After a restart of the computer, the task is often faster than Docker. Docker Desktop even waits for a user to sign in.
function Wait-Docker {
    $waited = 0
    while (-not (Test-StopRequest)) {
        if ((Invoke-Tool $Plan.Program @('version', '--format', '{{.Server.Version}}') (Get-DockerEnvironment $Plan)).Code -eq 0) { return }
        if ($waited % 300 -eq 0) { Write-Note 'Waiting for the Docker engine' }
        Write-State 'waiting for Docker'
        Wait-Second 5
        $waited += 5
    }
}

# KEY=value lines, as Docker reads them: no quotes, no variables.
function Read-EnvFile([string]$File) {
    foreach ($line in [System.IO.File]::ReadAllLines($File)) {
        if ($line.Trim() -and -not $line.TrimStart().StartsWith('#') -and $line.Contains('=')) { $line.TrimStart() }
    }
}

function Start-Program {
    $info = New-ProcessStartInfo $Plan.Program $Plan.Arguments
    $info.WorkingDirectory = $Plan.Folder
    $variables = @($Plan.Environment)
    if ($Plan.EnvFile) { $variables += @(Read-EnvFile $Plan.EnvFile) }
    foreach ($variable in $variables) {
        $name, $value = $variable -split '=', 2
        $info.EnvironmentVariables[$name] = $value
    }
    $docker = Get-DockerEnvironment $Plan
    foreach ($name in $docker.Keys) { $info.EnvironmentVariables[$name] = $docker[$name] }
    if ($CanControl) { [SdtNative]::HearCtrlC() }
    $process = [System.Diagnostics.Process]::Start($info)
    if ($CanControl) { $null = [SdtNative]::AddToJob($Job, $process.Handle) }
    return $process
}

# Asks the program to stop, and ends it with everything it started when it does not.
function Stop-Program($Process) {
    Write-Note "Stopping, with a limit of $($Plan.StopTimeout) seconds"
    if ($Plan.Type -ne 'program') { Remove-OwnContainer $Plan }
    elseif ($CanControl) { $null = [SdtNative]::SendCtrlC() }
    return [DateTime]::UtcNow.AddSeconds($Plan.StopTimeout)
}

# Runs the program once and copies its output to the log. Returns why it ended: exit, stop or timeout.
function Invoke-Program {
    $process = Start-Program
    $script:Starts++
    Write-Note "Started $($Plan.Program), process $($process.Id)"
    Write-State 'running' $process.Id
    $reason = 'exit'
    $killAt = $null
    $endedAt = $null
    $lastLook = [DateTime]::MinValue
    $limit = if ($Plan.JobTimeout) { [DateTime]::UtcNow.AddMinutes($Plan.JobTimeout) } else { [DateTime]::MaxValue }
    $streams = @($process.StandardOutput.BaseStream, $process.StandardError.BaseStream)
    $buffers = @((New-Object byte[] 65536), (New-Object byte[] 65536))
    $reads = @(0, 1 | ForEach-Object { $streams[$_].ReadAsync($buffers[$_], 0, 65536) })

    while ($true) {
        $open = [System.Threading.Tasks.Task[]]@($reads | Where-Object { $_ })
        if ($open.Length) { $null = [System.Threading.Tasks.Task]::WaitAny($open, 500) } else { $null = $process.WaitForExit(500) }
        foreach ($i in 0, 1) {
            if (-not $reads[$i] -or -not $reads[$i].IsCompleted) { continue }
            $count = if ($reads[$i].Status -eq 'RanToCompletion') { $reads[$i].Result } else { 0 }
            if ($count -gt 0) {
                Write-LogByte $buffers[$i] $count
                $reads[$i] = $streams[$i].ReadAsync($buffers[$i], 0, 65536)
            } else {
                $reads[$i] = $null
            }
        }
        if ($process.HasExited) {
            # Something that the program started can keep the output open. Two seconds are enough for the last lines.
            if (-not $endedAt) { $endedAt = [DateTime]::UtcNow }
            if (-not ($reads | Where-Object { $_ }) -or ([DateTime]::UtcNow - $endedAt).TotalSeconds -gt 2) { break }
            continue
        }
        # A program that writes a lot must not make this look at the disk all the time.
        $now = [DateTime]::UtcNow
        if (($now - $lastLook).TotalMilliseconds -lt 500) { continue }
        $lastLook = $now
        if ($killAt) {
            if ($now -gt $killAt) {
                Write-Note 'It did not stop in time and is ended now'
                $null = Invoke-Tool "$env:SystemRoot\System32\taskkill.exe" @('/PID', "$($process.Id)", '/T', '/F')
                $killAt = $now.AddSeconds(10)
            }
        } elseif (Test-StopRequest) {
            $reason = 'stop'
            $killAt = Stop-Program $process
        } elseif ($now -gt $limit) {
            $reason = 'timeout'
            Write-Note "The job reached its limit of $($Plan.JobTimeout) minutes"
            $killAt = Stop-Program $process
        }
    }
    $process.WaitForExit()
    $script:ExitCode = $process.ExitCode
    $process.Dispose()
    return $reason
}

# ----------------------------------------------------------------------------------------------------------------------

$ExitCode = 0
if ($Plan.Schedule) {
    $Since = (Get-Process -Id $PID).StartTime.ToUniversalTime()
} else {
    $Since = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime()
    if ((Test-StopRequest) -or (Test-GivenUp)) { exit 0 }
}
try {
    Add-Type -TypeDefinition $NativeCode
    $Job = [SdtNative]::CreateJob()
    $CanControl = $true
} catch {
    # Some companies do not allow compiled code in PowerShell. Everything but the polite stop works without it.
    $CanControl = $false
    Write-Note "Programs cannot be stopped with Ctrl+C on this computer: $($_.Exception.Message)"
}

while (-not (Test-StopRequest)) {
    if ($Plan.Type -ne 'program') {
        Wait-Docker
        if (Test-StopRequest) { break }
        # A container that a power failure left behind
        if ($Plan.Type -eq 'docker') { Remove-OwnContainer $Plan }
    }
    $reason = 'exit'
    try { $reason = Invoke-Program } catch {
        Write-Note "It could not be started: $($_.Exception.Message)"
        $Starts++
        $ExitCode = 1
    }
    if ($Plan.Type -eq 'docker') { Remove-OwnContainer $Plan }
    Write-State 'stopped' 0 $ExitCode
    if ($reason -eq 'stop') { break }
    Write-Note "Ended with exit code $ExitCode"
    if ($Plan.Schedule) { exit $(if ($reason -eq 'timeout') { 124 } else { $ExitCode }) }
    if ($ExitCode -eq $Plan.NoRestartExitCode) {
        Write-Note "Exit code $ExitCode means a mistake in the configuration, so it is not started again"
        Write-State 'failed' 0 $ExitCode
        exit 0
    }
    Write-Note "Starting again in $($Plan.RestartDelay) seconds"
    Wait-Second $Plan.RestartDelay
}
Write-Note 'Stopped'
Write-State 'stopped' 0 $ExitCode
exit 0
