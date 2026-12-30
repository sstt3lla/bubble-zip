using System.Text;

namespace BubbleZip.Core;

/// <summary>Port of ServerParser.swift: VPN servers from share links, Xray configs and sing-box configs.
/// Every form is first brought to the parameters of a VLESS share link, and one place (`Stream`) makes the
/// outbound from them. Only known fields are taken: a config from outside must not bring a way out of its own.
/// Both apps are checked against the same file, Fixtures/subscriptions-expected.json.</summary>
public static partial class LinkParser
{
    /// <summary>Schemes of links that hold one server.</summary>
    static readonly string[] ServerSchemes = ["vless", "vmess", "trojan", "ss", "hysteria2", "hy2"];
    /// <summary>Servers Bubble Zip has no engine settings for. Named, so that the user knows what to ask for.</summary>
    static readonly string[] OtherSchemes = ["tuic", "wireguard", "wg", "anytls", "hysteria", "ssr", "naive+https"];

    static string? Scheme(string link) => link.IndexOf("://", StringComparison.Ordinal) is >= 0 and var i ? link[..i].ToLowerInvariant() : null;

    static bool IsServerLink(string s) => Scheme(s) is { } scheme && ServerSchemes.Contains(scheme);

    public static ParsedServer ParseServer(string link) => Scheme(link) switch
    {
        "vmess" => ParseVmess(link),
        "trojan" => ParseTrojan(link),
        "ss" => ParseShadowsocks(link),
        "hysteria2" or "hy2" => ParseHysteria2(link),
        "vless" => ParseVless(link),
        var other => new(Split(link).Name, null, LF($"{other ?? ""} is not supported"), Kind: "VPN"),
    };

    // MARK: Links

    /// <summary>Port as written: Hysteria2 may name several (`443,20000-30000`).</summary>
    sealed record LinkParts(string? User, string Host, string PortText, Dictionary<string, string> Query, string Name);

    /// <summary>Split by hand: URL parsers refuse some passwords and lists of ports.</summary>
    static LinkParts Split(string link)
    {
        var sep = link.IndexOf("://", StringComparison.Ordinal);
        var rest = sep >= 0 ? link[(sep + 3)..] : link;
        var name = "";
        if (rest.IndexOf('#') is >= 0 and var hash) (name, rest) = (Decode(rest[(hash + 1)..]), rest[..hash]);
        var query = new Dictionary<string, string>();
        if (rest.IndexOf('?') is >= 0 and var mark)
        {
            foreach (var (key, value) in Query(rest[(mark + 1)..])) query.TryAdd(key, value);
            rest = rest[..mark];
        }
        string? user = null;
        if (rest.LastIndexOf('@') is >= 0 and var at) (user, rest) = (rest[..at], rest[(at + 1)..]);
        if (user is not null && rest.IndexOf('/') is >= 0 and var slash) rest = rest[..slash];
        var (host, port) = HostPort(rest);
        return new(user, host, port, query, name.Length == 0 ? "server" : name);
    }

    static (string Host, string Port) HostPort(string s)
    {
        var (host, port) = (s, "");
        if (!s.EndsWith(']') && s.LastIndexOf(':') is >= 0 and var colon) (host, port) = (s[..colon], s[(colon + 1)..]);
        if (host.StartsWith('[') && host.EndsWith(']')) host = host[1..^1];
        return (host, port);
    }

    static string? Filled(string? s) => string.IsNullOrEmpty(s) ? null : s;
    static int? PortOf(string? s) => s is null ? null : Port(s);
    static ParsedServer Broken(string name, string kind) => new(name, null, LF($"This {kind} link is not complete"), true, kind);

