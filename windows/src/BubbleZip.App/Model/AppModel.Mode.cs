using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>Off, Split, Proxy, VPN, the pause, and the way from the saved settings to the config the service runs.</summary>
public sealed partial class AppModel
{
    /// <summary>The mode the user asked for last, shown by the picker until it is applied.</summary>
    public RoutingMode? RequestedMode { get; private set; }
    /// <summary>A mode change is being applied (the picker shows a small spinner).</summary>
    public bool SwitchingMode { get; private set; }
    Task? modeWorker;

    /// <summary>The only way to Off: the user reads what it means and confirms.
    /// `evenIfOff`: a failed first setup leaves the wall up while the mode is still off.</summary>
    public void ConfirmTurnOff(bool evenIfOff = false)
    {
        if (!evenIfOff && Data.Mode == RoutingMode.Off) return;
        Alert = new(L("Turn protection off?"),
            L("The wall comes down and traffic goes straight to the internet. All apps and sites will see your real IP address."),
            L("Turn Off"), true, () => _ = SetMode(RoutingMode.Off));
    }

    /// <summary>Clicks never wait: every click only records the wanted mode. One worker applies the latest wish
    /// and skips the ones clicked over in between.</summary>
    public void RequestMode(RoutingMode mode)
    {
        if (mode == RoutingMode.Off) { ConfirmTurnOff(); return; }
        RequestedMode = mode;
        Notify();
        if (modeWorker is null) modeWorker = Work();

        async Task Work()
        {
            SwitchingMode = true;
            // Let a quick burst of clicks settle before touching the service.
            await Task.Delay(150);
            while (RequestedMode is { } target && (target != Data.Mode || Data.Pause is not null))
            {
                await SetMode(target);
                if (RequestedMode == target) break;
            }
            RequestedMode = null;
            SwitchingMode = false;
            modeWorker = null;
            Notify();
        }
    }

    /// <summary>`Off` takes the wall down: call it only from `ConfirmTurnOff`.</summary>
    public async Task SetMode(RoutingMode mode)
    {
        if (mode == RoutingMode.Off)
        {
            Edit(d => { d.Pause = null; d.Mode = RoutingMode.Off; });
            await Run("mode", Engine.Stop);
            await Refresh();
            return;
        }
        if (!Snapshot.Installed) { OpenSetupWindow?.Invoke(); return; }
        // From the first moment until the service is up and the snapshot is fresh,
        // the status is "connecting", not "the service stopped" (red).
        var starting = !Snapshot.Running;
        if (starting) Transitioning = true;
        try
        {
            Edit(d => { d.Pause = null; d.Mode = d.LastActiveMode = mode; });
            OutboundDown = false;
            failures.Clear();
            await ApplyNow(startIfStopped: true);
            await MeasureHealth();
        }
        finally { if (starting) Transitioning = false; Notify(); }
    }

    /// <summary>A pause closes the proxy routes, so in VPN mode there is nothing to pause.</summary>
    public bool CanPause => Data.Mode is not (RoutingMode.Off or RoutingMode.Vpn) && Snapshot.Installed;

    /// <summary>The app’s own background requests: only while everything is up and running.</summary>
    public bool MayUseNetwork => Snapshot.Running && Data.Mode != RoutingMode.Off && Data.Pause is null;

    public async Task Pause(PauseDuration duration)
    {
        if (!CanPause) return;
        Edit(d => d.Pause = duration switch
        {
            PauseDuration.UntilRestart => new(PauseKind.UntilRestart, BootSession: BootSession()),
            PauseDuration.UntilResume => new(PauseKind.Indefinite),
            _ => new(PauseKind.Until, DateTimeOffset.Now + (duration.Interval() ?? TimeSpan.FromMinutes(15))),
        });
        // The wall and sing-box stay. Only what goes through the proxy is closed.
        await ApplyNow(startIfStopped: true);
    }

    public async Task Resume()
    {
        Edit(d => { d.Pause = null; if (d.Mode == RoutingMode.Off) d.Mode = ModeToTurnOn; });
        await ApplyNow(startIfStopped: true);
    }

    /// <summary>Ctrl+P: pause for the default length from Settings, or resume a pause.</summary>
    public async Task TogglePause()
    {
        if (Data.Pause is not null) await Resume();
        else if (CanPause) await Pause(Data.Settings.DefaultPause);
    }

    RoutingMode ModeToTurnOn => Data.LastActiveMode == RoutingMode.Off ? RoutingMode.Split : Data.LastActiveMode;
    public Task TurnOn() => SetMode(ModeToTurnOn);

