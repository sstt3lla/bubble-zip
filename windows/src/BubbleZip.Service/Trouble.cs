using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Xml.Linq;
using BubbleZip.Core;

namespace BubbleZip.Service;

/// <summary>Why protection did not turn on, in words the person can pass on: no addresses, names or passwords in them.</summary>
static partial class Trouble
{
    /// <summary>The proxy and VPN servers of a config: those written as addresses and those whose names have been looked up.</summary>
    public static List<(IPAddress Address, ushort Port)> Servers(ServiceConfig config, IReadOnlyDictionary<string, string[]>? names = null) => [.. Endpoints(config)
        .SelectMany(e => names is not null && names.TryGetValue(e.Host.ToLowerInvariant(), out var found) ? found.Select(a => (Host: a, e.Port)) : [e])
        .Where(e => IPAddress.TryParse(e.Host, out var a) && !IPAddress.IsLoopback(a) && !a.Equals(IPAddress.Any) && !a.Equals(IPAddress.IPv6Any))
        .Select(e => (IPAddress.Parse(e.Host), (ushort)e.Port)).Distinct()];

    internal static IEnumerable<(string Host, int Port)> Endpoints(ServiceConfig config)
    {
        foreach (var o in config.SingBox["outbounds"]?.Items ?? [])
            if (o["server"]?.Str is { } host && o["server_port"]?.Int is > 0 and <= 65535 and { } port) yield return (host, port);
        foreach (var o in config.Xray?["outbounds"]?.Items ?? [])
        {
            var settings = o["settings"];
            foreach (var s in settings?["vnext"]?.Items ?? settings?["servers"]?.Items ?? (settings is null ? [] : [settings]))
                if (s["address"]?.Str is { } host && s["port"]?.Int is > 0 and <= 65535 and { } port) yield return (host, port);
            var down = o["streamSettings"]?["xhttpSettings"]?["extra"]?["downloadSettings"];
            if (down?["address"]?.Str is { } other && down["port"]?.Int is > 0 and <= 65535 and { } p) yield return (other, p);
        }
    }

