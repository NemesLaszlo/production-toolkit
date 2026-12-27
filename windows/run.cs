// Compiled by run.ps1, and copied to each installed service with it. Windows PowerShell 5.1 compiles it, so it is limited to C# 5.
// Ctrl+C is the only polite way to stop a console program on Windows. The job object makes Windows end the program when
// this script ends for any reason, so that no second copy runs after the next start.
using System;
using System.Runtime.InteropServices;
public static class PtkNative {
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
    [DllImport("kernel32.dll")] public static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);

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
}
