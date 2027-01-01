namespace BubbleZip.Core;

public enum FindingSeverity { Blocker, Fixable, Info }

/// <summary>Something already on the PC that would clash with Bubble Zip.</summary>
public abstract record FindingKind(string Id)
{
    /// <summary>The kit installed by its own scripts (task, wall, addresses).</summary>
    public sealed record Kit(KitInstall Install) : FindingKind("kit");
    public sealed record ForeignSingBox(IReadOnlyList<int> Pids) : FindingKind("singbox");
    /// <summary>A VPN from Windows settings that is connected.</summary>
    public sealed record SystemVpn(string Name) : FindingKind($"nc-{Name}");
    /// <summary>A VPN or proxy program: its processes, services and autostart entries.</summary>
    public sealed record VpnApp(VpnProgram Program) : FindingKind($"app-{Program.Name}");
    /// <summary>A tunnel adapter that is not ours and whose program is unknown.</summary>
    public sealed record ForeignTunnel(string Adapter) : FindingKind($"tun-{Adapter}");
    public sealed record SystemProxy(string Summary) : FindingKind("proxy");
    public sealed record PortBusy(int Port, string? Owner, int? Pid) : FindingKind($"port-{Port}");
    /// <summary>Windows Firewall lets in every connection from outside.</summary>
    public sealed record OpenFirewall() : FindingKind("firewall");
    /// <summary>The guard of the very first scripts: it closes Claude and ChatGPT in Windows Firewall.</summary>
    public sealed record OldGuard() : FindingKind("oldguard");
    public sealed record Tailscale() : FindingKind("tailscale");
}

/// <summary>FixTitle is null when there is nothing the app can do. RevertedOnUninstall: removing Bubble Zip puts it back.</summary>
public sealed record CompatibilityFinding(FindingKind Kind, FindingSeverity Severity, string Title, string Message, string? FixTitle, bool RevertedOnUninstall)
{
    public string Id => Kind.Id;
}

/// <summary>A process, a Windows service or an autostart entry seen on the PC. Path may be unknown.</summary>
public sealed record SeenProcess(int Pid, string Name, string? Path = null);
public sealed record SeenService(string Name, string DisplayName, bool Running, bool Automatic);
/// <summary>Source tells the service where the entry is (a Run key, a Startup folder, a task).</summary>
public sealed record SeenAutostart(string Source, string Name, string Command);

public sealed record VpnProgram(string Name)
{
    public List<int> Pids { get; init; } = [];
    public List<string> Services { get; init; } = [];
    public List<SeenAutostart> Autostart { get; init; } = [];
    public bool IsRunning { get; set; }
}

/// <summary>What the kit's own scripts left on this PC. ToString hides the addresses: they hold passwords.</summary>
public sealed record KitInstall(bool TaskInstalled, string? ProxyUrl, string? SubscriptionUrl, IReadOnlyList<(string Name, string Url)> ExtraProxies)
{
    public const string TaskName = "BubbleZip sing-box";
    public bool HasConnections => ProxyUrl is not null || SubscriptionUrl is not null || ExtraProxies.Count > 0;
    public override string ToString() => $"KitInstall {{ TaskInstalled = {TaskInstalled}, HasConnections = {HasConnections} }}";

