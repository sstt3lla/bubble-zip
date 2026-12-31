using System.Text;

namespace BubbleZip.Core;

/// <summary>What a pasted string turned out to be (the Add Connection window, the setup assistant).</summary>
public abstract record DetectedLink
{
    public sealed record Proxy(ProxyDraft Draft) : DetectedLink;
    public sealed record Server(ParsedServer Parsed) : DetectedLink;
    public sealed record Subscription(string Url) : DetectedLink;
    public sealed record Invalid(string Reason) : DetectedLink;

    public string KindTitle => this switch
    {
        Proxy p => $"{p.Draft.Scheme.Title()} proxy",
        Server s => LF($"{s.Parsed.Kind} server"),
        Subscription => L("VPN subscription"),
        _ => L("Not recognized"),
    };
}

public sealed record ProxyDraft(ProxyScheme Scheme, string Host, int Port, string? Username = null, string? Password = null, string? Name = null);

/// <summary>A server parsed from a link or a config: its sing-box outbound (no tag) or the reason it cannot be used.
/// IsMalformed: the link itself is broken, unlike a good one with a transport that is not supported.
/// Kind is what the user sees: VLESS, Trojan, …</summary>
public sealed record ParsedServer(string Name, JsonValue? Outbound, string? UnsupportedReason = null, bool IsMalformed = false, string Kind = "VLESS");

public sealed class NoServersException() : CoreException(L("No VPN servers were found in the subscription"));

public sealed class ClashException() : CoreException(
    L("This is a Clash subscription, and Bubble Zip cannot read this format yet. Ask your provider for a link for Happ or v2rayNG."));

public sealed class OtherProtocolsException(IReadOnlyList<string> protocols) : CoreException(
    LF($"The subscription has {string.Join(", ", protocols)} servers only. Bubble Zip supports VLESS, VMess, Trojan, Shadowsocks and Hysteria2: ask your provider for one of these."))
{
    public IReadOnlyList<string> Protocols { get; } = protocols;
}

public sealed class HttpStatusException(int code) : CoreException(LF($"The server answered HTTP {code}"))
{
    public int Code { get; } = code;
}

/// <summary>Port of LinkParser.swift.</summary>
public static partial class LinkParser
{
    /// <summary>`proxyScheme` is the type picked in the window: it is used for bare proxy input
    /// and overrides the scheme of a pasted proxy link.</summary>
    public static DetectedLink Detect(string raw, ProxyScheme? proxyScheme = null)
    {
        var result = DetectLink(raw);
        return proxyScheme is { } scheme && result is DetectedLink.Proxy p ? new DetectedLink.Proxy(p.Draft with { Scheme = scheme }) : result;
    }

    /// <summary>The proxy type written in the link itself, if any (`socks5://`, `http://host:port`).</summary>
    public static ProxyScheme? ExplicitProxyScheme(string raw) =>
        raw.Contains("://") && DetectLink(raw) is DetectedLink.Proxy p ? p.Draft.Scheme : null;

    static bool Starts(string s, string prefix) => s.StartsWith(prefix, StringComparison.OrdinalIgnoreCase);
    static DetectedLink.Invalid Bad(string reason) => new(reason);

    static DetectedLink DetectLink(string raw)
    {
        var s = raw.Trim();
        if (s.Length == 0) return Bad(L("Paste a link"));
        if (s.Any(char.IsWhiteSpace)) return Bad(L("The link contains spaces or line breaks"));

        // Links of subscription apps (Happ, v2RayTun, Hiddify, Clash, sing-box…)
        // wrap the real address: happ://add/https://…, clash://install-config?url=…
        if (UnwrapClientLink(s) is { } client)
        {
            if (client.EncryptedApp is { } app)
                return Bad(LF($"This is an encrypted {app} link. Only {app} can read it. Ask your provider for the regular subscription link that starts with https://"));
            return DetectLink(client.Link!);
        }

        if (IsServerLink(s))
        {
            var server = ParseServer(s);
            return server is { IsMalformed: true, UnsupportedReason: { } reason } ? Bad(reason) : new DetectedLink.Server(server);
        }
        if (Starts(s, "socks5://") || Starts(s, "socks5h://") || Starts(s, "socks://")) return ParseProxy(s, ProxyScheme.Socks5);
        if (Starts(s, "http://") || Starts(s, "https://"))
        {
            // An http URL with a path or query is a subscription; a bare
            // http://user:pass@host:port is an HTTP proxy.
            var bare = s[(s.IndexOf("://", StringComparison.Ordinal) + 3)..].TrimEnd('/');
            if (Starts(s, "http://") && bare.IndexOfAny(['/', '?']) < 0 && HasPort(bare)) return ParseProxy(s, ProxyScheme.Http);
            return Uri.TryCreate(s, UriKind.Absolute, out var url) && url.Host.Length > 0
                ? new DetectedLink.Subscription(s) : Bad(L("This is not a valid URL"));
        }
        if (s.Contains("://")) return Bad(L("Unsupported link type"));
        // Providers hand out bare addresses; the type comes from the picker.
        return ParseBareProxy(s);
    }

