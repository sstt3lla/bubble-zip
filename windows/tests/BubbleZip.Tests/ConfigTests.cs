using System.Diagnostics;
using System.Text.Json;
using System.Text.RegularExpressions;
using BubbleZip.Core;

namespace BubbleZip.Tests;

/// <summary>The same checks as the Mac app's KitParity, Core, Leak and DirectAndBridge tests.</summary>
public class ConfigTests
{
    const string XhttpLink = "vless://0b9e4d5c-6f1a-4c55-9d1e-2f3a4b5c6d7e@xhttp.example.com:8443?type=xhttp&security=reality&pbk=jNXHt1yRo0vDuchQlIP6Z0ZvjT3KtzVI-T4E7RoLJS0&sid=0123abcd&sni=www.example.com&fp=chrome&path=%2Fup&mode=auto#XHTTP";

    readonly MemorySecretStore secrets = new();
    readonly AppData data;

    public ConfigTests() => data = SampleData.Make(secrets);

    ServiceConfig Service(RoutingMode mode = RoutingMode.Split, bool test = false) =>
        new KitExporter(data, secrets, "c").BuildService(mode, "/tmp/r", test, _ => true);
    JsonValue Build(RoutingMode mode = RoutingMode.Split, bool test = false) => Service(mode, test).SingBox;
    static IReadOnlyList<JsonValue> Rules(JsonValue c) => c["route"]!["rules"]!.Items!;
    static IReadOnlyList<JsonValue> Dns(JsonValue c) => c["dns"]!["rules"]!.Items!;
    static JsonValue? Outbound(JsonValue c, string tag) => c["outbounds"]!.Items!.FirstOrDefault(o => o["tag"]?.Str == tag);

    void UseXhttp()
    {
        var (servers, outbounds) = LinkParser.Servers([XhttpLink]);
        Assert.True(servers[0].IsSupported);
        data.ActiveVpn!.Servers = servers;
        secrets.Set(data.ActiveVpn.OutboundsSecretKey, JsonValue.Obj(outbounds).ToJson());
    }

    // MARK: parity with the kit's Python script

    static readonly string Fixtures = Path.Combine(AppContext.BaseDirectory, "Fixtures");
    static string? Python() => new[] { "/usr/bin/python3", "/opt/homebrew/bin/python3" }.FirstOrDefault(File.Exists);

    static JsonValue RunPython(string mode, string dir)
    {
        var info = new ProcessStartInfo(Python()!) { RedirectStandardError = true, RedirectStandardOutput = true };
        foreach (var a in new[] { "-I", Path.Combine(Fixtures, "build-config.py"), "--routes", Path.Combine(dir, "routes.json"),
                     "--proxies", Path.Combine(dir, "proxies.json"), "--out-dir", dir, "--mode", mode, "--no-check" }) info.ArgumentList.Add(a);
        using var p = Process.Start(info)!;
        var error = p.StandardError.ReadToEndAsync();
        p.StandardOutput.ReadToEnd();
        p.WaitForExit();
        Assert.True(p.ExitCode == 0, error.Result);
        return JsonValue.Parse(File.ReadAllText(Path.Combine(dir, mode == "tun" ? "config.json" : "config-test.json")));
    }

    static List<(string, JsonValue)> Ordered(string json)
    {
        using var d = JsonDocument.Parse(json);
        return d.RootElement.EnumerateObject().Select(p => (p.Name, JsonValue.From(p.Value))).ToList();
    }

    static void InTemp(Action<string> body)
    {
        var dir = Directory.CreateTempSubdirectory("bz-parity-").FullName;
        try { Directory.CreateDirectory(Path.Combine(dir, "rules")); body(dir); }
        finally { Directory.Delete(dir, true); }
    }

    static void FakeRules(string dir, JsonValue routes)
    {
        foreach (var tag in routes["rule_sets"]?.Fields?.Keys ?? []) File.WriteAllText(Path.Combine(dir, "rules", tag + ".srs"), "x");
    }