    static string? ReadFile(string path)
    {
        try { return File.Exists(path) ? File.ReadAllText(path) : null; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    /// <summary>Reads the folder in the user's profile where the kit keeps its addresses. Null when nothing is left.</summary>
    public static KitInstall? Find(string home, bool taskInstalled, Func<string, string?>? readFile = null)
    {
        string? Read(string name) => (readFile ?? ReadFile)(Path.Combine(home, ".secrets", "common", name))?.TrimStart('\uFEFF');
        string? FirstLine(string name) => Read(name)?.Split('\n', '\r').Select(l => l.Trim()).FirstOrDefault(l => l.Length > 0);
        var extra = new List<(string, string)>();
        if (Read("sing-box-proxies.json") is { } text && JsonValue.TryParse(text) is { } all)
            foreach (var (tag, title) in new[] { ("proxy-ru", "RU Proxy"), ("proxy-alt", "Alt Proxy") })
            {
                if (all[tag] is not { } p || p["enabled"]?.IsTruthy != true || p["type"]?.Str != "socks"
                    || p["server"]?.Str is not { } host || p["server_port"]?.Int is not { } port) continue;
                var auth = p["username"]?.Str is { } user
                    ? $"{Uri.EscapeDataString(user)}:{Uri.EscapeDataString(p["password"]?.Str ?? "")}@" : "";
                extra.Add((title, $"socks5://{auth}{host}:{port}"));
            }
        var kit = new KitInstall(taskInstalled, FirstLine("socks-proxy-url.txt"), FirstLine("vless-subscription-url.txt"), extra);
        return kit.TaskInstalled || kit.HasConnections ? kit : null;
    }
}

/// <summary>Finds VPN and proxy programs by the names of processes, services and autostart entries.</summary>
public static class VpnCatalog
{
    /// <summary>Compared with the whole name: these words are also parts of ordinary names.</summary>
    static readonly Dictionary<string, string> Exact = Named(
        "Happ", "Clash", "Mihomo", "Stash", "Surge", "Throne", "Outline", "Lantern", "Karing", "Xray", "V2Ray", "Hysteria", "SFW", "Shadowsocks", "Trojan");

    /// <summary>Found anywhere in the name, so `NordVPN`, `nordvpn-service` and `NordVPN Service` are one program.</summary>
    static readonly Dictionary<string, string> Parts = Named(
        "Clash Verge", "FlClash", "Hiddify", "v2rayN", "NekoRay", "NekoBox", "FoXray", "V2Box", "v2RayTun", "WireGuard", "OpenVPN", "NordVPN",
        "ExpressVPN", "ProtonVPN", "Surfshark", "AmneziaVPN", "AmneziaWG", "Windscribe", "Mullvad", "AdGuard VPN", "Cloudflare WARP", "Psiphon",
        "v2rayA", "Qv2ray", "Tun2socks", "Shadowrocket", "Proxifier", "PlanetVPN", "Radmin VPN", "CyberGhost", "TunnelBear", "Hotspot Shield", "SoftEther", "Streisand");

    /// <summary>Names that do not contain the program's own.</summary>
    static readonly Dictionary<string, string> Aliases = new()
    {
        ["warpsvc"] = "Cloudflare WARP", ["vergemihomo"] = "Clash Verge", ["mihomoparty"] = "Mihomo", ["clashforwindows"] = "Clash", ["clashmeta"] = "Clash",
        ["outlineservice"] = "Outline", ["outlineclient"] = "Outline", ["happd"] = "Happ", ["hysteriaserver"] = "Hysteria", ["xrayserver"] = "Xray", ["happservice"] = "Happ",
    };

    static Dictionary<string, string> Named(params string[] names) => names.ToDictionary(Key);

    static string Key(string name) => string.Concat(name.Where(char.IsLetterOrDigit)).ToLowerInvariant();

    static string Base(string name)
    {
        foreach (var end in Os.IsLinux ? [".exe", ".service", ".desktop", ".AppImage"] : new[] { ".exe" })
            if (name.EndsWith(end, StringComparison.OrdinalIgnoreCase)) return name[..^end.Length];
        return name;
    }

    /// <summary>The program a process, service or autostart name belongs to; null for anything else. Tailscale is compatible.</summary>
    public static string? Match(string name)
    {
        var key = Key(Base(name));
        if (key.Length == 0 || key.Contains("tailscale") || key.Contains("bubblezip")) return null;
        if (key.StartsWith("wgquick", StringComparison.Ordinal)) return "WireGuard"; // wg-quick@wg0.service
        return Aliases.GetValueOrDefault(key) ?? Exact.GetValueOrDefault(key) ?? Parts.FirstOrDefault(p => key.Contains(p.Key)).Value;
    }

    /// <summary>The program file in an autostart command: `"C:\A B\x.exe" --tray` gives `x.exe`.</summary>
    internal static string CommandFile(string command)
    {
        var c = command.Trim();
        // `env NAME=1 /opt/x/x --tray %U`: the program is the first word that is neither env nor a setting.
        if (Os.IsLinux) c = c.StartsWith('"') ? c : c.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault(w => w != "env" && !w.Contains('=')) ?? c;
        var quote = c.StartsWith('"') ? c.IndexOf('"', 1) : -1;
        var exe = c.IndexOf(".exe", StringComparison.OrdinalIgnoreCase);
        var path = quote > 0 ? c[1..quote] : exe >= 0 ? c[..(exe + 4)] : c;
        return path[(path.LastIndexOfAny(['\\', '/']) + 1)..];
    }

    static bool IsOwn(string? path, string ownFolder) =>
        path is not null && path.StartsWith(ownFolder.TrimEnd('\\', '/') + Os.Slash, StringComparison.OrdinalIgnoreCase);

    /// <summary>One entry per program that runs or starts by itself. A program that is only installed is left alone.</summary>
    public static List<VpnProgram> Programs(IEnumerable<SeenProcess> processes, IEnumerable<SeenService> services,
        IEnumerable<SeenAutostart> autostart, string ownFolder)
    {
        var found = new SortedDictionary<string, VpnProgram>(StringComparer.OrdinalIgnoreCase);
        VpnProgram Get(string name) => found.TryGetValue(name, out var p) ? p : found[name] = new VpnProgram(name);
        foreach (var p in processes.Where(p => !IsOwn(p.Path, ownFolder)))
            if (Match(p.Name) is { } name) { Get(name).Pids.Add(p.Pid); Get(name).IsRunning = true; }
        foreach (var s in services.Where(s => s.Running || s.Automatic))
            if ((Match(s.Name) ?? Match(s.DisplayName)) is { } name) { Get(name).Services.Add(s.Name); Get(name).IsRunning |= s.Running; }
        foreach (var a in autostart)
            if ((Match(CommandFile(a.Command)) ?? Match(a.Name)) is { } name) Get(name).Autostart.Add(a);
        return [.. found.Values];
    }

    public static bool IsSingBox(string processName) => Key(Base(processName)) == "singbox";
}

/// <summary>Everything the check saw.</summary>
public sealed record CompatibilityFacts
{
    public KitInstall? Kit { get; init; }
    public IReadOnlyList<int> SingBoxPids { get; init; } = [];
    public IReadOnlyList<string> SystemVpns { get; init; } = [];
    public IReadOnlyList<VpnProgram> Programs { get; init; } = [];
    public IReadOnlyList<string> Tunnels { get; init; } = [];
    public string? SystemProxy { get; init; }
    public IReadOnlyList<(int Port, string? Owner, int? Pid)> BusyPorts { get; init; } = [];
    public bool FirewallOpen { get; init; }
    public bool OldGuard { get; init; }
    public bool Tailscale { get; init; }
}

public static class CompatibilityReport
{
    public static List<CompatibilityFinding> Findings(CompatibilityFacts f)
    {
        var result = new List<CompatibilityFinding>();
        void Add(FindingKind kind, FindingSeverity severity, string title, string message, string? fix, bool reverted = false) =>
            result.Add(new(kind, severity, title, message, fix, reverted));

        if (f.Kit is { } kit)
        {
            var what = new List<string>();
            if (kit.HasConnections) what.Add(L("import its proxy and VPN subscription"));
            if (kit.TaskInstalled) what.Add(L("stop its background task and take over its protection"));
            Add(new FindingKind.Kit(kit), FindingSeverity.Fixable, L("Bubble Zip kit found"),
                L("The kit was installed with its scripts. Bubble Zip will ") + string.Join(", ", what) + ".", L("Take over the kit"));
        }
        // The kit's own sing-box stops together with its task.
        if (f.SingBoxPids.Count > 0 && f.Kit is not { TaskInstalled: true })
            Add(new FindingKind.ForeignSingBox(f.SingBoxPids), FindingSeverity.Blocker, L("Another sing-box is running"),
                L("It would fight Bubble Zip for the traffic. Bubble Zip ships its own sing-box."), L("Stop it"));
        foreach (var name in f.SystemVpns)
            Add(new FindingKind.SystemVpn(name), FindingSeverity.Fixable, LF($"VPN “{name}” is connected"),
                L("Two VPNs at once break routing."), L("Disconnect it"));
        foreach (var p in f.Programs)
            Add(new FindingKind.VpnApp(p), FindingSeverity.Fixable,
                p.IsRunning ? LF($"{p.Name} is running") : LF($"{p.Name} starts with Windows"),
                L("Another VPN or proxy app breaks routing while Bubble Zip is on. Bubble Zip closes it and turns off its autostart. The app stays installed, and removing Bubble Zip turns its autostart back on."),
                p.IsRunning ? LF($"Quit {p.Name}") : L("Turn off autostart"), reverted: true);
        if (f.Programs.Count == 0 && f.Kit is not { TaskInstalled: true })
            foreach (var adapter in f.Tunnels)
                Add(new FindingKind.ForeignTunnel(adapter), FindingSeverity.Fixable, LF($"Another VPN is active ({adapter})"),
                    L("Turn it off in its app before turning Bubble Zip on."), null);
        if (f.SystemProxy is { } proxy)
            Add(new FindingKind.SystemProxy(proxy), FindingSeverity.Fixable, L("A system proxy is set"),
                LF($"{proxy}. Left by another app, it stops sites from opening once that app quits. Bubble Zip does not need it."), L("Turn it off"), reverted: true);
        foreach (var (port, owner, pid) in f.BusyPorts)
            Add(new FindingKind.PortBusy(port, owner, pid), FindingSeverity.Blocker, LF($"Port {port} is busy"),
                LF($"{owner ?? L("Another program")} uses 127.0.0.1:{port}, which Bubble Zip needs."),
                pid is not null && owner is not null ? LF($"Quit {owner}") : null);
        // Taking over the kit closes it too.
        if (f.FirewallOpen && f.Kit is not { TaskInstalled: true })
            Add(new FindingKind.OpenFirewall(), FindingSeverity.Fixable, L("Windows Firewall lets everyone in"),
                L("Programs on this PC can be reached from outside. Bubble Zip will set it back to how Windows comes: closed from outside."), L("Close it"));
        if (f.OldGuard)
            Add(new FindingKind.OldGuard(), FindingSeverity.Fixable, L("An old guard blocks Claude and ChatGPT"),
                L("The first Bubble Zip scripts left rules in Windows Firewall that close these sites. Bubble Zip will remove the rules and stop the script: its own protection replaces them."), L("Remove it"));
        if (f.Tailscale)
            Add(new FindingKind.Tailscale(), FindingSeverity.Info, L("Tailscale is running, this is fine"),
                L("It does not get in the way. Only your own Tailscale devices are reached directly. Nothing to do."), null);
        return result;
    }
}
