using System.Net;
using System.Net.Sockets;
using System.Text;
using BubbleZip.Core;

namespace BubbleZip.Service;

/// <summary>
/// The wall: a table of nftables that lets out only our own sing-box. It belongs to the kernel, not to this
/// process: it stays when sing-box, the service or the app dies. At the start of the computer
/// bubblezip-wall.service loads it from a file before the network comes up. The rules repeat those of Windows
/// (`Wall.Raise` there) in the same order of strength. UFW and other tables keep their own settings.
///
/// Allowed: the computer itself, the tunnel, the engines (they run in a group of their own that no other program can
/// get into), the exact address and port of your proxy and VPN servers, the local network (without the ports a router
/// could answer names or pages on) and DHCP. Everything else is closed, IPv4 and IPv6, in both directions, and so is
/// what containers and virtual machines send through this computer.
/// </summary>
static class Wall
{
    const string Table = "inet bubblezip";
    static readonly string[] Private4 = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10"];
    static readonly string[] Private6 = ["fe80::/10", "fc00::/7"];
    static readonly string[] Local4 = [.. Private4, "169.254.0.0/16", "224.0.0.0/4", "255.255.255.255/32"];
    static readonly string[] Local6 = [.. Private6, "ff00::/8"];
    static readonly ushort[] RouterPorts = [53, 80, 443, 853, 5351, 1900];

    static readonly Lock Gate = new();
    static (IPAddress Address, ushort Port)[] servers = [];
    static ulong? tunnel;
    static IPAddress? names;

    /// <summary>The whole table as nft reads it. It replaces the old one in one step: there is no moment without a wall.</summary>
    internal static string Text(uint group, IEnumerable<(IPAddress Address, ushort Port)> servers, ulong? tunnel = null, IPAddress? names = null)
    {
        static string Set(IEnumerable<string> v) => "{ " + string.Join(", ", v) + " }";
        var ports = Set(RouterPorts.Select(p => $"{p}"));
        var o = new StringBuilder();
        o.AppendLine($"table {Table}\ndelete table {Table}\ntable {Table} {{");

        o.AppendLine("\tchain going-out {\n\t\ttype filter hook output priority filter; policy drop;");
        o.AppendLine("\t\toifname \"lo\" accept comment \"this computer\"");
        o.AppendLine($"\t\tmeta skgid {group} accept comment \"engines\"");
        if (tunnel is { } t) o.AppendLine($"\t\toif {t} accept comment \"tunnel\"");
        if (names is not null) o.AppendLine($"\t\tip daddr {names} udp dport 53 accept comment \"names of the servers\"");
        foreach (var (address, port) in servers.Distinct())
            o.AppendLine($"\t\t{(address.AddressFamily == AddressFamily.InterNetworkV6 ? "ip6" : "ip")} daddr {address} meta l4proto {{ tcp, udp }} th dport {port} accept comment \"your server\"");
        o.AppendLine($"\t\tip daddr {Set(Private4)} meta l4proto {{ tcp, udp }} th dport {ports} drop comment \"router\"");
        o.AppendLine($"\t\tip6 daddr {Set(Private6)} meta l4proto {{ tcp, udp }} th dport {ports} drop comment \"router\"");
        o.AppendLine($"\t\tip daddr {Set(Local4)} accept comment \"local network\"");
        o.AppendLine($"\t\tip6 daddr {Set(Local6)} accept comment \"local network\"");
        o.AppendLine("\t\tudp sport 68 udp dport 67 accept comment \"dhcp\"");
        o.AppendLine("\t\tudp sport 546 udp dport 547 accept comment \"dhcp\"");
        o.AppendLine("\t}");

        o.AppendLine("\tchain coming-in {\n\t\ttype filter hook input priority filter; policy drop;");
        o.AppendLine("\t\tiifname \"lo\" accept");
        if (tunnel is { } u) o.AppendLine($"\t\tiif {u} accept");
        // Answers to what was let out above; going-out does not trust a connection for being old.
        o.AppendLine("\t\tct state established,related accept");
        o.AppendLine($"\t\tip saddr {Set(Local4)} accept");
        o.AppendLine($"\t\tip6 saddr {Set(Local6)} accept");
        o.AppendLine("\t\tudp sport 67 udp dport 68 accept");
        o.AppendLine("\t\tudp sport 547 udp dport 546 accept");
        o.AppendLine("\t}");

        o.AppendLine("\tchain going-through {\n\t\ttype filter hook forward priority filter; policy drop;");
        if (tunnel is { } v) o.AppendLine($"\t\toif {v} accept");
        o.AppendLine($"\t\tip daddr {Set(Local4)} accept");
        o.AppendLine($"\t\tip6 daddr {Set(Local6)} accept");
        o.AppendLine("\t}\n}");
        return o.ToString();
    }

    static (int Code, string Output, string Error) Nft(string what, string[] arguments, string? input = null)
    {
        var answer = Os.Run("nft", arguments, input) ?? Os.Run("/usr/sbin/nft", arguments, input)
            ?? throw new WallException(L("The system has no nftables, so the wall cannot be put up. Install it: sudo apt install nftables"));
        return what.Length == 0 || answer.Code == 0 ? answer : throw new WallException($"{what}: {answer.Error.Trim()}");
    }

    static void Load() => Nft("wall", ["-f", "-"], Text(Native.EngineGroup, servers, tunnel, names));

    /// <summary>Puts the wall up, or replaces the one that stands. What is open for the running tunnel stays open.</summary>
    public static void Raise(string singBoxPath, IEnumerable<(IPAddress Address, ushort Port)> servers)
    {
        lock (Gate)
        {
            Wall.servers = [.. servers];
            // First for the next start of the computer: a power cut in between must not open it.
            AtomicFile.Write(Files.Wall, Encoding.UTF8.GetBytes(Text(Native.EngineGroup, Wall.servers)));
            Load();
        }
    }

    /// <summary>Lets programs into the tunnel. The adapter is new at every start of sing-box, so the permission is too.</summary>
    public static void OpenTunnel(ulong index) { lock (Gate) { tunnel = index; Load(); } }

    public static void CloseTunnel()
    {
        lock (Gate)
        {
            tunnel = null;
            if (Stands()) Load(); // turned off meanwhile: nothing to close
        }
    }

    /// <summary>Lets one DNS server answer while the service looks up the names of the servers.</summary>
    public static void OpenNames(IPAddress dns)
    {
        if (dns.AddressFamily != AddressFamily.InterNetwork) return;
        lock (Gate) { names = dns; if (Stands()) Load(); }
    }

    public static void CloseNames() { lock (Gate) { names = null; if (Stands()) Load(); } }

    /// <summary>Takes the wall down, now and for the next start of the computer.</summary>
    public static void Remove()
    {
        lock (Gate)
        {
            if (File.Exists(Files.Wall)) File.Delete(Files.Wall);
            (servers, names) = ([], null);
            // Creating it first makes the removal succeed when there is none.
            Nft("wall", ["-f", "-"], $"table {Table}\ndelete table {Table}\n");
        }
    }

    static bool Stands() => Nft("", ["list", "chain", "inet", "bubblezip", "going-out"]) is { Code: 0 } a && a.Output.Contains("policy drop") && a.Output.Contains("skgid");

    /// <summary>Read from the kernel itself. Nothing is sent to the network to find out.</summary>
    public static bool Holds() { lock (Gate) return Stands(); }
}

sealed class WallException(string what) : Exception(what);
