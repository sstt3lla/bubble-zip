namespace BubbleZip.Core;

/// <summary>
/// Turns the app's data into the kit's formats (`routes.json` and the resolved proxies
/// list), which KitConfigBuilder then turns into a sing-box config. Port of KitExporter.swift.
/// </summary>
public sealed class KitExporter(AppData data, ISecretStore secrets, string? clashSecret = null)
{
    public const string ProxyTag = "isp-main";
    public const string VpnTag = "vpn-auto";
    public const string VpnFastestTag = "vpn-fastest";
    public const int MixedPort = 1088;
    public const int TestPort = 1089;
    public const int ClashPort = 19090;
    /// <summary>Local ports whose traffic always leaves through the proxy (1090) or the VPN (1091),
    /// whatever the rules say. Bubble Zip reads the exit address and its IP score through them.</summary>
    public const int ProbeProxyPort = 1090;
    public const int ProbeVpnPort = 1091;
    /// <summary>A third one with a server switch of its own (`vpn-check`): VPN servers that are not
    /// in use are measured through it, and the user's traffic stays where it is.</summary>
    public const int CheckPort = 1092;
    public const string VpnCheckTag = "vpn-check";
    public const string DirectDns = "77.88.8.8";
    public const string ProxyDns = "1.1.1.1";
    /// <summary>Not the Mac's 172.19.0.1: other VPN programs for Windows often take that one.</summary>
    public const string TunAddress = "198.18.0.1/30";

    /// <summary>The service gives the adapter a fresh name at every start (a leftover one blocks the next).</summary>
    public string TunName { get; init; } = "BubbleZip";

    public sealed record Output(JsonValue Routes, List<(string Tag, JsonValue Spec)> Proxies, SortedDictionary<string, string> RuleSetUrls)
    {
        /// <summary>Servers Xray carries (see XrayBridge), with their real outbounds.</summary>
        internal List<(string Tag, JsonValue Spec)> Bridged { get; init; } = [];
    }

    public enum Problem { NoProxy, NoVpn, NoServers }

    public sealed class ExportException(Problem problem) : CoreException(problem switch
    {
        Problem.NoProxy => L("There is no active proxy. Add one in Connections."),
        Problem.NoVpn => L("There is no active VPN. Add a subscription in Connections."),
        _ => L("The active VPN has no working servers."),
    })
    {
        public Problem Problem { get; } = problem;
    }

    public static string OutboundTag(RouteTarget route) => route switch
    {
        RouteTarget.Proxy => ProxyTag,
        RouteTarget.Vpn => VpnTag,
        RouteTarget.Direct => "direct",
        _ => "block",
    };

    /// <summary>True when two sing-box configs differ in the chosen VPN server and nothing else.
    /// The running sing-box is switched live then, so it needs no restart.</summary>
    public static bool DiffersOnlyInServer(JsonValue a, JsonValue b)
    {
        static JsonValue Neutral(JsonValue c) => c["outbounds"]?.Items is not { } outbounds ? c
            : c.With("outbounds", outbounds.Select(o => o["tag"]?.Str == VpnTag ? o.With("default", null) : o).ToArray());
        return a != b && Neutral(a) == Neutral(b);
    }

    /// <summary>Download URL of a rule-set tag (`geosite-openai`, `geoip-ru`).</summary>
    public static string RuleSetUrl(string tag) =>
        $"https://raw.githubusercontent.com/SagerNet/{(tag.StartsWith("geoip-", StringComparison.Ordinal) ? "sing-geoip" : "sing-geosite")}/rule-set/{tag}.srs";

    /// <summary>`geosite:openai` → `geosite-openai`; null for a plain value.</summary>
    internal static string? RuleSetTag(string value)
    {
        var v = value.Trim().ToLowerInvariant();
        foreach (var prefix in new[] { "geosite", "geoip" })
            if (v.StartsWith(prefix + ":", StringComparison.Ordinal))
                return v.Length == prefix.Length + 1 ? null : $"{prefix}-{v[(prefix.Length + 1)..]}";
        return null;
    }

    internal static string NormalizedCidr(string v) => v.Contains('/') ? v : v.Contains(':') ? v + "/128" : v + "/32";

    /// <summary>A program given by its full path: `C:\Program Files\App\app.exe`.</summary>
    static bool IsPath(string v) => v.Contains('\\') || v.Contains('/');

    /// <summary>`Telegram.exe`, `Telegram` (.exe is implied), a full path, or a ready ^pattern.</summary>
    internal static string ProgramPattern(string v) => ProgramPattern(v, OperatingSystem.IsLinux());

