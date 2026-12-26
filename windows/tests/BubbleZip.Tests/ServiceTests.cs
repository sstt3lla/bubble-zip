using System.Text.RegularExpressions;
using System.Xml.Linq;
using BubbleZip.Core;
using BubbleZip.Service;

namespace BubbleZip.Tests;

public class ServiceTests
{
    readonly MemorySecretStore secrets = new();
    ServiceConfig Config(RoutingMode mode = RoutingMode.Split) => new KitExporter(SampleData.Make(secrets), secrets, "c").BuildService(mode, "/tmp/r", false, _ => true);

    // MARK: what the service agrees to run

    [Theory]
    [InlineData(RoutingMode.Split)]
    [InlineData(RoutingMode.Proxy)]
    [InlineData(RoutingMode.Vpn)]
    public void OwnConfigsPass(RoutingMode mode) => ConfigGuard.Check(Config(mode));

    [Theory]
    [InlineData("""{"log":{"output":"C:\\x"}}""")]
    [InlineData("""{"services":[]}""")]
    [InlineData("""{"inbounds":[{"type":"mixed","listen":"0.0.0.0"}]}""")]
    [InlineData("""{"inbounds":[{"type":"mixed"}]}""")]
    [InlineData("""{"outbounds":[{"tls":{"certificate_path":"C:\\x"}}]}""")]
    [InlineData("""{"experimental":{"clash_api":{"external_controller":"0.0.0.0:1"}}}""")]
    [InlineData("""{"experimental":{"clash_api":{"external_ui":"C:\\x"}}}""")]
    [InlineData("""{"experimental":{"cache_file":{"path":"C:\\x"}}}""")]
    public void FilesAndOpenDoorsAreRefused(string json) =>
        Assert.Throws<CoreException>(() => ConfigGuard.Check(new(JsonValue.Parse(json))));

    [Theory]
    [InlineData("""{"log":{"access":"C:\\x"}}""")]
    [InlineData("""{"log":{"error":"C:\\x"}}""")]
    [InlineData("""{"api":{}}""")]
    [InlineData("""{"outbounds":[{"streamSettings":{"tlsSettings":{"masterKeyLog":"C:\\x"}}}]}""")]
    public void XrayFilesAreRefused(string json) =>
        Assert.Throws<CoreException>(() => ConfigGuard.Check(new(JsonValue.Obj(), JsonValue.Parse(json))));

    [Fact]
    public void EveryStartHasItsOwnTunnelName()
    {
        var c = Engines.WithTunnelName(Config().SingBox, "BubbleZip 1a2b");
        Assert.Equal("BubbleZip 1a2b", c["inbounds"]!.Items!.Single(i => i["type"]?.Str == "tun")["interface_name"]?.Str);
        Assert.Equal(Config().SingBox["inbounds"]!.Items!.Count, c["inbounds"]!.Items!.Count);
    }

    // MARK: protocol

    [Fact]
    public async Task MessagesTravelWhole()
    {
        var s = new MemoryStream();
        await ServiceProtocol.Write(s, JsonValue.Obj(("op", "старт"), ("n", 5)));
        s.Position = 0;
        var back = await ServiceProtocol.Read(s);
        Assert.Equal("старт", back["op"]?.Str);
        await Assert.ThrowsAsync<InvalidDataException>(() => ServiceProtocol.Read(new MemoryStream([255, 255, 255, 255, 1])));
    }

    [Fact]
    public void FactsTravelWhole()
    {
        var facts = new CompatibilityFacts
        {
            Programs = [new VpnProgram("Happ") { Services = ["HappService"], Autostart = [new("HKLM|Run", "Happ", "happ.exe")] }],
            BusyPorts = [(1088, "x", 7)], FirewallOpen = true, OldGuard = true,
        };
        var back = ServiceProtocol.UnpackFacts(ServiceProtocol.Pack(facts));
        Assert.Equal((1088, "x", 7), back.BusyPorts[0]);
        Assert.Equal("Happ", back.Programs[0].Autostart[0].Name);
        Assert.True(back.FirewallOpen);
        Assert.True(back.OldGuard);
    }