    /// <summary>`vmess://` and base64 of a JSON object; newer apps write it like a VLESS link.</summary>
    static ParsedServer ParseVmess(string link)
    {
        var coded = link["vmess://".Length..].Split('#', 2)[0];
        if (Base64Texts(coded).FirstOrDefault(t => t.Contains('{')) is not { } text || JsonValue.TryParse(text) is not { Fields: not null } json)
        {
            var p = Split(link);
            if (Filled(p.User) is not { } user || p.Host.Length == 0 || PortOf(p.PortText) is not { } at) return Broken(p.Name, "VMess");
            var rest = p.Query.Where(x => x.Key != "encryption").ToDictionary();
            return Vmess(p.Name, p.Host, at, Decode(user), p.Query.GetValueOrDefault("encryption"), 0, rest);
        }
        string? Get(string key) => json[key]?.Text;
        var name = Filled(Get("ps")) ?? "server";
        if (Filled(Get("add")) is not { } host || PortOf(Get("port")) is not { } port || Filled(Get("id")) is not { } id) return Broken(name, "VMess");
        var (net, path, type) = (Get("net") ?? "tcp", Get("path"), Get("type"));
        var q = new Dictionary<string, string> { ["type"] = net };
        void Set(string key, string? value) { if (value is not null) q[key] = value; }
        Set("security", Get("tls"));
        foreach (var (from, to) in new[] { ("host", "host"), ("sni", "sni"), ("alpn", "alpn"), ("fp", "fp"), ("insecure", "insecure"), ("allowInsecure", "insecure"),
                     ("pcs", "pcs"), ("vcn", "vcn") }) Set(to, Filled(Get(from)));
        switch (net)
        {
            case "grpc": Set("serviceName", path); break;
            case "kcp" or "mkcp": Set("seed", path); Set("headerType", type ?? "none"); break;
            case "xhttp" or "splithttp": Set("path", path); Set("mode", type); break;
            default: Set("path", path); Set("headerType", type); break;
        }
        return Vmess(name, host, port, id, Get("scy"), int.TryParse(Get("aid"), out var aid) ? aid : 0, q);
    }

    static ParsedServer Vmess(string name, string host, int port, string id, string? cipher, int alterId, Dictionary<string, string> q) =>
        Stream(JsonValue.Obj(("type", "vmess"), ("server", host), ("server_port", port), ("uuid", id), ("security", Filled(cipher) ?? "auto"),
            ("alter_id", alterId > 0 ? (JsonValue)alterId : null)), q, name, "VMess");

    static ParsedServer ParseTrojan(string link)
    {
        var p = Split(link);
        if (Filled(p.User) is not { } user || p.Host.Length == 0 || PortOf(p.PortText) is not { } port) return Broken(p.Name, "Trojan");
        return Trojan(p.Name, p.Host, port, Decode(user), p.Query);
    }

    static ParsedServer Trojan(string name, string host, int port, string password, Dictionary<string, string> q)
    {
        // Trojan means TLS unless the link says otherwise.
        if (Filled(q.GetValueOrDefault("security")) is null) q["security"] = "tls";
        if (q.TryGetValue("peer", out var peer)) q.TryAdd("sni", peer);
        return Stream(JsonValue.Obj(("type", "trojan"), ("server", host), ("server_port", port), ("password", password)), q, name, "Trojan");
    }

    /// <summary>`ss://base64(method:password)@host:port`, the same in plain text, or all of it in base64.</summary>
    static ParsedServer ParseShadowsocks(string link)
    {
        var p = Split(link);
        var (user, host, portText) = (p.User, p.Host, p.PortText);
        if (user is null)
        {
            var coded = link["ss://".Length..].Split('#', '?')[0];
            if (Base64Texts(coded).FirstOrDefault() is not { } text || text.LastIndexOf('@') is not (>= 0 and var at)) return Broken(p.Name, "Shadowsocks");
            user = text[..at];
            (host, portText) = HostPort(text[(at + 1)..]);
        }
        else
        {
            var plain = Decode(user);
            user = plain.Contains(':') ? plain : Base64Texts(plain).FirstOrDefault();
        }
        if (user is null || user.IndexOf(':') is not (>= 0 and var colon) || host.Length == 0 || PortOf(portText) is not { } port) return Broken(p.Name, "Shadowsocks");
        return Shadowsocks(p.Name, host, port, user[..colon], user[(colon + 1)..], p.Query.GetValueOrDefault("plugin"), p.Query);
    }

