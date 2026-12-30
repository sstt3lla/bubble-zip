namespace BubbleZip.Core;

/// <summary>The state of the PC as far as protection is concerned. DNS needs no fixing as on the Mac: while the
/// tunnel is up, Windows asks its server, and the wall closes the router's.</summary>
public sealed record SystemSnapshot
{
    /// <summary>The background service answers.</summary>
    public bool ServiceReady { get; init; } = true;
    /// <summary>Protection was set up at least once.</summary>
    public bool Installed { get; init; }
    /// <summary>The person turned protection on; the service keeps it so by itself.</summary>
    public bool TurnedOn { get; init; }
    public bool Running { get; init; }
    public bool TunnelUp { get; init; }
    public bool WallUp { get; init; }
    /// <summary>The service looked and the wall is not there. No answer is not the same: then both are false.</summary>
    public bool WallMissing { get; init; }
    public long LogSize { get; init; }
    /// <summary>Another VPN that breaks routing.</summary>
    public string? OtherVpn { get; init; }
}

public enum StepState { Pending, Running, Passed, Failed, Skipped }

public sealed record TestStep(TestStep.StepKind Kind, StepState State = StepState.Pending, string? Detail = null)
{
    public enum StepKind { ProxyResponds, AddressChanges, EncryptedDns }

    public string Title => Kind switch
    {
        StepKind.ProxyResponds => L("The connection responds"),
        StepKind.AddressChanges => L("Your address changes"),
        _ => L("Encrypted DNS works"),
    };
}

/// <summary>
/// Everything that touches the system goes through an engine. The real one talks to the service
/// and to sing-box; the sandbox simulates the whole world, so every state can be seen without
/// changing the PC.
/// </summary>
public interface IProtectionEngine
{
    bool IsSandbox { get; }

    Task<SystemSnapshot> Snapshot();
    /// <summary>The first start: wall up, engines on, and a check that the internet answers through them.</summary>
    Task Install(byte[] config);
    /// <summary>Wall up, engines on, with a fresh config.</summary>
    Task Start(byte[] config);
    /// <summary>Engines off, wall down. Never one without the other.</summary>
    Task Stop();
    /// <summary>New config, wall stays up. The engines restart, unless only the chosen VPN server differs: that one is switched live.</summary>
    Task Apply(byte[] config);
    /// <summary>The wall alone: it goes up before another VPN is closed, so nothing slips out in between.</summary>
    Task RaiseWall();
    Task RepairLeakProtection();
    Task<IReadOnlyList<string>> Log(int lines);
    Task ClearLog();
    /// <summary>Puts back everything Bubble Zip changed in Windows and turns protection off.</summary>
    Task Uninstall();

    /// <summary>Delay through an outbound of the running service; null when it is off or does not answer.</summary>
    Task<int?> Latency(string tag, string? host = null);
    Task<TrafficSnapshot?> Traffic();
    Task<IReadOnlyList<LiveConnection>> LiveConnections();
    /// <summary>The server a group currently uses (`vpn-fastest` → `vless-3-…`).</summary>
    Task<string?> CurrentServer(string group);
    /// <summary>Switches the group live. Open connections stay on the old server unless `closingOld`.</summary>
    Task SelectServer(string id, string group, bool closingOld);

    /// <summary>Setup Assistant: runs sing-box on a local test port only.</summary>
    Task<bool> RunSafeTest(byte[] config, Action<TestStep> update);

    /// <summary>What already on the PC would clash with Bubble Zip.</summary>
    Task<IReadOnlyList<CompatibilityFinding>> InspectCompatibility();
    /// <summary>Applies the fix of one finding (only after the person ticked it).</summary>
    Task Fix(CompatibilityFinding finding);

    /// <summary>The app's own requests go through the proxy or the VPN while the service runs, never around them.</summary>
    Task<byte[]> Fetch(string url, CancellationToken ct = default);
    /// <summary>Downloads a file the same way.</summary>
    Task Download(string url, string path, IProgress<double>? progress = null, CancellationToken ct = default);
    /// <summary>Downloads a VPN subscription the way subscription apps do, so panels that check them answer.</summary>
    Task<byte[]> FetchSubscription(string url, string deviceId, CancellationToken ct = default);
    /// <summary>Servers the engines would refuse, with the reasons. Empty when they could not be asked.</summary>
    Task<Dictionary<string, string>> RefusedServers(IReadOnlyDictionary<string, JsonValue> outbounds) => Task.FromResult(new Dictionary<string, string>());
    /// <summary>GET through one connection only (the probe ports), for the IP score.</summary>
    Task<byte[]> Probe(string url, RouteTarget via, CancellationToken ct = default);
    /// <summary>The same through one VPN server that need not be in use. One server at a time.</summary>
    Task BeginServerProbe(string server);
    Task<byte[]> ProbeServer(string url, CancellationToken ct = default);
    /// <summary>While protection is off there is no connection to probe through. This starts a short-lived sing-box
    /// of the person's own (local port only, no system changes), and Probe then goes through it.</summary>
    Task BeginOfflineProbe(byte[] config);
    Task EndOfflineProbe();
    Task<ReleaseInfo?> CheckForUpdate(string currentVersion);
    /// <summary>Hands a downloaded installer to the service, which checks it and starts it.</summary>
    Task InstallUpdate(string path, string version, string signature);
}
