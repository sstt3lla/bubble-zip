using System.Diagnostics;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.ServiceProcess;
using System.Xml.Linq;
using BubbleZip.Core;
using Microsoft.Win32;

namespace BubbleZip.Service;

/// <summary>One setting of another program or of Windows that the service changed, and what it was.
/// Kinds: `startup` (Where = hive|list), `service` (Before = how it started), `task`, `proxy` (Where = the person's SID).</summary>
sealed record Change(string Kind, string Where, string Name, string? Before);

/// <summary>Finds what would clash with Bubble Zip, turns it off and puts it back on removal.
/// Autostart is switched off the way Task Manager does it, so nothing of another program is deleted.</summary>
static class OtherPrograms
{
    const string CurrentVersion = @"Software\Microsoft\Windows\CurrentVersion";
    const string InternetSettings = CurrentVersion + @"\Internet Settings";
    const string FirewallPolicy = @"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy";

    static string System32(string file) => Path.Combine(Environment.SystemDirectory, file);

    internal static int Run(string file, params string[] arguments)
    {
        using var p = Process.Start(new ProcessStartInfo(System32(file), arguments) { UseShellExecute = false, CreateNoWindow = true })!;
        if (p.WaitForExit(30_000)) return p.ExitCode;
        p.Kill();
        return -1;
    }

    // MARK: looking

    public static List<SeenProcess> Processes() => Process.GetProcesses().Select(p =>
    {
        using (p) return new SeenProcess(p.Id, p.ProcessName, Native.ProcessPath(p.Id));
    }).ToList();

    static List<SeenService> Services() => ServiceController.GetServices().Select(s =>
    {
        using (s)
            try { return new SeenService(s.ServiceName, s.DisplayName, s.Status is not (ServiceControllerStatus.Stopped or ServiceControllerStatus.StopPending), s.StartType == ServiceStartMode.Automatic); }
            catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { return null; }
    }).OfType<SeenService>().ToList();

    static RegistryKey? Open(string hive, string path, bool writable = false) =>
        hive == "HKLM" ? Registry.LocalMachine.OpenSubKey(path, writable) : Registry.Users.OpenSubKey($@"{hive}\{path}", writable);

    static string Approved(string list) => $@"{CurrentVersion}\Explorer\StartupApproved\{list}";

    /// <summary>Task Manager's mark: an odd first byte means the entry is off.</summary>
    static bool IsOff(string hive, string list, string name)
    {
        using var key = Open(hive, Approved(list));
        return key?.GetValue(name) is byte[] { Length: > 0 } b && (b[0] & 1) == 1;
    }

    static List<SeenAutostart> Autostart(string? sid)
    {
        var seen = new List<SeenAutostart>();
        void RunKey(string hive, string path, string list)
        {
            using var key = Open(hive, path);
            foreach (var name in key?.GetValueNames() ?? [])
                if (key!.GetValue(name) is string command && !IsOff(hive, list, name)) seen.Add(new($"{hive}|{list}", name, command));
        }
        void Folder(string hive, string? path)
        {
            if (path is null || !Directory.Exists(path)) return;
            foreach (var file in Directory.GetFiles(path).Select(f => Path.GetFileName(f)))
                if (!IsOff(hive, "StartupFolder", file)) seen.Add(new($"{hive}|StartupFolder", file, Path.GetFileNameWithoutExtension(file)));
        }
        RunKey("HKLM", CurrentVersion + @"\Run", "Run");
        RunKey("HKLM", @"Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run", "Run32");
        Folder("HKLM", Environment.GetFolderPath(Environment.SpecialFolder.CommonStartup));
        if (sid is not null)
        {
            RunKey(sid, CurrentVersion + @"\Run", "Run");
            using var folders = Open(sid, CurrentVersion + @"\Explorer\Shell Folders");
            Folder(sid, folders?.GetValue("Startup") as string);
        }
        seen.AddRange(Tasks());
        return seen;
    }