    static ParsedServer Shadowsocks(string name, string host, int port, string method, string password, string? plugin, Dictionary<string, string>? q = null)
    {
        ParsedServer No(string why) => new(name, null, why, Kind: "Shadowsocks");
        var ob = JsonValue.Obj(("type", "shadowsocks"), ("server", host), ("server_port", port), ("method", method.ToLowerInvariant()), ("password", password));
        if (Filled(plugin) is { } written)
        {
            var parts = written.Split(';', 2);
            var id = parts[0] == "simple-obfs" ? "obfs-local" : parts[0];
            if (id is not ("obfs-local" or "v2ray-plugin")) return No(LF($"They use the {id} plugin"));
            ob = ob.With("plugin", id).With("plugin_opts", parts.Length > 1 ? parts[1] : "");
        }
        var transport = q?.GetValueOrDefault("type") ?? "tcp";
        if (transport is not ("" or "tcp" or "raw" or "none")) return No(LF($"They use the {transport} transport"));
        var security = q?.GetValueOrDefault("security") ?? "none";
        if (security is not ("" or "none")) return No(LF($"They use {security} security"));
        return new(name, ob, Kind: "Shadowsocks");
    }

    static ParsedServer ParseHysteria2(string link)
    {
        var p = Split(link);
        var q = p.Query;
        // `host:443,20000-30000` and `mport=20000-30000` name the ports the client hops over.
        var written = (p.PortText.Length == 0 ? "443" : p.PortText).Split(',', StringSplitOptions.RemoveEmptyEntries);
        var port = written.Select(x => PortOf(x.Split('-')[0])).FirstOrDefault(x => x is not null);
        if (Filled(p.User) is not { } user || p.Host.Length == 0 || port is null) return Broken(p.Name, "Hysteria2");
        IEnumerable<string> hop = written.Length > 1 || written[0].Contains('-') ? written : [];
        return Hysteria2(p.Name, p.Host, port.Value, Decode(user), hop.Concat(q.GetValueOrDefault("mport", "").Split(',')),
            q.GetValueOrDefault("obfs"), q.GetValueOrDefault("obfs-password"), q);
    }

    static ParsedServer Hysteria2(string name, string host, int port, string password, IEnumerable<string> hop, string? obfs, string? obfsPassword,
        Dictionary<string, string> q)
    {
        var tls = Certificate(q, JsonValue.Obj(("enabled", true), ("server_name", Filled(q.GetValueOrDefault("sni")))));
        // The first port is always there too: the wall and the bridge go by it.
        var ob = JsonValue.Obj(("type", "hysteria2"), ("server", host), ("server_port", port), ("password", password), ("tls", tls));
        if (Filled(obfs) is { } mask && mask != "none")
        {
            if (mask != "salamander") return new(name, null, LF($"They use the {mask} obfuscation"), Kind: "Hysteria2");
            ob = ob.With("obfs", JsonValue.Obj(("type", "salamander"), ("password", obfsPassword ?? "")));
        }
        var ranges = new List<string>();
        foreach (var part in hop)
        {
            var ends = part.Split('-', StringSplitOptions.RemoveEmptyEntries).Select(x => PortOf(x.Trim())).ToList();
            if (ends.Count is 1 or 2 && ends[0] is { } first && ends[^1] is { } last && first <= last) ranges.Add($"{first}:{last}");
        }
        if (ranges.Count > 0 && tls["pin"] is null) ob = ob.With("server_ports", JsonValue.Strings(ranges));
        return new(name, ob, Kind: "Hysteria2");
    }

