using System.Buffers.Binary;
using System.Text.Json;

namespace BubbleZip.Core;

/// <summary>
/// How the app talks to the service: one request and one answer per connection of a named pipe,
/// each a JSON object after its length. Requests: {op, lang, …}; answers: {error} or {…}.
/// </summary>
public static class ServiceProtocol
{
    public const string PipeName = "BubbleZip.Service";
    public const string ServiceName = "BubbleZip";
    /// <summary>Linux: the service's socket. Its folder belongs to root, so nobody else can take its place.</summary>
    public const string SocketPath = "/run/bubblezip/service.sock";
    public static readonly string AppFile = OperatingSystem.IsWindows() ? "BubbleZip.exe" : "BubbleZip";
    /// <summary>A config with every rule database fits many times over.</summary>
    const int Limit = 128 << 20;

    public static async Task Write(Stream stream, JsonValue message, CancellationToken ct = default)
    {
        var body = message.Encode(pretty: false);
        var frame = new byte[body.Length + 4];
        BinaryPrimitives.WriteInt32LittleEndian(frame, body.Length);
        body.CopyTo(frame, 4);
        await stream.WriteAsync(frame, ct).ConfigureAwait(false);
        await stream.FlushAsync(ct).ConfigureAwait(false);
    }

    public static async Task<JsonValue> Read(Stream stream, CancellationToken ct = default)
    {
        var head = new byte[4];
        await stream.ReadExactlyAsync(head, ct).ConfigureAwait(false);
        var length = BinaryPrimitives.ReadInt32LittleEndian(head);
        if (length is < 2 or > Limit) throw new InvalidDataException("bad message length");
        var body = new byte[length];
        await stream.ReadExactlyAsync(body, ct).ConfigureAwait(false);
        return JsonValue.Parse(body);
    }

    static readonly JsonSerializerOptions Options = new() { IncludeFields = true };
    public static string Pack(CompatibilityFacts facts) => JsonSerializer.Serialize(facts with { Kit = null }, Options);
    public static CompatibilityFacts UnpackFacts(string text) => JsonSerializer.Deserialize<CompatibilityFacts>(text, Options)!;
}

/// <summary>
/// The service runs the engines with full rights, so it takes only configs that cannot name a file
/// or open a door of their own: a program that got into the app must gain nothing by it.
/// </summary>
public static class ConfigGuard
{
    static readonly HashSet<string> SingBoxParts = ["log", "dns", "inbounds", "outbounds", "route", "experimental"];
    static readonly HashSet<string> XrayParts = ["log", "inbounds", "outbounds", "routing"];
    /// <summary>`access` is Xray's log file, `output` is sing-box's; masterKeyLog is written by TLS.</summary>
    static readonly HashSet<string> Files = new(StringComparer.OrdinalIgnoreCase)
    {
        "output", "error", "masterKeyLog", "certificateFile", "keyFile", "echServerKeys", "external_ui", "external_ui_download_url",
        "cache_file", "v2ray_api", "debug", "ssmgr", "script", "plugin", "plugin_opts", "executable_path", "data_directory", "extra_args", "torrc",
    };

    public static void Check(ServiceConfig config)
    {
        Parts(config.SingBox, SingBoxParts);
        Walk(config.SingBox);
        foreach (var inbound in config.SingBox["inbounds"]?.Items ?? [])
            if (inbound["type"]?.Str != "tun" && inbound["listen"]?.Str != "127.0.0.1") throw Bad("listen");
        if (config.SingBox["experimental"] is { } more)
        {
            Parts(more, ["clash_api"]);
            if (more["clash_api"]?["external_controller"]?.Str?.StartsWith("127.0.0.1:", StringComparison.Ordinal) == false) throw Bad("external_controller");
        }
        if (config.Xray is not { } xray) return;
        Parts(xray, XrayParts);
        Walk(xray);
        if (xray["log"]?["access"] is { } access && access.Str != "none") throw Bad("access");
        foreach (var inbound in xray["inbounds"]?.Items ?? [])
            if (inbound["listen"]?.Str != "127.0.0.1") throw Bad("listen");
    }

    static CoreException Bad(string field) => new(LF($"The service refused the settings: “{field}” is not allowed."));

    static void Parts(JsonValue v, HashSet<string> allowed)
    {
        foreach (var (name, _) in v.Fields ?? throw Bad("config"))
            if (!allowed.Contains(name)) throw Bad(name);
    }

    static readonly Dictionary<string, JsonValue> NoFields = [];

    static void Walk(JsonValue v)
    {
        foreach (var item in v.Items ?? []) Walk(item);
        foreach (var (name, value) in v.Fields ?? NoFields)
        {
            if (Files.Contains(name) || (name.EndsWith("_path", StringComparison.OrdinalIgnoreCase) && name != "process_path")) throw Bad(name);
            Walk(value);
        }
    }
}

/// <summary>Runs the service's steps one after another. Turning protection off never waits for
/// a check that is still polling: such a check looks at OffIsWaiting and gives up.</summary>
public sealed class ServiceTurn
{
    readonly SemaphoreSlim step = new(1);
    int waiting;

    public bool OffIsWaiting => Volatile.Read(ref waiting) > 0;

    public async Task<T> Take<T>(bool off, Func<Task<T>> body)
    {
        if (off) Interlocked.Increment(ref waiting);
        await step.WaitAsync().ConfigureAwait(false);
        if (off) Interlocked.Decrement(ref waiting);
        try { return await body().ConfigureAwait(false); }
        finally { step.Release(); }
    }
}
