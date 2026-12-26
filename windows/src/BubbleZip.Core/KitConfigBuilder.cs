using System.Net;
using System.Net.Sockets;

namespace BubbleZip.Core;

/// <summary>An error whose text is written for the user.</summary>
public class CoreException(string message) : Exception(message);

/// <summary>
/// C# port of the Mac app's KitConfigBuilder (itself a port of the kit's
/// scripts/build-config.py). Input: routes and an ordered list of proxies.
/// Output: a sing-box 1.14 config. Extensions beyond the kit are marked "app:"
/// and act only when their key is present, so kit inputs give the kit's config.
/// </summary>
public sealed class KitConfigBuilder(string rulesDir, Func<string, bool>? fileExists = null, Func<string, string>? readUrlFile = null)
{
    public enum Mode { Tun, Test }

    readonly Func<string, bool> fileExists = fileExists ?? File.Exists;
    readonly Func<string, string> readUrlFile = readUrlFile ?? File.ReadAllText;

    static CoreException BadProxyUrl(string tag) => new(LF($"The address of {tag} cannot be read"));

    // MARK: proxies

    public static (string Host, int Port, string? User, string? Pass) ParseSocksUrl(string text)
    {
        var raw = text.Split('\n', '\r').Select(l => l.Trim()).FirstOrDefault(l => l.Length > 0) ?? throw BadProxyUrl("isp-main");
        var scheme = raw.IndexOf("://", StringComparison.Ordinal);
        if (scheme >= 0) raw = raw[(scheme + 3)..];
        string? user = null, pass = null;
        var hostPort = raw;
        var at = raw.LastIndexOf('@');
        if (at >= 0)
        {
            var info = raw[..at];
            hostPort = raw[(at + 1)..];
            var c = info.IndexOf(':');
            (user, pass) = c >= 0 ? (info[..c], info[(c + 1)..]) : (info, "");
        }
        var colon = hostPort.LastIndexOf(':');
        if (colon < 0 || !int.TryParse(hostPort[(colon + 1)..].Trim(), out var port)) throw BadProxyUrl("isp-main");
        return (hostPort[..colon].Trim(), port, user, pass);
    }

    sealed class Outbounds
    {
        public List<JsonValue> Items = [];
        public HashSet<string> ActiveTags = ["direct"];
        public List<string> ServerIPs = [];
        public List<string> ServerDomains = [];
    }

    Outbounds BuildOutbounds(IEnumerable<(string Tag, JsonValue Spec)> proxies)
    {
        var r = new Outbounds();
        foreach (var (tag, spec) in proxies)
        {
            if (spec.Fields is not { } fields) continue;
            // Python: spec.get("enabled", True); a missing key means on, null means off.
            if (fields.TryGetValue("enabled", out var enabled) && !enabled.IsTruthy) continue;
            JsonValue ob;
            string host;
            if (spec["type"]?.Str == "socks-from-url-file")
            {
                var p = ParseSocksUrl(readUrlFile(spec["path"]?.Str ?? ""));
                host = p.Host;
                ob = JsonValue.Obj(("type", "socks"), ("tag", tag), ("server", p.Host), ("server_port", p.Port));
                if (p.User is not null) ob = ob.With("username", p.User).With("password", p.Pass ?? "");
            }
            else
            {
                ob = JsonValue.Obj(fields.Where(f => f.Key is not ("enabled" or "bridge_host") && f.Value.Kind != JsonKind.Null)).With("tag", tag);
                host = ob["server"]?.Str ?? "";
            }
            ob = ob.With("detour", spec["detour"] is { IsTruthy: true } detour ? detour : null);
            // app: bridge_host names the real servers behind a local Xray outbound.
            foreach (var h in spec["bridge_host"]?.StringItems ?? [host])
            {
                if (h.Length == 0) continue;
                if (HostCidr(h) is { } cidr) { if (!r.ServerIPs.Contains(cidr)) r.ServerIPs.Add(cidr); }
                else if (!r.ServerDomains.Contains(h)) r.ServerDomains.Add(h);
            }
            r.Items.Add(ob);
            r.ActiveTags.Add(tag);
        }
        r.Items.Add(JsonValue.Obj(("type", "direct"), ("tag", "direct")));
        return r;
    }