    /// <summary>How the server proves itself, when it is not an ordinary certificate.
    /// `pin` and `verify_name` are for Xray (see `XrayBridge.Carries`): sing-box has nothing like them.</summary>
    static JsonValue Certificate(Dictionary<string, string> q, JsonValue tls)
    {
        var pin = (q.GetValueOrDefault("pcs") ?? q.GetValueOrDefault("pinSHA256") ?? "").Replace(":", "").ToLowerInvariant();
        if (pin.Length > 0) return tls.With("pin", pin);
        if (Filled(q.GetValueOrDefault("vcn")) is { } verify) return tls.With("verify_name", verify);
        return new[] { "insecure", "allowInsecure", "allow_insecure", "allowinsecure" }.Any(k => q.GetValueOrDefault(k)?.ToLowerInvariant() is "1" or "true")
            ? tls.With("insecure", true) : tls;
    }

    // MARK: TLS and transport

    /// <summary>VLESS, VMess and Trojan travel the same ways: `ob` gets the TLS and the transport of `q`.</summary>
    static ParsedServer Stream(JsonValue ob, Dictionary<string, string> q, string name, string kind)
    {
        ParsedServer No(string why) => new(name, null, why, Kind: kind);
        string? Get(string key) => Filled(q.GetValueOrDefault(key));

        var security = Get("security") ?? "none";
        JsonValue? tls = null;
        if (security is "tls" or "reality")
        {
            // REALITY works with a browser's handshake only, and sing-box refuses it without one.
            var fp = Get("fp") ?? (security == "reality" ? "chrome" : null);
            tls = JsonValue.Obj(("enabled", true), ("server_name", Get("sni")),
                ("utls", fp is null ? null : JsonValue.Obj(("enabled", true), ("fingerprint", fp))));
            if (security == "tls") tls = Certificate(q, tls);
            else if (Get("pbk") is not { } pbk) return No(L("REALITY without a public key"));
            else tls = tls.With("reality", JsonValue.Obj(("enabled", true), ("public_key", pbk), ("short_id", q.GetValueOrDefault("sid", ""))));
        }
        else if (security != "none") return No(LF($"They use {security} security"));

        var transport = Get("type") ?? "tcp";
        JsonValue path = q.GetValueOrDefault("path", "/");
        var hosts = JsonValue.Strings((Get("host") ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries).Select(h => h.Trim()));
        JsonValue? way = null;
        switch (transport)
        {
            case "ws" or "websocket":
                way = JsonValue.Obj(("type", "ws"), ("path", path), ("headers", Get("host") is { } h ? JsonValue.Obj(("Host", h)) : null));
                break;
            case "httpupgrade":
                way = JsonValue.Obj(("type", "httpupgrade"), ("path", path), ("host", Get("host")));
                break;
            case "h2" or "http":
                way = JsonValue.Obj(("type", "http"), ("path", path), ("host", hosts.IsTruthy ? hosts : null));
                break;
            case "xhttp" or "splithttp":
                // Carried by Xray, see `XrayBridge`.
                var alpn = q.GetValueOrDefault("alpn", "").Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
                if (alpn is ["h3"]) return No(L("They use the xhttp transport over HTTP/3"));
                JsonValue? extra = null;
                if (Get("extra") is { } written)
                {
                    extra = JsonValue.TryParse(written);
                    if (extra?.Fields is null) return No(L("The xhttp settings in the link cannot be read"));
                }
                way = JsonValue.Obj(("type", "xhttp"), ("path", path), ("mode", Get("mode") ?? "auto"), ("host", Get("host")), ("extra", extra));
                ob = ob.With("encryption", Get("encryption"));
                if (alpn.Length > 0) tls = tls?.With("alpn", JsonValue.Strings(alpn));
                if (tls?["reality"] is { } reality)
                    tls = tls.With("reality", reality.With("spider_x", Get("spx")).With("mldsa65_verify", Get("pqv")));
                break;
            case "grpc" or "gun":
                // A name that starts with "/" is Xray's own way to write the whole path.
                var service = q.GetValueOrDefault("serviceName", "");
                way = JsonValue.Obj(("type", "grpc"), ("service_name", service), ("authority", service.StartsWith('/') ? Get("authority") : null));
                break;
            case "kcp" or "mkcp":
                if (KcpMasks(q) is not { } masks) return No(LF($"They use the {transport} transport"));
                way = JsonValue.Obj(("type", "mkcp"), ("masks", masks));
                break;
            case "tcp" or "raw" or "none":
                if (Get("headerType") == "http") way = JsonValue.Obj(("type", "raw-http"), ("path", Get("path") ?? "/"), ("host", hosts));
                break;
            default:
                return No(LF($"They use the {transport} transport"));
        }
        // VLESS with encryption of its own exists in Xray only.
        if (Get("encryption") is { } e && e != "none") ob = ob.With("encryption", e);
        if (tls is not null) ob = ob.With("tls", tls);
        return new(name, way is null ? ob : ob.With("transport", way), Kind: kind);
    }

