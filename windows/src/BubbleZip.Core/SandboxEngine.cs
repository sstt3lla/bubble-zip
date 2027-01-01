using System.Text;
using System.Text.Json;

namespace BubbleZip.Core;

/// <summary>The simulated PC of the sandbox. It is a JSON file (`world.json`) read again on every snapshot,
/// so a tester can change it while the app runs (break the proxy, drop the wall…).</summary>
public sealed class SandboxWorld
{
    public bool ServiceReady { get; set; } = true;
    public bool Installed { get; set; } = true;
    public bool On { get; set; }
    public bool Running { get; set; }
    public bool WallUp { get; set; }
    public string? OtherVpn { get; set; }
    /// <summary>Latency in ms by proxy host or server name; -1 means no answer.</summary>
    public Dictionary<string, int> Latency { get; set; } = [];
    public string ProxyIp { get; set; } = "185.143.xxx.12 · France";
    public bool FailInstall { get; set; }
    public string? LatestVersion { get; set; }
    public List<string> LatestNotes { get; set; } = [];
    /// <summary>What the engine did, shown in its log.</summary>
    public List<string> Actions { get; set; } = [];

    // Things already on the simulated PC (scenario "conflicts").
    public bool KitInstalled { get; set; }
    public bool ForeignSingBox { get; set; }
    public string? ConnectedSystemVpn { get; set; }
    public List<string> VpnPrograms { get; set; } = [];
    public string? SystemProxy { get; set; }
    public int? BusyPort { get; set; }
    public bool FirewallOpen { get; set; }
    public bool OldGuard { get; set; }
    public bool Tailscale { get; set; }
    public bool LogCleared { get; set; }
    /// <summary>IP score: the proxy's exit address looks flagged (scenario "ip-flagged").</summary>
    public bool ProxyIpFlagged { get; set; }
    /// <summary>Fraud score of a VPN server's address by server name.</summary>
    public Dictionary<string, int> ServerRisk { get; set; } = [];

    /// <summary>The world that matches the mockups.</summary>
    public static SandboxWorld Demo() => new()
    {
        Latency = new()
        {
            ["185.143.0.12"] = 46, ["91.204.13.7"] = 120, ["45.77.200.31"] = -1,
            ["Netherlands 2"] = 180, ["Netherlands 1"] = 210, ["Germany 1"] = 860, ["Finland 1"] = -1,
            ["Poland 1"] = 95, ["Poland 2"] = 140, ["Latvia 1"] = 230,
        },
        ServerRisk = new() { ["Netherlands 2"] = 22, ["Netherlands 1"] = 0, ["Germany 1"] = 12 },
        LatestVersion = "9.0",
        LatestNotes = ["Manual server choice inside a subscription", "Presets update in the background", "Fixed: Leak Protection check after system updates"],
    };
}

/// <summary>Simulates everything the real engine does. Nothing leaves the PC and nothing on it changes.</summary>
public sealed class SandboxEngine : IProtectionEngine
{
    static readonly JsonSerializerOptions Json = new() { WriteIndented = true };
    readonly Lock gate = new();
    readonly string file;
    readonly TimeSpan delay;
    readonly Dictionary<string, string> selected = [];
    JsonValue? config;
    DateTimeOffset startedAt = DateTimeOffset.Now;
    bool offlineProbe;
    string? checkedServer;

    public SandboxEngine(string directory, TimeSpan? delay = null)
    {
        this.delay = delay ?? TimeSpan.FromMilliseconds(450);
        file = Path.Combine(directory, "world.json");
        Directory.CreateDirectory(directory);
        if (!File.Exists(file)) Save(SandboxWorld.Demo());
    }

    public bool IsSandbox => true;

    public SandboxWorld Load()
    {
        lock (gate)
            try { return JsonSerializer.Deserialize<SandboxWorld>(File.ReadAllBytes(file)) ?? SandboxWorld.Demo(); }
            catch (Exception e) when (e is IOException or JsonException) { return SandboxWorld.Demo(); }
    }

    public void Save(SandboxWorld world) { lock (gate) AtomicFile.Write(file, JsonSerializer.SerializeToUtf8Bytes(world, Json)); }

    public void Mutate(Action<SandboxWorld> change)
    {
        lock (gate) { var w = Load(); change(w); Save(w); }
    }

