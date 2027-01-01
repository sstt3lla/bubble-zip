using System.Diagnostics;
using System.Text;
using System.Text.RegularExpressions;
using BubbleZip.Core;

namespace BubbleZip.Service;

/// <summary>One setting of another program that the service changed, and what it was. Kinds: `startup` (Where = the person's id,
/// Name = the file in ~/.config/autostart, Before = its text or null when there was none), `service`, `proxy` (Before = the mode).</summary>
sealed record Change(string Kind, string Where, string Name, string? Before);

/// <summary>Finds what would clash with Bubble Zip, turns it off and puts it back on removal. Nothing of another program is deleted.</summary>
static partial class OtherPrograms
{
    // MARK: looking

    public static List<SeenProcess> Processes() => Process.GetProcesses().Select(p =>
    {
        using (p)
            try { return Native.ProcessPath(p.Id) is { } path ? new SeenProcess(p.Id, Path.GetFileName(path) is var file && VpnCatalog.Match(file) is not null ? file : p.ProcessName, path) : null; }
            catch (InvalidOperationException) { return null; } // it has just ended
    }).OfType<SeenProcess>().ToList(); // threads of the kernel have no file

    static List<SeenService> Services()
    {
        var names = (Os.Run("systemctl", ["list-unit-files", "--type=service", "--state=enabled", "--no-legend", "--plain"])?.Output ?? "").Split('\n')
            .Concat((Os.Run("systemctl", ["list-units", "--type=service", "--state=active,activating,reloading", "--no-legend", "--plain"])?.Output ?? "").Split('\n'))
            .Select(l => l.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault()).OfType<string>()
            // A template has no state of its own, and openvpn.service is empty: it is there, and "active", with the package alone.
            .Where(n => !n.EndsWith("@.service", StringComparison.Ordinal) && n != "openvpn.service").Distinct().ToList();
        return names.Count == 0 ? [] : ReadServices(Os.Run("systemctl", ["show", "-p", "Id,Description,ActiveState,UnitFileState", "--", .. names])?.Output ?? "");
    }

    /// <summary>Blocks of `Name=value` lines with an empty line between them.</summary>
    internal static List<SeenService> ReadServices(string text) => [.. text.Split("\n\n").Select(block =>
    {
        var v = block.Split('\n').Select(l => l.Split('=', 2)).Where(p => p.Length == 2).GroupBy(p => p[0]).ToDictionary(g => g.Key, g => g.First()[1]);
        return v.TryGetValue("Id", out var id) ? new SeenService(id, v.GetValueOrDefault("Description", ""), v.GetValueOrDefault("ActiveState") is "active" or "activating" or "reloading", v.GetValueOrDefault("UnitFileState") == "enabled") : null;
    }).OfType<SeenService>()];

    static string AutostartFolder(string home) => Path.Combine(home, ".config", "autostart");

    /// <summary>The command of an entry that starts at sign-in; null when it is off.</summary>
    internal static string? CommandOf(string desktop)
    {
        string? Value(string name) => desktop.Split('\n').Select(l => l.Trim()).FirstOrDefault(l => l.StartsWith(name + "=", StringComparison.Ordinal))?[(name.Length + 1)..].Trim();
        return Value("Hidden") == "true" || Value("X-GNOME-Autostart-enabled") == "false" ? null : Value("Exec");
    }

    static List<SeenAutostart> Autostart(string? sid)
    {
        if (sid is null || Native.Person(sid) is not { } person) return [];
        var files = new Dictionary<string, string>();
        const string common = "/etc/xdg/autostart";
        if (Directory.Exists(common)) foreach (var f in Directory.GetFiles(common, "*.desktop")) files[Path.GetFileName(f)] = File.ReadAllText(f);
        // A file of the same name in the home folder wins over the common one.
        var mine = AutostartFolder(person.Home);
        foreach (var name in (Native.AsPerson(sid, ["ls", "-1", "--", mine])?.Output ?? "").Split('\n').Where(n => n.EndsWith(".desktop", StringComparison.Ordinal)))
            files[name] = Native.AsPerson(sid, ["cat", "--", Path.Combine(mine, name)])?.Output ?? "";
        return [.. files.Select(f => CommandOf(f.Value) is { } command ? new SeenAutostart(sid, f.Key, command) : null).OfType<SeenAutostart>()];
    }