    [Theory]
    [InlineData("tun")]
    [InlineData("test")]
    public void SameConfigAsPython(string mode)
    {
        if (Python() is null) return;
        InTemp(dir =>
        {
            var routesText = File.ReadAllText(Path.Combine(Fixtures, "routes.json"));
            var routes = JsonValue.Parse(routesText);
            FakeRules(dir, routes);
            var socks = Path.Combine(dir, "socks-proxy-url.txt");
            File.WriteAllText(socks, "socks5://alex:p@ss:w0rd@185.143.0.12:1080\n");
            var proxies = File.ReadAllText(Path.Combine(Fixtures, "proxies.json")).Replace("SOCKS_FILE", socks);
            File.WriteAllText(Path.Combine(dir, "routes.json"), routesText);
            File.WriteAllText(Path.Combine(dir, "proxies.json"), proxies);
            var actual = new KitConfigBuilder(Path.Combine(dir, "rules"))
                .Build(routes, Ordered(proxies), mode == "tun" ? KitConfigBuilder.Mode.Tun : KitConfigBuilder.Mode.Test);
            var expected = RunPython(mode, dir);
            Assert.Equal(expected.ToJson(true), actual.ToJson(true), ignoreLineEndingDifferences: true);
        });
    }

    [Fact]
    public void ExportedAppDataMatchesPython()
    {
        if (Python() is null) return;
        InTemp(dir =>
        {
            var output = new KitExporter(data, secrets).Export(RoutingMode.Split);
            var routes = output.Routes;
            // The kit does not know the app's own keys.
            foreach (var key in new[] { "local_direct", "server_domains_direct", "dns_protected", "dns_by_rules", "dns_direct_suffixes" })
                routes = routes.With(key, null);
            FakeRules(dir, routes);
            File.WriteAllText(Path.Combine(dir, "routes.json"), routes.ToJson());
            File.WriteAllText(Path.Combine(dir, "proxies.json"),
                "{" + string.Join(",", output.Proxies.Select(p => JsonSerializer.Serialize(p.Tag) + ":" + p.Spec.ToJson())) + "}");
            var actual = new KitConfigBuilder(Path.Combine(dir, "rules")).Build(routes, output.Proxies, KitConfigBuilder.Mode.Tun);
            Assert.Equal(RunPython("tun", dir).ToJson(true), actual.ToJson(true));
        });
    }

    // MARK: export

    [Fact]
    public void SplitUsesRulesAndProxyDefault()
    {
        var c = Build();
        Assert.Equal("isp-main", c["route"]?["final"]?.Str);
        Assert.Contains(Rules(c), r => r["port"] == JsonValue.Arr(22) && r["outbound"]?.Str == "vpn-auto");
        Assert.Equal("sandbox-password", Outbound(c, "isp-main")?["password"]?.Str);
        Assert.Equal("c", c["experimental"]?["clash_api"]?["secret"]?.Str);
        Assert.Equal("selector", Outbound(c, "vpn-auto")?["type"]?.Str);
        Assert.Equal(5, Outbound(c, "vpn-auto")?["outbounds"]?.Items?.Count);
    }

    [Theory]
    [InlineData("Telegram.exe", @"C:\Users\d\AppData\Roaming\Telegram Desktop\telegram.EXE", true)]
    [InlineData("telegram", @"C:\Apps\Telegram.exe", true)]
    [InlineData("gram.exe", @"C:\Apps\Telegram.exe", false)]
    [InlineData("Telegram.exe", @"C:\Apps\Telegram.exe.evil", false)]
    [InlineData("node.exe", @"C:\Apps\nodeXexe", false)]
    [InlineData(@"C:\Program Files (x86)\A+B\app.exe", @"c:\program files (x86)\a+b\APP.exe", true)]
    [InlineData(@"C:\App\app.exe", @"D:\C:\App\app.exe", false)]
    [InlineData("Яндекс Музыка.exe", @"C:\Apps\яндекс музыка.exe", true)]
    public void ProgramNamesIgnoreCase(string value, string path, bool matches) =>
        Assert.Equal(matches, Regex.IsMatch(path, KitExporter.ProgramPattern(value, linux: false)));