    /// <summary>When Windows started, in seconds.</summary>
    static string BootSession() => (DateTimeOffset.UtcNow.ToUnixTimeSeconds() - Environment.TickCount64 / 1000).ToString(CultureInfo.InvariantCulture);
    /// <summary>The clock may be corrected a little while the PC runs.</summary>
    static bool SameBoot(string? session) =>
        long.TryParse(session, out var then) && Math.Abs(then - long.Parse(BootSession(), CultureInfo.InvariantCulture)) < 120;

    // MARK: config

    async Task<byte[]> BuildConfig(RoutingMode? mode = null, bool test = false, Guid? proxy = null, (Guid Id, string Server)? vpn = null)
    {
        if (proxy is null && (vpn?.Id ?? Data.ActiveVpn?.Id) is { } id) await LeaveOutRefusedServers(id);
        var source = DataStore.Copy(Data);
        // A check of another proxy: a config with that proxy alone.
        if (proxy is not null) { source.ActiveProxyId = proxy; source.ActiveVpnId = null; }
        // The same for one VPN server, whichever subscription it belongs to.
        if (vpn is { } v && source.Subscriptions.FirstOrDefault(s => s.Id == v.Id) is { } sub)
        {
            source.ActiveVpnId = v.Id;
            sub.IsEnabled = true;
            sub.SelectedServer = v.Server;
        }
        var effective = mode ?? (Data.Mode == RoutingMode.Off ? Data.LastActiveMode : Data.Mode);
        if (effective == RoutingMode.Off) effective = RoutingMode.Split;
        SecretFields.Check(source, effective, Secrets);
        var exporter = new KitExporter(source, Secrets, ClashSecret);
        await EnsureRuleFiles(exporter.Export(effective, test).RuleSetUrls);
        return exporter.BuildService(effective, RulesDirectory, test).Encoded();
    }

    /// <summary>Rule databases shipped next to the app.</summary>
    static string BundledRules => Path.Combine(AppContext.BaseDirectory, "rules");

    async Task EnsureRuleFiles(IReadOnlyDictionary<string, string> urls, bool force = false)
    {
        Directory.CreateDirectory(RulesDirectory);
        foreach (var (tag, url) in urls.OrderBy(u => u.Key, StringComparer.Ordinal))
        {
            var file = Path.Combine(RulesDirectory, tag + ".srs");
            if (!force && File.Exists(file)) continue;
            // The app ships the databases of its default rules.
            var bundled = Path.Combine(BundledRules, tag + ".srs");
            var bytes = !force && File.Exists(bundled) ? await File.ReadAllBytesAsync(bundled) : await Engine.Fetch(url);
            if (bytes.Length == 0) throw new HttpStatusException(204);
            if (File.Exists(file) && (await File.ReadAllBytesAsync(file)).AsSpan().SequenceEqual(bytes)) continue;
            AtomicFile.Write(file, bytes);
            // The config names the file but not what is in it: the service has to take it again.
            AppliedConfigHash = null;
        }
    }

    CancellationTokenSource? applyWait;
    /// <summary>The saved settings are newer than what sing-box runs. Server ids may mean other servers there,
    /// so nothing is switched live until it catches up.</summary>
    bool configPending;

    /// <summary>Builds the config and gives it to the service. When the service is stopped and `startIfStopped`, it starts it (wall first).</summary>
    public async Task ApplyNow(bool startIfStopped = false)
    {
        applyWait?.Cancel();
        applyWait = null;
        if (!Snapshot.Installed || Data.Mode == RoutingMode.Off) return;
        var outer = Transitioning;
        try
        {
            // A rule database may take a while to download. If the settings changed meanwhile,
            // the config is built again, so an old one never replaces a newer one.
            AppData built;
            byte[] config;
            do
            {
                built = DataStore.Copy(Data);
                config = await BuildConfig();
            } while (!Same(built, Data));
            if (Data.Mode == RoutingMode.Off) return;
            if (Snapshot.Running)
            {
                // Nothing to do if the service already runs the same.
                if (Hash(config) != AppliedConfigHash) await Engine.Apply(config);
                ConfigApplied(config, built);
                await FollowSelection(); // a server chosen while this was pending
            }
            else if (startIfStopped)
            {
                // Only a real start shows "Connecting…" on Home.
                Transitioning = true;
                Notify();
                await Engine.Start(config);
                ConfigApplied(config, built);
            }
            LastError = null;
        }
        catch (Exception e) when (IsExpected(e))
        {
            LastError = e.Message;
            SecretsFailed = e is SecretsUnreadableException or SecretMissingException;
            if (!SecretsFailed) KeepRunningVpn(e);
        }
        await Refresh();
        // Cleared only after the fresh snapshot is in, unless a caller holds it.
        if (!outer) { Transitioning = false; Notify(); }
    }

