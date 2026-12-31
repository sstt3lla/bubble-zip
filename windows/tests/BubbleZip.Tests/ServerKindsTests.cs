using System.Diagnostics;
using System.Runtime.CompilerServices;
using BubbleZip.Core;

namespace BubbleZip.Tests;

/// <summary>2.7.7: every ordinary kind of VPN server and every ordinary form of a subscription. Port of ServerKindsTests.swift.</summary>
public class ServerKindsTests
{
    static JsonValue Fixture(string name) => JsonValue.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Fixtures", name)));

    static string Vendor([CallerFilePath] string file = "") => Path.GetFullPath(Path.Combine(Path.GetDirectoryName(file)!, "..", "..", "..", "build", "vendor"));
    static bool HasEngines => !OperatingSystem.IsWindows() && File.Exists(Path.Combine(Vendor(), "sing-box")) && File.Exists(Path.Combine(Vendor(), "xray"));

    static Func<JsonValue, string?> Ask(string file, params string[] arguments) => config =>
    {
        using var p = Process.Start(new ProcessStartInfo(Path.Combine(Vendor(), file), arguments) { RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true })!;
        var (output, error) = (p.StandardOutput.ReadToEndAsync(), p.StandardError.ReadToEndAsync());
        try { p.StandardInput.Write(config.ToJson()); p.StandardInput.Close(); } catch (IOException) { }
        p.WaitForExit();
        return p.ExitCode == 0 ? null : (error.Result + output.Result).Trim();
    };
    static readonly Func<JsonValue, string?> SingBox = Ask("sing-box", "check", "-c", "stdin"), Xray = Ask("xray", "run", "-test", "-config", "stdin:");

    /// <summary>The Mac app reads the same subscriptions and wrote this file (ServerKindsTests.swift).</summary>
    [Fact]
    public void EverySubscriptionIsReadAsOnMac()
    {
        var expected = Fixture("subscriptions-expected.json");
        foreach (var (name, body) in Fixture("subscriptions.json").Fields!)
        {
            JsonValue actual;
            try
            {
                var (servers, outbounds) = LinkParser.ServersOf(body.Str!);
                Assert.All(servers, s => Assert.Equal(s.IsSupported, outbounds.ContainsKey(s.Id)));
                actual = JsonValue.Arr(servers.Select(s => JsonValue.Obj(("id", s.Id), ("name", s.Name),
                    ("outbound", outbounds.GetValueOrDefault(s.Id)), ("xray", Bridged(s.Id, outbounds)), ("reason", s.UnsupportedReason))));
            }
            catch (CoreException e) { actual = JsonValue.Obj(("error", e.Message)); }
            var wanted = expected[name]!;
            Assert.Equal(wanted.Items?.Count, actual.Items?.Count);
            foreach (var (a, b) in (wanted.Items ?? [wanted]).Zip(actual.Items ?? [actual])) Assert.Equal(a.ToJson(), a == b ? a.ToJson() : b.ToJson());
        }
    }

    static JsonValue? Bridged(string id, Dictionary<string, JsonValue> outbounds) =>
        outbounds.TryGetValue(id, out var saved) && XrayBridge.Opened(saved) is var real && XrayBridge.Carries(real)
            ? XrayBridge.Config([(id, real)], XrayBridge.Ports.Service)["outbounds"]!.Items!.First(o => o["tag"]?.Str == id) : null;

    [Fact]
    public void TheEnginesTakeEveryServer()
    {
        if (!HasEngines) return; // they ship with the app; on Windows the live check runs them
        foreach (var (name, body) in Fixture("subscriptions.json").Fields!)
        {
            Dictionary<string, JsonValue> outbounds;
            try { outbounds = LinkParser.ServersOf(body.Str!).Outbounds; } catch (CoreException) { continue; }
            // Keys in the examples are made up; these need real ones.
            var refused = ServerCheck.Refused(outbounds, SingBox, Xray).Where(r => !r.Key.Contains("encrypted") && !r.Key.Contains("pin")).ToList();
            Assert.True(refused.Count == 0, $"{name}: {string.Join("; ", refused)}");
        }
    }

    [Fact]
    public void OneBadServerDoesNotTakeTheOthers()
    {
        // Engines that answer as the real ones do: with the number, and without it.
        string? Box(JsonValue c) => c["outbounds"]!.Items!.ToList().FindIndex(o => o["password"]?.Str == "bad") is >= 0 and var i ? $"FATAL[0000] outbounds[{i}].tls: unknown thing" : null;
        string? X(JsonValue c) => c["outbounds"]!.Items!.Any(o => o.ToJson().Contains("nonsense")) ? "Failed to start: bad encryption" : null;
        var all = Enumerable.Range(0, 40).ToDictionary(i => $"s-{i}", i => JsonValue.Obj(("type", "trojan"), ("server", "h"), ("server_port", 1), ("password", i is 7 or 31 ? "bad" : "good")));
        for (var i = 0; i < 9; i++) all[$"x-{i}"] = XrayBridge.Sealed(LinkParser.ParseServer($"vless://11111111-2222-4333-8444-555555555555@h:1?encryption={(i == 4 ? "nonsense" : "mlkem")}").Outbound!);
        Assert.Equal(["s-31", "s-7", "x-4"], ServerCheck.Refused(all, Box, X).Keys.Order(StringComparer.Ordinal));
    }

    /// <summary>2.7.6 starts Xray for VLESS over XHTTP only. It must skip the other Xray servers, not fail on them.</summary>
    [Fact]
    public void OlderVersionsSkipWhatTheyCannotStart()
    {
        foreach (var ob in LinkParser.ServersOf(Fixture("subscriptions.json")["links"]!.Str!).Outbounds.Values)
        {
            var real = XrayBridge.Opened(ob);
            var old = real["transport"]?["type"]?.Str == "xhttp" && real["type"]?.Str == "vless";
            Assert.Equal(!XrayBridge.Carries(real) || old, ob.Fields is not null);
        }
    }

    /// <summary>Xray gets out through sing-box only, whatever carries the server.</summary>
    [Fact]
    public void EveryXrayServerGoesBackThroughSingBox()
    {
        var carried = LinkParser.ServersOf(Fixture("subscriptions.json")["links"]!.Str!).Outbounds.Select(o => (o.Key, XrayBridge.Opened(o.Value))).Where(o => XrayBridge.Carries(o.Item2)).ToList();
        Assert.True(carried.Count >= 9);
        Assert.All(XrayBridge.Config(carried, XrayBridge.Ports.Service)["outbounds"]!.Items!.Where(o => o["tag"]?.Str is not ("drop" or "via")),
            o => Assert.Equal("via", o["streamSettings"]?["sockopt"]?["dialerProxy"]?.Str));
    }

    [Fact]
    public void AutoLeavesOutServersNobodyChecks()
    {
        var (servers, _) = LinkParser.Servers(["trojan://p@h.example:443#A", "hy2://p@h.example:443?insecure=1#B"]);
        var sub = new VpnSubscription { Name = "x", Servers = servers };
        sub.KeepUnverifiedOutOfAuto(servers);
        Assert.Equal(["A"], sub.AutomaticServers.Select(s => s.Name));
    }
}