    [Fact]
    public void AppRuleHasOneProcessCondition()
    {
        var rule = KitExporter.KitRule(new Rule { Kind = MatchKind.App, Values = ["a.exe", @"C:\b.exe", "^c$"], Sites = ["https://*.x.com/", "geosite:openai"] }, "r")!;
        Assert.Equal(3, rule["process_path_regex"]?.Items?.Count);
        Assert.Null(rule["process_name"]);
        Assert.Null(rule["process_path"]);
        Assert.Equal(["x.com"], rule["domain_suffix"]!.StringItems);
        Assert.Equal(["geosite-openai"], rule["rule_set"]!.StringItems);
        Assert.Null(KitExporter.KitRule(new Rule { Kind = MatchKind.Port, Values = ["0", "70000", "x"] }, "r"));
    }

    [Fact]
    public void SingleRouteModesIgnoreRules()
    {
        var p = Build(RoutingMode.Proxy);
        Assert.Equal("isp-main", p["route"]?["final"]?.Str);
        // Only the probe port may lead to the VPN in Proxy mode.
        Assert.DoesNotContain(Rules(p), r => r["outbound"]?.Str == "vpn-auto" && r["inbound"] is null);
        var v = Build(RoutingMode.Vpn);
        Assert.Equal("vpn-auto", v["route"]?["final"]?.Str);
        Assert.Null(Outbound(v, "isp-main"));
        Assert.Equal("vpn-auto", v["dns"]!["servers"]!.Items![^1]["detour"]?.Str);
    }

    [Fact]
    public void ServerChoice()
    {
        var auto = Build();
        var servers = data.ActiveVpn!.SupportedServers;
        data.ActiveVpn.SelectedServer = servers[1].Id;
        var pinned = Build();
        Assert.Equal(servers[1].Id, Outbound(pinned, "vpn-auto")?["default"]?.Str);
        Assert.True(KitExporter.DiffersOnlyInServer(auto, pinned));
        Assert.False(KitExporter.DiffersOnlyInServer(auto, auto));
        Assert.False(KitExporter.DiffersOnlyInServer(auto, Build(RoutingMode.Vpn)));
        data.ActiveVpn.SelectedServer = null;
        Assert.True(data.ActiveVpn.SetAutomatic(false, servers[0]));
        var fastest = Outbound(Build(), "vpn-fastest")!["outbounds"]!.StringItems;
        Assert.Equal(servers.Skip(1).Select(s => s.Id), fastest);
    }

    [Fact]
    public void AutoNeverFallsBackToAManualOnlyServer()
    {
        var vpn = data.ActiveVpn!;
        var manual = vpn.SupportedServers.First();
        vpn.Servers = [manual, new() { Id = "missing", Name = "No settings" }];
        Assert.True(vpn.SetAutomatic(false, manual));
        Assert.Null(Outbound(Build(), KitExporter.VpnFastestTag));
        Assert.Null(Outbound(Build(), KitExporter.VpnTag));
        Assert.Equal(KitExporter.Problem.NoServers, Assert.Throws<KitExporter.ExportException>(() => Build(RoutingMode.Vpn)).Problem);
        vpn.SelectedServer = manual.Id;
        var config = Build(RoutingMode.Vpn);
        Assert.Equal(manual.Id, Outbound(config, KitExporter.VpnTag)?["default"]?.Str);
        Assert.Null(Outbound(config, KitExporter.VpnFastestTag));
    }