    static bool HasPort(string authority)
    {
        var hash = authority.IndexOf('#');
        if (hash >= 0) authority = authority[..hash];
        var colon = authority.LastIndexOf(':');
        return colon > authority.LastIndexOf('@') && int.TryParse(authority[(colon + 1)..], out _);
    }

    sealed record ClientLink(string? Link, string? EncryptedApp);

    /// <summary>Deep-link schemes of subscription apps and the name shown to the user.</summary>
    static readonly Dictionary<string, string> ClientSchemes = new(StringComparer.OrdinalIgnoreCase)
    {
        ["happ"] = "Happ", ["v2raytun"] = "v2RayTun", ["v2rayng"] = "v2rayNG", ["v2rayn"] = "v2rayN",
        ["hiddify"] = "Hiddify", ["clash"] = "Clash", ["clashmeta"] = "Clash", ["flclash"] = "FlClash", ["flclashx"] = "FlClashX",
        ["stash"] = "Stash", ["sing-box"] = "sing-box", ["singbox"] = "sing-box", ["streisand"] = "Streisand",
        ["karing"] = "Karing", ["v2box"] = "V2Box", ["foxray"] = "FoxRay", ["shadowrocket"] = "Shadowrocket",
    };

    /// <summary>The address inside an app deep link, or a note that it is encrypted
    /// (`happ://crypt3/…`: made for the app's own key, nobody else can open it).</summary>
    static ClientLink? UnwrapClientLink(string s)
    {
        var sep = s.IndexOf("://", StringComparison.Ordinal);
        if (sep < 0 || !ClientSchemes.TryGetValue(s[..sep], out var app)) return null;
        var rest = s[(sep + 3)..];
        if (Starts(rest, "crypt")) return new(null, app);
        // `…?url=<encoded address>` (Clash, sing-box, v2rayNG, Karing).
        var q = rest.IndexOf('?');
        if (q >= 0)
        {
            var hash = rest.IndexOf('#', q);
            var query = hash >= 0 ? rest[(q + 1)..hash] : rest[(q + 1)..];
            var item = Query(query).FirstOrDefault(x => x.Name.ToLowerInvariant() is "url" or "link" or "sub").Value;
            if (!string.IsNullOrEmpty(item)) return new(item, null);
        }
        // `…/https://address` or an address with its colons escaped.
        if (rest.Contains("%3a%2f%2f", StringComparison.OrdinalIgnoreCase)) rest = Decode(rest);
        var starts = ServerSchemes.Concat(["https", "http"])
            .Select(p => rest.IndexOf(p + "://", StringComparison.OrdinalIgnoreCase)).Where(i => i >= 0).ToList();
        return new(starts.Count == 0 ? rest : rest[starts.Min()..], null);
    }

    /// <summary>The address inside an app deep link (null for anything else).</summary>
    public static string? UnwrapClientLinkText(string s) => UnwrapClientLink(s)?.Link;

    static string Decode(string s) => Uri.UnescapeDataString(s);

    static IEnumerable<(string Name, string Value)> Query(string query) =>
        from part in query.Split('&')
        let eq = part.IndexOf('=')
        where eq > 0
        select (Decode(part[..eq]), Decode(part[(eq + 1)..]));

    static int? Port(string s) =>
        s.Length > 0 && s.All(char.IsAsciiDigit) && int.TryParse(s, out var p) && p is >= 1 and <= 65535 ? p : null;

    static bool IsHost(string h) =>
        h.Length > 0 && (h.Contains('.') || h == "localhost") && h.All(c => char.IsLetterOrDigit(c) || c is '.' or '-');