    /// <summary>Xray took the disguise out of mKCP itself: servers made before that need it as a mask.</summary>
    static JsonValue? KcpMasks(Dictionary<string, string> q)
    {
        if (Filled(q.GetValueOrDefault("fm")) is { } fm) return JsonValue.TryParse(fm) is { Items: not null } list ? list : null;
        var seed = q.GetValueOrDefault("seed", "");
        var header = q.TryGetValue("headerType", out var written) ? written == "none" ? "" : written : null;
        if (header is null && seed.Length == 0) return JsonValue.Arr();
        var kind = header switch
        {
            null or "" => "",
            "wechat-video" or "wechat" => "wechat",
            "dns" or "dtls" or "srtp" or "utp" or "wireguard" => header,
            _ => null,
        };
        if (kind is null || kind.Length > 0 && seed.Length > 0) return null;
        return JsonValue.Arr(JsonValue.Obj(("type", "mkcp-legacy"),
            ("settings", JsonValue.Obj(("header", kind), ("value", kind == "dns" ? q.GetValueOrDefault("host", "") : seed)))));
    }

    // MARK: Whole subscriptions

    /// <summary>Any subscription: links (plain or in base64), Xray's or sing-box's JSON.</summary>
    public static (List<VpnServer> Servers, Dictionary<string, JsonValue> Outbounds) ServersOf(string body)
    {
        var raw = body.Trim().Trim('\uFEFF').Trim();
        static bool IsJson(string s) => s.StartsWith('{') || s.StartsWith('[');
        List<string> texts = [raw, .. IsJson(raw) ? [] : Base64Texts(raw)];
        foreach (var text in texts.Select(t => t.Trim()))
        {
            if (!IsJson(text) || JsonValue.TryParse(text) is not { } json) continue;
            if (json.StringItems is { Count: > 0 } lines) return Servers(SubscriptionLinks(string.Join('\n', lines)));
            var parsed = ServersOfJson(json);
            return parsed.Count > 0 ? Numbered(parsed) : throw new NoServersException();
        }
        if (texts.Any(t => Lines(t).Any(l => l.StartsWith("proxies:", StringComparison.Ordinal)))) throw new ClashException();
        return Servers(SubscriptionLinks(raw));
    }

