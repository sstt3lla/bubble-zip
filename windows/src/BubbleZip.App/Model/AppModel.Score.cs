using System.Diagnostics;
using System.Text.Json;
using BubbleZip.Core;
using Report = BubbleZip.Core.IpPassport.Report;
using Source = BubbleZip.Core.IpPassport.Source;

namespace BubbleZip.App;

public sealed record ScoreTarget(RouteTarget Route, Guid Id, string? Server)
{
    public static ScoreTarget Proxy(Guid id) => new(RouteTarget.Proxy, id, null);
    public static ScoreTarget Vpn(Guid id, string server) => new(RouteTarget.Vpn, id, server);
    public string Key => Server is null ? $"proxy:{Id}" : $"vpn:{Id}:{Server}";
}

/// <summary>
/// IP score of every proxy and of the VPN server in use.
///
/// When: at once after a connection is added or edited; again when the result is a day old; for the connection in
/// use the exit address is also read again every 30 minutes and the passport redone if it changed. A failed check is
/// repeated after 20 s, 1 min and 5 min. Checks run one at a time, the ones the user asked for first.
///
/// The proxy in use is measured through the running service. A server of the active VPN always goes through the check
/// port, also when it is the one in use: there it is held in place, while “Auto” may move the traffic to another server
/// at any moment. Everything else is measured through a short-lived sing-box of its own. So the lookups always leave
/// through the connection being judged. Connections with the same exit address share one result. Only a hash and a
/// masked form of the address are kept.
/// </summary>
public sealed partial class AppModel
{
    /// <summary>Reports by connection key (ip-scores.json).</summary>
    public Dictionary<string, Report> IpScores { get; private set; } = [];
    /// <summary>Keys being checked right now.</summary>
    public HashSet<string> Scoring { get; } = [];
    /// <summary>Why a score could not be measured, by target key.</summary>
    public Dictionary<string, string> ScoreErrors { get; } = [];
    /// <summary>Lookups that have answered in the check now running, by target key.</summary>
    public Dictionary<string, Dictionary<Source, IpPassport.Row>> ScoreAnswered { get; } = [];
    /// <summary>Checks the user asked for: they go first and redo everything.</summary>
    readonly HashSet<string> scoreForced = [];
    /// <summary>One check at a time; the others wait here.</summary>
    bool scoreTurnTaken;
    readonly List<(string Key, TaskCompletionSource Go)> scoreWaiting = [];
    readonly Dictionary<string, DateTimeOffset> scoreExitChecked = [];
    readonly Dictionary<string, (int Count, DateTimeOffset At)> scoreRetry = [];
    CancellationTokenSource? scoreWait;

    string IpScoresFile => Path.Combine(Store.Folder, "ip-scores.json");

    void LoadIpScores()
    {
        try
        {
            if (!File.Exists(IpScoresFile)) return;
            var saved = JsonSerializer.Deserialize<Dictionary<string, Report>>(File.ReadAllBytes(IpScoresFile)) ?? [];
            IpScores = saved.ToDictionary(p => p.Key, p => IpPassport.Rescored(p.Value, expectHosting: p.Key.StartsWith("vpn:", StringComparison.Ordinal)));
            // The same address was measured more than once: the newest result is right for all.
            foreach (var key in IpScores.Keys.ToList()) ShareIpScore(key);
        }
        catch (Exception e) when (e is IOException or JsonException) { }
    }

