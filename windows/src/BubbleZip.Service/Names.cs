using System.Buffers.Binary;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using BubbleZip.Core;

namespace BubbleZip.Service;

/// <summary>
/// Addresses of the servers a config names by a domain, as subscriptions do. The service looks them up
/// itself, before the engines start: the wall then opens the exact addresses, and sing-box needs no lookup
/// past the wall. Without it a PC whose Windows does not recognise sing-box by its path has no VPN.
/// </summary>
static class Names
{
    const string LookupTag = "dns-server";
    static string Store => Path.Combine(Files.Root, "names.json");

    /// <summary>The last known addresses, also for a start of Windows without a network yet.</summary>
    public static Dictionary<string, string[]> Known()
    {
        try { return JsonSerializer.Deserialize<Dictionary<string, string[]>>(File.ReadAllBytes(Store)) ?? []; }
        catch (Exception e) when (e is IOException or JsonException) { return []; }
    }

    public static void Forget() => File.Delete(Store);

    static List<string> Hosts(ServiceConfig config) => [.. Trouble.Endpoints(config)
        .Select(e => e.Host.ToLowerInvariant()).Where(h => h.Length > 0 && !IPAddress.TryParse(h, out _)).Distinct()];

    static JsonValue? Lookup(ServiceConfig config) => config.SingBox["dns"]?["servers"]?.Items?.FirstOrDefault(s => s["tag"]?.Str == LookupTag);

    /// <summary>Asks the config's own direct DNS server and keeps the answers. The wall opens that one address for these seconds only.</summary>
    public static async Task<(Dictionary<string, string[]> Names, bool All)> Find(ServiceConfig config)
    {
        var known = Known();
        var hosts = Hosts(config);
        if (hosts.Count == 0 || !IPAddress.TryParse(Lookup(config)?["server"]?.Str, out var dns)) return ([], true);
        var names = known.Where(k => hosts.Contains(k.Key)).ToDictionary();
        var found = new Dictionary<string, string[]>();
        Wall.OpenNames(dns);
        try
        {
            foreach (var (host, answer) in await Task.WhenAll(hosts.Select(async h => (h, await Ask(h, dns).ConfigureAwait(false)))).ConfigureAwait(false))
                if (answer.Length > 0) found[host] = answer;
        }
        finally { Wall.CloseNames(); }
        foreach (var (host, answer) in found) names[host] = Keep(names.GetValueOrDefault(host), answer);
        AtomicFile.Write(Store, JsonSerializer.SerializeToUtf8Bytes(names));
        return (names, found.Count == hosts.Count);
    }

    /// <summary>A name with many addresses gives other ones every time. While an old one is still among them, nothing has moved.</summary>
    internal static string[] Keep(string[]? old, string[] fresh) => old is not null && old.Intersect(fresh).Any() ? old : fresh;

    public static bool Same(Dictionary<string, string[]> a, Dictionary<string, string[]> b) =>
        a.Count == b.Count && a.All(x => b.TryGetValue(x.Key, out var y) && x.Value.SequenceEqual(y));

    /// <summary>The config with the answers in it. A name without an answer leaves the lookup to sing-box, as before.</summary>
    public static ServiceConfig Pin(ServiceConfig config, IReadOnlyDictionary<string, string[]> names)
    {
        var hosts = Hosts(config);
        if (hosts.Count == 0 || Lookup(config) is null || !hosts.Any(names.ContainsKey)) return config;
        const string pinned = "dns-pinned";
        var box = config.SingBox;
        var known = JsonValue.Strings(hosts.Where(names.ContainsKey));
        var dns = box["dns"]!;
        JsonValue Resolver(JsonValue o) => o["server"]?.Str is { } s && names.ContainsKey(s.ToLowerInvariant()) && o["domain_resolver"]?.Str == LookupTag ? o.With("domain_resolver", pinned) : o;
        box = box
            .With("dns", dns
                .With("servers", dns["servers"]!.Items!.Append(JsonValue.Obj(("type", "hosts"), ("tag", pinned),
                    ("predefined", JsonValue.Obj([.. hosts.Where(names.ContainsKey).Select(h => (h, (JsonValue?)JsonValue.Strings(names[h])))])))).ToArray()))
            .With("outbounds", (box["outbounds"]?.Items ?? []).Select(Resolver).ToArray());
        // Xray hands its servers over by name; sing-box would look them up with its general direct server.
        if (config.Xray is not null && box["route"] is { } route)
            box = box.With("route", route.With("rules", (route["rules"]?.Items ?? []).Prepend(JsonValue.Obj(
                ("inbound", JsonValue.Strings([XrayBridge.InboundTag])), ("domain", known), ("action", "resolve"), ("server", pinned))).ToArray()));
        return config with { SingBox = box };
    }

