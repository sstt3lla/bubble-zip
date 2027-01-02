using System.Globalization;
using System.Net.Http.Headers;

namespace BubbleZip.Core;

public sealed record TrafficSnapshot
{
    /// <summary>Bytes per outbound tag (`isp-main`, `vpn-auto`, `direct`) since the service started.</summary>
    public Dictionary<string, long> Bytes { get; init; } = [];
    /// <summary>Distinct app names per outbound.</summary>
    public Dictionary<string, SortedSet<string>> Apps { get; init; } = [];
}

/// <summary>One open connection as sing-box sees it. Rule is the one that matched, as sing-box names it;
/// Chain goes from the rule's outbound to the last hop.</summary>
public sealed record LiveConnection(string Process, string? ProcessPath, string Host, string? DestinationIp, int Port, string Network,
    string Rule, IReadOnlyList<string> Chain, long Upload, long Download, DateTimeOffset? Started);

/// <summary>sing-box's Clash-compatible API on 127.0.0.1 (enabled by the app's config):
/// live traffic, outbound delays and server switching without a restart.</summary>
public sealed class ClashApi : IDisposable
{
    readonly HttpClient http;
    readonly Func<string> secret;

    public ClashApi(string secret, int port = KitExporter.ClashPort) : this(() => secret, port) { }

    /// <summary>The password is asked for at every request: it may change while the app runs.</summary>
    public ClashApi(Func<string> secret, int port = KitExporter.ClashPort)
    {
        this.secret = secret;
        // Never through a proxy set in Windows.
        http = new(new SocketsHttpHandler { UseProxy = false }) { BaseAddress = new($"http://127.0.0.1:{port}"), Timeout = TimeSpan.FromSeconds(8) };
    }

    public void Dispose() => http.Dispose();

    async Task<JsonValue> Request(string path, HttpMethod? method = null, JsonValue? body = null)
    {
        using var request = new HttpRequestMessage(method ?? HttpMethod.Get, path);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", secret());
        if (body is not null)
        {
            request.Content = new ByteArrayContent(body.Encode(pretty: false));
            request.Content.Headers.ContentType = new("application/json");
        }
        using var response = await http.SendAsync(request).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode) throw new HttpStatusException((int)response.StatusCode);
        var data = await response.Content.ReadAsByteArrayAsync().ConfigureAwait(false);
        return data.Length == 0 ? JsonValue.Null : JsonValue.Parse(data);
    }

    /// <summary>The service may be off or restarting: then there is no answer, and that is not an error.</summary>
    async Task<JsonValue?> TryRequest(string path, HttpMethod? method = null)
    {
        try { return await Request(path, method).ConfigureAwait(false); }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException or HttpStatusException or System.Text.Json.JsonException) { return null; }
    }

    static string Escape(string s) => Uri.EscapeDataString(s);

    public async Task<int?> Delay(string tag, string url = "https://www.gstatic.com/generate_204", int timeoutMs = 5000) =>
        (await TryRequest($"/proxies/{Escape(tag)}/delay?url={Escape(url)}&timeout={timeoutMs}").ConfigureAwait(false))?["delay"]?.Int;

    public async Task<string?> Now(string group) => (await TryRequest($"/proxies/{Escape(group)}").ConfigureAwait(false))?["now"]?.Str;

    public Task Select(string server, string group) => Request($"/proxies/{Escape(group)}", HttpMethod.Put, JsonValue.Obj(("name", server)));

    /// <summary>Closes the open connections that go through the group; the programs open new ones.</summary>
    public async Task CloseConnections(string group)
    {
        var open = (await TryRequest("/connections").ConfigureAwait(false))?["connections"]?.Items ?? [];
        foreach (var id in ConnectionIds(group, open)) await TryRequest($"/connections/{Escape(id)}", HttpMethod.Delete).ConfigureAwait(false);
    }

    internal static List<string> ConnectionIds(string group, IEnumerable<JsonValue> connections) =>
        connections.Where(c => c["chains"]?.StringItems.Contains(group) == true).Select(c => c["id"]?.Str).OfType<string>().ToList();

    public async Task<List<LiveConnection>> Connections() =>
        ((await TryRequest("/connections").ConfigureAwait(false))?["connections"]?.Items ?? []).Select(Parse).ToList();

    internal static string FileName(string path) => path[(path.LastIndexOfAny(['\\', '/']) + 1)..];

    internal static LiveConnection Parse(JsonValue c)
    {
        var m = c["metadata"];
        var path = m?["processPath"]?.Str is { Length: > 0 } p ? p : null;
        var ip = m?["destinationIP"]?.Str;
        var rule = string.Join("=", new[] { c["rule"]?.Str, c["rulePayload"]?.Str }.Where(s => !string.IsNullOrEmpty(s)));
        return new(
            path is null ? m?["process"]?.Str ?? "unknown" : FileName(path), path,
            m?["host"]?.Str is { Length: > 0 } host ? host : ip ?? "", ip,
            int.TryParse(m?["destinationPort"]?.Str, out var port) ? port : m?["destinationPort"]?.Int ?? 0,
            m?["network"]?.Str ?? "tcp",
            rule.Length == 0 ? "final" : rule,
            (c["chains"]?.StringItems ?? []).AsEnumerable().Reverse().ToList(),
            (long)(c["upload"]?.Num ?? 0), (long)(c["download"]?.Num ?? 0),
            DateTimeOffset.TryParse(c["start"]?.Str, CultureInfo.InvariantCulture, out var start) ? start : null);
    }

    /// <summary>Bytes per outbound since the service started; null when it does not answer.</summary>
    public async Task<TrafficSnapshot?> Traffic(TrafficMemory memory)
    {
        // The window asks from several places at once. One at a time, with the request: an older answer counted
        // after a newer one would add the same bytes twice, and two at once break the memory for good.
        await memory.Turn.WaitAsync().ConfigureAwait(false);
        try { return await TryRequest("/connections").ConfigureAwait(false) is { } v ? memory.Update(v["connections"]?.Items ?? []) : null; }
        finally { memory.Turn.Release(); }
    }
}

