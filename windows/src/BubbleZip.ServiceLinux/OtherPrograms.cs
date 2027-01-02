using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using BubbleZip.Core;

namespace BubbleZip.Service;

/// <summary>Finds what would clash with Bubble Zip, turns it off and puts it back on removal.
/// Kinds of changes: `service` (a unit that started with the PC), `autostart` (Where = the person, Name = the file),
/// `proxy` (Where = the person, Before = the mode).</summary>
static class OtherPrograms
{
    // MARK: looking

    public static List<SeenProcess> Processes()
    {
        var all = new List<SeenProcess>();
        foreach (var dir in Directory.EnumerateDirectories("/proc"))
            if (int.TryParse(Path.GetFileName(dir), CultureInfo.InvariantCulture, out var pid))
            {
                var path = Native.ProcessPath(pid);
                // The kernel cuts the short name at 15 characters; programs in Python or Node have only it.
                var name = path is null || IsInterpreter(path) ? Native.ReadOrNull($"{dir}/comm")?.Trim() : Path.GetFileName(path);
                if (!string.IsNullOrEmpty(name) && path is not null) all.Add(new(pid, name, path));
            }
        return all;
    }

    static bool IsInterpreter(string path) => Path.GetFileName(path) is var n && (n.StartsWith("python", StringComparison.Ordinal) || n is "node" or "electron" or "java");

    static List<SeenService> Services()
    {
        var running = Lines(Native.Run("systemctl", null, "list-units", "--type=service", "--state=active", "--plain", "--no-legend", "--no-pager").Text);
        var enabled = Lines(Native.Run("systemctl", null, "list-unit-files", "--type=service", "--state=enabled", "--no-legend", "--no-pager").Text);
        return ParseServices(running, enabled);
    }

    static string[] Lines(string text) => text.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

    /// <summary>`openvpn.service` only groups the connections and is on in every Ubuntu with OpenVPN, so it says nothing.</summary>
    internal static List<SeenService> ParseServices(string[] running, string[] enabled)
    {
        static HashSet<string> Names(string[] lines) => lines.Select(l => l.Split(' ')[0]).Where(n => n.EndsWith(".service", StringComparison.Ordinal) && n != "openvpn.service").ToHashSet();
        var (on, atStart) = (Names(running), Names(enabled));
        return [.. on.Union(atStart).Order(StringComparer.Ordinal).Select(n => new SeenService(n, n[..^".service".Length], on.Contains(n), atStart.Contains(n)))];
    }

    /// <summary>Programs that open when the person signs in. The person's own file hides the system's one of the same name.</summary>
    static List<SeenAutostart> Autostart(string? uid)
    {
        var seen = new Dictionary<string, SeenAutostart?>();
        var folders = new List<string>();
        if (uid is not null && Native.Person(uid) is { } person) folders.Add(Path.Combine(person.Home, ".config/autostart"));
        folders.Add("/etc/xdg/autostart");
        foreach (var folder in folders.Where(Directory.Exists))
            foreach (var file in Directory.EnumerateFiles(folder, "*.desktop"))
            {
                // A huge file or a link to a device is not an autostart entry.
                if (new FileInfo(file) is { Length: > 64 * 1024 } || Native.ReadOrNull(file) is not { } text) continue;
                seen.TryAdd(Path.GetFileName(file), DesktopFile.Parse(text) is { Hidden: false, Exec: { } exec } d && d.AutostartEnabled ? new("autostart", Path.GetFileName(file), Path.GetFileName(DesktopFile.Program(exec)) ?? exec) : null);
            }
        return [.. seen.Values.OfType<SeenAutostart>()];
    }

    /// <summary>Tunnels of other programs: TUN adapters and WireGuard. Virtual machines use TAP, which is not a VPN.</summary>
    static IEnumerable<string> Tunnels() => Directory.EnumerateDirectories("/sys/class/net").Select(d => Path.GetFileName(d))
        .Where(n => !n.StartsWith(Native.TunnelPrefix, StringComparison.Ordinal) && !n.StartsWith("tailscale", StringComparison.Ordinal) && Native.IsUp(n))
        .Where(n => Native.ReadOrNull($"/sys/class/net/{n}/uevent")?.Contains("DEVTYPE=wireguard", StringComparison.Ordinal) == true
            || Native.ReadOrNull($"/sys/class/net/{n}/tun_flags")?.Trim() is ['0', 'x', .. var hex] && int.TryParse(hex, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var f) && (f & 1) == 1);