    /// <summary>`user:pass@host:port`, `host:port@user:pass`, `host:port:user:pass`,
    /// `user:pass:host:port`, `host:port`.</summary>
    static DetectedLink ParseBareProxy(string s)
    {
        var at = s.LastIndexOf('@');
        if (at >= 0)
        {
            string left = s[..at], right = s[(at + 1)..];
            // host:port@user:pass: the host part is on the left.
            string[] lp = left.Split(':', 2), rp = right.Split(':', 2);
            if (lp.Length == 2 && IsHost(lp[0]) && Port(lp[1]) is not null
                && !(rp.Length == 2 && Port(rp[1]) is not null && IsHost(rp[0])))
                return ParseProxy($"socks5://{right}@{left}", ProxyScheme.Socks5);
            return ParseProxy("socks5://" + s, ProxyScheme.Socks5);
        }
        var parts = s.Split(':');
        if (parts.Length < 4) return ParseProxy("socks5://" + s, ProxyScheme.Socks5);
        static DetectedLink Proxy(string host, int port, string user, string pass) =>
            new DetectedLink.Proxy(new ProxyDraft(ProxyScheme.Socks5, host, port, user.Length == 0 ? null : user, pass));
        if (IsHost(parts[0]) && Port(parts[1]) is { } first)
            return Proxy(parts[0], first, parts[2], string.Join(':', parts[3..]));
        if (IsHost(parts[^2]) && Port(parts[^1]) is { } last)
            return Proxy(parts[^2], last, parts[0], string.Join(':', parts[1..^2]));
        return Bad(L("Use user:password@host:port or host:port:user:password"));
    }

    static DetectedLink ParseProxy(string s, ProxyScheme scheme)
    {
        // Split by hand: URL parsers reject some valid passwords.
        var sep = s.IndexOf("://", StringComparison.Ordinal);
        if (sep < 0) return Bad(L("Not a proxy link"));
        var rest = s[(sep + 3)..];
        string? name = null, user = null, pass = null;
        var hash = rest.IndexOf('#');
        if (hash >= 0) (name, rest) = (Decode(rest[(hash + 1)..]), rest[..hash]);
        if (rest.EndsWith('/')) rest = rest[..^1];
        var hostPort = rest;
        var at = rest.LastIndexOf('@');
        if (at >= 0)
        {
            var info = rest[..at];
            hostPort = rest[(at + 1)..];
            var c = info.IndexOf(':');
            (user, pass) = c >= 0 ? (Decode(info[..c]), Decode(info[(c + 1)..])) : (Decode(info), "");
        }
        var colon = hostPort.LastIndexOf(':');
        if (colon < 0) return Bad(L("Add the port: host:port"));
        var host = hostPort[..colon];
        if (host.StartsWith('[') && host.EndsWith(']')) host = host[1..^1];
        if (host.Length == 0 || Port(hostPort[(colon + 1)..]) is not { } port) return Bad(L("Check the host and the port (1–65535)"));
        return new DetectedLink.Proxy(new ProxyDraft(scheme, host, port, user, pass, name));
    }

    /// <summary>Port of `parse_vless` in the kit's update-vless.py.</summary>
    public static ParsedServer ParseVless(string link)
    {
        if (!Starts(link, "vless://")) return new("server", null, L("Invalid vless link"), true);
        var rest = link["vless://".Length..];
        var name = "server";
        var hash = rest.IndexOf('#');
        if (hash >= 0)
        {
            if (Decode(rest[(hash + 1)..]) is { Length: > 0 } n) name = n;
            rest = rest[..hash];
        }
        var q = new Dictionary<string, string>();
        var mark = rest.IndexOf('?');
        if (mark >= 0)
        {
            foreach (var (key, value) in Query(rest[(mark + 1)..])) q.TryAdd(key, value);
            rest = rest[..mark];
        }
        var slash = rest.IndexOf('/');
        if (slash >= 0) rest = rest[..slash];
        var at = rest.LastIndexOf('@');
        var uuid = at < 0 ? "" : Decode(rest[..at].Split(':')[0]);
        if (uuid.Length == 0) return new(name, null, L("Invalid vless link: no uuid"), true);
        var address = rest[(at + 1)..];
        var colon = address.LastIndexOf(':');
        var host = colon < 0 ? "" : address[..colon];
        if (host.StartsWith('[') && host.EndsWith(']')) host = host[1..^1];
        if (host.Length == 0 || Port(address[(colon + 1)..]) is not { } port)
            return new(name, null, L("Invalid vless link: no host or port"), true);

        return Vless(name, host, port, uuid, q);
    }