    [Theory]
    [InlineData("v2.30|Action=Block|Active=TRUE|Dir=Out|RA4=192.0.2.1|Name=ClaudeBubble block 192.0.2.1|EmbedCtxt=ClaudeBubble|", true)]
    [InlineData("v2.30|Action=Block|Active=TRUE|Dir=Out|App=C:\\git.exe|EmbedCtxt=ClaudeBubbleChildren|", true)]
    [InlineData("v2.30|Action=Block|Active=TRUE|Dir=Out|Name=ClaudeBubble|", false)]
    [InlineData("v2.30|Action=Allow|Active=TRUE|Dir=In|Name=Claude|EmbedCtxt=ClaudeBubbleOther|", false)]
    public void OldGuardIsKnownByItsGroup(string rule, bool known) => Assert.Equal(known, OtherPrograms.IsOldGuardRule(rule));

    [Fact]
    public async Task TurningOffIsSeenByARunningStep()
    {
        var turn = new ServiceTurn();
        var entered = new TaskCompletionSource();
        var slow = turn.Take(false, async () => { entered.SetResult(); while (!turn.OffIsWaiting) await Task.Delay(5); return 1; });
        await entered.Task;
        Assert.Equal(2, await turn.Take(true, () => Task.FromResult(2)).WaitAsync(TimeSpan.FromSeconds(5)));
        Assert.Equal(1, await slow);
        Assert.False(turn.OffIsWaiting);
    }

    // MARK: scheduled tasks of other programs

    [Theory]
    [InlineData("<Triggers><LogonTrigger><Enabled>true</Enabled></LogonTrigger></Triggers><Settings><Enabled>true</Enabled></Settings>", true)]
    [InlineData("<Triggers><BootTrigger/></Triggers><Settings/>", true)]
    [InlineData("<Triggers><LogonTrigger/></Triggers><Settings><Enabled>false</Enabled></Settings>", false)]
    [InlineData("<Triggers><CalendarTrigger/></Triggers><Settings/>", false)]
    public void TasksThatStartWithWindows(string body, bool counts)
    {
        var xml = XDocument.Parse($"<Task xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\">{body}<Actions><Exec><Command>C:\\v\\Vpn.exe</Command></Exec></Actions></Task>");
        Assert.Equal(counts ? @"C:\v\Vpn.exe" : null, OtherPrograms.ReadTask(@"\V", xml)?.Command);
    }

    // MARK: why protection did not turn on

    static ServiceConfig WithServers() => new(
        JsonValue.Obj(
            ("inbounds", JsonValue.Arr(JsonValue.Obj(("type", "mixed"), ("listen_port", 0)))),
            ("outbounds", JsonValue.Arr(
                JsonValue.Obj(("type", "socks"), ("server", "198.51.100.7"), ("server_port", 1080)),
                JsonValue.Obj(("type", "vless"), ("server", "127.0.0.1"), ("server_port", 19200)),
                JsonValue.Obj(("type", "trojan"), ("server", "vpn.example.com"), ("server_port", 443)),
                JsonValue.Obj(("type", "direct"))))),
        JsonValue.Obj(("outbounds", JsonValue.Arr(JsonValue.Obj(("settings", JsonValue.Obj(("vnext", JsonValue.Arr(
            JsonValue.Obj(("address", "2001:db8::5"), ("port", 8443)))))))))));

    [Fact]
    public void TheWallOpensTheServersAddressesOnly() =>
        Assert.Equal([("198.51.100.7", 1080), ("2001:db8::5", 8443)], Trouble.Servers(WithServers()).Select(s => (s.Address.ToString(), (int)s.Port)));