    static List<ParsedServer> ServersOfJson(JsonValue json)
    {
        // Shadowsocks' own list (SIP008).
        if (json["servers"]?.Items is { } sip && json["outbounds"] is null)
            return [.. sip.Select(s =>
            {
                if (s["server"]?.Text is not { } host || PortOf(s["server_port"]?.Text) is not { } port || s["method"]?.Text is not { } method) return null;
                var plugin = Filled(s["plugin"]?.Text) is { } p ? $"{p};{s["plugin_opts"]?.Text}" : null;
                return Shadowsocks(s["remarks"]?.Text ?? host, host, port, method, s["password"]?.Text ?? "", plugin);
            }).OfType<ParsedServer>()];
        // One config for each server, or one config with many. A config that repeats servers
        // the list has under names of their own ("Auto") adds nothing.
        var found = new List<(ParsedServer Server, bool Alone)>();
        foreach (var config in json.Items ?? [json])
        {
            var isOutbound = config["protocol"] is not null || config["type"] is not null;
            var outbounds = config["outbounds"]?.Items ?? (isOutbound ? [config] : []);
            var list = outbounds.Any(o => o["protocol"] is not null) ? XrayServers(outbounds) : SingBoxServers(outbounds);
            var title = Filled(config["remarks"]?.Text);
            found.AddRange(list.Select((s, i) => (title is null ? s : s with { Name = i == 0 ? title : $"{title} {i + 1}" }, list.Count == 1)));
        }
        var seen = found.Where(f => f.Alone).Select(f => f.Server.Outbound).OfType<JsonValue>().ToHashSet();
        return [.. found.Where(f => f.Alone || f.Server.Outbound is not { } ob || seen.Add(ob)).Select(f => f.Server)];
    }

    // MARK: Xray's outbounds

    static List<ParsedServer> XrayServers(IReadOnlyList<JsonValue> outbounds)
    {
        var proxies = outbounds.Where(o => (o["protocol"]?.Str ?? "freedom") is not ("freedom" or "direct" or "blackhole" or "block" or "dns" or "loopback")).ToList();
        var tags = proxies.Select(o => o["tag"]?.Str).OfType<string>().ToHashSet();
        string? Hop(JsonValue o) => new[] { o["proxySettings"]?["tag"]?.Str, o["streamSettings"]?["sockopt"]?["dialerProxy"]?.Str }
            .FirstOrDefault(t => t is not null && tags.Contains(t));
        var hops = proxies.Select(Hop).OfType<string>().ToHashSet();
        return [.. proxies.Where(o => !hops.Contains(o["tag"]?.Str ?? "")).Select(o => Hop(o) is null ? XrayServer(o)
            : XrayServer(o) with { Outbound = null, UnsupportedReason = L("They go through a chain of servers") })];
    }

