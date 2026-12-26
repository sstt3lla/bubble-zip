using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>What is checked while the app runs: connections, the VPN server in use, notifications, scheduled updates.</summary>
public sealed partial class AppModel
{
    readonly Dictionary<string, int> failures = [];
    /// <summary>The server with the best IP score, when the active VPN chooses by it.</summary>
    string? cleanestServerId;
    public string? CleanestServerId => cleanestServerId;
    /// <summary>Servers that stopped answering are left out for a while, so that a shaky one does not make the VPN jump back and forth.</summary>
    readonly Dictionary<string, DateTimeOffset> serverAvoidUntil = [];
    readonly HashSet<string> notifiedIssues = [];
    /// <summary>Subscriptions with skipped servers that were already read again since this launch.</summary>
    readonly HashSet<Guid> rereadSubscriptions = [];
    ProtectionStatus? lastStatus;
    bool checkedForUpdateSinceLaunch;

    /// <summary>VPN mode leaves the proxy out of the config, so nothing can fall back to it.</summary>
    public bool ProxyIsInConfig => Data.Mode != RoutingMode.Vpn;

    public async Task MeasureHealth()
    {
        if (!Snapshot.Running || Data.Mode == RoutingMode.Off)
        {
            Latency.Clear();
            failures.Clear();
            OutboundDown = false;
            Notify();
            return;
        }
        // Only what sing-box uses is measured. The others read as “not checked”:
        // pinging them directly would show the real address.
        foreach (var p in Data.Proxies.Where(p => p.Id != Data.ActiveProxyId || Data.Pause is not null || !ProxyIsInConfig))
        {
            Latency.Remove(p.Id.ToString());
            failures[p.Id.ToString()] = 0;
        }
        var checks = new List<Task>();
        async Task Check(string key, string tag)
        {
            var ms = await Engine.Latency(tag);
            Latency[key] = LatencyState.Of(ms);
            failures[key] = ms is null ? failures.GetValueOrDefault(key) + 1 : 0;
        }
        // Right after a switch the service still answers for the old proxy.
        if (Data.Pause is null && !Transitioning && ProxyIsInConfig && Data.ActiveProxy is { } active) checks.Add(Check(active.Id.ToString(), KitExporter.ProxyTag));
        foreach (var s in Data.ActiveVpn?.SupportedServers ?? []) checks.Add(Check(s.Id, s.Id));
        await Task.WhenAll(checks);
        if (!Snapshot.Running || Data.Mode == RoutingMode.Off) return;
        // VPN card: the server in use.
        if (Data.ActiveVpn is not null)
            Latency["vpn"] = ChosenVpnServerId is { } id && Latency.TryGetValue(id, out var l) ? l : LatencyState.Of(null);
        var threshold = IsSandbox ? 1 : 2;
        bool Down(string? key) => key is not null && failures.GetValueOrDefault(key) >= threshold;
        OutboundDown = MainRoute switch
        {
            RouteTarget.Proxy => Down(Data.ActiveProxyId?.ToString()),
            // Automatic choice: down only when every server is down.
            RouteTarget.Vpn when Data.ActiveVpn is { IsAutomaticSelection: true } vpn => vpn.AutomaticServers.Count > 0 && vpn.AutomaticServers.All(s => Down(s.Id)),
            RouteTarget.Vpn => Down(ActiveVpnServerId),
            _ => false,
        };
        EvaluateNotifications();
        Notify();
    }

    public LatencyState? LatencyOf(string key) => Latency.TryGetValue(key, out var l) ? l : null;

    // MARK: notifications

    void EvaluateNotifications()
    {
        var s = Status;
        var before = lastStatus;
        lastStatus = s;
        if (Notifier is not { } n) return;
        if (s.Kind == StatusKind.NoConnection && !WallIsDown && before != s && Data.Settings.NotifyConnectionProblems) n.ConnectionLost(s.Reason);
        if (!WallIsDown) notifiedIssues.Remove("leak");
        else if (Data.Settings.NotifyLeakProtection && notifiedIssues.Add("leak")) n.LeakReset();
    }

    // MARK: background

