using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;

namespace BubbleZip.Service;

/// <summary>What the service asks of Linux. The names repeat `Native.cs` of Windows where the shared code uses them.</summary>
static class Native
{
    // MARK: engines

    /// <summary>systemd ends everything in the service's group together with it, so there is nothing to do here.</summary>
    public static nint CreateKillJob() => 0;
    public static void Assign(nint job, Process p) { }

    public const string EngineUserName = "bubblezip";

    /// <summary>The user the package made for the engines. The wall lets out only its programs.</summary>
    public static (uint Uid, uint Gid) EngineUser => engineUser.Value;
    static readonly Lazy<(uint, uint)> engineUser = new(() => Person(EngineUserName) is { } p ? (p.Uid, p.Gid)
        : throw new WallException($"there is no user {EngineUserName}: install Bubble Zip again"));

    /// <summary>What sing-box needs: the tunnel, its own sockets past it, and to see which program a connection belongs to.</summary>
    const string Rights = "-all,+net_admin,+net_raw,+net_bind_service,+sys_ptrace,+dac_read_search";

    /// <summary>An engine runs as its own user and not as root. Xray and checks of a config get no rights at all.</summary>
    public static ProcessStartInfo Engine(string path, string[] arguments)
    {
        var (uid, gid) = EngineUser;
        var rights = path == Files.SingBox && arguments[0] == "run" ? Rights : "-all";
        return new("/usr/bin/setpriv",
        [
            $"--reuid={uid}", $"--regid={gid}", "--clear-groups", $"--inh-caps={rights}", $"--ambient-caps={rights}",
            $"--bounding-set={rights}", "--no-new-privs", "--", path, .. arguments,
        ]);
    }

    /// <summary>sing-box is asked first: killed at once, it leaves its routing rules in the system.</summary>
    public static void End(Process p)
    {
        kill(p.Id, 15);
        if (!p.WaitForExit(3000)) p.Kill();
    }

    [DllImport("libc")] static extern int kill(int pid, int signal);

    // MARK: the tunnel's adapter

    /// <summary>Linux takes at most 15 characters and no spaces.</summary>
    public const string TunnelPrefix = "bubblezip";

    public static ulong? AdapterLuid(string name) =>
        ulong.TryParse(ReadOrNull($"/sys/class/net/{name}/ifindex"), CultureInfo.InvariantCulture, out var index) ? index : null;

    /// <summary>A tunnel has no cable, so Linux calls its state unknown; the flag says whether it is on.</summary>
    public static bool IsUp(string name) => ReadOrNull($"/sys/class/net/{name}/flags")?.Trim() is ['0', 'x', .. var hex]
        && int.TryParse(hex, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var flags) && (flags & 1) == 1;

    /// <summary>systemd-resolved asks the servers of every network card on its own. With this it asks inside the tunnel only;
    /// the setting belongs to the adapter and goes away with it.</summary>
    public static void NamesThroughTunnel(ulong index)
    {
        if (!Directory.Exists("/run/systemd/resolve")) return;
        var address = NetworkInterface.GetAllNetworkInterfaces().FirstOrDefault(n => AdapterLuid(n.Name) == index)?.GetIPProperties()
            .UnicastAddresses.FirstOrDefault(a => a.Address.AddressFamily == AddressFamily.InterNetwork)?.Address.GetAddressBytes();
        if (address is null) return;
        address[3]++; // the other end: sing-box answers there
        var id = index.ToString(CultureInfo.InvariantCulture);
        foreach (var arguments in new string[][] { ["dns", id, new IPAddress(address).ToString()], ["domain", id, "~."], ["default-route", id, "yes"], ["flush-caches"] })
            if (Run("resolvectl", null, arguments) is { Code: not 0 } bad) throw new WallException($"resolvectl {arguments[0]}: {bad.Error.Trim()}");
    }

    // MARK: who is on the other end of the socket