    static IEnumerable<SeenAutostart> Tasks()
    {
        var root = System32("Tasks");
        var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true };
        foreach (var file in Directory.EnumerateFiles(root, "*", options))
        {
            var name = file[root.Length..];
            if (name.StartsWith(@"\Microsoft\", StringComparison.OrdinalIgnoreCase)) continue;
            SeenAutostart? task = null;
            try { task = ReadTask(name, XDocument.Load(file)); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Xml.XmlException) { }
            if (task is not null) yield return task;
        }
    }

    /// <summary>A scheduled task that starts a program with Windows or at sign-in; null for any other and for one that is off.</summary>
    internal static SeenAutostart? ReadTask(string name, XDocument xml)
    {
        var all = xml.Descendants().ToList();
        if (all.Any(e => e.Name.LocalName == "Enabled" && e.Parent?.Name.LocalName == "Settings" && e.Value.Trim() == "false")) return null;
        if (!all.Any(e => e.Name.LocalName is "LogonTrigger" or "BootTrigger")) return null;
        return all.FirstOrDefault(e => e.Name.LocalName == "Command") is { } command ? new("task", name, command.Value.Trim()) : null;
    }

    static string? SystemProxy(string? sid)
    {
        if (sid is null) return null;
        using var key = Open(sid, InternetSettings);
        if (key?.GetValue("ProxyEnable") is 1 && key.GetValue("ProxyServer") is string { Length: > 0 } server) return server;
        return key?.GetValue("AutoConfigURL") as string is { Length: > 0 } pac ? pac : null;
    }

    /// <summary>Windows Firewall lets in every connection from outside. The old scripts left it so.</summary>
    static bool FirewallIsOpen() => new[] { "StandardProfile", "PublicProfile" }.Any(profile =>
    {
        using var key = Registry.LocalMachine.OpenSubKey($@"{FirewallPolicy}\{profile}");
        return key?.GetValue("DefaultInboundAction") is 0;
    });

    static IEnumerable<NetworkInterface> Up() => NetworkInterface.GetAllNetworkInterfaces().Where(n =>
        n.OperationalStatus == OperationalStatus.Up && n.GetIPProperties().UnicastAddresses.Any(a => a.Address.AddressFamily == AddressFamily.InterNetwork));

    const string OldGuardTask = "ClaudeBubbleWall";
    static readonly string[] OldGuardGroups = ["ClaudeBubble", "ClaudeBubbleChildren"];

    /// <summary>One firewall rule as the registry keeps it: "v2.30|Action=Block|...|EmbedCtxt=group|".</summary>
    internal static bool IsOldGuardRule(string rule) => rule.Split('|').Any(part =>
        part.StartsWith("EmbedCtxt=", StringComparison.OrdinalIgnoreCase) && OldGuardGroups.Contains(part["EmbedCtxt=".Length..], StringComparer.OrdinalIgnoreCase));

    internal static bool OldGuardIsOn()
    {
        if (TaskIsOn(OldGuardTask)) return true;
        using var rules = Registry.LocalMachine.OpenSubKey($@"{FirewallPolicy}\FirewallRules");
        return rules?.GetValueNames().Any(n => rules.GetValue(n) is string rule && IsOldGuardRule(rule)) == true;
    }

    static bool KitTaskIsOn() => TaskIsOn(KitInstall.TaskName);

    static bool TaskIsOn(string name)
    {
        var file = Path.Combine(System32("Tasks"), name);
        try { return File.Exists(file) && ReadTask(name, XDocument.Load(file)) is not null; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Xml.XmlException) { return false; }
    }

    public static (CompatibilityFacts Facts, bool KitTask) Look(string? sid)
    {
        var processes = Processes();
        var services = Services();
        var tunnels = Up().Where(n => !n.Name.StartsWith("BubbleZip", StringComparison.Ordinal)
            && !$"{n.Name} {n.Description}".Contains("tailscale", StringComparison.OrdinalIgnoreCase)
            && new[] { "wintun", "wireguard", "tap-", "tunnel", "vpn", "sing-tun" }.Any(w => $"{n.Name} {n.Description}".Contains(w, StringComparison.OrdinalIgnoreCase)));
        var busy = new List<(int, string?, int?)>();
        foreach (var port in Ports)
            if (Native.ListenerPid(port) is { } pid)
            {
                var owner = processes.FirstOrDefault(p => p.Pid == pid);
                if (!IsOwn(owner?.Path)) busy.Add((port, owner?.Name, pid));
            }
        return (new()
        {
            SingBoxPids = processes.Where(p => VpnCatalog.IsSingBox(p.Name) && !IsOwn(p.Path)).Select(p => p.Pid).ToList(),
            SystemVpns = Up().Where(n => n.NetworkInterfaceType == NetworkInterfaceType.Ppp).Select(n => n.Name).ToList(),
            Programs = VpnCatalog.Programs(processes.Where(p => !IsOwn(p.Path)), services, Autostart(sid), Files.App),
            Tunnels = tunnels.Where(n => n.NetworkInterfaceType != NetworkInterfaceType.Ppp).Select(n => n.Name).ToList(),
            SystemProxy = SystemProxy(sid),
            BusyPorts = busy,
            FirewallOpen = FirewallIsOpen(),
            OldGuard = OldGuardIsOn(),
            Tailscale = processes.Any(p => p.Name.Contains("tailscale", StringComparison.OrdinalIgnoreCase)),
        }, KitTaskIsOn());
    }

    static readonly int[] Ports = [KitExporter.MixedPort, KitExporter.TestPort, KitExporter.ClashPort, KitExporter.ProbeProxyPort, KitExporter.ProbeVpnPort, KitExporter.CheckPort];

    static bool IsOwn(string? path) => path is not null && new[] { Files.App, Files.Root }.Any(d => path.StartsWith(d + "\\", StringComparison.OrdinalIgnoreCase));

    // MARK: turning off

    static void Kill(int pid)
    {
        try { using var p = Process.GetProcessById(pid); p.Kill(entireProcessTree: true); p.WaitForExit(5000); }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception or AggregateException) { }
    }