    static ParsedServer XrayServer(JsonValue o)
    {
        var (name, proto, settings) = (o["tag"]?.Text ?? "server", o["protocol"]?.Str ?? "", o["settings"]);
        var to = settings?["vnext"]?.Items?.FirstOrDefault() ?? settings?["servers"]?.Items?.FirstOrDefault() ?? settings;
        var user = to?["users"]?.Items?.FirstOrDefault() ?? to;
        ParsedServer No(string why, string kind = "VPN") => new(name, null, why, Kind: kind);
        if (proto is not ("vless" or "vmess" or "trojan" or "shadowsocks" or "hysteria" or "hysteria2")) return No(LF($"{proto} is not supported"));
        if (Filled(to?["address"]?.Text) is not { } host || PortOf(to?["port"]?.Text) is not { } port) return No(L("The server has no address"));

        var st = o["streamSettings"];
        var q = new Dictionary<string, string>();
        void Set(string key, JsonValue? v) { if (Filled(v?.Text ?? string.Join(',', v?.StringItems ?? [])) is { } t) q[key] = t; }
        var net = (st?["method"] ?? st?["network"])?.Str switch
        {
            null or "raw" => "tcp", "websocket" => "ws", "splithttp" => "xhttp", "mkcp" => "kcp", "gun" => "grpc", var other => other,
        };
        q["type"] = net;
        Set("security", st?["security"]);
        var tls = q.GetValueOrDefault("security") == "reality" ? st?["realitySettings"] : st?["tlsSettings"];
        foreach (var (from, key) in new[] { ("serverName", "sni"), ("fingerprint", "fp"), ("password", "pbk"), ("publicKey", "pbk"), ("shortId", "sid"),
                     ("spiderX", "spx"), ("mldsa65Verify", "pqv"), ("alpn", "alpn"), ("allowInsecure", "insecure"), ("pinnedPeerCertSha256", "pcs"),
                     ("verifyPeerCertByName", "vcn") }) Set(key, tls?[from]);

        // Masks change every packet: one that is not known here means no connection.
        var mask = st?["finalmask"];
        var udp = mask?["udp"]?.Items ?? [];
        if (mask?["tcp"]?.Items?.Select(m => m["type"]?.Str).OfType<string>().FirstOrDefault(t => t != "fragment") is { } foreign)
            return No(LF($"They use the {foreign} obfuscation"));

        if (proto.StartsWith("hysteria", StringComparison.Ordinal))
        {
            if ((settings?["version"]?.Int ?? 2) != 2) return No(LF($"{"Hysteria 1"} is not supported"), "Hysteria");
            if (net != "hysteria" && st is not null && proto != "hysteria2") return No(LF($"They use the {net} transport"), "Hysteria2");
            var hy = st?["hysteriaSettings"];
            string? obfs = null, secret = null;
            foreach (var m in udp)
            {
                var type = m["type"]?.Str ?? "";
                if (type == "noise") continue; // sent before the data; the server does not wait for it
                if (type != "salamander" || Filled(m["settings"]?["packetSize"]?.Text) is not null) return No(LF($"They use the {type} obfuscation"), "Hysteria2");
                (obfs, secret) = (type, m["settings"]?["password"]?.Text);
            }
            var hop = mask?["quicParams"]?["udpHop"]?["ports"]?.Text ?? hy?["udphop"]?["port"]?.Text ?? "";
            return Hysteria2(name, host, port, hy?["auth"]?.Text ?? user?["password"]?.Text ?? "", hop.Split(','), obfs, secret, q);
        }

        if (udp.Count > 0)
        {
            if (net != "kcp" || udp.Any(m => m["type"]?.Str is not ("mkcp-legacy" or "salamander"))) return No(LF($"They use the {udp[0]["type"]?.Str ?? ""} obfuscation"));
            q["fm"] = JsonValue.Arr(udp.Select(m => JsonValue.Obj(("type", m["type"]), ("settings", JsonValue.Obj([.. new[] { "header", "value", "password" }
                .Select(k => (k, (JsonValue?)m["settings"]?[k]?.Text))]))))).ToJson();
        }

        JsonValue? Options(string key) => st?[key + "Settings"];
        void SetFrom(JsonValue? options, params string[] keys) { foreach (var k in keys) Set(k, options?[k]); }
        switch (net)
        {
            case "ws":
                SetFrom(Options("ws"), "path");
                Set("host", Options("ws")?["host"] ?? Options("ws")?["headers"]?["Host"] ?? Options("ws")?["headers"]?["host"]);
                break;
            case "httpupgrade": SetFrom(Options("httpupgrade"), "path", "host"); break;
            case "grpc": SetFrom(Options("grpc"), "serviceName", "authority"); break;
            case "h2" or "http": SetFrom(Options("http"), "path", "host"); break;
            case "kcp":
                SetFrom(Options("kcp"), "seed");
                Set("headerType", Options("kcp")?["header"]?["type"]);
                Set("host", Options("kcp")?["header"]?["domain"]);
                break;
            case "xhttp":
                var x = Options("xhttp") ?? Options("splithttp");
                SetFrom(x, "path", "host", "mode");
                // The finer settings may stand next to the path or inside `extra`.
                var extra = (x?.Fields ?? new Dictionary<string, JsonValue>()).Where(f => f.Key is not ("path" or "host" or "mode" or "extra")).ToDictionary();
                foreach (var (k, v) in x?["extra"]?.Fields ?? new Dictionary<string, JsonValue>()) extra[k] = v;
                if (extra.Count > 0) q["extra"] = JsonValue.Obj(extra).ToJson();
                break;
            default:
                var header = (Options("raw") ?? Options("tcp"))?["header"];
                Set("headerType", header?["type"]);
                if (header?["request"] is { } request)
                {
                    if (request["path"]?.StringItems.FirstOrDefault() is { } first) q["path"] = first;
                    Set("host", request["headers"]?["Host"]);
                }
                break;
        }

        switch (proto)
        {
            case "vless":
                if (Filled(user?["id"]?.Text) is not { } id) return No(L("Invalid vless link: no uuid"), "VLESS");
                SetFrom(user, "flow", "encryption");
                return Vless(name, host, port, id, q);
            case "vmess":
                if (Filled(user?["id"]?.Text) is not { } uuid) return No(L("The server has no address"), "VMess");
                return Vmess(name, host, port, uuid, user?["security"]?.Text, user?["alterId"]?.Int ?? 0, q);
            case "trojan":
                q.TryAdd("security", "none"); // written out here, unlike in a link
                return Trojan(name, host, port, user?["password"]?.Text ?? "", q);
            default:
                return Shadowsocks(name, host, port, to?["method"]?.Text ?? "", to?["password"]?.Text ?? "", null, q);
        }
    }

