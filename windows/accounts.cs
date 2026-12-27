// What PowerShell has no command for: the rights of an account, and trying a password. Loaded by Import-AccountCode in checks.ps1.
// Windows PowerShell 5.1 compiles it, so it is limited to C# 5.
using System;
using System.Runtime.InteropServices;

public static class PtkAccounts {
    [StructLayout(LayoutKind.Sequential)]
    struct Text { public ushort Length; public ushort MaximumLength; public IntPtr Buffer; }
    [StructLayout(LayoutKind.Sequential)]
    struct Attributes { public int Length; public IntPtr Root, Name; public int Flags; public IntPtr Descriptor, Quality; }

    [DllImport("advapi32.dll")] static extern uint LsaOpenPolicy(IntPtr system, ref Attributes attributes, uint access, out IntPtr policy);
    [DllImport("advapi32.dll")] static extern uint LsaAddAccountRights(IntPtr policy, byte[] sid, Text[] rights, uint count);
    [DllImport("advapi32.dll")] static extern uint LsaRemoveAccountRights(IntPtr policy, byte[] sid, [MarshalAs(UnmanagedType.U1)] bool all, Text[] rights, uint count);
    [DllImport("advapi32.dll")] static extern int LsaNtStatusToWinError(uint status);
    [DllImport("advapi32.dll")] static extern uint LsaClose(IntPtr policy);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool LogonUser(string user, string domain, string password, int type, int provider, out IntPtr token);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);

    // Adds or removes one line of the rights of this server, and leaves all others as they are. Returns the error code of Windows, or 0.
    public static int SetRight(byte[] sid, string right, bool granted) {
        IntPtr policy;
        Attributes attributes = new Attributes();
        uint status = LsaOpenPolicy(IntPtr.Zero, ref attributes, 0x810, out policy); // POLICY_LOOKUP_NAMES, POLICY_CREATE_ACCOUNT
        if (status != 0) return LsaNtStatusToWinError(status);
        IntPtr buffer = Marshal.StringToHGlobalUni(right);
        try {
            Text text = new Text();
            text.Buffer = buffer;
            text.Length = (ushort)(right.Length * 2);
            text.MaximumLength = (ushort)(right.Length * 2 + 2);
            Text[] rights = new Text[] { text };
            status = granted ? LsaAddAccountRights(policy, sid, rights, 1) : LsaRemoveAccountRights(policy, sid, false, rights, 1);
            return status == 0 ? 0 : LsaNtStatusToWinError(status);
        } finally {
            Marshal.FreeHGlobal(buffer);
            LsaClose(policy);
        }
    }

    // Signs in once, and out again. Type 4 is the sign-in of a task, 5 the one of a service. Returns the error code of Windows, or 0.
    public static int TryPassword(string user, string domain, string password, int type) {
        IntPtr token;
        if (!LogonUser(user, domain, password, type, 0, out token)) return Marshal.GetLastWin32Error();
        CloseHandle(token);
        return 0;
    }
}