    /// <summary>Services first: many of them start the program's window again.</summary>
    public static void TurnOff(VpnProgram program, Action<Change> remember)
    {
        foreach (var name in program.Services)
        {
            using var key = Registry.LocalMachine.OpenSubKey($@"SYSTEM\CurrentControlSet\Services\{name}");
            if (key?.GetValue("Start") is 2)
            {
                remember(new("service", "", name, key.GetValue("DelayedAutostart") is 1 ? "delayed-auto" : "auto"));
                Run("sc.exe", "config", name, "start=", "demand");
            }
            try
            {
                using var s = new ServiceController(name);
                if (s.Status != ServiceControllerStatus.Stopped)
                {
                    s.Stop();
                    s.WaitForStatus(ServiceControllerStatus.Stopped, TimeSpan.FromSeconds(15));
                }
            }
            catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception or System.ServiceProcess.TimeoutException) { }
        }
        foreach (var entry in program.Autostart)
        {
            if (entry.Source == "task")
            {
                remember(new("task", "", entry.Name, null));
                Run("schtasks.exe", "/Change", "/TN", entry.Name, "/DISABLE");
                continue;
            }
            if (entry.Source.Split('|') is not [var hive, var list]) continue;
            using var key = CreateApproved(hive, list);
            remember(new("startup", entry.Source, entry.Name, key.GetValue(entry.Name) is byte[] b ? Convert.ToBase64String(b) : null));
            key.SetValue(entry.Name, (byte[])[3, 0, 0, 0, .. BitConverter.GetBytes(DateTime.UtcNow.ToFileTimeUtc())], RegistryValueKind.Binary);
        }
        // Again by name: a service may have started new ones.
        foreach (var p in Processes().Where(p => !IsOwn(p.Path) && VpnCatalog.Match(p.Name) == program.Name)) Kill(p.Pid);
    }

    static RegistryKey CreateApproved(string hive, string list) =>
        (hive == "HKLM" ? Registry.LocalMachine : Registry.Users).CreateSubKey(hive == "HKLM" ? Approved(list) : $@"{hive}\{Approved(list)}");

    public static void KillSingBox(IEnumerable<int> pids) { foreach (var pid in pids) Kill(pid); }

    public static void FreePort(int port)
    {
        if (Native.ListenerPid(port) is { } pid && !IsOwn(Native.ProcessPath(pid))) Kill(pid);
    }

    public static void TurnOffProxy(string sid, Action<Change> remember)
    {
        using var key = Open(sid, InternetSettings, writable: true);
        if (key is null) return;
        remember(new("proxy", sid, "", JsonValue.Obj(("on", key.GetValue("ProxyEnable") is 1), ("pac", key.GetValue("AutoConfigURL") as string)).ToJson()));
        key.SetValue("ProxyEnable", 0, RegistryValueKind.DWord);
        key.DeleteValue("AutoConfigURL", false);
    }

    /// <summary>What Windows has out of the box: closed from outside, open to the inside.</summary>
    public static void CloseFirewall() => Run("netsh.exe", "advfirewall", "set", "allprofiles", "firewallpolicy", "blockinbound,allowoutbound");

    /// <summary>Stops the old script install. Its files and addresses stay where they are.</summary>
    public static void TakeOverKit()
    {
        Run("schtasks.exe", "/Change", "/TN", KitInstall.TaskName, "/DISABLE");
        Run("schtasks.exe", "/End", "/TN", KitInstall.TaskName);
        KillSingBox(Processes().Where(p => VpnCatalog.IsSingBox(p.Name) && !IsOwn(p.Path)).Select(p => p.Pid));
        Run(@"WindowsPowerShell\v1.0\powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
            "Get-NetFirewallRule -Group bubblezip-singbox -ErrorAction SilentlyContinue | Remove-NetFirewallRule");
        Wall.RemoveKitWall();
        CloseFirewall();
    }

    /// <summary>The script goes first, otherwise it would put its rules back in two seconds.</summary>
    public static void RemoveOldGuard()
    {
        Run("schtasks.exe", "/Change", "/TN", OldGuardTask, "/DISABLE");
        Run("schtasks.exe", "/End", "/TN", OldGuardTask);
        Run(@"WindowsPowerShell\v1.0\powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
            $"Get-NetFirewallRule -Group {string.Join(',', OldGuardGroups)} -ErrorAction SilentlyContinue | Remove-NetFirewallRule");
    }

    // MARK: putting back

    public static void Restore(IEnumerable<Change> changes)
    {
        foreach (var c in changes.Reverse())
            try
            {
                switch (c.Kind)
                {
                    case "service": Run("sc.exe", "config", c.Name, "start=", c.Before!); break;
                    case "task": Run("schtasks.exe", "/Change", "/TN", c.Name, "/ENABLE"); break;
                    case "startup" when c.Where.Split('|') is [var hive, var list]:
                        using (var key = CreateApproved(hive, list))
                            if (c.Before is null) key.DeleteValue(c.Name, false);
                            else key.SetValue(c.Name, Convert.FromBase64String(c.Before), RegistryValueKind.Binary);
                        break;
                    case "proxy":
                        using (var key = Open(c.Where, InternetSettings, writable: true))
                        {
                            var before = JsonValue.Parse(c.Before!);
                            if (before["on"]?.Bool == true) key?.SetValue("ProxyEnable", 1, RegistryValueKind.DWord);
                            if (before["pac"]?.Str is { } pac) key?.SetValue("AutoConfigURL", pac);
                        }
                        break;
                }
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Security.SecurityException) { } // the rest must still be put back
    }
}