    void SaveIpScores()
    {
        try { AtomicFile.Write(IpScoresFile, JsonSerializer.SerializeToUtf8Bytes(IpScores)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        Notify();
    }

    /// <summary>The server the active VPN uses right now: pinned, the cleanest or the fastest.</summary>
    public string? ChosenVpnServerId => Data.ActiveVpn is { } vpn ? vpn.SelectedServer ?? (vpn.ChoosesCleanest ? cleanestServerId : null) ?? CurrentVpnServer : null;
    public string? ActiveVpnServerId => ChosenVpnServerId ?? Data.ActiveVpn?.AutomaticServers.FirstOrDefault()?.Id;

    public ScoreTarget? ProxyScoreTarget => Data.ActiveProxy is { } p ? ScoreTarget.Proxy(p.Id) : null;
    public ScoreTarget? VpnScoreTarget => Data.ActiveVpn is { } v && ActiveVpnServerId is { } s ? ScoreTarget.Vpn(v.Id, s) : null;

    public Report? IpScoreOf(Guid proxy) => IpScores.GetValueOrDefault(ScoreTarget.Proxy(proxy).Key);
    public Report? IpScoreOf(VpnSubscription vpn, string? server = null) =>
        (server ?? (vpn.Id == Data.ActiveVpnId ? ActiveVpnServerId : null)) is { } s ? IpScores.GetValueOrDefault(ScoreTarget.Vpn(vpn.Id, s).Key) : null;

    /// <summary>The connection carries traffic now, so its exit address is watched.</summary>
    bool IsLive(ScoreTarget t) => MayUseNetwork && (t.Server is null ? t.Id == Data.ActiveProxyId && ProxyIsInConfig : t == VpnScoreTarget);

    enum Way { Live, Server, Offline }

    /// <summary>How to reach the connection, or null and `WhyNot` says the reason.</summary>
    Way? WayTo(ScoreTarget t)
    {
        if (t.Server is null && IsLive(t)) return Way.Live;
        // A pause closes what goes through the proxy; the VPN keeps working.
        if (t.Server is { } server && Snapshot.Running && Data.Mode != RoutingMode.Off && !configPending
            && Data.ActiveVpn is { } vpn && vpn.Id == t.Id && vpn.SupportedServers.Any(s => s.Id == server)) return Way.Server;
        if (Data.Pause is not null) return null;
        // The wall lets out only the engines of the service; a check of one's own goes through the tunnel, so that has to be up.
        if (Snapshot.WallUp && !Snapshot.Running) return null;
        var known = t.Server is null ? Data.Proxies.Any(p => p.Id == t.Id && p.IsEnabled)
            : Data.Subscriptions.Any(s => s.Id == t.Id && s.SupportedServers.Any(x => x.Id == t.Server));
        return known ? Way.Offline : null;
    }

    string WhyNot() => Data.Pause is not null ? L("Protection is paused, so this connection cannot be checked. Resume it and try again.")
        : Snapshot.WallUp && !Snapshot.Running ? L("The wall is up and there is no connection, so nothing can be checked. Restart protection and try again.")
        : L("This connection is turned off. Turn it on and try again.");

    List<ScoreTarget> ScoreTargets
    {
        get
        {
            // The connections in use first.
            var o = Data.Proxies.Where(p => p.IsEnabled).OrderBy(p => p.Id != Data.ActiveProxyId).Select(p => ScoreTarget.Proxy(p.Id)).ToList();
            if (VpnScoreTarget is { } v) o.Add(v);
            // A server that does not answer would only hold up the others.
            if (Data.ActiveVpn is { ChoosesCleanest: true } vpn)
                o.AddRange(vpn.AutomaticServers.Where(s => !IsServerDown(s.Id)).Select(s => ScoreTarget.Vpn(vpn.Id, s.Id)).Where(t => t != VpnScoreTarget));
            return o;
        }
    }

    bool IsDue(ScoreTarget t)
    {
        if (scoreRetry.TryGetValue(t.Key, out var retry)) return DateTimeOffset.Now >= retry.At;
        if (IpScores.GetValueOrDefault(t.Key) is not { IsFresh: true, Score: not null }) return true;
        return IsLive(t) && DateTimeOffset.Now - scoreExitChecked.GetValueOrDefault(t.Key) >= IpPassport.ExitCheckEvery;
    }

    /// <summary>The background pass: whatever is due, one after another. Only behind a running protection:
    /// on its own the app never goes out directly.</summary>
    public async Task RefreshIpScores()
    {
        if (!MayUseNetwork) return;
        foreach (var t in ScoreTargets)
            if (WayTo(t) is not null && IsDue(t) && ScoreTargets.Contains(t)) await CheckIpScore(t, force: false);
    }

    /// <summary>A new or edited proxy: its old result goes, ping and score are measured at once.</summary>
    void ConnectionEdited(Guid id)
    {
        var t = ScoreTarget.Proxy(id);
        IpScores.Remove(t.Key);
        ScoreErrors.Remove(t.Key);
        scoreRetry.Remove(t.Key);
        Latency.Remove(id.ToString());
        SaveIpScores();
        _ = TestProxy(id, quiet: true);
        // The delay lets the service take the new settings first.
        _ = CheckIpScore(t, force: false, after: 1500);
    }

    /// <summary>`force`: the user asked, so the whole passport is redone. It always ends with a result or
    /// a reason in `ScoreErrors`, never with nothing.</summary>
    public async Task CheckIpScore(ScoreTarget target, bool force = true, int after = 0)
    {
        var key = target.Key;
        if (force)
        {
            // Spinners in the passport from the click on.
            scoreForced.Add(key);
            ScoreAnswered.TryAdd(key, []);
        }
        Notify();
        // The check already waiting or running takes the wish over.
        if (!Scoring.Add(key)) return;
        try
        {
            if (after > 0) await Task.Delay(after);
            await TakeScoreTurn(key);
            try
            {
                await RunIpScore(target);
                // Pressed while the background check was already past the point of looking.
                while (scoreForced.Contains(key)) await RunIpScore(target);
            }
            finally { EndScoreTurn(); }
        }
        finally
        {
            Scoring.Remove(key);
            ScoreAnswered.Remove(key);
            Notify();
        }
    }

    Task TakeScoreTurn(string key)
    {
        if (!scoreTurnTaken) { scoreTurnTaken = true; return Task.CompletedTask; }
        var go = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        scoreWaiting.Add((key, go));
        return go.Task;
    }

    /// <summary>Hands the turn over: first to what the user asked for.</summary>
    void EndScoreTurn()
    {
        if (scoreWaiting.Count == 0) { scoreTurnTaken = false; return; }
        var next = Math.Max(scoreWaiting.FindIndex(w => scoreForced.Contains(w.Key)), 0);
        var go = scoreWaiting[next].Go;
        scoreWaiting.RemoveAt(next);
        go.SetResult();
    }

    async Task RunIpScore(ScoreTarget target)
    {
        var key = target.Key;
        // A switch in the middle spoils a check; one the user asked for is done again.
        for (var attempt = 0; attempt < 3; attempt++)
        {
            // While the service is restarting it would answer for the old connection.
            for (var i = 0; i < 60 && (Transitioning || Snapshot.Running && configPending); i++) await Task.Delay(300);
            var asked = scoreForced.Contains(key);
            // Not asked for by the user: only while the protection works.
            if (!asked && !MayUseNetwork) return;
            if (WayTo(target) is not { } way)
            {
                if (asked) ScoreErrors[key] = WhyNot();
                scoreForced.Remove(key);
                return;
            }
            ScoreErrors.Remove(key);
            if (await Measure(target, way)) return;
            if (!scoreForced.Contains(key)) return;
        }
        scoreForced.Remove(key);
        ScoreErrors[key] = L("The connection changed during the check. Try again in a moment.");
    }

    /// <summary>False when the connection changed on the way and the result was dropped.</summary>
    async Task<bool> Measure(ScoreTarget target, Way way)
    {
        try
        {
            if (way == Way.Server) await Engine.BeginServerProbe(target.Server!);
            if (way == Way.Offline)
                await Engine.BeginOfflineProbe(target.Server is { } s ? await BuildConfig(RoutingMode.Vpn, test: true, vpn: (target.Id, s))
                    : await BuildConfig(RoutingMode.Proxy, test: true, proxy: target.Id));
        }
        catch (Exception e) when (IsExpected(e)) { ScoreFailed(target.Key, e.Message); return true; }
        try { return await MeasureIpScore(target, way); }
        finally { if (way == Way.Offline) await Engine.EndOfflineProbe(); }
    }

    void ScoreFailed(string key, string message)
    {
        ScoreErrors[key] = message;
        scoreForced.Remove(key);
        var count = scoreRetry.GetValueOrDefault(key).Count + 1;
        scoreRetry[key] = (count, DateTimeOffset.Now + count switch
        {
            1 => TimeSpan.FromSeconds(20), 2 => TimeSpan.FromMinutes(1), 3 => TimeSpan.FromMinutes(5), _ => IpPassport.ExitCheckEvery,
        });
    }

    string? ProxyNow(ScoreTarget t) => t.Server is null && Data.Proxies.FirstOrDefault(p => p.Id == t.Id) is { } p ? JsonSerializer.Serialize(p) : null;

    async Task<bool> MeasureIpScore(ScoreTarget target, Way way)
    {
        var (key, vpn, before, name) = (target.Key, target.Route == RouteTarget.Vpn, ProxyNow(target), ScoreName(target));
        // The connection was edited or switched under the check: drop the result.
        bool Outdated() => vpn && ScoreName(target) != name // an update of the server list can give the id to another server
            || way switch
            {
                Way.Live => ProxyNow(target) != before || !IsLive(target),
                Way.Server => Transitioning || WayTo(target) != way,
                _ => ProxyNow(target) != before,
            };
        Task<byte[]> Probe(string url) => way == Way.Server ? Engine.ProbeServer(url) : Engine.Probe(url, target.Route);

        // 1. The exit address, through the connection.
        string? ip = null, problem = null;
        foreach (var url in IpPassport.SelfLookups)
        {
            try { ip = IpPassport.ExitIp(await Probe(url)); }
            catch (Exception e) when (IsExpected(e)) { problem ??= e.Message; }
            if (Outdated()) return false;
            if (ip is not null) break;
        }
        if (ip is null)
        {
            ScoreFailed(key, problem is not null ? LF($"No answer through this connection ({problem}). Check that the proxy or VPN works.")
                : L("The connection answered, but the exit address could not be read."));
            return true;
        }
        scoreExitChecked[key] = DateTimeOffset.Now;
        // What is known about this address, whichever connection it was found through.
        var hash = IpPassport.Hash(ip);
        var old = IpScores.GetValueOrDefault(key);
        var known = IpScores.Where(p => p.Value.IpHash == hash && p.Key.StartsWith(key[..4], StringComparison.Ordinal)).Select(p => p.Value).MaxBy(r => r.Date);
        var force = scoreForced.Remove(key);
        IReadOnlyList<Source> sources = IpPassport.Sources;
        if (!force && known is { IsFresh: true, Score: not null })
        {
            IpScores[key] = known with { Confirmed = DateTimeOffset.Now };
            ShareIpScore(key);
            // Only what did not answer before is asked again, a few times.
            sources = known.MissingKeySources;
            var tries = scoreRetry.GetValueOrDefault(key).Count;
            if (sources.Count == 0 || tries is 0 or > 3)
            {
                PlanCompletion(key, tries);
                SaveIpScores();
                return true;
            }
        }

        // 2. The other lookups, through the same connection, shown as they come in.
        var whole = sources.Count == IpPassport.Sources.Length;
        if (whole) ScoreAnswered[key] = [];
        var sites = whole ? CheckSites(Probe) : null;
        var answers = new Dictionary<Source, byte[]>();
        var silent = new Dictionary<Source, string>();
        Report Evaluate() => IpPassport.Evaluate(ip, answers, silent, known, expectHosting: vpn);
        await Task.WhenAll(sources.Select(async source =>
        {
            try { answers[source] = await Probe(source.Url(ip)); }
            catch (Exception e) when (IsExpected(e)) { silent[source] = e.Message; }
            if (ScoreAnswered.TryGetValue(key, out var shown) && Evaluate().Rows.FirstOrDefault(r => r.Source == source) is { } row) shown[source] = row;
            Notify();
        }));
        if (Outdated())
        {
            if (force) scoreForced.Add(key);
            return false;
        }
        var report = Evaluate();
        // Filling the gaps does not make the other answers newer.
        if (!whole && known is not null) report = report with { Date = known.Date };
        // A warning the user hid stays hidden for the same address.
        if (known is not null) report = report with { WarningDismissed = known.WarningDismissed, Sites = known.Sites };
        IpScores[key] = report;
        PlanCompletion(key, scoreRetry.GetValueOrDefault(key).Count);
        ShareIpScore(key);
        // The score is ready: the sites below do not hold it up.
        ScoreAnswered.Remove(key);
        SaveIpScores();
        if ((target == ProxyScoreTarget || target == VpnScoreTarget) && report is { Level: IpPassport.Level.Flagged, WarningDismissed: false }
            && (old?.Level != IpPassport.Level.Flagged || old.IpHash != report.IpHash)) Notifier?.IpFlagged(ScoreName(target));
        if (sites is null) return true;
        var opened = await sites;
        if (Outdated() || IpScores.GetValueOrDefault(key) is not { } now || now.IpHash != hash) return true;
        IpScores[key] = now with { Sites = opened };
        ShareIpScore(key);
        SaveIpScores();
        return true;
    }

    /// <summary>One address has one score, whichever subscription or server leads to it. A proxy and a VPN server do
    /// not share: a data centre is normal for a VPN and costs a proxy points.</summary>
    void ShareIpScore(string key)
    {
        if (!IpScores.TryGetValue(key, out var report)) return;
        foreach (var (other, theirs) in IpScores.ToList())
            if (other != key && other[..4] == key[..4] && theirs.IpHash == report.IpHash && theirs.Date <= report.Date) IpScores[other] = report;
    }

    /// <summary>Services that kept silent are asked again after 5 min, 30 min and 2 h.</summary>
    void PlanCompletion(string key, int tries)
    {
        if (IpScores.GetValueOrDefault(key) is not { MissingKeySources.Count: > 0 } report || tries >= 3 && report.Score is not null) { scoreRetry.Remove(key); return; }
        scoreRetry[key] = (Math.Min(tries + 1, 3), DateTimeOffset.Now.AddMinutes(new[] { 5, 30, 120 }[Math.Min(tries, 2)]));
    }

    /// <summary>Opens a few well-known sites through the connection. Any HTTP answer means the site is reachable;
    /// the score does not depend on it.</summary>
    static async Task<List<IpPassport.SiteCheck>> CheckSites(Func<string, Task<byte[]>> probe) => [.. await Task.WhenAll(IpPassport.Sites.Select(async site =>
    {
        var clock = Stopwatch.StartNew();
        int Ms() => (int)clock.ElapsedMilliseconds;
        try { await probe(site.Url); return new IpPassport.SiteCheck(site.Name, Ms()); }
        catch (HttpStatusException e) { return new(site.Name, Ms(), e.Code); }
        catch (Exception e) when (IsExpected(e)) { return new(site.Name, null); }
    }))];

    public string ScoreName(ScoreTarget t)
    {
        if (t.Server is null) return Data.Proxies.FirstOrDefault(p => p.Id == t.Id)?.Name ?? L("The proxy");
        var s = Data.Subscriptions.FirstOrDefault(s => s.Id == t.Id);
        return string.Join(" · ", new[] { s?.Name, s?.Servers.FirstOrDefault(x => x.Id == t.Server)?.Name }.OfType<string>());
    }

    public void DismissIpWarning(string key)
    {
        if (IpScores.TryGetValue(key, out var r)) IpScores[key] = r with { WarningDismissed = true };
        SaveIpScores();
    }

    /// <summary>Home: a flagged address of a connection in use.</summary>
    IEnumerable<Issue> IpScoreIssues =>
        from t in new[] { ProxyScoreTarget, VpnScoreTarget }.OfType<ScoreTarget>()
        let r = IpScores.GetValueOrDefault(t.Key)
        where r is { Level: IpPassport.Level.Flagged, WarningDismissed: false }
        select new Issue($"ipscore-{t.Key}", IssueSeverity.Warning, LF($"{ScoreName(t)}: bad address"),
            r.Findings.FirstOrDefault() is { } f ? $"{f.Title}. {f.Meaning}" : r.Summary, L("Details"), IssueAct.ShowConnections, CanDismiss: true);
}
