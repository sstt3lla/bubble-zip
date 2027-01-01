using System.Text.RegularExpressions;
using BubbleZip.Core;

namespace BubbleZip.Tests;

sealed class FakeHost : IAgentHost
{
    public readonly MemorySecretStore Secrets = new();
    public AppData Data;
    public AgentPermission Permission = AgentPermission.Rules;
    public readonly List<AgentActivity> Activity = [];
    public List<LiveConnection> Live = [];
    public List<string> Lines = [];

    public FakeHost() => Data = SampleData.Make(Secrets);

    public AppData AgentData => Data;
    public AgentPermission AgentPermission => Permission;
    public AgentChangeRequest? AgentChangeRequest { get; private set; }
    public AgentStatusInfo AgentStatus() => new("connected", "Connected", "Traffic goes through your rules.", [], true, true, true, "2.0.1", true);
    public int? AgentLatency(string key) => 46;
    public string? AgentCurrentServer() => Data.ActiveVpn?.SupportedServers[0].Id;
    public TrafficSnapshot AgentTraffic() => new();
    public Task<IReadOnlyList<LiveConnection>> AgentLiveConnections() => Task.FromResult<IReadOnlyList<LiveConnection>>(Live);
    public Task<IReadOnlyList<string>> AgentLog(int lines) => Task.FromResult<IReadOnlyList<string>>(Lines);
    public Redactor AgentRedactor() => Redactor.Make(Data, Secrets);
    public Task AgentApplyRouting(RoutingSettings routing, string tool, string summary)
    {
        Activity.Add(new(tool, summary, Data.Routing));
        Data.Routing = routing;
        return Task.CompletedTask;
    }
    public Task<AgentChangeRequest> AgentRequestChange(AgentChangeRequest r) { AgentChangeRequest = r; return Task.FromResult(r); }
    public Task<int?> AgentTestProxy(Guid id) => Task.FromResult<int?>(46);
    public void AgentRecord(string tool, string summary) => Activity.Add(new(tool, summary));

    /// <summary>Every secret value of this fake PC.</summary>
    public IEnumerable<string> AllSecrets => new[] { "sandbox-password", "sandbox-token", "lumen.example", "00000000-0000-4000-8000-000000000000", "SANDBOXpublicKEYsandboxPUBLICkeySANDBOXpk", "203.0.113.2" }
        .Concat(Data.Proxies.Select(p => p.Host)).Concat(Data.Proxies.Select(p => p.Username).OfType<string>());
}

public class AgentTests
{
    readonly FakeHost host = new();

    Task<JsonValue> Call(string name, params (string, JsonValue?)[] a) =>
        new AgentService(host).Handle(JsonValue.Obj(("method", "call"), ("params", JsonValue.Obj(("name", name), ("arguments", JsonValue.Obj(a))))));
    async Task<JsonValue> Good(string name, params (string, JsonValue?)[] a)
    {
        var r = await Call(name, a);
        Assert.True(r["ok"]?.Bool, $"{name}: {r}");
        return r["result"]!;
    }
    async Task Refused(string name, params (string, JsonValue?)[] a) => Assert.False((await Call(name, a))["ok"]?.Bool);

    [Fact]
    public async Task ReadToolsNeverLeakSecrets()
    {
        var address = host.Data.Proxies[0].Host;
        host.Live = [new("curl.exe", null, address, address, 1080, "tcp", "final", ["direct"], 0, 0, null)];
        host.Lines =
        [
            "socks5://alex:sandbox-password@185.143.0.12:1080 connected", "fetch https://lumen.example/sub/sandbox-token",
            "vless://00000000-0000-4000-8000-000000000000@203.0.113.2:443?pbk=SANDBOXpublicKEYsandboxPUBLICkeySANDBOXpk#NL",
        ];
        foreach (var tool in new[] { "get_status", "list_connections", "get_rules", "get_traffic", "get_live_connections", "get_log", "get_guide" })
        {
            var text = (await Good(tool)).ToJson();
            Assert.All(host.AllSecrets, s => Assert.False(text.Contains(s, StringComparison.Ordinal), $"{tool} leaked {s}"));
        }
        var described = await new AgentService(host).Handle(JsonValue.Obj(("method", "describe")));
        Assert.Equal(AgentTools.All.Length, described["result"]?["tools"]?.Items?.Count);
    }