    [Fact]
    public void AServerWrittenByNameGetsItsAddress()
    {
        var names = new Dictionary<string, string[]> { ["vpn.example.com"] = ["203.0.113.4", "203.0.113.5"] };
        Assert.Equal(["198.51.100.7:1080", "203.0.113.4:443", "203.0.113.5:443", "2001:db8::5:8443"], Trouble.Servers(WithServers(), names).Select(s => $"{s.Address}:{s.Port}"));

        var secrets = new MemorySecretStore();
        var (servers, outbounds) = LinkParser.Servers([
            "vless://0b9e4d5c-6f1a-4c55-9d1e-2f3a4b5c6d7e@a.example.com:8443?type=xhttp&security=none&path=%2Fup#A",
            "vless://0b9e4d5c-6f1a-4c55-9d1e-2f3a4b5c6d7e@b.example.com:443?type=tcp&security=none#B",
            "vless://0b9e4d5c-6f1a-4c55-9d1e-2f3a4b5c6d7e@lost.example.com:443?type=tcp&security=none#C"]);
        var vpn = new VpnSubscription { Name = "x", Servers = servers };
        secrets.Set(vpn.OutboundsSecretKey, JsonValue.Obj(outbounds).ToJson());
        var config = new KitExporter(new() { Subscriptions = [vpn], ActiveVpnId = vpn.Id }, secrets, "c").BuildService(RoutingMode.Vpn, "/tmp/r", false, _ => true);
        Assert.Same(config, Names.Pin(config, new Dictionary<string, string[]>()));
        var pinned = Names.Pin(config, new Dictionary<string, string[]> { ["a.example.com"] = ["203.0.113.1"], ["b.example.com"] = ["203.0.113.2"] });
        string? Resolver(string host) => pinned.SingBox["outbounds"]!.Items!.First(o => o["server"]?.Str == host)["domain_resolver"]?.Str;
        Assert.Equal(("dns-pinned", "dns-server"), (Resolver("b.example.com"), Resolver("lost.example.com")));
        var first = pinned.SingBox["route"]!["rules"]!.Items![0];
        Assert.Equal(("resolve", "dns-pinned"), (first["action"]?.Str, first["server"]?.Str));
        if (Environment.GetEnvironmentVariable("BZ_DUMP_CONFIGS") is { Length: > 0 } dir) File.WriteAllBytes(Path.Combine(dir, "pinned.json"), pinned.SingBox.Encode());
    }

    [Fact]
    public void ReadsADnsAnswer()
    {
        var q = Names.Question("vpn.example.com")!;
        byte[] head = [q[0], q[1], 0x81, 0x80, 0, 1, 0, 2, 0, 0, 0, 0];
        byte[] alias = [0xc0, 12, 0, 5, 0, 1, 0, 0, 0, 60, 0, 4, 1, (byte)'x', 0xc0, 12];
        byte[] address = [0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 203, 0, 113, 9];
        byte[] answer = [.. head, .. q[12..], .. alias, .. address];
        Assert.Equal(["203.0.113.9"], Names.Answers(q, answer));
        for (var cut = 0; cut < answer.Length; cut++) Assert.Empty(Names.Answers(q, answer.AsSpan(0, cut)));
        answer[0] ^= 1;
        Assert.Empty(Names.Answers(q, answer));
        Assert.Null(Names.Question(""));
        Assert.Null(Names.Question("a..b"));
    }

    [Fact]
    public void AServerMovedOnlyWhenNoOldAddressIsLeft()
    {
        Assert.Equal(["1", "2"], Names.Keep(["1", "2"], ["2", "3"]));
        Assert.Equal(["3"], Names.Keep(["1", "2"], ["3"]));
        Assert.Equal(["3"], Names.Keep(null, ["3"]));
    }