    async Task BackgroundMaintenance()
    {
        if (!MayUseNetwork) return;
        // Subscriptions on their interval; new servers are announced.
        foreach (var sub in Data.Subscriptions.Where(s => s is { IsEnabled: true, Kind: SubscriptionKind.Subscription }).ToList())
        {
            // A newer app may support servers an older one skipped: read the list again once per launch.
            var reread = sub.UnsupportedServers.Count > 0 && rereadSubscriptions.Add(sub.Id);
            if (reread || sub.UpdateInterval.Interval() is { } every && DateTimeOffset.Now - (sub.LastUpdated ?? default) >= every)
                await RefreshSubscription(sub.Id, quiet: true);
        }
        if (Data.Routing.PresetsAutoUpdate && Data.Routing.RuleSets.Where(s => s.Remote is not null).Select(s => s.LastUpdated ?? default).DefaultIfEmpty(DateTimeOffset.Now).Min() is var oldest
            && DateTimeOffset.Now - oldest > TimeSpan.FromDays(1)) await UpdatePresets();
        // Once at every launch, then every few hours while the app runs.
        if (!checkedForUpdateSinceLaunch || DateTimeOffset.Now - (Data.Settings.LastUpdateCheck ?? default) > TimeSpan.FromHours(6))
        {
            checkedForUpdateSinceLaunch = true;
            await CheckForUpdates(userInitiated: false);
        }
    }

    // MARK: which VPN server the running sing-box uses

    /// <summary>Keeps the running sing-box on the chosen server. Switched live, so a new choice restarts nothing.
    /// The cleanest server is never written to the config: after a restart sing-box begins with the fastest one
    /// and this puts the choice back. `now`: the user chose this moment, with the server list sing-box already runs.
    /// Only then open connections are closed, so that everything moves to the new address.</summary>
    async Task FollowSelection(bool now = false)
    {
        if (Data.ActiveVpn is not { } vpn || !Snapshot.Running || Transitioning) { cleanestServerId = null; return; }
        if (!now && configPending) return;
        if (!vpn.ChoosesCleanest)
        {
            cleanestServerId = null;
            await Use(vpn.SelectedServer ?? KitExporter.VpnFastestTag, vpn, now);
            return;
        }
        foreach (var s in vpn.AutomaticServers.Where(s => IsServerDown(s.Id))) serverAvoidUntil[s.Id] = DateTimeOffset.Now.AddMinutes(10);
        var best = CleanestServer.Pick(vpn.AutomaticServers.Select(s => new CleanestServer.Candidate(s.Id, IpScoreOf(vpn, s.Id)?.Score,
            LatencyOf(s.Id) is { Kind: LatencyKind.Value } l ? l.Ms : null, serverAvoidUntil.GetValueOrDefault(s.Id) > DateTimeOffset.Now)), cleanestServerId);
        // Connections to a server that stopped answering would only hang.
        var closing = now || cleanestServerId is { } old && IsServerDown(old);
        if (await Use(best ?? KitExporter.VpnFastestTag, vpn, closing)) cleanestServerId = best;
    }

    /// <summary>False when sing-box did not switch or the user has chosen something else in the meantime.</summary>
    async Task<bool> Use(string target, VpnSubscription vpn, bool closingOld)
    {
        var (selected, cleanest, servers) = (vpn.SelectedServer, vpn.ChoosesCleanest, vpn.Servers);
        if (await Engine.CurrentServer(KitExporter.VpnTag) is not { } current) return false;
        if (Data.ActiveVpn is not { } now || now.Id != vpn.Id || now.SelectedServer != selected || now.ChoosesCleanest != cleanest || !Same(now.Servers, servers)) return false;
        if (current == target) return true;
        try { await Engine.SelectServer(target, KitExporter.VpnTag, closingOld); return true; }
        catch (Exception e) when (IsExpected(e)) { return false; }
    }

    /// <summary>A live switch is possible: sing-box runs the server list the user sees.</summary>
    bool CanSwitchLive => Snapshot.Running && !configPending;

    /// <summary>After an update of the server list everything known about a server follows it to its new id.</summary>
    void ServersMoved(Dictionary<string, string> moved, List<VpnServer> old, Guid subscription)
    {
        if (old.All(s => moved.GetValueOrDefault(s.Id) == s.Id)) return;
        string Key(string id) => ScoreTarget.Vpn(subscription, id).Key;
        void Move<T>(Dictionary<string, T> values, Func<string, string> name)
        {
            var known = new List<(string Id, T Value)>();
            foreach (var s in old) if (values.Remove(name(s.Id), out var v)) known.Add((s.Id, v));
            foreach (var (id, value) in known) if (moved.TryGetValue(id, out var fresh)) values[name(fresh)] = value;
        }
        Move(IpScores, Key);
        Move(ScoreErrors, Key);
        Move(scoreRetry, Key);
        Move(scoreExitChecked, Key);
        SaveIpScores();
        if (subscription != Data.ActiveVpnId) return;
        Move(Latency, id => id);
        Move(failures, id => id);
        Move(serverAvoidUntil, id => id);
        cleanestServerId = cleanestServerId is { } c ? moved.GetValueOrDefault(c) : null;
        CurrentVpnServer = CurrentVpnServer is { } v ? moved.GetValueOrDefault(v) : null;
    }

    /// <summary>Two unanswered checks in a row.</summary>
    bool IsServerDown(string id) => failures.GetValueOrDefault(id) >= 2;
}