    /// <summary>GNOME's own proxy setting: `gsettings` answers with quotes.</summary>
    static string? Proxy(string sid, string key, string part = "") =>
        Native.AsPerson(sid, ["gsettings", "get", "org.gnome.system.proxy" + part, key]) is { Code: 0 } a ? a.Output.Trim().Trim('\'') : null;

    static string? SystemProxy(string? sid)
    {
        if (sid is null) return null;
        switch (Proxy(sid, "mode"))
        {
            case "auto": return Proxy(sid, "autoconfig-url") is { Length: > 0 } pac ? pac : "WPAD";
            case "manual":
                foreach (var part in new[] { ".https", ".http", ".socks" })
                    if (Proxy(sid, "host", part) is { Length: > 0 } host) return $"{host}:{Proxy(sid, "port", part)}";
                return null;
            default: return null;
        }
    }

    /// <summary>`NAME:TYPE:DEVICE` of nmcli; a colon inside a name has a backslash before it.</summary>
    internal static List<(string Name, string Device)> ReadVpns(string text) => [.. text.Split('\n')
        .Select(l => Colon().Split(l.Trim()).Select(x => x.Replace("\\:", ":").Replace("\\\\", "\\")).ToArray())
        .Where(p => p is [_, "vpn" or "wireguard", _]).Select(p => (p[0], p[2]))];
    [GeneratedRegex(@"(?<!\\):")] private static partial Regex Colon();

    /// <summary>Tunnel adapters that nobody else explains: not ours, not Tailscale's, not a cable of a virtual machine.</summary>
    static List<string> Tunnels()
    {
        const string net = "/sys/class/net";
        static string Read(string file) { try { return File.ReadAllText(file); } catch (IOException) { return ""; } }
        return [.. Directory.GetDirectories(net).Where(d =>
        {
            var name = Path.GetFileName(d);
            if (name.StartsWith(Native.TunnelPrefix, StringComparison.Ordinal) || name.StartsWith("tailscale", StringComparison.Ordinal) || Read(d + "/operstate").Trim() == "down") return false;
            var isTun = Read(d + "/tun_flags").Trim() is { Length: > 2 } flags && (Convert.ToInt32(flags, 16) & 1) == 1; // 2 is a tap
            return isTun || Read(d + "/uevent").Contains("DEVTYPE=wireguard", StringComparison.Ordinal) || name.StartsWith("ppp", StringComparison.Ordinal);
        }).Select(d => Path.GetFileName(d)!).Order()];
    }

    public static (CompatibilityFacts Facts, bool KitTask) Look(string? sid)
    {
        var processes = Processes();
        var busy = new List<(int, string?, int?)>();
        foreach (var port in Ports)
            if (Native.ListenerPid(port) is { } pid)
            {
                var owner = processes.FirstOrDefault(p => p.Pid == pid);
                if (!IsOwn(owner?.Path)) busy.Add((port, owner?.Name, pid));
            }
        var vpns = ReadVpns(Os.Run("nmcli", ["-t", "-f", "NAME,TYPE,DEVICE", "connection", "show", "--active"])?.Output ?? "");
        return (new()
        {
            SingBoxPids = processes.Where(p => VpnCatalog.IsSingBox(p.Name) && !IsOwn(p.Path)).Select(p => p.Pid).ToList(),
            SystemVpns = vpns.Select(v => v.Name).ToList(),
            Programs = VpnCatalog.Programs(processes, Services(), Autostart(sid), Files.App),
            // A VPN of NetworkManager is found by its name; its adapter would be the same thing twice.
            Tunnels = vpns.Count > 0 ? [] : Tunnels(),
            SystemProxy = SystemProxy(sid),
            BusyPorts = busy,
            Tailscale = processes.Any(p => p.Name.Contains("tailscale", StringComparison.OrdinalIgnoreCase)),
        }, false);
    }

    static readonly int[] Ports = [KitExporter.MixedPort, KitExporter.TestPort, KitExporter.ClashPort, KitExporter.ProbeProxyPort, KitExporter.ProbeVpnPort, KitExporter.CheckPort];

    static bool IsOwn(string? path) => path?.StartsWith(Files.App + "/", StringComparison.Ordinal) == true;

    /// <summary>UFW is on and its rule for everything outgoing is not "allow".</summary>
    internal static bool UfwClosesOutgoing()
    {
        static bool Has(string file, string line) { try { return File.ReadLines(file).Any(l => l.Replace("\"", "").Trim().Equals(line, StringComparison.OrdinalIgnoreCase)); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; } }
        return Has("/etc/ufw/ufw.conf", "ENABLED=yes") && (Has("/etc/default/ufw", "DEFAULT_OUTPUT_POLICY=DROP") || Has("/etc/default/ufw", "DEFAULT_OUTPUT_POLICY=REJECT"));
    }