    [Fact]
    public void TheReasonHasNoAddresses()
    {
        string[] log =
        [
            "+0300 2026-12-26 20:00:00 ERROR [1 0ms] connection: old",
            Trouble.Marker,
            "+0300 2026-12-26 20:00:01 INFO [2 0ms] outbound/socks[isp-main]: outbound connection to www.gstatic.com:443",
            "+0300 2026-12-26 20:00:05 ERROR [2 5.0s] connection: dial tcp 198.51.100.7:1080: i/o timeout, vpn.example.com, 2001:db8::5, 127.0.0.1:1090",
        ];
        Assert.StartsWith("ERROR [2 5.0s] connection: dial tcp [address]:1080: i/o timeout, [server], [address], 127.0.0.1:1090", Trouble.Complaint(log, WithServers()));
        Assert.Null(Trouble.Complaint(log[..2], WithServers()));
    }

    [Fact]
    public void WhatTheWallDropped()
    {
        static string Item(string app, string address, int port, string type = "FWPM_NET_EVENT_TYPE_CLASSIFY_DROP") =>
            $"<item><header><remoteAddrV4>{address}</remoteAddrV4><remotePort>{port}</remotePort><appId><data>{Convert.ToHexString(System.Text.Encoding.Unicode.GetBytes(app + "\0"))}</data></appId></header><type>{type}</type><classifyDrop><filterId>77</filterId></classifyDrop></item>";
        var xml = XDocument.Parse("<wfpdiag><netEvents>" + Item("System", "198.51.100.7", 1080) + Item("System", "198.51.100.7", 1080)
            + Item(@"\device\harddiskvolume3\x\sing-box.exe", "203.0.113.9", 53) + Item(@"\device\chrome.exe", "203.0.113.9", 443)
            + Item("System", "198.51.100.7", 1080, "FWPM_NET_EVENT_TYPE_CLASSIFY_ALLOW") + "</netEvents></wfpdiag>");
        var found = Trouble.ReadDrops(xml, WithServers(), id => $"filter {id}");
        Assert.Equal(2, found.Count);
        Assert.Contains("filter 77", found[0]);
        Assert.Contains("system", found[0]);
        Assert.EndsWith("1080 ×2", found[0]);
        Assert.Contains("sing-box.exe", found[1]);
        Assert.DoesNotContain("203.0.113.9", string.Join(' ', found));
    }

    [Fact]
    public async Task ABusyPortIsNamed()
    {
        using var taken = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0);
        taken.Start();
        var port = ((System.Net.IPEndPoint)taken.LocalEndpoint).Port;
        var config = new ServiceConfig(JsonValue.Obj(("inbounds", JsonValue.Arr(JsonValue.Obj(("listen_port", port))))));
        if (!OperatingSystem.IsWindows()) return; // the owner of a port is asked from Windows
        Assert.Contains($"{port}", (await Assert.ThrowsAsync<CoreException>(() => Trouble.CheckPorts(config))).Message);
    }

    // MARK: the wall's numbers against the Windows SDK

    [Fact]
    public void WallNumbersMatchTheWindowsSdk()
    {
        const string kits = @"C:\Program Files (x86)\Windows Kits\10\Include";
        var headers = Directory.Exists(kits) ? Directory.GetFiles(kits, "fwpmu.h", SearchOption.AllDirectories) : [];
        if (headers.Length == 0)
        {
            Assert.NotEqual("1", Environment.GetEnvironmentVariable("BZ_REQUIRE_SDK"));
            return;
        }
        var text = File.ReadAllText(headers[^1]);
        var sdk = Regex.Matches(text, @"DEFINE_GUID\s*\(\s*(\w+)\s*,([^)]*)\)").ToDictionary(m => m.Groups[1].Value, m =>
        {
            var n = Regex.Matches(m.Groups[2].Value, "0x([0-9a-fA-F]+)").Select(x => Convert.ToUInt32(x.Groups[1].Value, 16)).ToArray();
            return n.Length != 11 ? Guid.Empty : new Guid(n[0], (ushort)n[1], (ushort)n[2], (byte)n[3], (byte)n[4], (byte)n[5], (byte)n[6], (byte)n[7], (byte)n[8], (byte)n[9], (byte)n[10]);
        });
        Assert.All(Wall.Known, k => Assert.Equal((k.Key, sdk.GetValueOrDefault(k.Key)), (k.Key, k.Value)));
    }
}
