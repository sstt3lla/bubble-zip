using System.Security.Cryptography;
using System.Text;

namespace BubbleZip.Core;

/// <summary>
/// XHTTP is a transport sing-box does not have, so Xray-core carries it as a second
/// process that has no way out of its own:
///
///     program → sing-box → Xray (127.0.0.1) → sing-box → the VPN server
///
/// Xray's only outbound is a SOCKS inbound of sing-box, and sing-box lets that inbound
/// reach the VPN servers' own addresses and nothing else. The firewall does not let Xray
/// out either. If Xray stops, its servers stop answering; nothing goes around them.
/// </summary>
public static class XrayBridge
{
    public sealed record Ports(int Vless, int Socks)
    {
        public static readonly Ports Service = new(19200, 19201);
        /// <summary>The safe test runs next to a working service.</summary>
        public static readonly Ports Test = new(19210, 19211);
    }

    internal sealed record Endpoint(string Host, int Port);

    internal const string InboundTag = "xray-in";

    /// <summary>True for a stored outbound that only Xray can carry.</summary>
    public static bool Carries(JsonValue outbound) => outbound["transport"]?["type"]?.Str == "xhttp";

    /// <summary>Local credentials come from the server's own secret: the same subscription gives
    /// the same config, and another program cannot guess them.</summary>
    static byte[] Secret(string purpose, string seed) => SHA256.HashData(Encoding.UTF8.GetBytes($"bubblezip-xray|{purpose}|{seed}"));

    internal static string LocalUuid(string tag, JsonValue outbound)
    {
        var b = Secret($"uuid|{tag}", outbound["uuid"]?.Str ?? "")[..16];
        b[6] = (byte)((b[6] & 0x0f) | 0x40);
        b[8] = (byte)((b[8] & 0x3f) | 0x80);
        return new Guid(b, bigEndian: true).ToString();
    }

    internal static string Password(IEnumerable<(string Tag, JsonValue Spec)> servers) =>
        Convert.ToHexStringLower(Secret("socks", string.Join("|", servers.Select(s => s.Spec["uuid"]?.Str ?? ""))));

    /// <summary>What sing-box gets instead of the real server. `bridge_host` is read by
    /// KitConfigBuilder: the real address still needs direct DNS and a TUN exclusion.</summary>
    internal static JsonValue LocalOutbound(string tag, JsonValue outbound, Ports ports) => JsonValue.Obj(
        ("enabled", true),
        ("type", "vless"),
        ("server", "127.0.0.1"),
        ("server_port", ports.Vless),
        ("uuid", LocalUuid(tag, outbound)),
        ("packet_encoding", "xudp"),
        ("bridge_host", JsonValue.Strings(Endpoints(outbound).Select(e => e.Host))));

    /// <summary>Addresses Xray may open for this server: the server itself and, when the link
    /// has one, the separate download server.</summary>
    internal static List<Endpoint> Endpoints(JsonValue outbound)
    {
        var result = new List<Endpoint>();
        void Add(string? host, int? port)
        {
            if (string.IsNullOrEmpty(host) || port is not { } p) return;
            var e = new Endpoint(host.ToLowerInvariant(), p);
            if (!result.Contains(e)) result.Add(e);
        }
        Add(outbound["server"]?.Str, outbound["server_port"]?.Int);
        var down = outbound["transport"]?["extra"]?["downloadSettings"];
        Add(down?["address"]?.Str, down?["port"]?.Int);
        return result;
    }

    static readonly JsonValue Via = JsonValue.Obj(("dialerProxy", "via"));

    internal static JsonValue StreamSettings(JsonValue ob)
    {
        var transport = ob["transport"];
        var extra = transport?["extra"];
        // The download half must not find its own way out.
        if (extra?["downloadSettings"] is { Fields: not null } down) extra = extra.With("downloadSettings", down.With("sockopt", Via));
        var stream = JsonValue.Obj(
            ("network", "xhttp"),
            ("security", "none"),
            ("xhttpSettings", JsonValue.Obj(
                ("path", transport?["path"] ?? "/"),
                ("mode", transport?["mode"] ?? "auto"),
                ("host", transport?["host"]),
                ("extra", extra?.Fields is null ? null : extra))),
            ("sockopt", Via));
        if (ob["tls"] is not { } tls || tls["enabled"]?.IsTruthy != true) return stream;
        var settings = JsonValue.Obj(
            ("serverName", tls["server_name"]),
            ("fingerprint", tls["utls"]?["fingerprint"] ?? "chrome"));
        if (tls["reality"] is { } reality)
            return stream.With("security", "reality").With("realitySettings", settings
                .With("publicKey", reality["public_key"])
                .With("shortId", reality["short_id"] ?? "")
                .With("spiderX", reality["spider_x"])
                .With("mldsa65Verify", reality["mldsa65_verify"]));
        return stream.With("security", "tls").With("tlsSettings", settings.With("alpn", tls["alpn"]));
    }