    /// <summary>"1.2.3.4" → "1.2.3.4/32"; null for a name. Short forms such as "1" are names, as in inet_pton.</summary>
    internal static string? HostCidr(string host)
    {
        if (host.Contains(':'))
            return !host.Contains('%') && !host.Contains('[') && !host.Contains('/') && IPAddress.TryParse(host, out var v6)
                && v6.AddressFamily == AddressFamily.InterNetworkV6 ? $"{v6}/128" : null;
        var parts = host.Split('.');
        if (parts.Length != 4) return null;
        foreach (var p in parts)
            if (p.Length is 0 or > 3 || !p.All(char.IsAsciiDigit) || (p.Length > 1 && p[0] == '0') || int.Parse(p) > 255) return null;
        return host + "/32";
    }

    // MARK: DNS rules

    static readonly string[] RuleKeys =
    [
        "domain", "domain_suffix", "domain_keyword", "domain_regex", "ip_cidr", "rule_set",
        "process_name", "process_path", "process_path_regex", "port", "network",
        "protocol", // app: protocol
    ];

    static bool On(JsonValue item, string key) => item[key]?.IsTruthy ?? false;

    /// <summary>
    /// The lookup that belongs to one route rule: a direct rule asks the direct server,
    /// any other asks through the proxy. Addresses are not known yet at this point, so
    /// conditions on them are left out. A direct rule that also depends on a port or
    /// protocol gets no lookup of its own: that would open more than the rule does.
    /// </summary>
    internal static JsonValue? DnsRule(JsonValue item, ISet<string> activeTags)
    {
        var target = item["outbound"]?.Str ?? "";
        if (target != "block" && !activeTags.Contains(target)) return null;
        var direct = target == "direct";
        if (direct && new[] { "port", "port_range", "protocol", "network" }.Any(k => On(item, k))) return null;
        var names = JsonValue.Obj();
        foreach (var key in new[] { "domain", "domain_suffix", "domain_keyword", "domain_regex" })
            if (On(item, key)) names = names.With(key, item[key]);
        var sets = item["rule_set"]?.StringItems ?? [];
        var sites = sets.Where(s => !s.StartsWith("geoip-", StringComparison.Ordinal)).ToList();
        if (sites.Count > 0) names = names.With("rule_set", JsonValue.Strings(sites));
        var hasAddresses = On(item, "ip_cidr") || On(item, "ip_is_private") || sites.Count < sets.Count;
        // Only an address decides here, so the name says nothing about the route.
        if (names.Fields!.Count == 0 && hasAddresses) return null;
        foreach (var key in new[] { "process_name", "process_path", "process_path_regex" })
            if (On(item, key)) names = names.With(key, item[key]);
        return names.Fields!.Count == 0 ? null : names.With("server", direct ? "dns-direct" : "dns-proxy");
    }

    /// <summary>How long a direct lookup may take before the proxy is asked instead.</summary>
    const string DirectLookupTimeout = "500ms";

    /// <summary>
    /// Some networks block the encrypted direct server. A direct rule asks it first and
    /// asks through the proxy when no usable answer came, so sites keep opening. The
    /// connection itself still goes direct. "No such name" is an answer too.
    /// The tag must be unique: sing-box refuses to start on a repeated one.
    /// </summary>
    static IEnumerable<JsonValue> WithProxyFallback(JsonValue rule, string tag)
    {
        if (rule["server"]?.Str != "dns-direct") return [rule];
        return
        [
            rule.With("action", "evaluate").With("tag", tag).With("timeout", DirectLookupTimeout),
            JsonValue.Obj(("match_response", tag), ("response_rcode", "NOERROR"), ("action", "respond")),
            JsonValue.Obj(("match_response", tag), ("response_rcode", "NXDOMAIN"), ("action", "respond")),
            rule.With("server", "dns-proxy"),
        ];
    }