    [Fact]
    public void QuickRoutesPreserveDefaultsAndPriority()
    {
        var before = data.Routing.RuleSets.Select(s => s.Id).ToArray();
        var app = new AppTarget(@"C:\Program Files\Chat\Chat.exe", "Chat");
        var second = new AppTarget(@"C:\Tools\Player\Player.exe", "Player");
        data.Mode = RoutingMode.Split;
        data.Routing.RouteApps([app, second], RouteTarget.Vpn, "Apps");
        var set = data.Routing.AppRouteSet!;
        var id = set.Rules.Single(r => r.Name == "Chat").Id;
        data.Routing.RouteApps([app with { Path = app.Path.ToLowerInvariant() }], RouteTarget.Direct, "Other");
        Assert.Equal(2, set.Rules.Count);
        Assert.Equal(RouteTarget.Direct, DataStore.Copy(data).Routing.AppRouteSet!.Rules.Single(r => r.Id == id).Route);
        Assert.Equal(before, data.Routing.RuleSets.Skip(1).Select(s => s.Id));
        Assert.Equal("isp-main", Build()["route"]?["final"]?.Str);
        Assert.Equal(RouteTarget.Direct, new RouteExplainer(data).Explain(new(Process: app.Path)).Route);
        Assert.Equal(RouteTarget.Vpn, new RouteExplainer(data).Explain(new(Process: second.Path)).Route);
        Assert.Equal(RouteTarget.Proxy, new RouteExplainer(data).Explain(new(Process: @"C:\Other\Chat.exe")).Route);
        Assert.DoesNotContain(Rules(Build(RoutingMode.Proxy)), r => r["process_path_regex"] is not null);
        data.Routing.RouteApps([app], RouteTarget.Proxy, "Apps");
        Assert.Equal("isp-main", KitExporter.KitRules(data.Routing).Single(r => r["comment"]?.Str == "Apps: Chat")["outbound"]?.Str);
        set.IsEnabled = false;
        data.Routing.RouteApps([app], RouteTarget.Direct, "Apps");
        Assert.Equal(RouteTarget.Proxy, set.Rules.Single(r => r.Id == id).Route);
        data.Routing.RuleSets.Remove(set);
        Assert.Null(data.Routing.AppRouteSet);
    }

    [Theory]
    [InlineData(RouteTarget.Vpn, "vpn-auto")]
    [InlineData(RouteTarget.Proxy, "isp-main")]
    public void MissingAppRouteCannotFallThroughToDirect(RouteTarget target, string tag)
    {
        data.Mode = RoutingMode.Split;
        data.Routing.DefaultRoute = RouteTarget.Direct;
        var app = new AppTarget(@"C:\Tools\Chat\chat.exe", "Chat");
        data.Routing.RouteApps([app], target, "Apps");
        JsonValue Match() => Rules(Build()).First(r => r["process_path_regex"]?.StringItems.Contains(app.RuleValues[0]) == true);
        var (proxy, vpn) = (data.ActiveProxyId, data.ActiveVpnId);
        Assert.Equal(tag, Match()["outbound"]?.Str);
        if (target == RouteTarget.Vpn) data.ActiveVpnId = null; else data.ActiveProxyId = null;
        Assert.Equal("reject", Match()["action"]?.Str);
        Assert.Equal(RouteTarget.Block, new RouteExplainer(data).Explain(new(Process: app.Path)).Route);
        (data.ActiveProxyId, data.ActiveVpnId) = (proxy, vpn);
        Assert.Equal(tag, Match()["outbound"]?.Str);
    }

