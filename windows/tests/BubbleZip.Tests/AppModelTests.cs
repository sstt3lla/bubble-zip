using System.Collections.Concurrent;
using BubbleZip.App;
using BubbleZip.Core;

namespace BubbleZip.Tests;

/// <summary>The app's texts and the model are shared by the whole process, so these run on their own.</summary>
[CollectionDefinition("app", DisableParallelization = true)] public class AppCollection;

/// <summary>The app's model on the simulated PC of the sandbox, on one thread as in the window. Nothing real is touched.</summary>
[Collection("app")]
public class AppModelTests
{
    sealed class OneThread : SynchronizationContext
    {
        readonly BlockingCollection<(SendOrPostCallback, object?)> queue = [];
        public override void Post(SendOrPostCallback d, object? state) {
            try { queue.Add((d, state)); } catch (InvalidOperationException) { } // the test is over
        }

        public static void Run(Func<Task> body)
        {
            var (old, one) = (Current, new OneThread());
            SetSynchronizationContext(one);
            try
            {
                var task = body();
                task.ContinueWith(_ => one.queue.CompleteAdding(), TaskScheduler.Default);
                foreach (var (d, state) in one.queue.GetConsumingEnumerable()) d(state);
                task.GetAwaiter().GetResult();
            }
            finally { SetSynchronizationContext(old); }
        }
    }

    static void Check(string scenario, Func<AppModel, SandboxEngine, Task> body) => OneThread.Run(async () =>
    {
        var folder = Directory.CreateTempSubdirectory("bz-model-").FullName;
        var model = new AppModel(new() { Sandbox = true, DataFolder = folder, Scenario = scenario, Language = AppLanguage.En, EngineDelay = TimeSpan.FromMilliseconds(4) });
        var engine = (SandboxEngine)model.Engine;
        try
        {
            await model.Refresh();
            if (model.Snapshot.Installed && model.Data.Mode != RoutingMode.Off) await model.ApplyNow(startIfStopped: true);
            engine.Mutate(w => w.Actions = []);
            await body(model, engine);
        }
        finally { model.Shutdown(); await Task.Delay(30); Directory.Delete(folder, true); }
    });

    static async Task Until(Func<bool> done)
    {
        for (var i = 0; i < 150 && !done(); i++) await Task.Delay(20);
        Assert.True(done());
    }

    static int Did(SandboxEngine e, string what) => e.Load().Actions.Count(a => a.Contains(what));

    [Fact]
    public void ChoosingAServerRestartsNothing() => Check("vpn", async (m, e) =>
    {
        var vpn = m.Data.ActiveVpn!;
        var server = vpn.SupportedServers[1].Id;
        await m.SelectServer(server, false, vpn.Id);
        await Until(() => Did(e, "config applied") > 0);
        Assert.Equal(server, await e.CurrentServer(KitExporter.VpnTag));
        await m.SelectServer(null, false, vpn.Id);
        await Until(() => Did(e, "config applied") > 1);
        Assert.Equal(0, Did(e, "restarted"));
        // The service writes "applied" a moment before the app hears of it; a choice made in between follows right after.
        await Until(() => e.CurrentServer(KitExporter.VpnTag).Result == KitExporter.VpnFastestTag);
        Assert.Equal(KitExporter.VpnFastestTag, await e.CurrentServer(KitExporter.VpnTag));
        Assert.Equal(0, Did(e, "restarted"));
    });

    [Fact]
    public void AutoKeepsItsLastServerAndLetsTheUserReplaceIt() => Check("vpn", async (m, e) =>
    {
        var vpn = m.Data.ActiveVpn!;
        var servers = vpn.SupportedServers;
        foreach (var server in servers) m.SetAutomatic(false, server, vpn.Id);
        Assert.Equal(servers.Last().Id, Assert.Single(vpn.AutomaticServers).Id);
        Assert.Equal("At least one server must stay", m.Alert?.Title);
        m.Alert = null;
        m.SetAutomatic(true, servers.First(), vpn.Id);
        m.SetAutomatic(false, servers.Last(), vpn.Id);
        Assert.Equal(servers.First().Id, Assert.Single(vpn.AutomaticServers).Id);
        Assert.True(vpn.IsAutomaticSelection);
        Assert.Null(m.Alert);
        await m.ApplyNow();
        Assert.Null(m.LastError);
    });