/// <summary>Counts bytes per first outbound of each chain. sing-box lists open connections only:
/// one that is gone from the list is added to the totals and forgotten.</summary>
public sealed class TrafficMemory
{
    Dictionary<string, (string Outbound, long Bytes)> open = [];
    readonly Dictionary<string, long> closed = [];
    readonly Dictionary<string, SortedSet<string>> apps = [];

    internal readonly SemaphoreSlim Turn = new(1, 1);
    internal int OpenCount => open.Count;

    public TrafficSnapshot Update(IEnumerable<JsonValue> connections)
    {
        var now = new Dictionary<string, (string Outbound, long Bytes)>();
        foreach (var c in connections)
        {
            if (c["id"]?.Str is not { } id) continue;
            // Chains run from the last hop to the rule's outbound: [server, vpn-fastest, vpn-auto].
            var outbound = c["chains"]?.StringItems.LastOrDefault() ?? "direct";
            var bytes = (long)((c["upload"]?.Num ?? 0) + (c["download"]?.Num ?? 0));
            now[id] = (outbound, Math.Max(bytes, open.GetValueOrDefault(id).Bytes));
            if (c["metadata"]?["processPath"]?.Str is { Length: > 0 } path)
            {
                if (!apps.TryGetValue(outbound, out var names)) apps[outbound] = names = new(StringComparer.OrdinalIgnoreCase);
                names.Add(ClashApi.FileName(path));
            }
        }
        foreach (var (id, e) in open)
            if (!now.ContainsKey(id)) closed[e.Outbound] = closed.GetValueOrDefault(e.Outbound) + e.Bytes;
        open = now;
        var total = new Dictionary<string, long>(closed);
        foreach (var e in open.Values) total[e.Outbound] = total.GetValueOrDefault(e.Outbound) + e.Bytes;
        return new() { Bytes = total, Apps = apps.ToDictionary(a => a.Key, a => new SortedSet<string>(a.Value, a.Value.Comparer)) };
    }
}

/// <summary>Auto by IP score: the server with the highest score that answers.</summary>
public static class CleanestServer
{
    /// <summary>Score is null when not measured yet, or when the lookups gave none.</summary>
    public sealed record Candidate(string Id, int? Score, int? Latency = null, bool IsDown = false);

    /// <summary>A switch drops the VPN's connections, so the current server stays until another one is
    /// better by this much: one lookup that did not answer already costs a few points.</summary>
    public const int Margin = 10;

    /// <summary>Null while no server has a score: the fastest one is used until then. Among equals the quicker one wins.</summary>
    public static string? Pick(IEnumerable<Candidate> candidates, string? current)
    {
        var usable = candidates.Where(c => !c.IsDown && c.Score is not null).ToList();
        if (usable.Count == 0) return null;
        var top = usable.Max(c => c.Score!.Value);
        if (usable.FirstOrDefault(c => c.Id == current) is { } now && now.Score > top - Margin) return now.Id;
        return usable.Where(c => c.Score == top).MinBy(c => c.Latency ?? int.MaxValue)?.Id;
    }
}
