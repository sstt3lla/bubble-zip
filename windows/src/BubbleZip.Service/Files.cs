using System.Security.AccessControl;
using System.Security.Principal;
using System.Text.Json;
using BubbleZip.Core;

namespace BubbleZip.Service;

/// <summary>The service's own folder. Only Windows and administrators can open it: the config in it
/// holds passwords, and the programs in it are the ones the wall lets out.</summary>
static class Files
{
    /// <summary>Where the app, this service and the engines are installed.</summary>
    public static readonly string App = AppContext.BaseDirectory.TrimEnd('\\', '/');
    public static readonly string Root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "BubbleZip", "service");
    public static string Bin => Path.Combine(Root, "bin");
    public static string Rules => Path.Combine(Root, "rules");
    public static string Work => Path.Combine(Root, "work");
    public static string Update => Path.Combine(Root, "update");
    public static string Config => Path.Combine(Root, "config.json");
    public static string State => Path.Combine(Root, "state.json");
    public static string Log => Path.Combine(Root, "sing-box.log");
    public static string SingBox => Path.Combine(Bin, "sing-box.exe");
    public static string Xray => Path.Combine(Bin, "xray.exe");
    public const string Installer = "update.exe";
    /// <summary>The folder of the old script install, next to ours.</summary>
    public static readonly string Kit = Path.Combine(Path.GetDirectoryName(Root)!, "singbox");

    static readonly SecurityIdentifier System = new(WellKnownSidType.LocalSystemSid, null);
    static readonly SecurityIdentifier Administrators = new(WellKnownSidType.BuiltinAdministratorsSid, null);

    /// <summary>Anyone may create folders in ProgramData, so one that is already there is taken over:
    /// its owner and rights are replaced, and a link in its place is refused.</summary>
    public static void Prepare()
    {
        var parent = Path.GetDirectoryName(Root)!;
        foreach (var dir in new[] { parent, Root })
        {
            var info = new DirectoryInfo(dir);
            if (info.Exists && info.LinkTarget is not null) throw new IOException($"{dir} is a link");
            if (!info.Exists) info.Create();
        }
        var security = new DirectorySecurity();
        security.SetOwner(Administrators);
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        foreach (var who in new[] { System, Administrators })
            security.AddAccessRule(new(who, FileSystemRights.FullControl, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
        new DirectoryInfo(Root).SetAccessControl(security);
        foreach (var dir in new[] { Bin, Rules, Work }) Directory.CreateDirectory(dir);
    }

    /// <summary>Copies the engines from the app when an update brought other ones.</summary>
    public static void RefreshEngines()
    {
        foreach (var target in new[] { SingBox, Xray })
        {
            var source = Path.Combine(App, "engines", Path.GetFileName(target));
            if (!File.Exists(source)) throw new CoreException(LF($"{Path.GetFileName(target)} is missing from the app. Install Bubble Zip again."));
            if (File.Exists(target) && UpdateSignature.Sha256(source) == UpdateSignature.Sha256(target)) continue;
            var fresh = target + ".new";
            File.Copy(source, fresh, true);
            File.Move(fresh, target, true);
        }
    }
}

/// <summary>What the service remembers between starts of Windows.</summary>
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
        catch (FileNotFoundException) { return new(); }
        // A damaged file must not open the wall: it is taken down only by the person.
        catch (JsonException) { return new() { Installed = File.Exists(Files.Config), On = File.Exists(Files.Config) }; }
    }

    public void Save() => AtomicFile.Write(Files.State, JsonSerializer.SerializeToUtf8Bytes(this));
}