    internal static string ProgramPattern(string v, bool linux)
    {
        if (v.StartsWith('^')) return v;
        if (linux) return LinuxPattern(v);
        // Not Regex.Escape: sing-box reads the pattern with Go's syntax.
        var literal = string.Concat(v.Replace('/', '\\').Select(c => char.IsAscii(c) && !char.IsAsciiLetterOrDigit(c) && c != ' ' && c != '_' ? "\\" + c : c.ToString()));
        var exe = v.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) ? "" : "(\\.exe)?";
        return IsPath(v) ? $"(?i)^{literal}$" : $"(?i)(^|\\\\){literal}{exe}$";
    }

    /// <summary>`telegram-desktop` or `/opt/app/app`. A list made on Windows works too: `.exe` is left out. When an update
    /// replaces a program that is open, the kernel adds ` (deleted)` to its path: the rule must still hold.</summary>
    static string LinuxPattern(string v)
    {
        if (v.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) v = v[..^4];
        // `python3` is a link: the kernel names the real file, python3.12.
        var name = v.ToLowerInvariant() is "python" or "python3" ? "python[0-9.]*" : AppTarget.Escape(v);
        return $"{(v.StartsWith('/') ? "^" : "(?i)(^|/)")}{name}(\\.exe)?( \\(deleted\\))?$";
    }

    static readonly string[] Conditions = ["process_path_regex", "domain_suffix", "rule_set", "ip_cidr", "port"];

    /// <summary>One kit rule item for one app rule; null when it has no condition left.</summary>
    internal static JsonValue? KitRule(Rule rule, string comment)
    {
        var ruleSets = new List<string>();
        var suffixes = new List<string>();
        void AddSites(IEnumerable<string> sites)
        {
            foreach (var v in sites)
            {
                if (RuleSetTag(v) is { } t) { ruleSets.Add(t); continue; }
                var d = v.Trim().ToLowerInvariant().Replace("https://", "").Replace("http://", "").Trim('/', '*', '.');
                if (d.Length > 0) suffixes.Add(d);
            }
        }
        static JsonValue? List(IReadOnlyCollection<string> v) => v.Count == 0 ? null : JsonValue.Strings(v);

        var item = JsonValue.Obj(("enabled", rule.IsEnabled), ("comment", comment), ("outbound", OutboundTag(rule.Route)));
        var values = rule.Values.Select(v => v.Trim()).Where(v => v.Length > 0).ToList();
        switch (rule.Kind)
        {
            case MatchKind.App:
                // One condition for all: sing-box wants every process_* kind of a rule to match at once,
                // and compares names letter by letter, while Windows ignores their case.
                item = item.With("process_path_regex", List(values.Select(ProgramPattern).ToList()));
                AddSites(rule.Sites);
                break;
            case MatchKind.Website:
                AddSites(values);
                break;
            case MatchKind.Ip:
                var cidrs = new List<string>();
                foreach (var v in values)
                    if (RuleSetTag(v) is { } t) ruleSets.Add(t); else cidrs.Add(NormalizedCidr(v));
                item = item.With("ip_cidr", List(cidrs));
                AddSites(rule.Sites);
                break;
            case MatchKind.Port:
                var ports = values.Select(v => int.TryParse(v, out var p) ? p : 0).Where(p => p is >= 1 and <= 65535)
                    .Select(p => (JsonValue)p).ToArray();
                if (ports.Length > 0) item = item.With("port", ports);
                break;
        }
        item = item.With("domain_suffix", List(suffixes)).With("rule_set", List(ruleSets));
        return Conditions.Any(c => item[c] is not null) ? item : null;
    }

    /// <summary>The kit's rule list for the Split mode: rule sets from top to bottom.</summary>
    public static List<JsonValue> KitRules(RoutingSettings routing, bool hasProxy = true, bool hasVpn = true)
    {
        var result = new List<JsonValue>();
        foreach (var set in routing.RuleSets.Where(s => s.IsEnabled))
        {
            if (set.Remote is { } remote)
            {
                if (remote.Tags.Count == 0) continue;
                result.Add(JsonValue.Obj(
                    ("enabled", true),
                    ("comment", $"Preset: {set.Name}"),
                    ("outbound", OutboundTag(remote.Route)),
                    ("rule_set", JsonValue.Strings(remote.Tags))));
            }
            else
            {
                foreach (var rule in set.Rules.Where(r => r.IsEnabled))
                {
                    if (KitRule(rule, $"{set.Name}: {rule.Name}") is not { } item) continue;
                    // If the chosen connection is removed, an explicit app route must
                    // not fall through to a different route (possibly Direct).
                    if (routing.MissingAppRoute(set, rule, hasProxy, hasVpn)) item = item.With("outbound", "block");
                    result.Add(item);
                }
            }
        }
        return result;
    }

    string? Secret(string key)
    {
        try { return secrets.Get(key); } catch (Exception) { return null; }
    }

    public Output Export(RoutingMode mode, bool testMode = false)
    {
        var proxies = new List<(string Tag, JsonValue Spec)>();
        var bridged = new List<(string Tag, JsonValue Spec)>();
        var ports = testMode ? XrayBridge.Ports.Test : XrayBridge.Ports.Service;

        // VPN only: the proxy stays out of the config, so nothing can fall back to it.
        if (data.ActiveProxy is { } p && mode != RoutingMode.Vpn)
        {
            var ob = JsonValue.Obj(
                ("enabled", true),
                ("type", p.Scheme == ProxyScheme.Socks5 ? "socks" : "http"),
                ("server", p.Host),
                ("server_port", p.Port));
            if (!string.IsNullOrEmpty(p.Username))
                ob = ob.With("username", p.Username).With("password", Secret(p.SecretKey) ?? "");
            proxies.Add((ProxyTag, ob));
        }

        if (data.ActiveVpn is { } vpn)
        {
            var stored = Secret(vpn.OutboundsSecretKey) is { } text ? JsonValue.TryParse(text) : null;
            var tags = new List<string>();
            var automatic = new List<string>();
            var eligible = vpn.AutomaticServers.Select(s => s.Id).ToHashSet();
            foreach (var server in vpn.SupportedServers)
            {
                if (stored?[server.Id] is not { } saved || XrayBridge.Opened(saved) is not { Fields: not null } outbound) continue;
                if (XrayBridge.Carries(outbound))
                {
                    bridged.Add((server.Id, outbound));
                    proxies.Add((server.Id, XrayBridge.LocalOutbound(server.Id, outbound, ports)));
                }
                else
                    proxies.Add((server.Id, outbound.With("enabled", true)));
                tags.Add(server.Id);
                if (eligible.Contains(server.Id)) automatic.Add(server.Id);
            }
            // Missing connection data must never put a manual-only server back into Auto.
            var pinned = vpn.SelectedServer is { } id && tags.Contains(id) ? id : null;
            if (automatic.Count > 0)
            {
                // Fastest server, tested against web.telegram.org as in the kit.
                proxies.Add((VpnFastestTag, JsonValue.Obj(
                    ("enabled", true),
                    ("type", "urltest"),
                    ("outbounds", JsonValue.Strings(automatic)),
                    ("url", "https://web.telegram.org/"),
                    ("interval", "2m"),
                    ("tolerance", 150))));
                tags.Insert(0, VpnFastestTag);
            }
            if (automatic.Count > 0 || pinned is not null)
            {
                // A selector on top lets the app switch servers live through the Clash API.
                // Neither group drops open connections: a switch nobody asked for must not break
                // a download. When the user picks a server, the app closes them itself.
                proxies.Add((VpnTag, JsonValue.Obj(
                    ("enabled", true),
                    ("type", "selector"),
                    ("outbounds", JsonValue.Strings(tags)),
                    ("default", pinned ?? VpnFastestTag))));
            }
            else if (mode == RoutingMode.Vpn) throw new ExportException(Problem.NoServers);
        }

        var hasProxy = proxies.Any(x => x.Tag == ProxyTag);
        var hasVpn = proxies.Any(x => x.Tag == VpnTag);
        var defaultOutbound = mode switch
        {
            RoutingMode.Proxy => ProxyTag,
            RoutingMode.Vpn => VpnTag,
            _ => OutboundTag(data.Routing.DefaultRoute),
        };
        if (defaultOutbound == ProxyTag && !hasProxy) throw new ExportException(Problem.NoProxy);
        if (defaultOutbound == VpnTag && !hasVpn) throw new ExportException(Problem.NoVpn);
        var rules = mode is RoutingMode.Split or RoutingMode.Off ? KitRules(data.Routing, hasProxy, hasVpn) : [];

        // A pause closes the proxy's traffic instead of letting it out directly.
        // What goes through the VPN or directly keeps working. The proxy outbound
        // stays only to look up names, so those lookups do not leak either.
        if (data.Pause is not null && !testMode)
        {
            if (defaultOutbound == ProxyTag) defaultOutbound = "block";
            rules = rules.Select(r => r["outbound"]?.Str == ProxyTag ? r.With("outbound", "block") : r).ToList();
        }

        var ruleSetUrls = new SortedDictionary<string, string>(StringComparer.Ordinal);
        foreach (var tag in rules.SelectMany(r => r["rule_set"]?.StringItems ?? [])) ruleSetUrls[tag] = RuleSetUrl(tag);

        List<string> exclude = ["100.64.0.0/10"];
        if (data.Routing.LocalNetworkDirect) exclude.AddRange(["192.168.0.0/16", "10.0.0.0/8", "172.16.0.0/12"]);

        var routes = JsonValue.Obj(
            ("default_outbound", defaultOutbound),
            ("auto_ru_direct", false),
            // Any program could name the VPN server's domain and slip out directly.
            ("server_domains_direct", false),
            ("dns_protected", JsonValue.Arr()),
            // Names follow the same rules as connections, and never travel in clear text.
            ("dns_by_rules", true),
            ("dns_direct_suffixes", JsonValue.Arr()),
            ("block_quic", data.Routing.BlockQuic),
            ("local_direct", data.Routing.LocalNetworkDirect),
            ("mixed_listen", "127.0.0.1"),
            ("mixed_port", testMode ? TestPort : MixedPort),
            ("tun", JsonValue.Obj(
                ("interface_name", TunName),
                ("address", JsonValue.Strings([TunAddress])),
                ("stack", "gvisor"),
                ("auto_route", true),
                ("strict_route", false),
                ("exclude_cidr", JsonValue.Strings(exclude)))),
            ("dns", JsonValue.Obj(("direct_server", DirectDns), ("proxy_server", ProxyDns))),
            ("rule_sets", JsonValue.Obj(ruleSetUrls.Select(x => KeyValuePair.Create(x.Key, (JsonValue)x.Value)))),
            ("rules", rules.ToArray()));
        if (clashSecret is not null && !testMode)
            routes = routes.With("clash_api", JsonValue.Obj(("external_controller", $"127.0.0.1:{ClashPort}"), ("secret", clashSecret)));
        return new Output(routes, proxies, ruleSetUrls) { Bridged = bridged };
    }

    /// <summary>Ready configs for the service or for the safe test.</summary>
    public ServiceConfig BuildService(RoutingMode mode, string rulesDir, bool test = false, Func<string, bool>? fileExists = null)
    {
        var output = Export(mode, test);
        var ports = test ? XrayBridge.Ports.Test : XrayBridge.Ports.Service;
        var config = new KitConfigBuilder(rulesDir, fileExists)
            .Build(output.Routes, output.Proxies, test ? KitConfigBuilder.Mode.Test : KitConfigBuilder.Mode.Tun);
        config = XrayBridge.AddingReturnPath(config, output.Bridged, ports);
        return new ServiceConfig(
            test ? config : AddingProbes(config, proxyPaused: data.Pause is not null),
            output.Bridged.Count == 0 ? null : XrayBridge.Config(output.Bridged, ports));
    }

    /// <summary>Probe inbounds on 127.0.0.1 for the IP score, routed before any rule.</summary>
    internal static JsonValue AddingProbes(JsonValue config, bool proxyPaused = false)
    {
        if (config["inbounds"]?.Items is not { } inbounds || config["route"] is not { } route
            || route["rules"]?.Items is not { } rules) return config;
        var outbounds = config["outbounds"]?.Items?.ToList() ?? [];
        var probes = new List<JsonValue>();
        var probeRules = new List<JsonValue>();
        void Probe(string tag, int port, string outbound)
        {
            probes.Add(JsonValue.Obj(("type", "mixed"), ("tag", tag), ("listen", "127.0.0.1"), ("listen_port", port)));
            probeRules.Add(JsonValue.Obj(("inbound", JsonValue.Strings([tag])), ("outbound", outbound)));
        }
        bool Has(string tag) => outbounds.Any(o => o["tag"]?.Str == tag);
        if (!proxyPaused && Has(ProxyTag)) Probe("probe-proxy", ProbeProxyPort, ProxyTag);
        if (Has(VpnTag)) Probe("probe-vpn", ProbeVpnPort, VpnTag);
        var servers = outbounds.FirstOrDefault(o => o["tag"]?.Str == VpnTag)?["outbounds"]?.StringItems.Where(t => t != VpnFastestTag).ToList();
        if (servers is { Count: > 0 })
        {
            outbounds.Add(JsonValue.Obj(
                ("type", "selector"), ("tag", VpnCheckTag), ("outbounds", JsonValue.Strings(servers)),
                ("default", servers[0]), ("interrupt_exist_connections", true)));
            Probe("probe-check", CheckPort, VpnCheckTag);
        }
        return config
            .With("outbounds", outbounds)
            .With("inbounds", inbounds.Concat(probes).ToArray())
            .With("route", route.With("rules", probeRules.Concat(rules).ToArray()));
    }
}