    [Fact]
    public void AppRoutesAndAutoWorkTogether()
    {
        data.Mode = RoutingMode.Split;
        data.Routing = new RoutingSettings(); // No external rule databases needed.
        // Loopback fixtures are valid for sing-box check. The UI demo has dummy keys.
        var proxy = new ProxyConnection { Host = "127.0.0.1", Port = 12000 };
        data.Proxies = [proxy];
        data.ActiveProxyId = proxy.Id;
        var vpn = data.ActiveVpn!;
        var local = vpn.SupportedServers.Select((s, i) => new KeyValuePair<string, JsonValue>(s.Id,
            JsonValue.Obj(("type", "socks"), ("server", "127.0.0.1"), ("server_port", 12001 + i))));
        secrets.Set(vpn.OutboundsSecretKey, JsonValue.Obj(local).ToJson());
        var excluded = vpn.SupportedServers.First();
        Assert.True(vpn.SetAutomatic(false, excluded));
        var chat = new AppTarget(@"C:\Program Files (x86)\Тест+\Chat.exe", "Chat");
        var browser = new AppTarget(@"C:\Program Files\Browser\Application\browser.exe", "Browser");
        var player = new AppTarget(@"C:\Media\player.exe", "Player");
        data.Routing.RouteApps([chat], RouteTarget.Vpn, "Apps");
        data.Routing.RouteApps([browser], RouteTarget.Proxy, "Apps");
        data.Routing.RouteApps([player], RouteTarget.Direct, "Apps");
        JsonValue Config(string name)
        {
            var c = Build();
            if (Environment.GetEnvironmentVariable("BZ_DUMP_CONFIGS") is { Length: > 0 } dir)
                File.WriteAllBytes(Path.Combine(dir, $"windows-apps-{name}.json"), c.Encode());
            return c;
        }
        JsonValue Match(JsonValue c, AppTarget app) => Rules(c).First(r => r["process_path_regex"]?.StringItems.Contains(app.RuleValues[0]) == true);
        var c = Config("auto");
        Assert.DoesNotContain(excluded.Id, Outbound(c, KitExporter.VpnFastestTag)!["outbounds"]!.StringItems);
        Assert.Contains(excluded.Id, Outbound(c, KitExporter.VpnTag)!["outbounds"]!.StringItems);
        Assert.Equal(KitExporter.VpnTag, Match(c, chat)["outbound"]?.Str);
        Assert.Equal(KitExporter.ProxyTag, Match(c, browser)["outbound"]?.Str);
        Assert.Equal("direct", Match(c, player)["outbound"]?.Str);
        data.Pause = new PauseState(PauseKind.Indefinite);
        Assert.Equal("reject", Match(Config("paused"), browser)["action"]?.Str);
        data.Pause = null;
        data.ActiveVpnId = null;
        Assert.Equal("reject", Match(Config("missing"), chat)["action"]?.Str);
    }

    [Fact]
    public void PausedAppRouteMatchesTheGeneratedConfig()
    {
        var app = new AppTarget(@"C:\Chat\chat.exe", "Chat");
        data.Mode = RoutingMode.Split;
        data.Routing.RouteApps([app], RouteTarget.Proxy, "Apps");
        data.Pause = new PauseState(PauseKind.Indefinite);
        RouteTarget Explain(string path) => new RouteExplainer(data).Explain(new(Process: path)).Route;
        Assert.Equal("reject", Rules(Build()).First(r => r["process_path_regex"]?.StringItems.Contains(app.RuleValues[0]) == true)["action"]?.Str);
        Assert.Equal(RouteTarget.Block, Explain(app.Path));
        Assert.Equal(RouteTarget.Block, Explain(@"C:\Other\other.exe"));
        data.Routing.RouteApps([app], RouteTarget.Vpn, "Apps");
        Assert.Equal(RouteTarget.Vpn, Explain(app.Path));
        data.Routing.RouteApps([app], RouteTarget.Direct, "Apps");
        Assert.Equal(RouteTarget.Direct, Explain(app.Path));
        data.Mode = RoutingMode.Proxy;
        Assert.Equal(RouteTarget.Block, Explain(app.Path));
        data.Pause = null;
        Assert.Equal(RouteTarget.Proxy, Explain(app.Path));
    }

    [Fact]
    public void QuickAppEditingLeavesSiteAndGroupRulesAlone()
    {
        var app = new AppTarget(@"C:\Chat\chat.exe", "Chat");
        data.Routing.RouteApps([app], RouteTarget.Vpn, "Apps");
        var set = data.Routing.AppRouteSet!;
        var site = Assert.Single(set.Rules);
        site.Sites = ["example.com"];
        set.Rules.Add(new Rule { Kind = MatchKind.App, Name = "Group", Values = [.. app.RuleValues, "helper.exe"], Route = RouteTarget.Block });
        set.Rules.Add(new Rule { Kind = MatchKind.App, Name = "Off", Values = ["other.exe"], IsEnabled = false, Route = RouteTarget.Proxy });
        data.Routing.RouteApps([app], RouteTarget.Direct, "Apps");
        Assert.Equal(4, set.Rules.Count);
        Assert.Equal(RouteTarget.Vpn, site.Route);
        Assert.Equal(RouteTarget.Direct, Assert.Single(set.Rules, r => r.IsSingleAppRoute).Route);
    }

