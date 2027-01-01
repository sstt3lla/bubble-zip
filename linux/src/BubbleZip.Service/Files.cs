using System.Text.Json;
using BubbleZip.Core;

namespace BubbleZip.Service;

/// <summary>The service's own folder, closed to everyone but root: the config in it holds passwords.</summary>
static class Files
{
    /// <summary>Where the app, this service and the engines are installed. Only root can write there.</summary>
    public static readonly string App = AppContext.BaseDirectory.TrimEnd('/');
    /// <summary>The live check moves these two; an installed service always uses the real ones.</summary>
    public static string Root { get; internal set; } = "/var/lib/bubblezip";
    public static string Run { get; internal set; } = "/run/bubblezip";
    public static string Rules => Path.Combine(Root, "rules");
    public static string Work => Path.Combine(Root, "work");
    public static string Update => Path.Combine(Root, "update");
    public static string Config => Path.Combine(Root, "config.json");
    public static string State => Path.Combine(Root, "state.json");
    public static string Log => Path.Combine(Root, "sing-box.log");
    /// <summary>The wall as text: bubblezip-wall.service loads it at the start of the computer, before the network.</summary>
    public static string Wall => Path.Combine(Root, "wall.nft");
    public static string Socket => Path.Combine(Run, "service.sock");
    public const string Installer = "update.deb";
    // Used where they are installed: unlike on Windows, the folder of the app is as closed as this one.
    public static string SingBox => Path.Combine(App, "engines", "sing-box");
    public static string Xray => Path.Combine(App, "engines", "xray");

    public static void Prepare()
    {
        const UnixFileMode mine = UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute;
        const UnixFileMode open = mine | UnixFileMode.GroupRead | UnixFileMode.GroupExecute | UnixFileMode.OtherRead | UnixFileMode.OtherExecute;
        foreach (var dir in new[] { Root, Run })
            if (new DirectoryInfo(dir) is { Exists: true, LinkTarget: not null }) throw new IOException($"{dir} is a link");
        Directory.CreateDirectory(Root, mine);
        File.SetUnixFileMode(Root, mine);
        foreach (var dir in new[] { Rules, Work }) Directory.CreateDirectory(dir, mine);
        Directory.CreateDirectory(Run, open);
        File.SetUnixFileMode(Run, open);
    }

    public static void RefreshEngines()
    {
        foreach (var file in new[] { SingBox, Xray })
            if (!File.Exists(file)) throw new CoreException(LF($"{Path.GetFileName(file)} is missing from the app. Install Bubble Zip again."));
    }
}

/// <summary>What the service remembers between starts of the computer.</summary>
sealed class ServiceState
{
    /// <summary>Protection was set up at least once.</summary>
    public bool Installed { get; set; }
    /// <summary>The wall and the engines must be up, also right after a restart.</summary>
    public bool On { get; set; }
    /// <summary>Settings of other programs the service changed; removing Bubble Zip puts them back.</summary>
    public List<Change> Changes { get; set; } = [];
    /// <summary>Open the app again: an update closed it.</summary>
    public bool ReopenApp { get; set; }

    public static ServiceState Load()
    {
        try { return JsonSerializer.Deserialize<ServiceState>(File.ReadAllBytes(Files.State)) ?? new(); }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { return new(); }
        // A damaged file must not open the wall: it is taken down only by the person.
        catch (JsonException) { return new() { Installed = File.Exists(Files.Config), On = File.Exists(Files.Config) }; }
    }

    public void Save() => AtomicFile.Write(Files.State, JsonSerializer.SerializeToUtf8Bytes(this));
}