    void Record(string line) => Mutate(w =>
    {
        w.Actions.Add($"{DateTimeOffset.Now:yyyy-MM-dd HH:mm:ss} [sandbox] {line}");
        if (w.Actions.Count > 300) w.Actions.RemoveRange(0, w.Actions.Count - 300);
    });

    Task Pause(CancellationToken ct = default) => Task.Delay(delay, ct);

    static JsonValue Read(byte[] config) => ServiceConfig.Decode(config).SingBox;

    // MARK: protection

    public Task<SystemSnapshot> Snapshot()
    {
        var w = Load();
        var running = w.ServiceReady && w.Installed && w.Running;
        return Task.FromResult(new SystemSnapshot
        {
            ServiceReady = w.ServiceReady, Installed = w.Installed, TurnedOn = w.On, Running = running, TunnelUp = running,
            WallUp = w.WallUp, WallMissing = w.On && !w.WallUp, OtherVpn = w.OtherVpn, LogSize = w.LogCleared ? 0 : 52L << 20,
        });
    }

    async Task Begin(byte[] fresh, string note)
    {
        config = Read(fresh);
        lock (gate) selected.Clear();
        startedAt = DateTimeOffset.Now;
        Mutate(w => w.Installed = w.On = w.Running = w.WallUp = true);
        Record(note);
        await Task.CompletedTask.ConfigureAwait(false);
    }

    public async Task Install(byte[] config)
    {
        await Pause().ConfigureAwait(false);
        if (Load().FailInstall)
        {
            Mutate(w => w.Installed = w.On = w.WallUp = true);
            throw new CoreException(L("There is no internet through the proxy or VPN. The wall is up and your real address is hidden."));
        }
        await Begin(config, "wall up, sing-box started, internet checked").ConfigureAwait(false);
    }

    public async Task Start(byte[] config)
    {
        await Pause().ConfigureAwait(false);
        await Begin(config, "wall up, sing-box started").ConfigureAwait(false);
    }

    public async Task Stop()
    {
        await Pause().ConfigureAwait(false);
        Mutate(w => w.On = w.Running = w.WallUp = false);
        Record("sing-box stopped, wall down");
    }

    public async Task Apply(byte[] config)
    {
        await Pause().ConfigureAwait(false);
        var (old, fresh) = (this.config, Read(config));
        this.config = fresh;
        if (old is not null && KitExporter.DiffersOnlyInServer(old, fresh)) { Record("config applied, server switched live"); return; }
        lock (gate) selected.Clear(); // a restarted sing-box begins with the config's choice
        Record("config applied, sing-box restarted, wall kept up");
    }

    public async Task RaiseWall()
    {
        await Pause().ConfigureAwait(false);
        Mutate(w => w.On = w.WallUp = true);
        Record("wall up");
    }

    public async Task RepairLeakProtection()
    {
        await Pause().ConfigureAwait(false);
        Mutate(w => w.WallUp = w.On);
        Record("wall put up again");
    }

    /// <summary>`C:\\A\\Chrome.exe` is `Chrome.exe`, and `chrome` on the simulated Linux.</summary>
    static string FileOf(string path)
    {
        var file = path[(path.LastIndexOf('\\') + 1)..];
        return Os.IsLinux ? file.ToLowerInvariant().Replace(".exe", "", StringComparison.Ordinal) : file;
    }

    public Task<IReadOnlyList<string>> Log(int lines)
    {
        var w = Load();
        (string, string, string)[] samples =
        [
            ("Telegram.exe", "149.154.167.51:443", "vpn-auto"), ("msedge.exe", "ya.ru:443", "direct"), ("claude.exe", "api.anthropic.com:443", "isp-main"),
            ("curl.exe", "api.ipify.org:443", "isp-main"), ("ssh.exe", "github.com:22", "vpn-auto"), ("chrome.exe", "www.youtube.com:443", "isp-main"),
        ];
        var made = Enumerable.Range(0, w.LogCleared ? 0 : Math.Max(0, lines - w.Actions.Count)).Select(i =>
        {
            var s = samples[i % samples.Length];
            return $"{DateTimeOffset.Now.AddSeconds(-(lines - i) * 7):zz00 yyyy-MM-dd HH:mm:ss} INFO [{1000 + i}] outbound/{s.Item3}: process {FileOf(s.Item1)} → {s.Item2}";
        });
        return Task.FromResult<IReadOnlyList<string>>([.. made, .. w.Actions.TakeLast(lines)]);
    }