    // MARK: turning off

    /// <summary>A program of a service would be started again, so its service is stopped first.</summary>
    static void Kill(int pid)
    {
        try
        {
            var unit = Regex.Match(File.ReadAllText($"/proc/{pid}/cgroup"), @"/system\.slice/(?:[^/\n]+/)*([^/\n]+\.service)");
            if (unit.Success) Os.Run("systemctl", ["disable", "--now", "--", unit.Groups[1].Value], seconds: 30);
            using var p = Process.GetProcessById(pid);
            p.Kill(entireProcessTree: true);
            p.WaitForExit(5000);
        }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or IOException or System.ComponentModel.Win32Exception or AggregateException) { }
    }

    /// <summary>Services first: many of them start the program's window again.</summary>
    public static void TurnOff(VpnProgram program, Action<Change> remember)
    {
        foreach (var name in program.Services)
        {
            if (Os.Run("systemctl", ["is-enabled", "--", name])?.Output.Trim() == "enabled")
            {
                remember(new("service", "", name, "enabled"));
                Os.Run("systemctl", ["disable", "--", name]);
            }
            Os.Run("systemctl", ["stop", "--", name], seconds: 30);
        }
        foreach (var entry in program.Autostart)
        {
            if (Native.Person(entry.Source) is not { } person || entry.Name.Contains('/')) continue;
            var file = Path.Combine(AutostartFolder(person.Home), entry.Name);
            var old = Native.AsPerson(entry.Source, ["cat", "--", file]) is { Code: 0 } a ? a.Output : null;
            remember(new("startup", entry.Source, entry.Name, old));
            Native.AsPerson(entry.Source, ["mkdir", "-p", "--", AutostartFolder(person.Home)]);
            Native.AsPerson(entry.Source, ["tee", "--", file], TurnedOff(old, program.Name));
        }
        // Again by name: a service may have started new ones.
        foreach (var p in Processes().Where(p => !IsOwn(p.Path) && VpnCatalog.Match(p.Name) == program.Name)) Kill(p.Pid);
    }

    /// <summary>The entry with the mark the desktop itself uses for "off".</summary>
    internal static string TurnedOff(string? old, string name)
    {
        var text = old is { Length: > 0 } ? old : $"[Desktop Entry]\nType=Application\nName={name}\n";
        var at = text.IndexOf("[Desktop Entry]", StringComparison.Ordinal);
        var lines = string.Join('\n', text.Split('\n').Where(l => !l.StartsWith("Hidden=", StringComparison.Ordinal)));
        return at < 0 ? "[Desktop Entry]\nHidden=true\n" + lines : lines.Replace("[Desktop Entry]", "[Desktop Entry]\nHidden=true", StringComparison.Ordinal);
    }

    public static void KillSingBox(IEnumerable<int> pids) { foreach (var pid in pids) Kill(pid); }

    public static void FreePort(int port)
    {
        if (Native.ListenerPid(port) is { } pid && !IsOwn(Native.ProcessPath(pid))) Kill(pid);
    }

    public static void TurnOffProxy(string sid, Action<Change> remember)
    {
        if (Proxy(sid, "mode") is not ("manual" or "auto") and var _) return;
        remember(new("proxy", sid, "", Proxy(sid, "mode")));
        Native.AsPerson(sid, ["gsettings", "set", "org.gnome.system.proxy", "mode", "none"]);
    }

    // Found only on Windows: the old scripts were never on Linux.
    public static void CloseFirewall() { }
    public static void TakeOverKit() { }
    public static void RemoveOldGuard() { }

    // MARK: putting back

    public static void Restore(IEnumerable<Change> changes)
    {
        foreach (var c in changes.Reverse())
            switch (c.Kind)
            {
                case "service": Os.Run("systemctl", ["enable", "--", c.Name]); break;
                case "proxy": Native.AsPerson(c.Where, ["gsettings", "set", "org.gnome.system.proxy", "mode", c.Before!]); break;
                case "startup" when Native.Person(c.Where) is { } person && !c.Name.Contains('/'):
                    var file = Path.Combine(AutostartFolder(person.Home), c.Name);
                    if (c.Before is null) Native.AsPerson(c.Where, ["rm", "-f", "--", file]); else Native.AsPerson(c.Where, ["tee", "--", file], c.Before);
                    break;
            }
    }
}
