using BubbleZip.Core;

namespace BubbleZip.Tests;

public class SandboxTests
{
    readonly MemorySecretStore secrets = new();
    readonly AppData data;
    readonly SandboxEngine engine = new(Directory.CreateTempSubdirectory("bz-sandbox-").FullName, TimeSpan.FromMilliseconds(4));

    public SandboxTests() => data = SampleData.Make(secrets);

    byte[] Config(RoutingMode mode = RoutingMode.Split, bool test = false) => new KitExporter(data, secrets, "c").BuildService(mode, "/r", test, _ => true).Encoded();

    [Fact]
    public async Task ProtectionGoesOnAndOff()
    {
        await engine.Install(Config());
        Assert.True(await engine.Snapshot() is { TurnedOn: true, Running: true, WallUp: true, WallMissing: false });
        Assert.NotNull(await engine.Traffic());
        Assert.NotEmpty(await engine.LiveConnections());
        engine.Mutate(w => w.WallUp = false);
        Assert.True((await engine.Snapshot()).WallMissing);
        await engine.RepairLeakProtection();
        Assert.True((await engine.Snapshot()).WallUp);
        await engine.Stop();
        Assert.True(await engine.Snapshot() is { TurnedOn: false, Running: false, WallUp: false });
        Assert.Null(await engine.Traffic());
    }

    /// <summary>A dead proxy never opens the wall by itself.</summary>
    [Fact]
    public async Task AFailedStartKeepsTheWall()
    {
        engine.Mutate(w => w.FailInstall = true);
        await Assert.ThrowsAsync<CoreException>(() => engine.Install(Config()));
        Assert.True((await engine.Snapshot()).WallUp);
    }

    [Fact]
    public async Task LatencyAndServersComeFromTheWorld()
    {
        await engine.Start(Config());
        Assert.Equal(46, await engine.Latency(KitExporter.ProxyTag));
        Assert.Contains("netherlands-2", await engine.CurrentServer(KitExporter.VpnFastestTag));
        var other = data.ActiveVpn!.SupportedServers.First(s => s.Name == "Netherlands 1").Id;
        await engine.SelectServer(other, KitExporter.VpnTag, true);
        Assert.Equal(210, await engine.Latency(KitExporter.VpnTag));
    }

    [Fact]
    public async Task ConflictsAreFoundAndFixed()
    {
        engine.Mutate(w => { w.VpnPrograms = ["Happ"]; w.SystemProxy = "127.0.0.1:7890"; w.KitInstalled = w.Tailscale = w.FirewallOpen = true; });
        foreach (var f in (await engine.InspectCompatibility()).Where(f => f.FixTitle is not null)) await engine.Fix(f);
        Assert.Equal("tailscale", Assert.Single(await engine.InspectCompatibility()).Id);
    }

    /// <summary>The whole IP score, from the fake services to the verdict.</summary>
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task ProbesAnswer(bool vpn)
    {
        await engine.Start(Config());
        var answer = await engine.Probe(IpPassport.SelfLookups[0], vpn ? RouteTarget.Vpn : RouteTarget.Proxy);
        Assert.StartsWith(vpn ? "45.140.12." : "185.143.0.", IpPassport.ExitIp(answer));
        await engine.Stop();
        await Assert.ThrowsAsync<HttpStatusException>(() => engine.Probe(IpPassport.SelfLookups[0], RouteTarget.Proxy));
    }

    [Fact]
    public async Task TheSafeTestReportsEachStep()
    {
        var steps = new List<TestStep>();
        Assert.True(await engine.RunSafeTest(Config(test: true), steps.Add));
        Assert.Equal(3, steps.Count(s => s.State == StepState.Passed));
        engine.Mutate(w => w.Latency["185.143.0.12"] = -1);
        Assert.False(await engine.RunSafeTest(Config(test: true), steps.Add));
    }

    [Fact]
    public async Task SubscriptionsAreReadable()
    {
        var (servers, _) = LinkParser.Servers(LinkParser.SubscriptionLinks(System.Text.Encoding.UTF8.GetString(await engine.Fetch("https://lumen.example/sub"))));
        Assert.Equal((4, 9), (servers.Count(s => s.IsSupported), servers.Count(s => !s.IsSupported)));
    }
}