    [Fact]
    public void SameNameServersStayIndependentAcrossRefresh()
    {
        VpnServer a = new() { Id = "a", Name = "NL" }, b = new() { Id = "b", Name = "NL" };
        var sub = new VpnSubscription { Servers = [a, b], PrefersCleanest = true };
        Assert.True(sub.SetAutomatic(false, a));
        Assert.True(sub.ChoosesCleanest);
        Assert.False(sub.SetAutomatic(false, b));
        sub.ReplaceServers([a, b], new Dictionary<string, JsonValue> { ["a"] = "two", ["b"] = "one" },
            new Dictionary<string, JsonValue> { ["a"] = "one", ["b"] = "two" });
        Assert.Equal("a", Assert.Single(sub.AutomaticServers).Id);
        Assert.True(sub.SetAutomatic(true, b));
        Assert.Equal(2, sub.AutomaticServers.Count);
    }

    [Fact]
    public void FirstClickAfterAllSurvivorsWereExcludedWorks()
    {
        var sub = new VpnSubscription { Servers = [new() { Id = "1", Name = "A" }, new() { Id = "2", Name = "B" }], AutoExcluded = ["A", "B", "gone"] };
        Assert.True(sub.SetAutomatic(false, sub.Servers[0]));
        Assert.Equal("B", Assert.Single(sub.AutomaticServers).Name);
        Assert.Contains("gone", sub.AutoExcluded);
    }

    [Fact]
    public void MissingConnectionsAreReported()
    {
        data.ActiveProxyId = null;
        Assert.Equal(KitExporter.Problem.NoProxy, Assert.Throws<KitExporter.ExportException>(() => Build(RoutingMode.Proxy)).Problem);
        data.ActiveVpnId = null;
        Assert.Equal(KitExporter.Problem.NoVpn, Assert.Throws<KitExporter.ExportException>(() => Build(RoutingMode.Vpn)).Problem);
        data.Routing.DefaultRoute = RouteTarget.Direct;
        Assert.Equal("direct", Build()["route"]?["final"]?.Str);
        data.Routing.DefaultRoute = RouteTarget.Block;
        Assert.Equal("blocked", Build()["dns"]!["servers"]!.Items![^1]["detour"]?.Str);
    }

    [Fact]
    public void BlockRuleLocalNetworkAndMissingFile()
    {
        data.Routing.RuleSets[3].IsEnabled = true;
        Assert.Contains(Rules(Build()), r => r["rule_set"] == JsonValue.Strings(["geosite-category-ads-all"]) && r["action"]?.Str == "reject");
        data.Routing.LocalNetworkDirect = false;
        Assert.DoesNotContain(Rules(Build()), r => r["ip_is_private"] is not null);
        Assert.ThrowsAny<CoreException>(() => new KitExporter(data, secrets).BuildService(RoutingMode.Split, "/nonexistent", fileExists: _ => false));
    }

    // MARK: leaks

    [Fact]
    public void PauseClosesTheProxyAndKeepsTheRest()
    {
        data.Pause = new PauseState(PauseKind.Indefinite);
        var c = Build();
        Assert.Equal("blocked", c["route"]?["final"]?.Str);
        Assert.DoesNotContain(Rules(c), r => r["outbound"]?.Str == "isp-main");
        Assert.Contains(Rules(c), r => r["outbound"]?.Str == "vpn-auto" && r["inbound"] is null);
        Assert.Equal("reject", Rules(c)[^1]["action"]?.Str);
        Assert.DoesNotContain(c["inbounds"]!.Items!, i => i["tag"]?.Str == "probe-proxy");
        Assert.Equal("isp-main", c["dns"]!["servers"]!.Items![^1]["detour"]?.Str);
        var only = Build(RoutingMode.Proxy);
        Assert.Equal("blocked", only["route"]?["final"]?.Str);
        Assert.DoesNotContain(Rules(only), r => r["outbound"]?.Str == "direct" && r["ip_cidr"] is null && r["ip_is_private"] is null);
        Assert.Equal("isp-main", Build(test: true)["route"]?["final"]?.Str);
    }