    public async Task ClearLog()
    {
        await Pause().ConfigureAwait(false);
        Mutate(w => { w.LogCleared = true; w.Actions = []; });
    }

    public async Task Uninstall()
    {
        await Pause().ConfigureAwait(false);
        Mutate(w => w.Installed = w.On = w.Running = w.WallUp = false);
        Record("protection removed, settings of other programs put back");
    }

    // MARK: live data

    JsonValue? Outbound(string tag) => config?["outbounds"]?.Items?.FirstOrDefault(o => o["tag"]?.Str == tag);

    /// <summary>`vless-3-netherlands-2` → `Netherlands 2`.</summary>
    static string? ServerName(string tag, IEnumerable<string> names) =>
        names.FirstOrDefault(n => tag.EndsWith(n.ToLowerInvariant().Replace(' ', '-'), StringComparison.OrdinalIgnoreCase));

    public async Task<int?> Latency(string tag, string? host = null)
    {
        await Task.Delay(delay / 4).ConfigureAwait(false);
        var known = Load().Latency;
        foreach (var name in new[] { host, tag == KitExporter.ProxyTag ? Outbound(tag)?["server"]?.Str : null, tag, ServerName(tag, known.Keys) }.OfType<string>())
            if (known.TryGetValue(name, out var ms)) return ms < 0 ? null : ms;
        if (tag is KitExporter.VpnTag or KitExporter.VpnFastestTag && VpnServer() is { } current) return await Latency(current).ConfigureAwait(false);
        return 40 + (host ?? tag).Aggregate(0, (sum, c) => (sum * 31 + c) & 0xffff) % 260; // stable made-up value
    }

    string? Now(string group)
    {
        lock (gate) if (selected.TryGetValue(group, out var id)) return id;
        if (group == KitExporter.VpnTag) return Outbound(group)?["default"]?.Str;
        var members = Outbound(group)?["outbounds"]?.StringItems ?? [];
        var known = Load().Latency;
        return members.Select(m => (Id: m, Ms: ServerName(m, known.Keys) is { } n ? known[n] : -1)).Where(m => m.Ms >= 0).OrderBy(m => m.Ms).Select(m => m.Id).FirstOrDefault() ?? members.FirstOrDefault();
    }

    /// <summary>The server the VPN's traffic goes through.</summary>
    string? VpnServer() => Now(KitExporter.VpnTag) is { } s and not KitExporter.VpnFastestTag ? s : Now(KitExporter.VpnFastestTag);

    public Task<string?> CurrentServer(string group) => Task.FromResult(Now(group));

    public Task SelectServer(string id, string group, bool closingOld)
    {
        lock (gate) selected[group] = id;
        Record($"selector {group} → {id}{(closingOld ? ", old connections closed" : "")}");
        return Task.CompletedTask;
    }

    string Final => config?["route"]?["final"]?.Str ?? KitExporter.ProxyTag;

    public Task<TrafficSnapshot?> Traffic()
    {
        if (!Load().Running) return Task.FromResult<TrafficSnapshot?>(null);
        var elapsed = (DateTimeOffset.Now - startedAt).TotalSeconds;
        var final = Final;
        var usesVpn = config?["route"]?["rules"]?.ToJson().Contains(KitExporter.VpnTag, StringComparison.Ordinal) == true;
        // A believable base, as in the mockups, plus growth while it runs.
        var bytes = new Dictionary<string, long> { ["direct"] = 34_000_000 + (long)(elapsed * 9_000), [KitExporter.ProxyTag] = 0 };
        var apps = new Dictionary<string, SortedSet<string>> { ["direct"] = ["Microsoft Edge", "Yandex Music"] };
        if (usesVpn) { bytes[KitExporter.VpnTag] = 186_000_000 + (long)(elapsed * 60_000); apps[KitExporter.VpnTag] = ["Telegram", "ssh"]; }
        bytes[final] = 1_020_000_000 + (long)(elapsed * 420_000);
        apps[final] = [.. Enumerable.Range(1, 31).Select(i => $"App {i}")];
        return Task.FromResult<TrafficSnapshot?>(new() { Bytes = bytes, Apps = apps });
    }