    /// <summary>The program on the other end and the number of the person who runs it, as the kernel names them.</summary>
    public static (string? Path, string? Person) Client(Socket socket)
    {
        Span<byte> who = stackalloc byte[12]; // pid, uid, gid
        socket.GetRawSocketOption(1 /* SOL_SOCKET */, 17 /* SO_PEERCRED */, who);
        return (ProcessPath(MemoryMarshal.Read<int>(who)), MemoryMarshal.Read<uint>(who[4..]).ToString(CultureInfo.InvariantCulture));
    }

    /// <summary>After an update the old file is gone and the kernel says so at the end of the path.</summary>
    public static string? ProcessPath(int pid)
    {
        try { return new FileInfo($"/proc/{pid}/exe").LinkTarget; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    // MARK: who listens on a local port

    public static int? ListenerPid(int port)
    {
        var sockets = new[] { "/proc/net/tcp", "/proc/net/tcp6" }.SelectMany(f => ReadOrNull(f)?.Split('\n').Skip(1) ?? [])
            .Select(l => Listener(l, port)).OfType<string>().ToHashSet();
        if (sockets.Count == 0) return null;
        foreach (var process in Directory.EnumerateDirectories("/proc").Where(d => char.IsAsciiDigit(Path.GetFileName(d)[0])))
            try
            {
                if (Directory.EnumerateFiles($"{process}/fd").Any(fd => new FileInfo(fd).LinkTarget is { } t && sockets.Contains(t)))
                    return int.Parse(Path.GetFileName(process), CultureInfo.InvariantCulture);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } // it has just ended
        return null;
    }

    /// <summary>One line of /proc/net/tcp: `0: 0100007F:1F90 00000000:0000 0A … inode`. Null unless it listens on this port.</summary>
    internal static string? Listener(string line, int port)
    {
        if (line.Split(' ', StringSplitOptions.RemoveEmptyEntries) is not [_, var local, _, "0A", _, _, _, _, _, var inode, ..]) return null;
        return local.EndsWith($":{port:X4}", StringComparison.Ordinal) ? $"socket:[{inode}]" : null;
    }

    // MARK: programs and people

    /// <summary>Runs a program of the system. `input` goes in through standard input.</summary>
    public static (int Code, string Text, string Error) Run(string file, string? input, params string[] arguments)
    {
        var info = new ProcessStartInfo(file, arguments) { UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true };
        info.Environment["LC_ALL"] = "C"; // the same words in every language of the system
        try
        {
            using var p = Process.Start(info)!;
            Task<string> text = p.StandardOutput.ReadToEndAsync(), error = p.StandardError.ReadToEndAsync();
            try { if (input is not null) p.StandardInput.Write(input); p.StandardInput.Close(); } catch (IOException) { }
            if (!p.WaitForExit(30_000)) { p.Kill(true); return (-1, "", $"{file} does not answer"); }
            return (p.ExitCode, text.Result, error.Result);
        }
        catch (Win32Exception e) { return (-1, "", $"{file}: {e.Message}"); }
    }

    public sealed record PersonEntry(string Name, uint Uid, uint Gid, string Home);

    /// <summary>A person or a service user from /etc/passwd, by name or number.</summary>
    public static PersonEntry? Person(string nameOrUid) => ReadOrNull("/etc/passwd")?.Split('\n').Select(ParsePerson)
        .FirstOrDefault(p => p is not null && (p.Name == nameOrUid || p.Uid.ToString(CultureInfo.InvariantCulture) == nameOrUid));

    internal static PersonEntry? ParsePerson(string line) => line.Split(':') is [var name, _, var uid, var gid, _, var home, ..]
        && uint.TryParse(uid, CultureInfo.InvariantCulture, out var u) && uint.TryParse(gid, CultureInfo.InvariantCulture, out var g) ? new(name, u, g, home) : null;

    public static string? ReadOrNull(string path)
    {
        try { return File.ReadAllText(path); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }
}