    // MARK: sing-box's outbounds

    static readonly HashSet<string> SingBoxFields = ["type", "tag", "server", "server_port", "server_ports", "hop_interval", "uuid", "password", "method", "plugin",
        "plugin_opts", "security", "alter_id", "global_padding", "authenticated_length", "flow", "packet_encoding", "network", "obfs", "tls", "transport"];
    static readonly HashSet<string> SingBoxTls = ["enabled", "disable_sni", "server_name", "insecure", "alpn", "min_version", "max_version", "cipher_suites",
        "certificate", "certificate_public_key_sha256", "fragment", "record_fragment", "utls", "reality"];
    /// <summary>Of no consequence for the connection: speed hints, how to look up and open it.</summary>
    static readonly HashSet<string> SingBoxIgnored = ["multiplex", "up_mbps", "down_mbps", "domain_strategy", "domain_resolver", "tcp_fast_open", "tcp_multi_path",
        "connect_timeout", "udp_fragment", "udp_over_tcp", "brutal_debug", "network_strategy", "fallback_delay"];

    static List<ParsedServer> SingBoxServers(IReadOnlyList<JsonValue> outbounds) => [.. outbounds.Select(o =>
    {
        if (o["type"]?.Str is not { } type || type is "direct" or "block" or "dns" or "selector" or "urltest" || o.Fields is not { } all) return null;
        var kind = type switch { "vless" => "VLESS", "vmess" => "VMess", "trojan" => "Trojan", "shadowsocks" => "Shadowsocks", "hysteria2" => "Hysteria2", _ => null };
        var name = o["tag"]?.Text ?? "server";
        ParsedServer No(string why) => new(name, null, why, Kind: kind ?? "VPN");
        if (kind is null) return No(LF($"{type} is not supported"));
        if (o["detour"] is not null) return No(L("They go through a chain of servers"));
        if (Filled(o["server"]?.Text) is null) return No(L("The server has no address"));
        var unknown = all.Keys.Where(k => !SingBoxFields.Contains(k) && !SingBoxIgnored.Contains(k))
            .Concat((o["tls"]?.Fields?.Keys ?? []).Where(k => !SingBoxTls.Contains(k))).Order(StringComparer.Ordinal).FirstOrDefault();
        if (unknown is not null) return No(LF($"They use the setting “{unknown}”, which Bubble Zip does not know"));
        var ob = JsonValue.Obj(all.Where(f => SingBoxFields.Contains(f.Key) && f.Key != "tag"));
        if (PortOf(o["server_port"]?.Text) is null)
        {
            if (PortOf(o["server_ports"]?.StringItems.FirstOrDefault()?.Split(':')[0]) is not { } first) return No(L("The server has no address"));
            ob = ob.With("server_port", first);
        }
        return new ParsedServer(name, ob, Kind: kind);
    }).OfType<ParsedServer>()];
}