    public Task<IReadOnlyList<LiveConnection>> LiveConnections()
    {
        if (!Load().Running) return Task.FromResult<IReadOnlyList<LiveConnection>>([]);
        string[] vpn = [KitExporter.VpnTag, KitExporter.VpnFastestTag, Now(KitExporter.VpnFastestTag) ?? "vless-1-netherlands-2"];
        string[] main = Final == KitExporter.VpnTag ? vpn : [Final];
        LiveConnection C(string path, string host, string ip, int port, string rule, string[] chain, long up, long down, int seconds) =>
            new(FileOf(path), Os.IsLinux ? "/usr/bin/" + FileOf(path) : path, host, ip, port, "tcp", rule, chain, up, down, DateTimeOffset.Now.AddSeconds(-seconds));
        return Task.FromResult<IReadOnlyList<LiveConnection>>(
        [
            C(@"C:\Users\user\AppData\Roaming\Telegram Desktop\Telegram.exe", "149.154.167.51", "149.154.167.51", 443, "ip_cidr=149.154.160.0/20", vpn, 48_000, 1_200_000, 600),
            C(@"C:\Program Files\Google\Chrome\Application\chrome.exe", "www.youtube.com", "142.250.74.78", 443, "final", main, 120_000, 38_000_000, 90),
            C(@"C:\Users\user\AppData\Local\AnthropicClaude\claude.exe", "api.anthropic.com", "160.79.104.10", 443, "process_path_regex=claude.exe", main, 90_000, 410_000, 30),
            C(@"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe", "ya.ru", "77.88.44.242", 443, "rule_set=geosite-category-ru", ["direct"], 8_000, 240_000, 15),
            C(@"C:\Windows\System32\OpenSSH\ssh.exe", "github.com", "140.82.121.4", 22, "port=22", vpn, 30_000, 52_000, 300),
            C(@"C:\Users\user\AppData\Roaming\Spotify\Spotify.exe", "audio-fa.scdn.co", "151.101.2.248", 443, "final", main, 4_000, 9_800_000, 200),
        ]);
    }

    public async Task<bool> RunSafeTest(byte[] config, Action<TestStep> update)
    {
        var proxy = Read(config)["outbounds"]?.Items?.FirstOrDefault(o => o["tag"]?.Str == KitExporter.ProxyTag);
        update(new(TestStep.StepKind.ProxyResponds, StepState.Running));
        await Pause().ConfigureAwait(false);
        var ms = await Latency(KitExporter.ProxyTag, proxy?["server"]?.Str).ConfigureAwait(false);
        if (proxy is not null && ms is null)
        {
            update(new(TestStep.StepKind.ProxyResponds, StepState.Failed, L("The connection did not answer. Check the address, the password or the link.")));
            return false;
        }
        update(new(TestStep.StepKind.ProxyResponds, StepState.Passed, ms is { } n ? LF($"{n} ms") : null));
        await Pause().ConfigureAwait(false);
        update(new(TestStep.StepKind.AddressChanges, StepState.Passed, LF($"Sites see {Load().ProxyIp}")));
        update(new(TestStep.StepKind.EncryptedDns, StepState.Running));
        await Pause().ConfigureAwait(false);
        update(new(TestStep.StepKind.EncryptedDns, StepState.Passed));
        return true;
    }

    // MARK: compatibility

    public async Task<IReadOnlyList<CompatibilityFinding>> InspectCompatibility()
    {
        await Pause().ConfigureAwait(false);
        var w = Load();
        return CompatibilityReport.Findings(new()
        {
            Kit = w.KitInstalled ? new(true, "socks5://kit:sandbox-kit-password@198.51.100.50:1080", "https://lumen.example/sub/kit-sandbox-token", []) : null,
            SingBoxPids = w.ForeignSingBox ? [4242] : [],
            SystemVpns = w.ConnectedSystemVpn is { } vpn ? [vpn] : [],
            Programs = [.. w.VpnPrograms.Select((name, i) => new VpnProgram(name) { Pids = [4343 + i], Services = [name + "Service"], Autostart = [new("HKLM|Run", name, name + ".exe")], IsRunning = true })],
            SystemProxy = w.SystemProxy, FirewallOpen = w.FirewallOpen, OldGuard = w.OldGuard, Tailscale = w.Tailscale,
            BusyPorts = w.BusyPort is { } port ? [(port, "Hiddify", 4444)] : [],
        });
    }

