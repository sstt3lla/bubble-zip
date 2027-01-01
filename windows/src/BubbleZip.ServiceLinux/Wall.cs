using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Text;
using BubbleZip.Core;

namespace BubbleZip.Service;

/// <summary>
/// The wall: a table of our own in nftables, the firewall of the kernel. It stays when sing-box, the service
/// or the app dies. At the start of the PC `bubblezip-wall.service` loads the same rules from a file before
/// the network comes up. The rules repeat those of Windows (`Wall.cs` there) and of the Mac. Tables of other
/// programs (ufw, Docker) are not touched: a packet has to pass all of them.
///
/// Allowed: the PC itself, the tunnel, our engines (they run as a user of their own), the exact address and
/// port of your proxy and VPN servers, the local network (without the ports a router could answer names or
/// pages on) and DHCP. Everything else is closed, IPv4 and IPv6, in both directions, and so is what
/// containers and virtual machines send through this PC.
///
/// A question for a DNS server outside the tunnel is refused, not dropped: the system asks the router for the
/// names of its network, and without an answer `sudo` and others wait for 10 seconds and more. The refusal
/// comes from the kernel to the program on this PC; nothing leaves it.
/// </summary>
static class Wall
{
    public const string Table = "inet bubblezip";
    /// <summary>Marks the connections of the engines, so that their last packets, sent after a program closed the socket, get out too.</summary>
    const string Mark = "0x425a5a50";

    const string Private4 = "10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10";
    const string Private6 = "fe80::/10, fc00::/7";
    const string Local4 = Private4 + ", 169.254.0.0/16, 224.0.0.0/4, 255.255.255.255";
    const string Local6 = Private6 + ", ff00::/8";
    const string RouterPorts = "53, 80, 443, 853, 5351, 1900";

    /// <summary>The whole wall as one transaction of nft: the old table goes and the new one comes in the same moment.</summary>
    internal static string Rules(uint engines, IEnumerable<(IPAddress Address, ushort Port)> servers)
    {
        var own = new StringBuilder();
        foreach (var (address, port) in servers.Distinct())
            own.Append(CultureInfo.InvariantCulture, $"    {(address.AddressFamily == AddressFamily.InterNetworkV6 ? "ip6" : "ip")} daddr {address} meta l4proto {{ tcp, udp }} th dport {port} accept\n");
        return $$"""
            table {{Table}} {
            }
            delete table {{Table}}
            table {{Table}} {
              chain names {
              }
              chain servers {
            {{own}}  }
              chain output {
                type filter hook output priority filter; policy drop;
                oifname "lo" accept
                oifname "{{Native.TunnelPrefix}}*" accept
                meta skuid {{engines}} ct mark set {{Mark}} accept
                ct mark {{Mark}} accept
                jump names
                jump servers
                udp dport { 53, 853 } reject
                tcp dport { 53, 853 } reject with tcp reset
                ip daddr { {{Private4}} } meta l4proto { tcp, udp } th dport { {{RouterPorts}} } drop
                ip6 daddr { {{Private6}} } meta l4proto { tcp, udp } th dport { {{RouterPorts}} } drop
                ip daddr { {{Local4}} } accept
                ip6 daddr { {{Local6}} } accept
                udp sport 68 udp dport 67 accept
                udp sport 546 udp dport 547 accept
                counter drop
              }
              chain input {
                type filter hook input priority filter; policy drop;
                iifname "lo" accept
                iifname "{{Native.TunnelPrefix}}*" accept
                ct state established,related accept
                ip saddr { {{Local4}} } accept
                ip6 saddr { {{Local6}} } accept
                udp sport 67 udp dport 68 accept
                udp sport 547 udp dport 546 accept
                counter drop
              }
              chain forward {
                type filter hook forward priority filter; policy drop;
                oifname "{{Native.TunnelPrefix}}*" accept
                iifname "{{Native.TunnelPrefix}}*" accept
                ip daddr { {{Local4}} } accept
                ip6 daddr { {{Local6}} } accept
                counter drop
              }
            }

            """;
    }

    // MARK: what the service calls

    /// <summary>Puts the wall up, or replaces the one that stands, in one step: there is no moment without it.</summary>
    public static void Raise(string singBoxPath, IEnumerable<(IPAddress Address, ushort Port)> servers)
    {
        var rules = Rules(Native.EngineUser.Uid, servers);
        // First on the disk: if the power goes now, the next start of the PC is closed already.
        AtomicFile.Write(Files.Wall, Encoding.UTF8.GetBytes(rules));
        Nft(rules);
    }

    /// <summary>The wall lets programs into every tunnel of ours by its name. What is left is to send the names of sites there.</summary>
    public static void OpenTunnel(ulong index) => Native.NamesThroughTunnel(index);

    public static void CloseTunnel() { } // the rules name the adapter, and it is gone

    /// <summary>Lets one DNS server answer while the service looks up the names of the servers.</summary>
    public static void OpenNames(IPAddress dns)
    {
        if (dns.AddressFamily != AddressFamily.InterNetwork) return;
        Nft($"flush chain {Table} names\nadd rule {Table} names meta skuid 0 ip daddr {dns} udp dport 53 accept\n");
    }

    public static void CloseNames() => Nft($"flush chain {Table} names\n");

    /// <summary>Takes the wall down, now and for the next start of the PC.</summary>
    public static void Remove()
    {
        if (File.Exists(Files.Wall)) File.Delete(Files.Wall);
        Nft($"table {Table} {{\n}}\ndelete table {Table}\n");
    }

    /// <summary>Read from the kernel itself: another program may have emptied the firewall.</summary>
    public static bool Holds()
    {
        var (code, text, _) = Native.Run("nft", null, "list", "table", "inet", "bubblezip");
        return code == 0 && new[] { "hook output", "hook input", "hook forward" }.All(text.Contains)
            && text.Split("policy drop").Length == 4 && text.Contains($"ct mark set {Mark}", StringComparison.Ordinal);
    }

    static void Nft(string rules)
    {
        var (code, _, error) = Native.Run("nft", rules, "-f", "-");
        if (code != 0) throw new WallException($"nft: {error.Trim()}");
    }
}

sealed class WallException(string what) : Exception(what);