    [Fact]
    public void NamesAreNeverSentInClearText()
    {
        var c = Build();
        Assert.All(c["dns"]!["servers"]!.Items!.Where(s => s["type"]?.Str != "https"), s => Assert.Equal("dns-server", s["tag"]?.Str));
        Assert.Equal("dns-proxy", c["dns"]?["final"]?.Str);
        Assert.Equal("dns-direct", c["route"]?["default_domain_resolver"]?.Str);
    }

    static JsonValue Named(JsonValue routes, string server = "px.example.com") => new KitConfigBuilder("/tmp/r", _ => true).Build(
        routes.With("dns_by_rules", true), [("isp-main", JsonValue.Obj(("type", "socks"), ("server", server), ("server_port", 1080)))], KitConfigBuilder.Mode.Tun);

    [Fact]
    public void ProxyNameIsLookedUpTheOldWay()
    {
        var c = Named(JsonValue.Obj());
        Assert.Equal(JsonValue.Obj(("domain", JsonValue.Strings(["px.example.com"])), ("server", "dns-server")), Dns(c)[0]);
        Assert.Equal("dns-server", c["outbounds"]!.Items![0]["domain_resolver"]?.Str);
        var digits = Named(JsonValue.Obj(), "203.0.113.5");
        Assert.DoesNotContain(digits["dns"]!["servers"]!.Items!, s => s["tag"]?.Str == "dns-server");
    }

    [Fact]
    public void DirectSitesDoNotHangOnOneLookupServer()
    {
        static JsonValue Direct(string site) => JsonValue.Obj(("outbound", "direct"), ("domain_suffix", JsonValue.Strings([site])));
        var c = Named(JsonValue.Obj(("rules", JsonValue.Arr(Direct("ya.ru")))));
        Assert.Equal(JsonValue.Parse("""
            [{"domain_suffix":["ya.ru"],"action":"evaluate","server":"dns-direct","tag":"direct-answer-1","timeout":"500ms"},
             {"match_response":"direct-answer-1","response_rcode":"NOERROR","action":"respond"},
             {"match_response":"direct-answer-1","response_rcode":"NXDOMAIN","action":"respond"},
             {"domain_suffix":["ya.ru"],"server":"dns-proxy"}]
            """), JsonValue.Arr(Dns(c).Skip(1)));
        var tags = Dns(Named(JsonValue.Obj(("rules", JsonValue.Arr(Direct("ya.ru"), Direct("vk.com")))))).Select(r => r["tag"]?.Str).OfType<string>().ToList();
        Assert.Equal(2, tags.Distinct().Count());
        Assert.Equal(2, tags.Count);
    }

    [Theory]
    [InlineData("""{"outbound":"direct","process_name":["Music"]}""", """{"process_name":["Music"],"server":"dns-direct"}""")]
    [InlineData("""{"outbound":"vpn-auto","domain_suffix":["t.me"]}""", """{"domain_suffix":["t.me"],"server":"dns-proxy"}""")]
    [InlineData("""{"outbound":"block","rule_set":["geosite-ads"]}""", """{"rule_set":["geosite-ads"],"server":"dns-proxy"}""")]
    // Conditions a lookup cannot check never open a direct lookup.
    [InlineData("""{"outbound":"direct","process_name":["Music"],"port":[443]}""", null)]
    [InlineData("""{"outbound":"direct","process_name":["Music"],"ip_cidr":["1.2.3.0/24"]}""", null)]
    [InlineData("""{"outbound":"direct","rule_set":["geoip-ru"]}""", null)]
    [InlineData("""{"outbound":"gone","domain":["a.com"]}""", null)]
    public void NamesFollowTheirRule(string rule, string? expected) => Assert.Equal(
        expected is null ? null : JsonValue.Parse(expected),
        KitConfigBuilder.DnsRule(JsonValue.Parse(rule), new HashSet<string> { "direct", "isp-main", "vpn-auto" }));