    /// <summary>Xray's config: one local VLESS inbound, a user per server, a route per user.
    /// The first outbound is a black hole, so an unmatched connection dies.</summary>
    internal static JsonValue Config(IReadOnlyList<(string Tag, JsonValue Spec)> servers, Ports ports)
    {
        var clients = new List<JsonValue>();
        var outbounds = new List<JsonValue> { JsonValue.Obj(("tag", "drop"), ("protocol", "blackhole")) };
        var rules = new List<JsonValue>();
        foreach (var (tag, ob) in servers)
        {
            clients.Add(JsonValue.Obj(("id", LocalUuid(tag, ob)), ("email", tag)));
            var user = JsonValue.Obj(("id", ob["uuid"] ?? ""), ("encryption", ob["encryption"] ?? "none"), ("flow", ob["flow"]));
            outbounds.Add(JsonValue.Obj(
                ("tag", tag),
                ("protocol", "vless"),
                ("settings", JsonValue.Obj(("vnext", JsonValue.Arr(JsonValue.Obj(
                    ("address", (ob["server"]?.Str ?? "").ToLowerInvariant()),
                    ("port", ob["server_port"] ?? 443),
                    ("users", JsonValue.Arr(user))))))),
                ("streamSettings", StreamSettings(ob))));
            rules.Add(JsonValue.Obj(("type", "field"), ("user", JsonValue.Strings([tag])), ("outboundTag", tag)));
        }
        outbounds.Add(JsonValue.Obj(
            ("tag", "via"),
            ("protocol", "socks"),
            ("settings", JsonValue.Obj(("servers", JsonValue.Arr(JsonValue.Obj(
                ("address", "127.0.0.1"),
                ("port", ports.Socks),
                ("users", JsonValue.Arr(JsonValue.Obj(("user", "xray"), ("pass", Password(servers))))))))))));
        return JsonValue.Obj(
            ("log", JsonValue.Obj(("loglevel", "warning"), ("access", "none"))),
            ("inbounds", JsonValue.Arr(JsonValue.Obj(
                ("tag", "from-sing-box"),
                ("listen", "127.0.0.1"),
                ("port", ports.Vless),
                ("protocol", "vless"),
                ("settings", JsonValue.Obj(("clients", clients), ("decryption", "none")))))),
            ("outbounds", outbounds),
            ("routing", JsonValue.Obj(("domainStrategy", "AsIs"), ("rules", rules))));
    }

    /// <summary>sing-box's side: the SOCKS inbound for Xray and the rules that allow it the
    /// servers' addresses only. The rules go before everything else in the route.</summary>
    internal static JsonValue AddingReturnPath(JsonValue config, IReadOnlyList<(string Tag, JsonValue Spec)> servers, Ports ports)
    {
        if (servers.Count == 0 || config["inbounds"]?.Items is not { } inbounds
            || config["route"] is not { } route || route["rules"]?.Items is not { } rules) return config;
        var inbound = JsonValue.Obj(
            ("type", "socks"), ("tag", InboundTag), ("listen", "127.0.0.1"), ("listen_port", ports.Socks),
            ("users", JsonValue.Arr(JsonValue.Obj(("username", "xray"), ("password", Password(servers))))));
        var from = JsonValue.Strings([InboundTag]);
        var own = new List<JsonValue>();
        foreach (var e in servers.SelectMany(s => Endpoints(s.Spec)).Distinct())
        {
            var cidr = KitConfigBuilder.HostCidr(e.Host);
            own.Add(JsonValue.Obj(
                ("inbound", from),
                ("port", JsonValue.Arr(e.Port)),
                ("outbound", "direct"),
                (cidr is null ? "domain" : "ip_cidr", JsonValue.Strings([cidr ?? e.Host]))));
        }
        own.Add(JsonValue.Obj(("inbound", from), ("action", "reject")));
        return config
            .With("inbounds", inbounds.Append(inbound).ToArray())
            .With("route", route.With("rules", own.Concat(rules).ToArray()));
    }
}

/// <summary>Everything the service runs from: sing-box's config and, when a server needs it, Xray's.</summary>
public sealed record ServiceConfig(JsonValue SingBox, JsonValue? Xray = null)
{
    /// <summary>What travels to the service. Without Xray it is the plain sing-box config;
    /// with it both sit in one envelope.</summary>
    public byte[] Encoded() => (Xray is null ? SingBox : JsonValue.Obj(("sing_box", SingBox), ("xray", Xray))).Encode();

    public static ServiceConfig Decode(ReadOnlyMemory<byte> data)
    {
        var v = JsonValue.Parse(data);
        if (v["sing_box"] is not { } singBox) return new(v);
        return new(singBox, v["xray"] is { Kind: not JsonKind.Null } xray ? xray : null);
    }
}