    static JsonValue Sorted(IEnumerable<string> values) => JsonValue.Strings(values.Distinct().Order(StringComparer.Ordinal));

    // MARK: config

    public JsonValue Build(JsonValue routes, IEnumerable<(string Tag, JsonValue Spec)> proxies, Mode mode)
    {
        var ob = BuildOutbounds(proxies);
        var activeTags = ob.ActiveTags;

        var defaultOb = routes["default_outbound"]?.Str ?? "isp-main";
        // app: "block" refuses everything the rules do not mention.
        var blocksByDefault = defaultOb == "block";
        if (!blocksByDefault && !activeTags.Contains(defaultOb))
        {
            var tags = string.Join(", ", activeTags.Order(StringComparer.Ordinal));
            throw new CoreException(LF($"The default route '{defaultOb}' is not among the active connections: {tags}"));
        }

        var available = routes["rule_sets"]?.Fields;
        bool Available(string tag) => available?.ContainsKey(tag) ?? false;
        var usedRuleSets = new HashSet<string>();
        var rules = (routes["rules"]?.Items ?? []).Where(i => i["enabled"]?.IsTruthy ?? true).ToList();

        // DNS
        var directDns = routes["dns"]?["direct_server"]?.Str ?? "77.88.8.8";
        var proxyDns = routes["dns"]?["proxy_server"]?.Str ?? "1.1.1.1";
        // app: dns_by_rules. Names follow the rules and are encrypted on the way.
        var dnsByRules = On(routes, "dns_by_rules");
        var blockedDetour = activeTags.Contains("vpn-auto") ? "vpn-auto" : dnsByRules ? "blocked" : "direct";
        var proxyDetour = activeTags.Contains("isp-main") ? "isp-main" : blocksByDefault ? blockedDetour : defaultOb;
        var dnsServers = new List<JsonValue>();
        if (dnsByRules)
        {
            dnsServers.Add(JsonValue.Obj(("tag", "dns-direct"), ("type", "https"), ("server", directDns),
                ("tls", JsonValue.Obj(("enabled", true), ("server_name", "common.dot.dns.yandex.net")))));
            // The proxy's own name cannot be looked up through the proxy, so it gets the
            // plain lookup that works on every network. Nothing else uses this server.
            if (ob.ServerDomains.Count > 0)
                dnsServers.Add(JsonValue.Obj(("tag", "dns-server"), ("type", "udp"), ("server", directDns)));
        }
        else dnsServers.Add(JsonValue.Obj(("tag", "dns-direct"), ("type", "udp"), ("server", directDns)));
        dnsServers.Add(JsonValue.Obj(("tag", "dns-proxy"), ("type", "https"), ("server", proxyDns),
            ("detour", proxyDetour == "direct" ? null : (JsonValue)proxyDetour)));

        var dnsRules = new List<JsonValue>();
        if (dnsByRules && ob.ServerDomains.Count > 0)
            dnsRules.Add(JsonValue.Obj(("domain", Sorted(ob.ServerDomains)), ("server", "dns-server")));
        var directRules = rules.Where(i => i["outbound"]?.Str == "direct").ToList();
        var directDomains = directRules.SelectMany(i => i["domain"]?.StringItems ?? []).Concat(ob.ServerDomains).ToList();
        var directSuffixes = directRules.SelectMany(i => i["domain_suffix"]?.StringItems ?? []).ToList();

        var autoRu = routes["auto_ru_direct"]?.IsTruthy ?? true;
        var dnsRuSets = new[] { "geosite-category-ru", "geosite-yandex" }.Where(Available).ToList();
        if (autoRu && dnsRuSets.Count > 0)
        {
            dnsRules.Add(JsonValue.Obj(("rule_set", JsonValue.Strings(dnsRuSets)), ("server", "dns-direct")));
            usedRuleSets.UnionWith(dnsRuSets);
        }
        // app: names inside a direct domain that must still be looked up through the proxy.
        if (routes["dns_protected"]?.StringItems is { Count: > 0 } protectedNames)
            dnsRules.Add(JsonValue.Obj(("domain_suffix", JsonValue.Strings(protectedNames)), ("server", "dns-proxy")));
        if (dnsByRules)
        {
            foreach (var item in rules)
            {
                if (DnsRule(item, activeTags) is not { } rule) continue;
                dnsRules.Add(rule);
                usedRuleSets.UnionWith(rule["rule_set"]?.StringItems ?? []);
            }
            if (routes["dns_direct_suffixes"]?.StringItems is { Count: > 0 } suffixes)
                dnsRules.Add(JsonValue.Obj(("domain_suffix", JsonValue.Strings(suffixes)), ("server", "dns-direct")));
        }
        else if (directDomains.Count > 0 || directSuffixes.Count > 0)
        {
            dnsRules.Add(JsonValue.Obj(("server", "dns-direct"),
                ("domain", directDomains.Count > 0 ? Sorted(directDomains) : null),
                ("domain_suffix", directSuffixes.Count > 0 ? Sorted(directSuffixes) : null)));
        }
        var dnsFinal = defaultOb == "direct" ? "dns-direct" : "dns-proxy";
        // The fallback needs a way that is neither direct nor closed.
        if (dnsByRules && proxyDetour is not ("direct" or "blocked"))
        {
            if (dnsFinal == "dns-direct")
                dnsRules.Add(JsonValue.Obj(("domain_regex", JsonValue.Strings(["."])), ("server", "dns-direct")));
            dnsRules = dnsRules.SelectMany((r, i) => WithProxyFallback(r, $"direct-answer-{i}")).ToList();
        }

        // Inbounds
        var inbounds = new List<JsonValue>();
        if (mode == Mode.Tun)
        {
            var tun = routes["tun"] ?? JsonValue.Obj();
            var exclude = tun["exclude_cidr"]?.StringItems ?? [];
            foreach (var cidr in ob.ServerIPs) if (!exclude.Contains(cidr)) exclude.Add(cidr);
            var iface = (tun["interface_name"]?.Str ?? "utun99").Trim();
            inbounds.Add(JsonValue.Obj(
                ("type", "tun"), ("tag", "tun-in"),
                ("address", tun["address"] ?? JsonValue.Strings(["172.19.0.1/30"])),
                ("stack", tun["stack"] ?? "gvisor"),
                ("auto_route", tun["auto_route"]?.IsTruthy ?? true),
                ("strict_route", tun["strict_route"]?.IsTruthy ?? false),
                ("route_exclude_address", JsonValue.Strings(exclude)),
                ("interface_name", iface.Length > 0 ? (JsonValue)iface : null)));
        }
        inbounds.Add(JsonValue.Obj(("type", "mixed"), ("tag", "mixed-in"),
            ("listen", routes["mixed_listen"] ?? "127.0.0.1"), ("listen_port", routes["mixed_port"]?.Int ?? 1088)));

        // Route rules
        var routeRules = new List<JsonValue>
        {
            JsonValue.Obj(("action", "sniff")),
            JsonValue.Obj(("protocol", "dns"), ("action", "hijack-dns")),
        };
        if (On(routes, "block_quic")) routeRules.Add(JsonValue.Obj(("protocol", "quic"), ("action", "reject")));
        // app: local_direct false sends the local network through the rules too.
        if (routes["local_direct"]?.IsTruthy ?? true)
            routeRules.Add(JsonValue.Obj(("ip_is_private", true), ("outbound", "direct")));
        routeRules.Add(JsonValue.Obj(("ip_cidr", JsonValue.Strings(["100.64.0.0/10"])), ("outbound", "direct")));
        if (ob.ServerIPs.Count > 0)
            routeRules.Add(JsonValue.Obj(("ip_cidr", JsonValue.Strings(ob.ServerIPs)), ("outbound", "direct")));
        // app: server_domains_direct false. sing-box reaches its servers by itself.
        if (ob.ServerDomains.Count > 0 && (routes["server_domains_direct"]?.IsTruthy ?? true))
            routeRules.Add(JsonValue.Obj(("domain", JsonValue.Strings(ob.ServerDomains)), ("outbound", "direct")));

        foreach (var item in rules)
        {
            var target = item["outbound"]?.Str ?? "";
            // app: "block" rejects the connection instead of routing it.
            var isBlock = target == "block";
            if (!isBlock && !activeTags.Contains(target)) continue;
            var r = JsonValue.Obj(RuleKeys.Where(k => On(item, k)).Select(k => KeyValuePair.Create(k, item[k]!)));
            if (r.Fields!.Count == 0) continue;
            usedRuleSets.UnionWith(r["rule_set"]?.StringItems ?? []);
            routeRules.Add(isBlock ? r.With("action", "reject") : r.With("outbound", target));
        }

        if (autoRu)
        {
            var ruSets = new[] { "geosite-category-ru", "geosite-yandex", "geoip-ru" }.Where(Available).ToList();
            if (ruSets.Count > 0)
            {
                routeRules.Add(JsonValue.Obj(("rule_set", JsonValue.Strings(ruSets)), ("outbound", "direct")));
                usedRuleSets.UnionWith(ruSets);
            }
        }

        // app: the reject rule covers TCP and UDP; "final" points at a closed local
        // port, so nothing that slips past the rule can leave directly.
        var outbounds = ob.Items;
        if (dnsByRules)
            outbounds = outbounds.Select(o => o["server"]?.Str is { } host && ob.ServerDomains.Contains(host) && o["detour"] is null
                ? o.With("domain_resolver", "dns-server") : o).ToList();
        if (blocksByDefault)
        {
            routeRules.Add(JsonValue.Obj(("network", JsonValue.Strings(["tcp", "udp"])), ("action", "reject")));
            outbounds.Add(JsonValue.Obj(("type", "socks"), ("tag", "blocked"), ("server", "127.0.0.1"), ("server_port", 9)));
        }

        var ruleSetDefs = new List<JsonValue>();
        foreach (var tag in usedRuleSets.Order(StringComparer.Ordinal))
        {
            var path = Path.Combine(rulesDir, tag + ".srs");
            if (!fileExists(path)) throw new CoreException(LF($"Rule database {path} is missing. Update presets first."));
            ruleSetDefs.Add(JsonValue.Obj(("tag", tag), ("type", "local"), ("format", "binary"), ("path", path)));
        }

        return JsonValue.Obj(
            ("log", JsonValue.Obj(("level", "info"), ("timestamp", true))),
            ("dns", JsonValue.Obj(("servers", dnsServers), ("rules", dnsRules), ("final", dnsFinal))),
            ("inbounds", inbounds),
            ("outbounds", outbounds),
            ("route", JsonValue.Obj(
                ("default_domain_resolver", "dns-direct"),
                ("auto_detect_interface", true),
                ("rules", routeRules),
                ("rule_set", ruleSetDefs),
                ("final", blocksByDefault ? "blocked" : defaultOb),
                ("find_process", mode == Mode.Tun ? (JsonValue)true : null))),
            // app: Clash API for live traffic, latency and server switching.
            ("experimental", routes["clash_api"] is { Fields: not null } clash ? JsonValue.Obj(("clash_api", clash)) : null));
    }
}