    /// <summary>VPNs from the network settings that are connected now.</summary>
    static List<string> SystemVpns() => ParseConnections(Native.Run("nmcli", null, "-t", "-f", "TYPE,NAME", "connection", "show", "--active").Text);

    internal static List<string> ParseConnections(string text) => [.. Lines(text).Select(l => l.Split(':', 2))
        .Where(p => p is ["vpn" or "wireguard", _]).Select(p => p[1].Replace(@"\:", ":", StringComparison.Ordinal))];

    public static (CompatibilityFacts Facts, bool KitTask) Look(string? uid)
    {
        var processes = Processes();
        var busy = new List<(int, string?, int?)>();
        foreach (var port in Ports)
            if (Native.ListenerPid(port) is { } pid)
            {
                var path = Native.ProcessPath(pid);
                if (!IsOwn(path)) busy.Add((port, Path.GetFileName(path), pid));
            }
        return (new()
        {
            SingBoxPids = processes.Where(p => VpnCatalog.IsSingBox(p.Name) && !IsOwn(p.Path)).Select(p => p.Pid).ToList(),
            SystemVpns = SystemVpns(),
            Programs = VpnCatalog.Programs(processes.Where(p => !IsOwn(p.Path)), Services(), Autostart(uid), Files.App),
            Tunnels = Tunnels().ToList(),
            SystemProxy = SystemProxy(uid),
            BusyPorts = busy,
            Tailscale = processes.Any(p => p.Name.Contains("tailscale", StringComparison.OrdinalIgnoreCase)),
        }, false);
    }

    static readonly int[] Ports = [KitExporter.MixedPort, KitExporter.TestPort, KitExporter.ClashPort, KitExporter.ProbeProxyPort, KitExporter.ProbeVpnPort, KitExporter.CheckPort];

    static bool IsOwn(string? path) => path is not null && path.StartsWith(Files.App + "/", StringComparison.Ordinal);

    /// <summary>UFW is on and its rule for everything outgoing is not "allow".</summary>
    internal static bool UfwClosesOutgoing() => UfwCloses(Native.ReadOrNull("/etc/ufw/ufw.conf"), Native.ReadOrNull("/etc/default/ufw"));

    internal static bool UfwCloses(string? conf, string? defaults)
    {
        static bool Has(string? text, string line) => text?.Split('\n').Any(l => l.Replace("\"", "").Trim().Equals(line, StringComparison.OrdinalIgnoreCase)) == true;
        return Has(conf, "ENABLED=yes") && (Has(defaults, "DEFAULT_OUTPUT_POLICY=DROP") || Has(defaults, "DEFAULT_OUTPUT_POLICY=REJECT"));
    }

    // MARK: as the person

    /// <summary>The settings of a person are changed with that person's rights, never with root's: nothing in their
    /// folders can lead the service to another file.</summary>
    static (int Code, string Text, string Error) AsPerson(string uid, params string[] command) => Native.Person(uid) is not { Uid: > 0 } p ? (-1, "", "no such person")
        : Native.Run("setpriv", null, [$"--reuid={p.Uid}", $"--regid={p.Gid}", "--init-groups", "--inh-caps=-all", "--no-new-privs", "--",
            "env", $"HOME={p.Home}", $"XDG_RUNTIME_DIR=/run/user/{p.Uid}", $"DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/{p.Uid}/bus", .. command]);

    const string ProxySettings = "org.gnome.system.proxy";

    static string? SystemProxy(string? uid)
    {
        if (uid is null || AsPerson(uid, "gsettings", "get", ProxySettings, "mode") is not { Code: 0 } mode) return null;
        string Get(string schema, string key) => AsPerson(uid, "gsettings", "get", schema, key).Text.Trim().Trim('\'');
        return mode.Text.Trim().Trim('\'') switch
        {
            "manual" => $"{Get(ProxySettings + ".http", "host")}:{Get(ProxySettings + ".http", "port")}" is { Length: > 2 } http && !http.StartsWith(':') ? http
                : $"{Get(ProxySettings + ".socks", "host")}:{Get(ProxySettings + ".socks", "port")}",
            "auto" => Get(ProxySettings, "autoconfig-url") is { Length: > 0 } pac ? pac : null,
            _ => null,
        };
    }