    [Fact]
    public async Task RulesAreEdited()
    {
        await Good("create_rule_set", ("name", "Streaming"), ("position", 1));
        var own = host.Data.Routing.RuleSets[0];
        Assert.Equal("Streaming", own.Name);
        await Good("add_rule", ("rule_set_id", own.Id.ToString()), ("name", "Spotify"), ("match", "app"), ("values", JsonValue.Arr("Spotify.exe")), ("route", "direct"));
        var rule = host.Data.Routing.RuleSets[0].Rules[0];
        Assert.Equal(["Spotify.exe"], rule.Values);
        Assert.Equal(RouteTarget.Direct, rule.Route);
        await Refused("add_rule", ("rule_set_id", own.Id.ToString()), ("match", "ip"), ("values", JsonValue.Arr("not-an-ip")), ("route", "vpn"));
        await Refused("add_rule", ("rule_set_id", own.Id.ToString()), ("match", "app"), ("values", JsonValue.Arr("^(broken")), ("route", "vpn"));
        await Good("update_rule", ("rule_id", rule.Id.ToString()), ("route", "proxy"), ("enabled", false));
        Assert.Equal((RouteTarget.Proxy, false), (host.Data.Routing.RuleSets[0].Rules[0].Route, host.Data.Routing.RuleSets[0].Rules[0].IsEnabled));
        var preset = host.Data.Routing.RuleSets.First(s => s.Remote is not null);
        await Refused("add_rule", ("rule_set_id", preset.Id.ToString()), ("match", "website"), ("values", JsonValue.Arr("x.com")), ("route", "vpn"));
        Assert.Equal(3, host.Activity.Count);
        // Undo needs the rules as they were: an edit must not touch them.
        Assert.Empty(host.Activity[1].RoutingBefore!.RuleSets[0].Rules);
        await Good("delete_rule_set", ("rule_set_id", own.Id.ToString()));
        Assert.DoesNotContain(host.Data.Routing.RuleSets, s => s.Id == own.Id);
    }

    [Fact]
    public async Task OnlyLookMeansOnlyLook()
    {
        host.Permission = AgentPermission.ReadOnly;
        await Refused("create_rule_set", ("name", "X"));
        await Refused("request_change", ("action", "set_mode"), ("mode", "vpn"), ("reason", "test"));
    }

    [Fact]
    public async Task ProtectionChangesNeedThePerson()
    {
        foreach (var name in new[] { "set_mode", "pause", "resume", "use_proxy", "use_vpn", "select_server" }) await Refused(name, ("mode", "off"));
        await Refused("request_change", ("action", "set_mode"), ("mode", "off"), ("reason", "test"));
        await Refused("request_change", ("action", "set_mode"), ("mode", "vpn"));
        var before = host.Data.Mode;
        var ask = await Good("request_change", ("action", "set_mode"), ("mode", "vpn"), ("reason", "Telegram needs the VPN"));
        Assert.Equal("pending", ask["status"]?.Str);
        Assert.Equal((before, RoutingMode.Vpn), (host.Data.Mode, host.AgentChangeRequest?.Mode));
        var status = await Good("get_status");
        Assert.Equal("pending", status["change_request"]?["status"]?.Str);
        Assert.False(status["agent_can_change_protection"]?.Bool);
    }

    [Fact]
    public async Task RuleEditsSayWhenTheyApply()
    {
        host.Data.Mode = RoutingMode.Proxy;
        Assert.Contains("Split", (await Good("create_rule_set", ("name", "Work")))["note"]?.Str);
        Assert.Equal(RoutingMode.Proxy, host.Data.Mode);
    }

    [Theory]
    [InlineData("process", "Telegram", "vpn")]
    [InlineData("process", @"C:\Apps\Telegram.exe", "vpn")]
    [InlineData("ip", "192.168.1.10", "direct")]
    [InlineData("ip", "149.154.167.51", "vpn")]
    [InlineData("domain", "api.openai.com", "proxy")]
    [InlineData("domain", "web.whatsapp.com", "proxy")]
    public async Task RoutesAreExplained(string what, string value, string route)
    {
        if (OperatingSystem.IsLinux()) value = value.Replace(@"C:\Apps\Telegram.exe", "/opt/telegram/Telegram", StringComparison.Ordinal);
        Assert.Equal(route, (await Good("explain_route", (what, value)))["route"]?.Str);
    }

