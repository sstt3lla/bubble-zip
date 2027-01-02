using System.Text;

namespace BubbleZip.Core;

/// <summary>Starter content. DefaultRuleSets is what a new user gets; Make builds the full demo
/// of the mockups and is used only by the sandbox and the tests.</summary>
public static class SampleData
{
    static readonly string[] WindowsTools =
    [
        "claude.exe", "ChatGPT.exe", "codex.exe", "Antigravity.exe", "language_server.exe", "OpenCode.exe", "opencode-cli.exe", "opencode-pty.exe",
        "curl.exe", "wget.exe", "python.exe", "pythonw.exe", "py.exe", "node.exe", "gh.exe", "git.exe",
        "git-remote-https.exe", "powershell.exe", "pwsh.exe", "bash.exe", "nslookup.exe", "ssh.exe", "scp.exe", "sftp.exe",
        "bun.exe", "deno.exe",
    ];
    static readonly string[] LinuxTools =
    [
        "claude", "claude-desktop", "^/.+/claude/versions/", "ChatGPT", "codex", "Antigravity", "language_server", "OpenCode", "opencode-cli", "opencode-pty",
        "curl", "wget", "python", "python3", "node", "gh", "git", "git-remote-http", "git-remote-https",
        "pwsh", "bash", "zsh", "dig", "nslookup", "ssh", "scp", "sftp", "bun", "deno",
    ];

    /// <summary>The Mac app's starter rules with the Windows names of the same programs.</summary>
    public static List<RuleSet> DefaultRuleSets() =>
    [
        new()
        {
            Name = "Messengers",
            Rules =
            [
                new() { Name = "Telegram", Kind = MatchKind.App, Values = OperatingSystem.IsLinux() ? ["Telegram", "telegram-desktop"] : ["Telegram.exe"], Route = RouteTarget.Vpn },
                new() { Name = "Telegram servers", Kind = MatchKind.Ip, Values = ["149.154.160.0/20", "91.108.0.0/16", "95.161.76.100/32", "194.221.250.50/32"], Route = RouteTarget.Vpn },
                new() { Name = "WhatsApp", Kind = MatchKind.Website, Values = ["whatsapp.com", "whatsapp.net"], Route = RouteTarget.Proxy },
            ],
        },
        new()
        {
            Name = "Work",
            Rules =
            [
                new() { Name = "SSH and Git (port 22)", Kind = MatchKind.Port, Values = ["22"], Route = RouteTarget.Vpn },
                new()
                {
                    Name = "AI apps and Terminal tools", Kind = MatchKind.App, Route = RouteTarget.Proxy,
                    Values =
                    [
                        .. OperatingSystem.IsLinux() ? LinuxTools : WindowsTools,
                    ],
                },
                new() { Name = "anthropic.com, openai.com", Kind = MatchKind.Website, Values = ["geosite:anthropic", "geosite:openai", "geosite:google-gemini"], Route = RouteTarget.Proxy },
                new() { Name = "youtube.com", Kind = MatchKind.Website, Values = ["youtube.com", "googlevideo.com", "ytimg.com"], Route = RouteTarget.Vpn, IsEnabled = false },
            ],
        },
        new()
        {
            Name = "Ads and trackers", IsEnabled = false,
            Remote = new() { Tags = ["geosite-category-ads-all"], SourceName = "sing-geosite", Route = RouteTarget.Block },
        },
    ];

    /// <summary>The demo from the mockups: four proxies, two subscriptions.</summary>
    public static AppData Make(ISecretStore secrets, DateTimeOffset? at = null)
    {
        var now = at ?? DateTimeOffset.Now;
        ProxyConnection main = new() { Name = "Main Proxy", Host = "185.143.0.12", Port = 1080, Username = "alex", HasPassword = true, Country = "France" };
        ProxyConnection backup = new() { Name = "Backup Proxy", Host = "91.204.13.7", Port = 1080, Username = "alex", HasPassword = true, Country = "Germany" };
        ProxyConnection work = new() { Name = "Work Proxy", Host = "45.77.200.31", Port = 1080, Country = "Finland" };
        ProxyConnection old = new() { Name = "Old Proxy", Host = "198.51.100.77", Port = 1080, IsEnabled = false };
        secrets.Set(main.SecretKey, "sandbox-password");
        secrets.Set(backup.SecretKey, "sandbox-password");

        VpnSubscription Subscription(string name, string body, string url, TimeSpan updated, string? selected = null)
        {
            var (servers, outbounds) = LinkParser.Servers(LinkParser.SubscriptionLinks(body));
            var s = new VpnSubscription
            {
                Name = name, Servers = servers, LastUpdated = now - updated,
                SelectedServer = servers.FirstOrDefault(v => v.Name == selected)?.Id,
            };
            secrets.Set(s.UrlSecretKey, url);
            secrets.Set(s.OutboundsSecretKey, JsonValue.Obj(outbounds).ToJson());
            return s;
        }
        var lumen = Subscription("Lumen VPN", LumenSubscription, "https://lumen.example/sub/sandbox-token", TimeSpan.FromMinutes(12));
        var second = Subscription("Backup VPN", BackupSubscription, "https://backup.example/sub/sandbox-token", TimeSpan.FromHours(3), "Poland 1");

        var sets = DefaultRuleSets();
        // In the demo "Russian sites" is a GitHub preset, as in the mockups.
        sets.Insert(2, new()
        {
            Name = "Russian sites", LastUpdated = now.AddHours(-5),
            Remote = new() { Tags = ["geosite-category-ru", "geoip-ru"], SourceName = "sing-geosite", Route = RouteTarget.Direct },
        });
        sets[3].LastUpdated = now.AddHours(-5);
        return new AppData
        {
            SetupCompleted = true, Mode = RoutingMode.Split, LastActiveMode = RoutingMode.Split,
            Proxies = [main, backup, work, old], Subscriptions = [lumen, second],
            ActiveProxyId = main.Id, ActiveVpnId = lumen.Id,
            Routing = new() { RuleSets = sets },
            Settings = new() { LastUpdateCheck = now.AddHours(-3) },
        };
    }

    // Fake subscriptions: made-up keys, documentation addresses.

    static string Vless(string name, string host, string transport = "tcp") =>
        $"vless://00000000-0000-4000-8000-000000000000@{host}:443?security=reality&sni=www.example.com&fp=chrome&pbk=SANDBOXpublicKEYsandboxPUBLICkeySANDBOXpk&sid=01&type={transport}&flow=xtls-rprx-vision#{Uri.EscapeDataString(name)}";

    internal static string LumenSubscription => Convert.ToBase64String(Encoding.UTF8.GetBytes(string.Join('\n',
        new[] { Vless("Netherlands 2", "203.0.113.2"), Vless("Netherlands 1", "203.0.113.1"), Vless("Germany 1", "203.0.113.11"), Vless("Finland 1", "203.0.113.21") }
            .Concat(new[] { "Sweden 1", "Sweden 2", "France 1", "France 2", "Spain 1", "Italy 1", "Austria 1", "Estonia 1", "Latvia 2" }
                .Select((n, i) => Vless(n, $"203.0.113.{100 + i}", "quic"))))));

    internal static string BackupSubscription => string.Join('\n',
        Vless("Poland 1", "198.51.100.1"), Vless("Poland 2", "198.51.100.2"), Vless("Latvia 1", "198.51.100.3"));
}
