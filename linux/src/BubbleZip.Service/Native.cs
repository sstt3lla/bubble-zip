using System.Diagnostics;
using System.Globalization;
using System.Net.Sockets;
using BubbleZip.Core;

namespace BubbleZip.Service;

static class Native
{
    // MARK: the engines run as their own user

    /// <summary>A user and a group of the package. The wall knows the engines by this group.</summary>
    public const string EngineUser = "bubblezip";
    public const string TunnelPrefix = "bubblezip-"; // 15 letters at most, with the 4 that follow

    static uint Id(string file) => File.ReadLines(file).Select(l => l.Split(':')).FirstOrDefault(p => p[0] == EngineUser) is { } found
        ? uint.Parse(found[2], CultureInfo.InvariantCulture) : throw new WallException($"{file}: no {EngineUser}");
    public static uint EngineGroup => Id("/etc/group");

    /// <summary>sing-box gets only what a tunnel needs: to make the adapter, to see which program a connection belongs to, and
    /// to read its rule databases in the closed folder. Xray gets nothing. Neither can become root.</summary>
    public static (string, string[]) AsEngine(string path, string[] arguments)
    {
        var powers = Path.GetFileName(path) == "sing-box" ? "-all,+net_admin,+net_raw,+sys_ptrace,+dac_read_search" : "-all";
        return ("setpriv", ["--reuid", $"{Id("/etc/passwd")}", "--regid", $"{EngineGroup}", "--clear-groups", "--no-new-privs",
            "--inh-caps", powers, "--ambient-caps", powers, "--bounding-set", powers, "--", path, .. arguments]);
    }

    /// <summary>systemd ends everything the service started together with it (KillMode=control-group).</summary>
    public static nint CreateKillJob() => 0;
    public static void Assign(nint job, Process p) { }

    // MARK: the tunnel's adapter

    /// <summary>The number the wall knows an adapter by; null while there is no such adapter.</summary>
    public static ulong? AdapterLuid(string name)
    {
        try { return ulong.Parse(File.ReadAllText($"/sys/class/net/{name}/ifindex"), CultureInfo.InvariantCulture); }
        catch (Exception e) when (e is IOException or FormatException) { return null; }
    }

    /// <summary>Names are asked through the tunnel. Otherwise systemd-resolved would go on asking the router, whom the wall closes.
    /// The setting belongs to the adapter and goes away with it.</summary>
    public static void TunnelIsUp(string name)
    {
        foreach (var arguments in new string[][]
        {
            ["dns", name, "198.18.0.2"], ["domain", name, "~."], ["default-route", name, "yes"], ["dnsovertls", name, "no"],
            ["dnssec", name, "no"], ["llmnr", name, "no"], ["mdns", name, "no"], ["flush-caches"],
        })
            if (Os.Run("resolvectl", arguments, seconds: 5) is null) return; // another resolver: it sends its questions through the tunnel by itself
    }

    /// <summary>Sends through this network card, past the tunnel.</summary>
    public static void TieToCard(Socket s, int index) => s.SetRawSocketOption(1 /* SOL_SOCKET */, 62 /* SO_BINDTOIFINDEX */, BitConverter.GetBytes(index));

    // MARK: who is on the other end of the socket

    public static (int Pid, uint Uid) Client(Socket s)
    {
        var who = new byte[12];
        s.GetRawSocketOption(1, 17 /* SO_PEERCRED */, who);
        return (BitConverter.ToInt32(who), BitConverter.ToUInt32(who, 4));
    }

    /// <summary>Somebody who is signed in at this computer. Without logind (a container) everybody is.</summary>
    public static bool IsSignedIn(uint uid)
    {
        if (uid == 0 || !Directory.Exists("/run/systemd/users")) return true;
        try { return File.ReadLines($"/run/systemd/users/{uid}").Any(l => l is "STATE=active" or "STATE=online"); }
        catch (IOException) { return false; }
    }

    public static string? ProcessPath(int pid)
    {
        try { return new FileInfo($"/proc/{pid}/exe").LinkTarget is { } path ? path.EndsWith(" (deleted)", StringComparison.Ordinal) ? path[..^10] : path : null; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    // MARK: acting as the person

    /// <summary>Runs a tool as the person, with the address of their session. Files of a home folder are touched only this way:
    /// root must not follow a link somebody put there.</summary>
    public static (int Code, string Output, string Error)? AsPerson(string sid, string[] command, string? input = null)
    {
        if (Person(sid) is not { } p) return null;
        return Os.Run("setpriv", ["--reuid", sid, "--regid", p.Group, "--init-groups", "--inh-caps=-all", "--reset-env", "--", "env", $"XDG_RUNTIME_DIR=/run/user/{sid}",
            $"DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/{sid}/bus", .. command], input);
    }

    public static (string Name, string Group, string Home)? Person(string sid) => uint.TryParse(sid, out var uid) && uid > 0
        && Os.Run("getent", ["passwd", sid]) is { Code: 0 } found && found.Output.Trim().Split(':') is { Length: >= 7 } p ? (p[0], p[3], p[5]) : null;

    /// <summary>The person whose desktop is in front; null on a computer where nobody has signed in.</summary>
    static string? InFront()
    {
        try { return File.ReadLines("/run/systemd/seats/seat0").FirstOrDefault(l => l.StartsWith("ACTIVE_UID=", StringComparison.Ordinal))?[11..]; }
        catch (IOException) { return null; }
    }

    /// <summary>Opens the app again after an update, on the person's desktop.</summary>
    public static bool StartForUser(string path, string arguments) => InFront() is { } sid && Person(sid) is not null
        && AsPerson(sid, ["systemd-run", "--user", "--collect", "--quiet", "--", path, .. arguments.Split(' ', StringSplitOptions.RemoveEmptyEntries)]) is { Code: 0 };

    /// <summary>In a unit of its own: the package stops this service on the way.</summary>
    public static void StartInstaller(string installer)
    {
        if (Os.Run("systemd-run", ["--collect", "--quiet", "--unit=bubblezip-update", "--setenv=DEBIAN_FRONTEND=noninteractive", "--",
            "apt-get", "install", "-y", "-o", "Dpkg::Options::=--force-confold", installer]) is not { Code: 0 } and var a) throw new IOException(a?.Error ?? "systemd-run");
    }

    // MARK: who listens on a local port

    /// <summary>The process that listens on 127.0.0.1:port or on every address.</summary>
    public static int? ListenerPid(int port)
    {
        var wanted = new HashSet<string>();
        foreach (var file in new[] { "/proc/net/tcp", "/proc/net/tcp6" })
            if (File.Exists(file))
                foreach (var line in File.ReadLines(file).Skip(1))
                    if (line.Split(' ', StringSplitOptions.RemoveEmptyEntries) is { Length: > 9 } f && f[3] == "0A" /* LISTEN */ && f[1].Split(':') is [var address, var p]
                        && Convert.ToInt32(p, 16) == port && (address is "00000000" or "0100007F" || address.All(c => c == '0'))) wanted.Add($"socket:[{f[9]}]");
        if (wanted.Count == 0) return null;
        foreach (var process in Directory.EnumerateDirectories("/proc"))
        {
            if (!int.TryParse(Path.GetFileName(process), out var pid)) continue;
            try { if (Directory.EnumerateFiles(process + "/fd").Any(d => new FileInfo(d).LinkTarget is { } t && wanted.Contains(t))) return pid; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } // it has just ended
        }
        return null;
    }
}
