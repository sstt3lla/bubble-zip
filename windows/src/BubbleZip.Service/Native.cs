using System.ComponentModel;
using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;

namespace BubbleZip.Service;

static unsafe class Native
{
    // MARK: engines die with the service

    /// <summary>A job that closes its processes when the service ends, however it ends.</summary>
    public static nint CreateKillJob()
    {
        var job = CreateJobObjectW(0, null);
        var info = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION { LimitFlags = 0x2000 /* KILL_ON_JOB_CLOSE */ };
        if (job == 0 || !SetInformationJobObject(job, 9, &info, sizeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION))) throw new Win32Exception();
        return job;
    }

    public static void Assign(nint job, Process p)
    {
        if (!AssignProcessToJobObject(job, p.Handle)) throw new Win32Exception();
    }

    [StructLayout(LayoutKind.Explicit, Size = 144)]
    struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION { [FieldOffset(16)] public uint LimitFlags; }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern nint CreateJobObjectW(nint sd, string? name);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetInformationJobObject(nint job, int kind, void* info, int size);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool AssignProcessToJobObject(nint job, nint process);

    // MARK: what differs on Linux

    public const string TunnelPrefix = "BubbleZip ";

    /// <summary>On Windows the engines run as the service does.</summary>
    public static (string, string[]) AsEngine(string path, string[] arguments) => (path, arguments);
    public static void TunnelIsUp(string name) { }

    /// <summary>Sends through this network card, past the tunnel.</summary>
    public static void TieToCard(System.Net.Sockets.Socket s, int index) =>
        s.SetSocketOption(System.Net.Sockets.SocketOptionLevel.IP, (System.Net.Sockets.SocketOptionName)31 /* IP_UNICAST_IF */, System.Net.IPAddress.HostToNetworkOrder(index));

    public static void StartInstaller(string installer) =>
        Process.Start(new ProcessStartInfo(installer, ["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART"]) { UseShellExecute = false, CreateNoWindow = true })!.Dispose();

    // MARK: the tunnel's adapter

    /// <summary>The number the wall knows an adapter by; null while there is no such adapter.</summary>
    public static ulong? AdapterLuid(string name) => ConvertInterfaceAliasToLuid(name, out var luid) == 0 ? luid : null;

    [DllImport("iphlpapi.dll", CharSet = CharSet.Unicode)] static extern uint ConvertInterfaceAliasToLuid(string alias, out ulong luid);

    // MARK: who is on the other end of the pipe

    /// <summary>The program on the other end and the SID of the person who runs it.</summary>
    public static (string? Path, string? Sid) Client(NamedPipeServerStream pipe)
    {
        if (!GetNamedPipeClientProcessId(pipe.SafePipeHandle.DangerousGetHandle(), out var pid)) throw new Win32Exception();
        var h = OpenProcess(0x1000 /* QUERY_LIMITED_INFORMATION */, false, pid);
        if (h == 0) throw new Win32Exception();
        try
        {
            if (!OpenProcessToken(h, 8 /* TOKEN_QUERY */, out var token)) throw new Win32Exception();
            try
            {
                using var person = new System.Security.Principal.WindowsIdentity(token);
                return (PathOf(h), person.User?.Value);
            }
            finally { CloseHandle(token); }
        }
        finally { CloseHandle(h); }
    }

    public static string? ProcessPath(int pid)
    {
        var h = OpenProcess(0x1000, false, (uint)pid);
        if (h == 0) return null;
        try { return PathOf(h); }
        finally { CloseHandle(h); }
    }

    static string? PathOf(nint process)
    {
        var buffer = new StringBuilder(32768);
        var size = buffer.Capacity;
        return QueryFullProcessImageNameW(process, 0, buffer, ref size) ? buffer.ToString() : null;
    }

    [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(nint process, uint access, out nint token);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetNamedPipeClientProcessId(nint pipe, out uint pid);
    [DllImport("kernel32.dll", SetLastError = true)] static extern nint OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool QueryFullProcessImageNameW(nint process, uint flags, StringBuilder name, ref int size);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(nint h);

    // MARK: opening the app again after an update

    /// <summary>Starts a program as the person who is signed in, on their desktop.</summary>
    public static bool StartForUser(string path, string arguments)
    {
        var session = WTSGetActiveConsoleSessionId();
        if (session == uint.MaxValue || !WTSQueryUserToken(session, out var token)) return false;
        nint environment = 0;
        try
        {
            CreateEnvironmentBlock(out environment, token, false);
            fixed (char* desktop = @"winsta0\default")
            {
                var start = new STARTUPINFOW { Size = (uint)sizeof(STARTUPINFOW), Desktop = desktop };
                var command = new StringBuilder($"\"{path}\" {arguments}");
                if (!CreateProcessAsUserW(token, path, command, 0, 0, false, 0x400 /* UNICODE_ENVIRONMENT */, environment, Path.GetDirectoryName(path), &start, out var p)) return false;
                CloseHandle(p.Process);
                CloseHandle(p.Thread);
                return true;
            }
        }
        finally
        {
            if (environment != 0) DestroyEnvironmentBlock(environment);
            CloseHandle(token);
        }
    }

    [StructLayout(LayoutKind.Explicit, Size = 104)] struct STARTUPINFOW { [FieldOffset(0)] public uint Size; [FieldOffset(16)] public char* Desktop; }
    [StructLayout(LayoutKind.Sequential)] struct PROCESS_INFORMATION { public nint Process, Thread; public uint Pid, Tid; }

    [DllImport("kernel32.dll")] static extern uint WTSGetActiveConsoleSessionId();
    [DllImport("wtsapi32.dll", SetLastError = true)] static extern bool WTSQueryUserToken(uint session, out nint token);
    [DllImport("userenv.dll", SetLastError = true)] static extern bool CreateEnvironmentBlock(out nint environment, nint token, bool inherit);
    [DllImport("userenv.dll")] static extern bool DestroyEnvironmentBlock(nint environment);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcessAsUserW(nint token, string app, StringBuilder command, nint processSd, nint threadSd, bool inherit, uint flags,
        nint environment, string? directory, STARTUPINFOW* start, out PROCESS_INFORMATION process);

    // MARK: who listens on a local port

    /// <summary>The process that listens on 127.0.0.1:port or on every address.</summary>
    public static int? ListenerPid(int port)
    {
        var size = 0;
        GetExtendedTcpTable(null, ref size, false, 2 /* IPv4 */, 3 /* listeners with their process */, 0);
        var buffer = new byte[size + 4096];
        size = buffer.Length;
        fixed (byte* p = buffer)
        {
            if (GetExtendedTcpTable(p, ref size, false, 2, 3, 0) != 0) return null;
            var count = *(int*)p;
            var row = (uint*)(p + 4); // state, local address, local port, remote address, remote port, pid
            for (var i = 0; i < count; i++, row += 6)
                if ((ushort)System.Net.IPAddress.NetworkToHostOrder((short)row[2]) == port && row[1] is 0 or 0x0100007F) return (int)row[5];
        }
        return null;
    }

    [DllImport("iphlpapi.dll")] static extern uint GetExtendedTcpTable(byte* table, ref int size, bool order, int family, int kind, uint reserved);
}
