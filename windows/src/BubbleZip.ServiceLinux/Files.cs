using BubbleZip.Core;

namespace BubbleZip.Service;

/// <summary>The service's own folder. Others may pass through it to the rule databases and no further:
/// the config and the log are for root only.</summary>
static class Files
{
    /// <summary>Where the package puts the app, this service and the engines. Only root can change it.</summary>
    public static readonly string App = AppContext.BaseDirectory.TrimEnd('/');
    public const string Root = "/var/lib/bubblezip";
    public static string Rules => Path.Combine(Root, "rules");
    public static string Work => Path.Combine(Root, "work");
    public static string Config => Path.Combine(Root, "config.json");
    public static string State => Path.Combine(Root, "state.json");
    public static string Log => Path.Combine(Root, "sing-box.log");
    /// <summary>The rules `bubblezip-wall.service` loads at the start of the PC. No file, no wall.</summary>
    public static string Wall => Path.Combine(Root, "wall.nft");
    public static string SingBox => Path.Combine(App, "engines", "sing-box");
    public static string Xray => Path.Combine(App, "engines", "xray");

    const UnixFileMode Mine = UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute;
    const UnixFileMode Pass = UnixFileMode.GroupExecute | UnixFileMode.OtherExecute;
    const UnixFileMode Look = UnixFileMode.GroupRead | UnixFileMode.OtherRead;

    public static void Prepare()
    {
        // The engines run as another user: they read the databases and keep their own small files in `work`.
        foreach (var (dir, mode) in new[] { (Root, Mine | Pass), (Rules, Mine | Pass | Look), (Work, Mine) })
        {
            Directory.CreateDirectory(dir);
            File.SetUnixFileMode(dir, mode);
        }
        var (uid, gid) = Native.EngineUser;
        if (Native.Run("chown", null, $"{uid}:{gid}", Work) is { Code: not 0 } bad) throw new IOException(bad.Error.Trim());
        if (!File.Exists(Log)) AtomicFile.Write(Log, []);
    }

    /// <summary>The engines are started right from the package: nobody but root can replace them there.</summary>
    public static void RefreshEngines()
    {
        foreach (var file in new[] { SingBox, Xray })
            if (!File.Exists(file)) throw new CoreException(LF($"{Path.GetFileName(file)} is missing from the app. Install Bubble Zip again."));
    }

    public static void LetEnginesRead(string path) => File.SetUnixFileMode(path, UnixFileMode.UserRead | UnixFileMode.UserWrite | Look);
}