    [Fact]
    public void RemovingAnAppRouteRestoresTheOriginalPreset() => Check("demo", async (m, e) =>
    {
        var app = new AppTarget(OperatingSystem.IsLinux() ? "/opt/telegram/Telegram" : @"C:\Program Files\Telegram Desktop\Telegram.exe", "Telegram");
        RouteTarget Route() => new RouteExplainer(m.Data).Explain(new(Process: app.Path)).Route;
        Assert.Equal(RouteTarget.Vpn, Route());
        m.Edit(d => d.Routing.RouteApps([app], RouteTarget.Proxy, "Apps"));
        await m.ApplyNow();
        Assert.Null(m.LastError);
        Assert.True(Did(e, "config applied") > 0);
        Assert.Equal(RouteTarget.Proxy, Route());
        var set = m.Data.Routing.AppRouteSet!;
        m.DeleteRule(Assert.Single(set.Rules).Id, set.Id);
        Assert.Equal(RouteTarget.Vpn, Route());
        m.DeleteRuleSet(set.Id);
        Assert.Null(m.Data.Routing.AppRouteSetId);
        await m.ApplyNow();
        Assert.Null(m.LastError);
        Assert.Equal(RouteTarget.Vpn, Route());
    });

    [Fact]
    public void TheLastOfTwoQuickChoicesWins() => Check("vpn", async (m, e) =>
    {
        var vpn = m.Data.ActiveVpn!;
        var second = vpn.SupportedServers[2].Id;
        await Task.WhenAll(m.SelectServer(vpn.SupportedServers[1].Id, false, vpn.Id), m.SelectServer(second, false, vpn.Id));
        await Until(() => Did(e, second) > 0);
        Assert.Equal(second, await e.CurrentServer(KitExporter.VpnTag));
        Assert.Equal(0, Did(e, "restarted"));
    });

    [Fact]
    public void ANewRuleDownloadsItsDatabase() => Check("demo", async (m, e) =>
    {
        m.Edit(d => d.Routing.RuleSets.Add(new() { Name = "New", Rules = [new() { Name = "x", Kind = MatchKind.Website, Values = ["geosite:github"], Route = RouteTarget.Vpn }] }));
        await Until(() => m.LastError is not null || Did(e, "restarted") > 0);
        Assert.Null(m.LastError);
        Assert.True(File.Exists(Path.Combine(m.RulesDirectory, "geosite-github.srs")));
    });

    [Fact]
    public void SettingsChangedWhileTheServiceIsDownAreApplied() => Check("demo", async (m, e) =>
    {
        e.Mutate(w => w.Running = false);
        await m.Refresh();
        m.Edit(d => d.Routing.BlockQuic = !d.Routing.BlockQuic);
        await m.ApplyNow();
        Assert.Equal(0, Did(e, "config applied"));
        e.Mutate(w => w.Running = true); // Windows brought it back
        await m.Refresh();
        await Until(() => Did(e, "restarted") > 0);
    });

    [Fact]
    public void AMissingWallIsShownAndRepaired() => Check("proxy", async (m, e) =>
    {
        Assert.False(m.WallIsDown);
        e.Mutate(w => w.WallUp = false);
        await m.Refresh();
        Assert.False(m.WallIsDown); // one miss can be a restart
        await m.Refresh();
        Assert.True(m.WallIsDown);
        Assert.Contains(m.Issues, i => i.Id == "wall" && i.Act == IssueAct.RepairLeak);
        await m.Perform(IssueAct.RepairLeak);
        await m.Refresh();
        Assert.False(m.WallIsDown);
    });

    /// <summary>Off needs a yes; a mode turns the protection on again.</summary>
    [Fact]
    public void OffIsConfirmedAndShowsIt() => Check("demo", async (m, e) =>
    {
        m.ConfirmTurnOff();
        Assert.Equal(RoutingMode.Split, m.Data.Mode);
        Assert.True(m.Alert!.Destructive);
        m.Alert.OnConfirm!();
        await Until(() => m.Data.Mode == RoutingMode.Off && !e.Load().WallUp && !m.Snapshot.TurnedOn);
        Assert.Equal(StatusKind.Off, m.Status.Kind);
        await m.TurnOn();
        await Until(() => m.Status.Kind == StatusKind.Connected);
        Assert.True(e.Load().WallUp);
        Assert.Equal(RoutingMode.Split, m.Data.Mode);
    });

    [Fact]
    public void APauseKeepsTheWall() => Check("proxy", async (m, e) =>
    {
        await m.Pause(PauseDuration.Minutes15);
        await Until(() => m.Status.Kind == StatusKind.Paused);
        Assert.True(e.Load() is { WallUp: true, Running: true });
        Assert.Contains(TrayMenu.Build(m), i => i.Title == "Resume Protection");
        await m.Resume();
        await Until(() => m.Status.Kind == StatusKind.Connected);
    });