    // MARK: turning off

    static void Kill(int pid)
    {
        try { using var p = Process.GetProcessById(pid); p.Kill(); p.WaitForExit(5000); }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or Win32Exception) { }
    }

    /// <summary>Services first: many of them start the program's window again.</summary>
    public static void TurnOff(VpnProgram program, Action<Change> remember)
    {
        foreach (var name in program.Services)
        {
            if (Native.Run("systemctl", null, "is-enabled", "--", name).Text.Trim() == "enabled")
            {
                remember(new("service", "", name, null));
                Native.Run("systemctl", null, "disable", "--", name);
            }
            Native.Run("systemctl", null, "stop", "--", name);
        }
        foreach (var entry in program.Autostart)
            if (Person is { } uid)
            {
                remember(new("autostart", uid, entry.Name, null));
                AsPerson(uid, Path.Combine(Files.App, "BubbleZipService"), "autostart", "off", entry.Name);
            }
        // Again by name: a service may have started new ones.
        foreach (var p in Processes().Where(p => !IsOwn(p.Path) && VpnCatalog.Match(p.Name) == program.Name)) Kill(p.Pid);
    }

    /// <summary>Whose request is being answered: the service takes one at a time.</summary>
    public static string? Person { get; set; }

    public static void KillSingBox(IEnumerable<int> pids) { foreach (var pid in pids) Kill(pid); }

    public static void FreePort(int port)
    {
        if (Native.ListenerPid(port) is { } pid && !IsOwn(Native.ProcessPath(pid))) Kill(pid);
    }

    public static void TurnOffProxy(string uid, Action<Change> remember)
    {
        var mode = AsPerson(uid, "gsettings", "get", ProxySettings, "mode").Text.Trim().Trim('\'');
        if (mode is not ("manual" or "auto")) return;
        remember(new("proxy", uid, "", mode));
        AsPerson(uid, "gsettings", "set", ProxySettings, "mode", "none");
    }

    // MARK: putting back

    public static void Restore(IEnumerable<Change> changes)
    {
        foreach (var c in changes.Reverse())
            switch (c.Kind)
            {
                case "service": Native.Run("systemctl", null, "enable", "--", c.Name); break;
                case "autostart": AsPerson(c.Where, Path.Combine(Files.App, "BubbleZipService"), "autostart", "on", c.Name); break;
                case "proxy" when c.Before is "manual" or "auto": AsPerson(c.Where, "gsettings", "set", ProxySettings, "mode", c.Before); break;
            }
    }

    // MARK: autostart, run as the person

    const string HiddenByUs = "Hidden=true # Bubble Zip", MadeByUs = "X-BubbleZip-Made=true";

    /// <summary>`autostart off|on name.desktop`. Off: a file of the person that says Hidden, as the desktop's own settings do. On: exactly as before.</summary>
    public static int Autostart(string folder, bool on, string name)
    {
        if (name != Path.GetFileName(name) || !name.EndsWith(".desktop", StringComparison.Ordinal)) return 2;
        var file = Path.Combine(folder, name);
        var text = Native.ReadOrNull(file);
        if (on)
        {
            if (text is null) return 0;
            if (text.Contains(MadeByUs, StringComparison.Ordinal)) File.Delete(file);
            else File.WriteAllText(file, text.Replace("\nX-BubbleZip=off\nHidden=true\n", "\n", StringComparison.Ordinal));
            return 0;
        }
        Directory.CreateDirectory(folder);
        if (text is null) File.WriteAllText(file, $"[Desktop Entry]\nType=Application\nName={name}\n{MadeByUs}\nHidden=true\n");
        else if (text.IndexOf("[Desktop Entry]", StringComparison.Ordinal) is >= 0 and var at && !text.Contains("\nX-BubbleZip=off\n", StringComparison.Ordinal))
            File.WriteAllText(file, text.Insert(at + "[Desktop Entry]".Length, "\nX-BubbleZip=off\nHidden=true"));
        return 0;
    }
}
