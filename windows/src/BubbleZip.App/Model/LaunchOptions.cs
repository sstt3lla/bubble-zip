using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>Command-line switches. `--sandbox` runs the app against a simulated PC in its own data folder;
/// nothing on the real system is read or changed.</summary>
public sealed record LaunchOptions
{
    public bool Sandbox { get; init; }
    public string? DataFolder { get; init; }
    /// <summary>demo, proxy, vpn, error, paused, off, fresh, wall-down, service-stopped, update, not-installed, conflicts…</summary>
    public string? Scenario { get; init; }
    public AppTab? Tab { get; init; }
    public string? RuleSet { get; init; }
    public int? SetupStep { get; init; }
    public bool? Dark { get; init; }
    public AppLanguage? Language { get; init; }
    /// <summary>Started with Windows or by an agent: only the icon near the clock appears.</summary>
    public bool Background { get; init; }
    /// <summary>For tests: how long the simulated PC thinks.</summary>
    public TimeSpan? EngineDelay { get; init; }

    public static LaunchOptions Parse(IReadOnlyList<string> args)
    {
        var o = new LaunchOptions();
        for (var i = 0; i < args.Count; i++)
        {
            string? Next() => i + 1 < args.Count ? args[++i] : null;
            o = args[i] switch
            {
                "--sandbox" => o with { Sandbox = true },
                "--data" => o with { DataFolder = Next() },
                "--scenario" => o with { Scenario = Next(), Sandbox = true },
                "--tab" => o with { Tab = Enum.TryParse<AppTab>(Next(), true, out var t) ? t : null },
                "--rule-set" => o with { RuleSet = Next() },
                "--setup" => o with { SetupStep = int.TryParse(Next(), out var n) ? n : 0 },
                "--appearance" => o with { Dark = Next() == "dark" },
                "--language" => o with { Language = Next() == "ru" ? AppLanguage.Ru : AppLanguage.En },
                "--background" => o with { Background = true },
                _ => o,
            };
        }
        return o;
    }
}

/// <summary>Ready states of the sandbox, to look at every screen.</summary>
public static class Scenarios
{
    public static AppData Apply(string scenario, SandboxEngine engine, ISecretStore secrets)
    {
        var w = SandboxWorld.Demo();
        var data = SampleData.Make(secrets);
        w.On = w.Running = w.WallUp = true;
        w.LatestVersion = scenario is "update" or "demo" ? "9.0" : null;
        void NotSetUp() => w.Installed = w.On = w.Running = w.WallUp = false;
        void Mode(RoutingMode m) => data.Mode = data.LastActiveMode = m;
        switch (scenario)
        {
            case "demo": data.Settings.LastUpdateCheck = DateTimeOffset.Now; break;
            case "proxy": Mode(RoutingMode.Proxy); break;
            case "vpn": Mode(RoutingMode.Vpn); break;
            case "error": w.Latency["185.143.0.12"] = -1; break;
            case "vpn-error":
                Mode(RoutingMode.Vpn);
                foreach (var name in new[] { "Netherlands 2", "Netherlands 1", "Germany 1", "Finland 1" }) w.Latency[name] = -1;
                break;
            case "paused": data.Pause = new(PauseKind.Until, DateTimeOffset.Now.AddMinutes(30)); break;
            case "off": data.Mode = RoutingMode.Off; w.On = w.Running = w.WallUp = false; break;
            case "service-stopped": w.Running = false; break;
            case "wall-down": w.WallUp = false; break;
            case "not-installed": NotSetUp(); break;
            case "cleanest": data.ActiveVpn!.PrefersCleanest = true; break;
            case "ip-flagged": w.ProxyIpFlagged = true; break;
            case "other-vpn": w.VpnPrograms = ["Happ"]; break;
            case "conflicts":
                data = AppModel.NewUserData();
                NotSetUp();
                w.KitInstalled = w.ForeignSingBox = w.Tailscale = w.FirewallOpen = true;
                w.ConnectedSystemVpn = "Work VPN";
                w.VpnPrograms = ["Hiddify"];
                w.SystemProxy = "127.0.0.1:7890";
                break;
            case "fresh": data = AppModel.NewUserData(); NotSetUp(); break;
        }
        engine.Save(w);
        return data;
    }
}