    /// <summary>First start on a PC with an old kit and other VPNs: nothing is touched before the last step.</summary>
    [Fact]
    public void SetupTurnsOthersOffOnlyBehindTheWall() => Check("conflicts", async (m, e) =>
    {
        await m.CheckCompatibility();
        var kit = m.Compatibility.Select(f => f.Kind).OfType<FindingKind.Kit>().Single().Install;
        await m.ImportKit(kit);
        Assert.NotNull(m.Data.ActiveProxy ?? (object?)m.Data.ActiveVpn);
        Assert.True(await m.RunSetupTest(_ => { }));
        Assert.True(e.Load() is { WallUp: false, KitInstalled: true, VpnPrograms.Count: 1 });
        Assert.Null(await m.InstallService([.. m.Compatibility.Where(f => f.FixTitle is not null)]));
        Assert.True(e.Load() is { WallUp: true, Running: true, KitInstalled: false, VpnPrograms.Count: 0, SystemProxy: null, FirewallOpen: false, Tailscale: true });
        var did = e.Load().Actions;
        Assert.True(did.FindIndex(a => a.Contains("wall")) < did.FindIndex(a => a.Contains("Hiddify")), string.Join('\n', did));
        Assert.Equal(StatusKind.Connected, m.Status.Kind);
    });

    [Fact]
    public void EveryPressOfTheScoreAnswers() => Check("demo", async (m, _) =>
    {
        var proxy = ScoreTarget.Proxy(m.Data.ActiveProxy!.Id);
        await Task.WhenAll(m.CheckIpScore(proxy, force: false), m.CheckIpScore(proxy));
        await Until(() => m.Scoring.Count == 0);
        Assert.NotNull(m.IpScores[proxy.Key].Score);
        var gone = ScoreTarget.Proxy(Guid.NewGuid());
        await m.CheckIpScore(gone);
        Assert.NotNull(m.ScoreErrors[gone.Key]);
        Assert.Empty(m.Scoring);
    });

    [Fact]
    public void TheMenuNearTheClockFollowsTheState()
    {
        foreach (var (scenario, first, has) in new[]
        {
            ("demo", "Bubble Zip · Connected", "Pause Protection"), ("vpn", "Bubble Zip · Connected", "Mode: VPN"), ("off", "Bubble Zip · Not Connected", "Turn On Protection"),
            ("not-installed", "Bubble Zip · Not Installed", "Set Up Bubble Zip…"),
        })
            Check(scenario, async (m, _) =>
            {
                await m.Refresh();
                var menu = TrayMenu.Build(m);
                Assert.Equal(first, menu[0].Title);
                Assert.Contains(menu, i => i.Title == has);
                Assert.Equal("Quit Bubble Zip", menu[^1].Title);
                Assert.Equal(scenario == "demo", menu.Any(i => i.Title == "Pause Protection"));
                Assert.DoesNotContain(menu, i => i is { Act: null, Items: null } && i != TrayItem.Line && i != menu[0]);
            });
    }

    [Fact]
    public void TheMascotNeverRepeatsAnAct()
    {
        foreach (var mood in new[] { Mood.Split, Mood.Proxy, Mood.Vpn, Mood.Paused, Mood.Error, Mood.Neutral })
        {
            var (last, random) = (Act.None, new Random(1));
            for (var i = 0; i < 200; i++)
            {
                var act = Pose.Next(mood, last, random);
                Assert.NotEqual(last, act);
                if (mood is Mood.Neutral or Mood.Paused) Assert.False(act is Act.Hop or Act.Blink);
                last = act;
            }
        }
    }

    /// <summary>Resource names must be the same on every system the app is built on.</summary>
    [Fact]
    public void EveryIconInTheCodeExists()
    {
        var root = AppContext.BaseDirectory;
        while (!File.Exists(Path.Combine(root, "BubbleZip.slnx"))) root = Path.GetDirectoryName(root)!;
        var names = Directory.GetFiles(Path.Combine(root, "src", "BubbleZip.App"), "*.cs", SearchOption.AllDirectories)
            .SelectMany(f => System.Text.RegularExpressions.Regex.Matches(File.ReadAllText(f), "\"((?:filled|outline)/[a-z0-9-]+)\"")).Select(m => m.Groups[1].Value).Distinct().ToList();
        Assert.True(names.Count > 40);
        Assert.All(names, n => Icon.Resource("Icons/" + n));
    }

    [Fact]
    public void ALinkBecomesTheNameOfItsSite()
    {
        Assert.Equal("example.com", RuleValidation.SiteName("https://www.Example.com/a?b"));
        Assert.Equal("example.com", RuleValidation.SiteName("example.com:8080"));
        Assert.Null(RuleValidation.SiteName("10.0.0.1"));
    }
}