    // MARK: Xray

    [Fact]
    public void XrayHasNoWayOut()
    {
        UseXhttp();
        var c = Service();
        var outbounds = c.Xray!["outbounds"]!.Items!;
        Assert.Equal("blackhole", outbounds[0]["protocol"]?.Str);
        Assert.DoesNotContain(outbounds, o => o["protocol"]?.Str == "freedom");
        Assert.All(outbounds.Where(o => o["protocol"]?.Str == "vless"), o => Assert.Equal("via", o["streamSettings"]?["sockopt"]?["dialerProxy"]?.Str));
        Assert.All(c.Xray["inbounds"]!.Items!, i => Assert.Equal("127.0.0.1", i["listen"]?.Str));
        var own = Rules(c.SingBox).Where(r => r["inbound"]?.StringItems.Contains("xray-in") == true).ToList();
        Assert.Equal(2, own.Count);
        Assert.Equal(["xhttp.example.com"], own[0]["domain"]!.StringItems);
        Assert.Equal(8443, own[0]["port"]?.Items?[0].Int);
        Assert.Equal("reject", own[1]["action"]?.Str);
        Assert.NotEqual(c.Xray["inbounds"]!.Items![0]["port"], Service(test: true).Xray!["inbounds"]!.Items![0]["port"]);
    }

    /// <summary>Xray refuses a user whose encryption is null instead of absent.</summary>
    [Fact]
    public void AbsentLinkFieldsLeaveNoNulls()
    {
        static bool HasNull(JsonValue v) => v.Kind == JsonKind.Null || (v.Items?.Any(HasNull) ?? false) || (v.Fields?.Values.Any(HasNull) ?? false);
        UseXhttp();
        var c = Service();
        Assert.False(HasNull(c.SingBox));
        Assert.False(HasNull(c.Xray!));
        Assert.Equal("none", c.Xray!["outbounds"]!.Items![1]["settings"]!["vnext"]!.Items![0]["users"]!.Items![0]["encryption"]?.Str);
    }

    [Fact]
    public void Envelope()
    {
        Assert.Null(Service().Xray);
        Assert.Equal(Service().SingBox.Encode(), Service().Encoded());
        UseXhttp();
        var c = Service();
        Assert.Equal(c, ServiceConfig.Decode(c.Encoded()));
    }

    /// <summary>Writes configs out for a real `sing-box check`: BZ_DUMP_CONFIGS = folder, BZ_RULES = folder with .srs files.</summary>
    [Fact]
    public void DumpForSingBox()
    {
        if (Environment.GetEnvironmentVariable("BZ_DUMP_CONFIGS") is not { Length: > 0 } dir) return;
        var rules = Environment.GetEnvironmentVariable("BZ_RULES") ?? "/tmp/r";
        void Write(string name, RoutingMode mode, bool test = false) => File.WriteAllBytes(Path.Combine(dir, name + ".json"),
            new KitExporter(data, secrets, "c").BuildService(mode, rules, test, _ => true).SingBox.Encode());
        Write("split", RoutingMode.Split);
        Write("proxy", RoutingMode.Proxy);
        Write("vpn", RoutingMode.Vpn);
        Write("test", RoutingMode.Split, true);
        data.Pause = new PauseState(PauseKind.Indefinite);
        Write("paused", RoutingMode.Split);
        data.Pause = null;
        UseXhttp();
        Write("xhttp", RoutingMode.Split);
        File.WriteAllBytes(Path.Combine(dir, "xray.json"), Service().Xray!.Encode());
    }
}