    public async Task Fix(CompatibilityFinding finding)
    {
        await Pause().ConfigureAwait(false);
        Mutate(w =>
        {
            switch (finding.Kind)
            {
                case FindingKind.Kit: w.KitInstalled = w.FirewallOpen = false; break; // as the service does
                case FindingKind.ForeignSingBox: w.ForeignSingBox = false; break;
                case FindingKind.SystemVpn: w.ConnectedSystemVpn = null; break;
                case FindingKind.VpnApp app: w.VpnPrograms.Remove(app.Program.Name); w.OtherVpn = null; break;
                case FindingKind.PortBusy: w.BusyPort = null; break;
                case FindingKind.SystemProxy: w.SystemProxy = null; break;
                case FindingKind.OpenFirewall: w.FirewallOpen = false; break;
                case FindingKind.OldGuard: w.OldGuard = false; break;
            }
        });
        Record($"fixed: {finding.Title}");
    }

    // MARK: requests

    public async Task<byte[]> Fetch(string url, CancellationToken ct = default)
    {
        await Pause(ct).ConfigureAwait(false);
        if (url.EndsWith(".srs", StringComparison.Ordinal)) return Encoding.UTF8.GetBytes($"SRS\u0001sandbox {url[(url.LastIndexOf('/') + 1)..]}");
        if (url.Contains("lumen", StringComparison.Ordinal)) return Encoding.UTF8.GetBytes(LumenSubscription);
        if (url.Contains("fail", StringComparison.Ordinal)) throw new HttpStatusException(404);
        return Encoding.UTF8.GetBytes(BackupSubscription);
    }

    public Task<byte[]> FetchSubscription(string url, string deviceId, CancellationToken ct = default) => Fetch(url, ct);

    public async Task Download(string url, string path, IProgress<double>? progress = null, CancellationToken ct = default)
    {
        for (var i = 1; i <= 5; i++) { await Task.Delay(delay / 2, ct).ConfigureAwait(false); progress?.Report(i / 5.0); }
        await File.WriteAllTextAsync(path, "sandbox", ct).ConfigureAwait(false);
    }

    public async Task<byte[]> Probe(string url, RouteTarget via, CancellationToken ct = default)
    {
        await Pause(ct).ConfigureAwait(false);
        var w = Load();
        if (!w.Running && !offlineProbe) throw new HttpStatusException(502);
        return Lookup(new(url), via == RouteTarget.Vpn, via == RouteTarget.Vpn ? VpnServer() : null, w);
    }

    public Task BeginServerProbe(string server) { checkedServer = server; return Task.CompletedTask; }

    public async Task<byte[]> ProbeServer(string url, CancellationToken ct = default)
    {
        await Pause(ct).ConfigureAwait(false);
        var w = Load();
        if (!w.Running || checkedServer is null) throw new HttpStatusException(502);
        return Lookup(new(url), true, checkedServer, w);
    }

    public async Task BeginOfflineProbe(byte[] config) { await Pause().ConfigureAwait(false); offlineProbe = true; }
    public Task EndOfflineProbe() { offlineProbe = false; return Task.CompletedTask; }

