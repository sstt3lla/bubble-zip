using System.Text.Json;
using System.Text.Json.Serialization;

namespace BubbleZip.Core;

/// <summary>Non-secret data in `%AppData%\Bubble Zip\state.json` (`~/.config/bubble-zip` on Linux), outside the program's folder, so updates keep it.</summary>
public sealed class DataStore(string directory)
{
    public static readonly JsonSerializerOptions Options = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
    };

    public string Folder { get; } = directory;
    public string FilePath => Path.Combine(Folder, "state.json");
    public string SecretsPath => Path.Combine(Folder, "secrets.dat");

    public static string DefaultDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), Os.IsLinux ? "bubble-zip" : "Bubble Zip");
    /// <summary>`--sandbox` keeps its own data next to the real ones.</summary>
    public static string SandboxDirectory => DefaultDirectory + (Os.IsLinux ? "-sandbox" : " Sandbox");

    /// <summary>Null when there is no document yet; throws JsonException when it is damaged.</summary>
    public AppData? Load() => File.Exists(FilePath) ? JsonSerializer.Deserialize<AppData>(File.ReadAllBytes(FilePath), Options) : null;

    public void Save(AppData data) => AtomicFile.Write(FilePath, JsonSerializer.SerializeToUtf8Bytes(data, Options));

    public static AppData Copy(AppData data) =>
        JsonSerializer.Deserialize<AppData>(JsonSerializer.SerializeToUtf8Bytes(data, Options), Options)!;

    /// <summary>Moves a damaged document aside so the app can start clean.</summary>
    public void QuarantineDamagedFile()
    {
        try { File.Move(FilePath, Path.Combine(Folder, $"state.damaged-{DateTimeOffset.Now.ToUnixTimeSeconds()}.json")); }
        catch (IOException) { }
    }
}

/// <summary>Keeps the secret parts of proxies (address, user name) out of state.json: they go to the
/// secret store, and the file gets empty values. So no program that can read the user's files,
/// an AI agent included, learns them from disk.</summary>
public static class SecretFields
{
    static string Key(ProxyConnection p) => $"proxy-endpoint-{p.Id}";

    /// <summary>The document as it is written to disk. Secrets are saved on the way.</summary>
    public static AppData Strip(AppData data, ISecretStore secrets)
    {
        var copy = DataStore.Copy(data);
        foreach (var p in copy.Proxies.Where(p => p.Host.Length > 0))
        {
            secrets.Set(Key(p), JsonValue.Obj(("host", p.Host), ("username", p.Username)).ToJson());
            p.Host = "";
            p.Username = null;
        }
        return copy;
    }

    /// <summary>Fills the secret parts back in after loading.</summary>
    public static void Hydrate(AppData data, ISecretStore secrets)
    {
        foreach (var p in data.Proxies.Where(p => p.Host.Length == 0))
        {
            string? text;
            try { text = secrets.Get(Key(p)); } catch (CoreException) { return; }
            if (text is null || JsonValue.TryParse(text) is not { } e || e["host"]?.Str is not { } host) continue;
            p.Host = host;
            p.Username = e["username"]?.Str;
        }
    }

    /// <summary>Throws when a connection this mode uses has lost its saved part. A config
    /// built without it has an empty address and takes the internet down.</summary>
    public static void Check(AppData data, RoutingMode mode, ISecretStore secrets)
    {
        if (mode != RoutingMode.Vpn && data.ActiveProxy is { } p)
        {
            if (p.Host.Length == 0) { secrets.Get(Key(p)); throw new SecretMissingException(p.Name); }
            if (p.HasPassword && secrets.Get(p.SecretKey) is null) throw new SecretMissingException(p.Name);
        }
        if (mode != RoutingMode.Proxy && data.ActiveVpn is { SupportedServers.Count: > 0 } vpn && secrets.Get(vpn.OutboundsSecretKey) is null)
            throw new SecretMissingException(vpn.Name);
    }

    public static void Remove(ProxyConnection p, ISecretStore secrets)
    {
        secrets.Delete(Key(p));
        secrets.Delete(p.SecretKey);
    }
}