    /// <summary>The engines need these local ports. Checked before the wall goes up: a port Windows keeps for
    /// itself (Hyper-V, WSL, Docker) or another program holds must not cost the person the internet.</summary>
    public static async Task CheckPorts(ServiceConfig config)
    {
        var ports = (config.SingBox["inbounds"]?.Items ?? []).Select(i => i["listen_port"]?.Int)
            .Concat((config.Xray?["inbounds"]?.Items ?? []).Select(i => i["port"]?.Int)).OfType<int>().Distinct();
        foreach (var port in ports)
            for (var tries = 0; ; tries++)
            {
                try
                {
                    using var s = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp) { ExclusiveAddressUse = false }; // as the engines do
                    s.Bind(new IPEndPoint(IPAddress.Loopback, port));
                    break;
                }
                catch (SocketException) when (tries < 15) { await Task.Delay(200).ConfigureAwait(false); } // our own engine has just closed it
                catch (SocketException e)
                {
                    var owner = Native.ListenerPid(port) is { } pid ? Path.GetFileName(Native.ProcessPath(pid)) : null;
                    throw new CoreException(owner is not null ? LF($"Port {port} is busy: {owner} uses it. Quit that program and try again.")
                        : LF($"Windows does not give Bubble Zip port {port} ({e.SocketErrorCode}). Restart the PC and try again."));
                }
            }
    }

    /// <summary>The last complaint of the engines, and what the wall did not let through.</summary>
    public static string Explain(string[] log, ServiceConfig config)
    {
        var parts = new List<string>();
        if (Complaint(log, config) is { } line) parts.Add(line);
        try { parts.AddRange(Drops(config)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Xml.XmlException or System.ComponentModel.Win32Exception or WallException) { }
        return string.Join("\n", parts);
    }

    internal static string? Complaint(string[] log, ServiceConfig config)
    {
        var start = Array.FindLastIndex(log, l => l.EndsWith(Marker, StringComparison.Ordinal));
        var fresh = log[(start + 1)..];
        var line = fresh.LastOrDefault(l => l.Contains("FATAL")) ?? fresh.LastOrDefault(l => l.Contains("ERROR"))
            ?? fresh.LastOrDefault(l => l.Contains("[Error]")) ?? fresh.LastOrDefault(l => l.StartsWith("[Bubble Zip] sing-box", StringComparison.Ordinal));
        return line is null ? null : Hide(Prefix().Replace(line, ""), config);
    }

    public const string Marker = "[Bubble Zip] turning on";

    /// <summary>Without addresses, names of the servers and passwords.</summary>
    internal static string Hide(string text, ServiceConfig config)
    {
        foreach (var host in Endpoints(config).Select(e => e.Host).Where(h => h.Length > 0 && !IPAddress.TryParse(h, out _)).Distinct())
            text = text.Replace(host, "[server]", StringComparison.OrdinalIgnoreCase);
        text = V4().Replace(text, m => m.Value.StartsWith("127.", StringComparison.Ordinal) ? m.Value : "[address]");
        text = V6().Replace(text, "[address]");
        return text.Length > 300 ? text[..300] : text;
    }

    [GeneratedRegex(@"\b\d{1,3}(\.\d{1,3}){3}\b")] private static partial Regex V4();
    [GeneratedRegex(@"\b[0-9a-fA-F]{1,4}(:[0-9a-fA-F]{0,4}){2,7}")] private static partial Regex V6();
    [GeneratedRegex(@"^.*?(?=FATAL|ERROR|\[Error\])")] private static partial Regex Prefix();

    /// <summary>What Windows remembers of the last minutes: connections of the engines, or to the servers, that some filter dropped.</summary>
#if LINUX
    /// <summary>nftables only counts what it drops; whose it was it does not keep. But UFW may be told to close everything outgoing.</summary>
    static IEnumerable<string> Drops(ServiceConfig config) => OtherPrograms.UfwClosesOutgoing()
        ? [L("The firewall of the system (UFW) blocks outgoing connections. Allow them: sudo ufw default allow outgoing")] : [];
#else
    static IEnumerable<string> Drops(ServiceConfig config)
    {
        var file = Path.Combine(Files.Work, "events.xml");
        try
        {
            OtherPrograms.Run("netsh.exe", "wfp", "show", "netevents", $"file={file}", "timewindow=120");
            return File.Exists(file) ? ReadDrops(XDocument.Load(file), config, Wall.NameOf, Names.Known()) : [];
        }
        finally { File.Delete(file); }
    }
#endif

    internal static List<string> ReadDrops(XDocument events, ServiceConfig config, Func<ulong, string?> filterName, IReadOnlyDictionary<string, string[]>? names = null)
    {
        var servers = Servers(config, names).Select(s => s.Address.ToString()).ToHashSet();
        var found = new List<string>();
        foreach (var item in events.Descendants("item"))
        {
            if (item.Element("type")?.Value is not { } type || !type.EndsWith("CLASSIFY_DROP", StringComparison.Ordinal) || item.Element("header") is not { } header) continue;
            var program = "";
            try { program = Encoding.Unicode.GetString(Convert.FromHexString(header.Element("appId")?.Element("data")?.Value ?? "")).TrimEnd('\0'); }
            catch (FormatException) { }
            program = program[(program.LastIndexOf('\\') + 1)..].ToLowerInvariant();
            var toServer = servers.Contains(header.Element("remoteAddrV4")?.Value ?? "-") || servers.Contains(header.Element("remoteAddrV6")?.Value ?? "-");
            if (!toServer && program is not ("sing-box.exe" or "xray.exe")) continue;
            var filter = ulong.TryParse(item.Descendants("filterId").FirstOrDefault()?.Value, out var id) ? filterName(id) ?? $"{id}" : "?";
            found.Add(LF($"Blocked by “{filter}”: {(program.Length == 0 ? "System" : program)}, {(toServer ? L("your server") : L("another address"))}, port {header.Element("remotePort")?.Value ?? "?"}"));
        }
        return [.. found.GroupBy(x => x).OrderByDescending(g => g.Count()).Take(3).Select(g => $"{g.Key} ×{g.Count()}")];
    }
}
