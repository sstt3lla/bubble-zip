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
            BusyPorts = [(1088, "x", 7)], FirewallOpen = true,
        };
        var back = ServiceProtocol.UnpackFacts(ServiceProtocol.Pack(facts));
        Assert.Equal((1088, "x", 7), back.BusyPorts[0]);
        Assert.Equal("Happ", back.Programs[0].Autostart[0].Name);
        Assert.True(back.FirewallOpen);
    }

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