    // MARK: one question to a DNS server, past the tunnel

    static async Task<string[]> Ask(string host, IPAddress dns)
    {
        if (Question(host) is not { } question) return [];
        var cards = NetworkInterface.GetAllNetworkInterfaces().Where(n => n.OperationalStatus == OperationalStatus.Up)
            .Select(n => (n, p: n.GetIPProperties())).Where(x => x.p.GatewayAddresses.Any(g => g.Address.AddressFamily == AddressFamily.InterNetwork && !g.Address.Equals(IPAddress.Any)))
            .Select(x => (Address: x.p.UnicastAddresses.FirstOrDefault(a => a.Address.AddressFamily == AddressFamily.InterNetwork)?.Address, x.p.GetIPv4Properties()?.Index, Card: x.n.Name))
            .Where(c => c.Address is not null && c.Index is not null).ToList();
        for (var tries = 0; tries < 2; tries++)
        {
            var answers = await Task.WhenAll(cards.Select(async c =>
            {
                try
                {
                    using var s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
                    s.Bind(new IPEndPoint(c.Address!, 0));
#if LINUX
                    s.SetRawSocketOption(1 /* SOL_SOCKET */, 25 /* SO_BINDTODEVICE */, Encoding.ASCII.GetBytes(c.Card + "\0"));
#else
                    s.SetSocketOption(SocketOptionLevel.IP, (SocketOptionName)31 /* IP_UNICAST_IF */, IPAddress.HostToNetworkOrder(c.Index!.Value));
#endif
                    using var limit = new CancellationTokenSource(2000);
                    await s.ConnectAsync(new IPEndPoint(dns, 53), limit.Token).ConfigureAwait(false);
                    await s.SendAsync(question, limit.Token).ConfigureAwait(false);
                    var buffer = new byte[1500];
                    var length = await s.ReceiveAsync(buffer, limit.Token).ConfigureAwait(false);
                    return Answers(question, buffer.AsSpan(0, length));
                }
                catch (Exception e) when (e is SocketException or OperationCanceledException) { return []; }
            })).ConfigureAwait(false);
            if (answers.FirstOrDefault(a => a.Length > 0) is { } good) return good;
        }
        return [];
    }

    internal static byte[]? Question(string host)
    {
        try { host = new System.Globalization.IdnMapping().GetAscii(host.TrimEnd('.')); } catch (ArgumentException) { return null; }
        if (host.Length is 0 or > 253) return null;
        var id = Random.Shared.Next(65536);
        var q = new List<byte> { (byte)(id >> 8), (byte)id, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0 };
        foreach (var part in host.Split('.')) { q.Add((byte)part.Length); q.AddRange(Encoding.ASCII.GetBytes(part)); }
        q.AddRange([0, 0, 1, 0, 1]);
        return [.. q];
    }

    /// <summary>The IPv4 addresses of an answer to this very question.</summary>
    internal static string[] Answers(byte[] question, ReadOnlySpan<byte> a)
    {
        var result = new List<string>();
        if (a.Length < question.Length || a[0] != question[0] || a[1] != question[1] || (a[2] & 0x80) == 0 || (a[3] & 0x0f) != 0) return [];
        var at = question.Length;
        for (var left = BinaryPrimitives.ReadUInt16BigEndian(a[6..]); left > 0; left--)
        {
            while (at < a.Length && a[at] != 0 && a[at] < 0xc0) at += a[at] + 1;
            if (at >= a.Length) break;
            at += a[at] == 0 ? 1 : 2;
            if (at + 10 > a.Length) break;
            var type = BinaryPrimitives.ReadUInt16BigEndian(a[at..]);
            var size = BinaryPrimitives.ReadUInt16BigEndian(a[(at + 8)..]);
            at += 10;
            if (at + size > a.Length) break;
            if (type == 1 && size == 4) result.Add(new IPAddress(a.Slice(at, 4)).ToString());
            at += size;
        }
        return [.. result.Where(x => x != "0.0.0.0" && !x.StartsWith("127.", StringComparison.Ordinal)).Distinct()];
    }
}