    /// <summary>The VPN of the config the service took last, while a newer choice waits.</summary>
    Guid? runningVpnId;

    /// <summary>The service keeps its old config when it refuses a new one. So the window goes back to the VPN
    /// that really runs, instead of showing the one that was refused.</summary>
    void KeepRunningVpn(Exception error)
    {
        if (!Snapshot.Running || Data.ActiveVpn is not { } refused || runningVpnId is not { } id || id == refused.Id
            || Data.Subscriptions.FirstOrDefault(s => s.Id == id && s.IsEnabled) is not { } running) return;
        Edit(d => d.ActiveVpnId = id);
        Alert = new(LF($"“{refused.Name}” could not be turned on"), LF($"“{running.Name}” keeps working. Reason: {error.Message}"));
    }

    void DataChanged(AppData old)
    {
        Persist();
        if (old.ActiveVpnId != Data.ActiveVpnId)
        {
            // Until a change is applied, the service runs the VPN from before the first change.
            if (!configPending) runningVpnId = old.ActiveVpnId;
            // Servers of two subscriptions may have the same ids: what was measured belongs to the old one.
            foreach (var id in Data.Subscriptions.Where(s => s.Id == old.ActiveVpnId || s.Id == Data.ActiveVpnId).SelectMany(s => s.Servers).Select(s => s.Id).Append("vpn").ToList())
            {
                Latency.Remove(id);
                failures.Remove(id);
                serverAvoidUntil.Remove(id);
            }
            (CurrentVpnServer, cleanestServerId) = (null, null);
        }
        var connection = old.ActiveProxyId != Data.ActiveProxyId || old.ActiveVpnId != Data.ActiveVpnId || old.ActiveVpn?.SelectedServer != Data.ActiveVpn?.SelectedServer;
        if (old.ActiveProxyId != Data.ActiveProxyId)
            foreach (var id in new[] { old.ActiveProxyId, Data.ActiveProxyId }.OfType<Guid>()) Latency.Remove(id.ToString());
        if (connection)
        {
            // A new connection gets its score once sing-box runs with it.
            scoreExitChecked.Clear();
            scoreRetry.Clear();
            _ = Later(ref scoreWait, 2000, RefreshIpScores);
        }
        if (connection || !Same(old.Proxies, Data.Proxies) || !Same(old.Subscriptions, Data.Subscriptions) || !Same(old.Routing, Data.Routing))
        {
            configPending = true;
            if (Snapshot.Running && Data.Mode != RoutingMode.Off) ScheduleApply();
        }
    }

    void ScheduleApply() => _ = Later(ref applyWait, 600, () => ApplyNow());

    /// <summary>Runs `body` after a pause; a new call puts the old one off.</summary>
    Task Later(ref CancellationTokenSource? wait, int ms, Func<Task> body)
    {
        wait?.Cancel();
        var mine = wait = CancellationTokenSource.CreateLinkedTokenSource(life.Token);
        return Go();
        async Task Go()
        {
            try { await Task.Delay(ms, mine.Token); } catch (OperationCanceledException) { return; }
            try { await body(); } catch (Exception e) when (e is not OperationCanceledException) { AppLog.Write(e); }
        }
    }

    /// <summary>The service runs with this config, built from `built`.</summary>
    void ConfigApplied(byte[] config, AppData built)
    {
        AppliedConfigHash = Hash(config);
        if (Same(built, Data)) configPending = false;
    }

    void Persist()
    {
        try { Store.Save(SecretFields.Strip(Data, Secrets)); }
        catch (Exception e) when (e is CoreException or IOException or UnauthorizedAccessException) { LastError = LF($"Settings could not be saved: {e.Message}"); }
    }

    /// <summary>Hash of the config the service runs, kept on disk so a relaunch of the app does not restart
    /// sing-box (and drop connections) for nothing.</summary>
    string? AppliedConfigHash
    {
        get { try { return File.ReadAllText(AppliedFile); } catch (IOException) { return null; } }
        set
        {
            try { if (value is null) File.Delete(AppliedFile); else AtomicFile.Write(AppliedFile, Encoding.UTF8.GetBytes(value)); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }
    string AppliedFile => Path.Combine(Store.Folder, "applied-config.sha256");

    /// <summary>The app version is a part of the hash: after an update the service gets the new wall and engines once,
    /// even when the settings did not change.</summary>
    static string Hash(byte[] config) => Convert.ToHexStringLower(SHA256.HashData([.. config, .. Encoding.UTF8.GetBytes(AppVersion)]));
}
