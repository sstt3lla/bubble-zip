using BubbleZip.Core;

namespace BubbleZip.Tests;

public class CompatibilityTests
{
    const string Own = @"C:\Program Files\Bubble Zip";

    [Theory]
    [InlineData("Happ.exe", "Happ")]
    [InlineData("nordvpn-service", "NordVPN")]
    [InlineData("AmneziaVPN-service.exe", "AmneziaVPN")]
    [InlineData("WireGuardTunnel$home", "WireGuard")]
    [InlineData("openvpn-gui.exe", "OpenVPN")]
    [InlineData("warp-svc", "Cloudflare WARP")]
    [InlineData("verge-mihomo.exe", "Clash Verge")]
    [InlineData("clash-verge-service", "Clash Verge")]
    [InlineData("HiddifyCli.exe", "Hiddify")]
    [InlineData("Surge.exe", "Surge")]
    [InlineData("tailscaled.exe", null)]
    [InlineData("BubbleZipService.exe", null)]
    [InlineData("WhatsApp.exe", null)]
    [InlineData("InsurgencySurge.exe", null)]
    [InlineData("outlook.exe", null)]
    [InlineData("svchost.exe", null)]
    public void KnownPrograms(string name, string? expected) => Assert.Equal(expected, VpnCatalog.Match(name));

    [Fact]
    public void ProgramPartsAreJoined()
    {
        var programs = VpnCatalog.Programs(
            [new(1, "NordVPN.exe"), new(2, "nordvpn-service.exe"), new(3, "xray.exe", @"c:\program files\bubble zip\xray.exe"), new(4, "chrome.exe")],
            [new("nordvpn-service", "NordVPN Service", true, true), new("OpenVPNService", "OpenVPN", false, false)],
            [new("HKCU Run", "Tray", "\"C:\\Program Files\\Happ\\Happ.exe\" --minimized")], Own);
        Assert.Equal(["Happ", "NordVPN"], programs.Select(p => p.Name));
        Assert.False(programs[0].IsRunning);
        Assert.Single(programs[0].Autostart);
        Assert.Equal([1, 2], programs[1].Pids);
        Assert.Equal(["nordvpn-service"], programs[1].Services);
        Assert.True(VpnCatalog.IsSingBox("sing-box.exe") && VpnCatalog.IsSingBox("sing-box") && !VpnCatalog.IsSingBox("singer"));
    }

    [Fact]
    public void KitConnectionsAreFoundAndNeverPrinted()
    {
        var files = new Dictionary<string, string>
        {
            ["socks-proxy-url.txt"] = "\uFEFF\r\nsocks5://u:hidden@192.0.2.1:1080\r\n",
            ["sing-box-proxies.json"] = """{"proxy-ru":{"enabled":true,"type":"socks","server":"192.0.2.2","server_port":1080,"username":"a@b","password":"p:w"},"proxy-alt":{"enabled":false}}""",
        };
        var kit = KitInstall.Find("/home", false, p => files.GetValueOrDefault(Path.GetFileName(p)))!;
        Assert.Equal("socks5://u:hidden@192.0.2.1:1080", kit.ProxyUrl);
        var draft = Assert.IsType<DetectedLink.Proxy>(LinkParser.Detect(kit.ExtraProxies.Single().Url)).Draft;
        Assert.Equal(("a@b", "p:w"), (draft.Username, draft.Password));
        Assert.DoesNotContain("hidden", kit.ToString());
        Assert.DoesNotContain("hidden", new FindingKind.Kit(kit).ToString());
        Assert.Null(KitInstall.Find("/home", false, _ => null));
    }

    [Fact]
    public void Report()
    {
        var list = CompatibilityReport.Findings(new()
        {
            Kit = new KitInstall(true, "x", null, []), SingBoxPids = [1], SystemVpns = ["Office"], Programs = [new("Happ") { IsRunning = true }],
            Tunnels = ["tun0"], SystemProxy = "127.0.0.1:7890", BusyPorts = [(1088, null, null)], Tailscale = true,
        });
        Assert.Equal(["kit", "nc-Office", "app-Happ", "proxy", "port-1088", "tailscale"], list.Select(f => f.Id));
        Assert.Null(list.Single(f => f.Id == "tailscale").FixTitle);
        // Leftover addresses without the task do not explain a running sing-box.
        var leftover = CompatibilityReport.Findings(new() { Kit = new KitInstall(false, "x", null, []), SingBoxPids = [1], Tunnels = ["tun0"] });
        Assert.Equal(["kit", "singbox", "tun-tun0"], leftover.Select(f => f.Id));
        Assert.Equal(["oldguard"], CompatibilityReport.Findings(new() { OldGuard = true }).Select(f => f.Id));
    }
}