    static ParsedServer Vless(string name, string host, int port, string id, Dictionary<string, string> q)
    {
        // `-udp443` only tells the client to let QUIC through; on the wire it is the same flow.
        var flow = Filled(q.GetValueOrDefault("flow")) is { } f ? f == "xtls-rprx-vision-udp443" ? "xtls-rprx-vision" : f : null;
        return Stream(JsonValue.Obj(("type", "vless"), ("server", host), ("server_port", port), ("uuid", id), ("flow", flow)), q, name, "VLESS");
    }

    static string[] Lines(string text) => text.Split(['\n', '\r'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);

    /// <summary>Decodes a subscription body: plain links or base64 (std or url-safe).</summary>
    public static List<string> SubscriptionLinks(string body)
    {
        var raw = body.Trim().TrimStart('\uFEFF');
        // A link starts a line ("ss://" must not be found inside "vmess://").
        static List<string> Links(string text, IEnumerable<string> schemes) => [.. Lines(text).Where(l => Scheme(l) is { } s && schemes.Contains(s))];
        List<string> texts = [raw, .. Base64Texts(raw)];
        if (texts.FirstOrDefault(t => Links(t, ServerSchemes).Count > 0) is { } good) return Links(good, ServerSchemes.Concat(OtherSchemes));
        // Servers of other kinds: say which, instead of "no servers".
        var seen = texts.SelectMany(t => Links(t, OtherSchemes)).Select(l => Scheme(l)!).Distinct().ToList();
        if (seen.Count > 0) throw new OtherProtocolsException(seen);
        throw new NoServersException();
    }

    /// <summary>What the text decodes to, as standard and as url-safe base64, with or without padding.</summary>
    static List<string> Base64Texts(string text)
    {
        var standard = string.Concat(text.Where(c => !char.IsWhiteSpace(c))).Replace('-', '+').Replace('_', '/').TrimEnd('=');
        try
        {
            var bytes = Convert.FromBase64String(standard.PadRight((standard.Length + 3) / 4 * 4, '='));
            return [new UTF8Encoding(false, throwOnInvalidBytes: true).GetString(bytes)];
        }
        catch (Exception e) when (e is FormatException or ArgumentException) { return []; }
    }

    /// <summary>Port of `slug` in update-vless.py: `vless-(idx)-(name)`. The beginning is the same for every
    /// kind of server: it is an inner number, and saved choices and older versions go by it.</summary>
    public static string Slug(string name, int index)
    {
        var text = new StringBuilder();
        foreach (var c in name)
            if (char.IsAsciiLetterOrDigit(c)) text.Append(char.ToLowerInvariant(c));
            else if (text.Length == 0 || text[^1] != '-') text.Append('-');
        var slug = text.ToString().Trim('-');
        if (slug.Length > 20) slug = slug[..20];
        return slug.Length == 0 ? $"vless-{index}" : $"vless-{index}-{slug}";
    }

    /// <summary>Parses all links of a subscription into servers and their outbounds.</summary>
    public static (List<VpnServer> Servers, Dictionary<string, JsonValue> Outbounds) Servers(IEnumerable<string> links) => Numbered(links.Select(ParseServer));

    /// <summary>The ids and the stored form of parsed servers.</summary>
    public static (List<VpnServer> Servers, Dictionary<string, JsonValue> Outbounds) Numbered(IEnumerable<ParsedServer> parsed)
    {
        var servers = new List<VpnServer>();
        var outbounds = new Dictionary<string, JsonValue>();
        foreach (var p in parsed)
        {
            var tag = Slug(p.Name, servers.Count + 1);
            servers.Add(new VpnServer
            {
                Id = tag, Name = p.Name, IsSupported = p.Outbound is not null, UnsupportedReason = p.Outbound is null ? p.UnsupportedReason : null,
                IsUnverified = p.Outbound?["tls"]?["insecure"]?.IsTruthy == true,
            });
            if (p.Outbound is { } ob) outbounds[tag] = XrayBridge.Sealed(ob);
        }
        return (servers, outbounds);
    }
}