    /// <summary>Simulated answers of the services the IP score asks.</summary>
    static byte[] Lookup(Uri url, bool vpn, string? server, SandboxWorld w)
    {
        // Each VPN server has an address and a fraud score of its own.
        var risk = server is not null && ServerName(server, w.ServerRisk.Keys) is { } name ? w.ServerRisk[name] : 8;
        var flagged = !vpn && w.ProxyIpFlagged;
        var ip = vpn ? $"45.140.12.{(risk == 8 ? 7 : 100 + risk)}" : "185.143.0.12";
        var (country, city, zone, asn, org) = vpn ? ("NL", "Amsterdam", "Europe/Amsterdam", 60068, "Datacamp Limited") : ("FR", "Paris", "Europe/Paris", 12876, "Example Telecom SAS");
        static JsonValue O(params (string, JsonValue?)[] pairs) => JsonValue.Obj(pairs);
        static JsonValue Pair(string key, string value) => O(("key", key), ("value", value));
        JsonValue? answer = url.Host switch
        {
            "api.ipapi.is" => O(("ip", ip), ("location", O(("country_code", country), ("city", city))), ("asn", O(("asn", asn), ("org", org))),
                ("company", O(("name", org), ("type", vpn ? "hosting" : "isp")))),
            "api.ipify.org" => O(("ip", ip)),
            "stat.ripe.net" when url.AbsolutePath.Contains("network-info", StringComparison.Ordinal) =>
                O(("data", O(("prefix", vpn ? "45.140.12.0/24" : "185.143.0.0/22"), ("asns", JsonValue.Arr($"{asn}"))))),
            "stat.ripe.net" when url.AbsolutePath.Contains("prefix-overview", StringComparison.Ordinal) =>
                O(("data", O(("asns", JsonValue.Arr(O(("asn", asn), ("holder", org))))))),
            "stat.ripe.net" => O(("data", O(("records", JsonValue.Arr(JsonValue.Arr(Pair("netname", vpn ? "DATACAMP-NL" : "EXAMPLE-FR"), Pair("country", country))))))),
            "api.ip2location.io" => O(("ip", ip), ("country_code", country), ("city_name", city), ("asn", $"{asn}"), ("as", org), ("is_proxy", flagged)),
            "proxycheck.io" => O(("status", "ok"), (ip, O(
                ("network", O(("asn", $"AS{asn}"), ("provider", org), ("type", vpn || flagged ? "Hosting" : "Residential"))),
                ("location", O(("country_code", country), ("city_name", vpn ? "Rotterdam" : city), ("timezone", zone))),
                ("detections", O(("vpn", vpn || flagged), ("proxy", flagged), ("tor", false), ("compromised", false), ("hosting", vpn || flagged)))))),
            "api.ipquery.io" => O(("ip", ip), ("isp", O(("asn", $"AS{asn}"), ("org", org))), ("location", O(("country_code", country), ("city", city), ("timezone", zone))),
                ("risk", O(("is_mobile", false), ("is_vpn", flagged), ("is_tor", false), ("is_proxy", false), ("is_datacenter", vpn)))),
            "api.stopforumspam.org" => O(("success", 1), ("ip", O(("value", ip), ("appears", 0), ("asn", asn), ("country", country.ToLowerInvariant())))),
            "ipinfo.io" => O(("ip", ip), ("city", city), ("country", country), ("org", $"AS{asn} {org}")),
            _ => null,
        };
        if (answer is not null) return answer.Encode(pretty: false);
        if (url.Host != "scamalytics.com") throw new HttpStatusException(404);
        var score = flagged ? 64 : vpn ? risk : 3;
        var words = O(("ip", ip), ("score", $"{score}"), ("risk", score > 34 ? "High" : score > 10 ? "Medium" : "Low"), ("is_blacklisted_external", false));
        return Encoding.UTF8.GetBytes($"<html><script>{words.ToJson()}</script></html>");
    }

    public async Task<ReleaseInfo?> CheckForUpdate(string currentVersion)
    {
        await Pause().ConfigureAwait(false);
        var w = Load();
        return w.LatestVersion is { } v && UpdateChecker.IsNewer(v, currentVersion) ? new(v, w.LatestNotes, null, null) : null;
    }

    public async Task InstallUpdate(string path, string version, string signature)
    {
        await Pause().ConfigureAwait(false);
        Record($"update {version} installed");
    }

    // MARK: fake subscriptions (made-up keys, documentation addresses)

    static string Vless(string name, string host, string transport = "tcp") =>
        $"vless://00000000-0000-4000-8000-000000000000@{host}:443?security=reality&sni=www.example.com&fp=chrome&pbk=SANDBOXpublicKEYsandboxPUBLICkeySANDBOXpk&sid=01&type={transport}&flow=xtls-rprx-vision#{Uri.EscapeDataString(name)}";

    public static string LumenSubscription => Convert.ToBase64String(Encoding.UTF8.GetBytes(string.Join('\n',
        new[] { Vless("Netherlands 2", "203.0.113.2"), Vless("Netherlands 1", "203.0.113.1"), Vless("Germany 1", "203.0.113.11"), Vless("Finland 1", "203.0.113.21") }
            .Concat(new[] { "Sweden 1", "Sweden 2", "France 1", "France 2", "Spain 1", "Italy 1", "Austria 1", "Estonia 1", "Latvia 2" }.Select((n, i) => Vless(n, $"203.0.113.{100 + i}", "quic"))))));

    public static string BackupSubscription => string.Join('\n', Vless("Poland 1", "198.51.100.1"), Vless("Poland 2", "198.51.100.2"), Vless("Latvia 1", "198.51.100.3"));
}