    [Fact]
    public async Task PortsAndDatabasesAreExplained()
    {
        Assert.Equal("vpn", (await Good("explain_route", ("domain", "github.com"), ("port", 22)))["route"]?.Str);
        Assert.NotEmpty((await Good("explain_route", ("domain", "api.openai.com")))["earlier_rules_that_may_match"]!.Items!);
    }

    [Fact]
    public void CredentialsAreHiddenEvenWhenUnknown()
    {
        var text = new Redactor().Redact("""
            socks5://bob:hunter2@10.0.0.1:1080 then vless://abc@host:443?x=1 and "password": "p@ss" Authorization: Bearer abc.def.ghi
            3f2b1c4d-1111-4222-8333-444455556666 https://sub.example/api/v1/client/AbCdEfGhIjKlMnOpQrStUvWxYz123456 ?token=zzz
            """);
        Assert.All(["hunter2", "bob:", "vless://abc", "p@ss", "abc.def.ghi", "3f2b1c4d-1111", "AbCdEfGhIjKlMnOpQrStUvWxYz123456", "=zzz"], leak => Assert.DoesNotContain(leak, text));
    }

    // MARK: the bridge

    [Fact]
    public async Task TheBridgeTalksToTheApp()
    {
        using var stop = new CancellationTokenSource();
        var name = AgentChannel.Name(Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString()));
        var service = new AgentService(host);
        var serving = AgentChannel.Serve(name, service.Handle, stop.Token);
        using var client = new AgentClient(name);
        for (var i = 0; i < 20 && !await client.Connect(); i++) { }
        var server = new McpServer("1.0", client.Send);
        var hello = JsonValue.Parse((await server.Handle("""{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"""))!);
        Assert.Equal("2025-03-26", hello["result"]?["protocolVersion"]?.Str);
        Assert.Null(await server.Handle("""{"jsonrpc":"2.0","method":"notifications/initialized"}"""));
        var status = JsonValue.Parse((await server.Handle("""{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_status"}}"""))!);
        Assert.Equal("connected", status["result"]?["structuredContent"]?["status"]?.Str);
        var unknown = JsonValue.Parse((await server.Handle("""{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"nope"}}"""))!);
        Assert.True(unknown["result"]?["isError"]?.Bool);
        await stop.CancelAsync();
        await serving.WaitAsync(TimeSpan.FromSeconds(5));
    }

    // MARK: rules for apps

    static bool Matches(string app, string program) => new AppTarget(app, "x").RuleValues.All(v => Regex.IsMatch(program, KitExporter.ProgramPattern(v)));

    [Theory]
    [InlineData(@"C:\Program Files\Telegram Desktop\Telegram.exe", @"c:\program files\telegram desktop\updater.exe", true)]
    [InlineData(@"C:\Program Files\Telegram Desktop\Telegram.exe", @"C:\Program Files\Telegram Desktop Old\Telegram.exe", false)]
    [InlineData(@"C:\Program Files\Google\Chrome\Application\chrome.exe", @"C:\Program Files\Google\Chrome\Application\140.0\helper.exe", true)]
    [InlineData(@"C:\Users\d\AppData\Local\Discord\app-1.0.9\Discord.exe", @"C:\Users\d\AppData\Local\Discord\app-1.0.12\Discord.exe", true)]
    [InlineData(@"C:\Windows\System32\curl.exe", @"C:\Windows\System32\svchost.exe", false)]
    [InlineData(@"C:\Users\d\Desktop\tool.exe", @"C:\Users\d\Desktop\other.exe", false)]
    [InlineData(@"C:\Program Files\A.B (1)\a.exe", @"C:\Program Files\AxB (1)\a.exe", false)]
    [InlineData(@"C:\Program Files\WindowsApps\Claude_1.2.3.0_x64__abc123\app\Claude.exe", @"C:\Program Files\WindowsApps\Claude_1.9.0.0_x64__abc123\app\Claude.exe", true)]
    [InlineData(@"C:\Program Files\WindowsApps\Claude_1.2.3.0_x64__abc123\app\Claude.exe", @"C:\Program Files\WindowsApps\Other_1.2.3.0_x64__abc123\app\Other.exe", false)]
    public void ARuleCoversTheWholeApp(string app, string program, bool matches)
    {
        Assert.True(Matches(app, app));
        Assert.Equal(matches, Matches(app, program));
        Assert.All(new AppTarget(app, "x").RuleValues, v => Assert.True(RuleValidation.IsValid(v, MatchKind.App)));
    }

    [Theory]
    [InlineData(@"C:\Program Files\A.B (1)\a.exe", "A.B (1)")]
    [InlineData(@"C:\Program Files\WindowsApps\Claude_1.2.3.0_x64__abc123\app\Claude.exe", "Claude")]
    [InlineData(@"C:\Windows\System32\curl.exe", "curl.exe")]
    public void PatternsReadAsNames(string app, string label) => Assert.Equal(label, AppTarget.Label(new AppTarget(app, "x").RuleValues[0]));

    [Theory]
    [InlineData("https://www.Example.com/a?b", "example.com")]
    [InlineData("example.com:8080", "example.com")]
    [InlineData("hello", null)]
    [InlineData("10.0.0.1", null)]
    [InlineData("geosite:openai", null)]
    [InlineData("пример.рф", "xn--e1afmkfd.xn--p1ai")]
    public void ALinkBecomesTheNameOfItsSite(string raw, string? site) => Assert.Equal(site, RuleValidation.SiteName(raw));

    [Theory]
    [InlineData("example.com", MatchKind.Website, true)]
    [InlineData("geosite:openai", MatchKind.Website, true)]
    [InlineData("not a domain", MatchKind.Website, false)]
    [InlineData("149.154.160.0/20", MatchKind.Ip, true)]
    [InlineData("2001:db8::/32", MatchKind.Ip, true)]
    [InlineData("1.2.3.4/33", MatchKind.Ip, false)]
    [InlineData("1", MatchKind.Ip, false)]
    [InlineData("geoip:ru", MatchKind.Ip, true)]
    [InlineData("443", MatchKind.Port, true)]
    [InlineData("70000", MatchKind.Port, false)]
    public void ValuesAreChecked(string value, MatchKind kind, bool valid) => Assert.Equal(valid, RuleValidation.IsValid(value, kind));

    // MARK: support

    /// <summary>Hashes of the grids the Mac encoder draws; its own tests read them back with the system's scanner.</summary>
    [Theory]
    [InlineData(1, "8c831c109964a381")]
    [InlineData(2, "b3a0cf898fa46790")]
    [InlineData(5, "5910d1e2cb3780c4")]
    [InlineData(7, "bed2f91a9d04febe")]
    [InlineData(10, "20f8bfa2df9acac1")]
    [InlineData(14, "79ff98f63314acdd")]
    [InlineData(15, "4a455ec97a85db93")]
    public void QrCodesAreTheSameAsOnTheMac(int version, string hash)
    {
        var text = string.Concat(Enumerable.Repeat("Ab9/", 40))[..(version == 1 ? 6 : version * 7)];
        var bits = string.Concat(QrEncoder.Grid(text, version)!.Cast<bool>().Select(b => b ? '1' : '0'));
        Assert.Equal(hash, Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(bits)))[..16]);
    }

    [Fact]
    public void CoinNamesFollowTheRule()
    {
        Assert.Equal("USDT(TRC-20)", new SupportCurrency("USDT", "tron", "").Title);
        Assert.Equal("BTC", new SupportCurrency("BTC", "bitcoin", "").Title);
        Assert.Equal("a?amount=10", new SupportCurrency("X", "tron", "a", "{address}?amount={amount}").Payload(10));
        Assert.Equal("a", new SupportCurrency("X", "tron", "a").Payload(null));
    }

    [Fact]
    public void ContactLinks()
    {
        var c = new SupportContact("example_bot", "a.b@example.com");
        Assert.Equal($"https://t.me/example_bot?start={(OperatingSystem.IsLinux() ? "linux" : "win")}_2-8-0_10-0-19045", c.TelegramUrl("2.8.0", "10.0.19045"));
        Assert.Equal("https://t.me/example_bot", c.TelegramUrl("2.8 beta", "10"));
        Assert.Equal("mailto:a.b@example.com?subject=%D0%94%D0%B0%20%26%20%D0%BD%D0%B5%D1%82%3F&body=1%2B1%0D%0A2", c.MailUrl("Да & нет?", "1+1\n2"));
        Assert.True(new SupportContact("", "").IsEmpty);
        Assert.True(new SupportContact("bot?x=1", "a@b?bcc=c@d.e").IsEmpty);
    }
}
