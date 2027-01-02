using System.Diagnostics;
using System.Text;
using System.Text.Json;
using BubbleZip.Core;

namespace BubbleZip.App;

public sealed record LoadedServers(List<VpnServer> Servers, Dictionary<string, JsonValue> Outbounds);

/// <summary>What the buttons do: connections, rules, settings, the service, updates.</summary>
public sealed partial class AppModel
{
    // MARK: connections

    public void UseProxy(Guid id) => Edit(d =>
    {
        if (d.Proxies.FirstOrDefault(p => p.Id == id) is not { } p) return;
        p.IsEnabled = true;
        d.ActiveProxyId = id;
        Latency.Remove(id.ToString());
    });

    public void ToggleProxy(Guid id) => Edit(d =>
    {
        if (d.Proxies.FirstOrDefault(p => p.Id == id) is not { } p) return;
        p.IsEnabled = !p.IsEnabled;
        if (!p.IsEnabled && d.ActiveProxyId == id) d.ActiveProxyId = d.Proxies.FirstOrDefault(x => x.IsEnabled)?.Id;
    });

    public void ConfirmDeleteProxy(ProxyConnection p) => Alert = new(LF($"Delete “{p.Name}”?"), L("Its address and password are removed from this PC."),
        L("Delete"), true, () => Edit(d =>
        {
            SecretFields.Remove(p, Secrets);
            d.Proxies.RemoveAll(x => x.Id == p.Id);
            if (d.ActiveProxyId == p.Id) d.ActiveProxyId = d.Proxies.FirstOrDefault(x => x.IsEnabled)?.Id;
        }));

    /// <summary>`quiet`: the app checks by itself after an edit, nothing to explain.</summary>
    public async Task TestProxy(Guid id, bool quiet = false)
    {
        if (Data.Proxies.FirstOrDefault(p => p.Id == id) is not { } p) return;
        if (id != Data.ActiveProxyId || !MayUseNetwork || !ProxyIsInConfig)
        {
            Latency.Remove(id.ToString());
            Notify();
            if (quiet) return;
            Alert = new(LF($"“{p.Name}” was not checked"), id == Data.ActiveProxyId && !ProxyIsInConfig
                ? L("In VPN mode everything goes through the VPN and the proxy is not used. Switch to Split or Proxy, then check again.")
                : L("A check goes out only through a working connection, so your real address is not shown. Make this proxy active and turn protection on, then check again."));
            return;
        }
        Latency[id.ToString()] = LatencyState.Testing;
        Notify();
        Latency[id.ToString()] = LatencyState.Of(await Engine.Latency(KitExporter.ProxyTag));
        Notify();
    }

    public ProxyConnection AddProxy(ProxyDraft draft, string name, bool? makeActive = null)
    {
        var p = new ProxyConnection
        {
            Name = name.Length > 0 ? name : draft.Name ?? L("Proxy"), Scheme = draft.Scheme, Host = draft.Host, Port = draft.Port,
            Username = draft.Username, HasPassword = !string.IsNullOrEmpty(draft.Password),
        };
        if (p.HasPassword) Secrets.Set(p.SecretKey, draft.Password!);
        Edit(d =>
        {
            d.Proxies.Add(p);
            if (makeActive ?? d.ActiveProxyId is null) d.ActiveProxyId = p.Id;
        });
        ConnectionEdited(p.Id);
        return p;
    }

    /// <summary>A null password stays as it was; an empty one is removed.</summary>
    public void UpdateProxy(ProxyConnection fresh, string? newPassword)
    {
        var i = Data.Proxies.FindIndex(p => p.Id == fresh.Id);
        if (i < 0) return;
        var old = Data.Proxies[i];
        if (newPassword is { Length: 0 }) { Secrets.Delete(old.SecretKey); fresh.HasPassword = false; }
        else if (newPassword is not null) { Secrets.Set(old.SecretKey, newPassword); fresh.HasPassword = true; }
        var changed = newPassword is not null || (old.Host, old.Port, old.Scheme, old.Username) != (fresh.Host, fresh.Port, fresh.Scheme, fresh.Username);
        Edit(d => d.Proxies[i] = fresh);
        // A new password does not show in the document, but the config has to be built again.
        if (newPassword is not null) { configPending = true; if (Snapshot.Running && Data.Mode != RoutingMode.Off) ScheduleApply(); }
        if (changed) ConnectionEdited(fresh.Id);
    }

    /// <summary>The random id of this install for subscription providers (made once).</summary>
    string SubscriptionDeviceId()
    {
        if (string.IsNullOrEmpty(Data.Settings.SubscriptionDeviceId)) Edit(d => d.Settings.SubscriptionDeviceId = Guid.NewGuid().ToString("N"));
        return Data.Settings.SubscriptionDeviceId!;
    }

    /// <summary>Downloads a subscription (or takes the link of one server), parses it and leaves out what the engines refuse.</summary>
    public async Task<LoadedServers> LoadServers(string link)
    {
        var (servers, outbounds) = LinkParser.Detect(link) switch
        {
            DetectedLink.Server { Parsed: var server } => LinkParser.Numbered([server]),
            DetectedLink.Subscription { Url: var url } => LinkParser.ServersOf(Encoding.UTF8.GetString(await Engine.FetchSubscription(url, SubscriptionDeviceId()))),
            _ => throw new NoServersException(),
        };
        await LeaveOutRefused(servers, outbounds);
        return new(servers, outbounds);
    }

    async Task LeaveOutRefused(List<VpnServer> servers, Dictionary<string, JsonValue> outbounds)
    {
        var refused = await Engine.RefusedServers(outbounds);
        foreach (var s in servers)
        {
            if (!refused.TryGetValue(s.Id, out var why)) continue;
            (s.IsSupported, s.UnsupportedReason) = (false, why);
            outbounds.Remove(s.Id);
        }
    }

    /// <summary>Saved server lists the engines have seen.</summary>
    readonly HashSet<string> checkedOutbounds = [];

    /// <summary>The same for the servers saved by a version that did not check them.
    /// Asked once for each saved list: it costs a part of a second.</summary>
    async Task LeaveOutRefusedServers(Guid id)
    {
        if (Data.Subscriptions.FirstOrDefault(s => s.Id == id) is not { } sub || Secrets.Get(sub.OutboundsSecretKey) is not { } text
            || checkedOutbounds.Contains(text) || JsonValue.TryParse(text)?.Fields is not { } saved) return;
        checkedOutbounds.Add(text);
        var servers = DataStore.Copy(Data).Subscriptions.First(s => s.Id == id).Servers;
        var outbounds = saved.ToDictionary();
        await LeaveOutRefused(servers, outbounds);
        if (outbounds.Count == saved.Count || Data.Subscriptions.FirstOrDefault(s => s.Id == id) is not { } now || Secrets.Get(now.OutboundsSecretKey) != text) return;
        SaveOutbounds(now, outbounds);
        checkedOutbounds.Add(Secrets.Get(now.OutboundsSecretKey)!);
        Edit(_ => now.Servers = servers);
    }

    void SaveOutbounds(VpnSubscription sub, Dictionary<string, JsonValue> outbounds) =>
        Secrets.Set(sub.OutboundsSecretKey, JsonValue.Obj([.. outbounds.Select(o => (o.Key, (JsonValue?)o.Value))]).ToJson());

    public async Task<VpnSubscription> AddSubscription(string link, string name, UpdateInterval interval, LoadedServers? preloaded = null)
    {
        var parsed = preloaded ?? await LoadServers(link);
        var detected = LinkParser.Detect(link);
        var single = detected is DetectedLink.Server;
        var sub = new VpnSubscription
        {
            Name = name.Length > 0 ? name : "VPN", Kind = single ? SubscriptionKind.Single : SubscriptionKind.Subscription, Servers = parsed.Servers,
            UpdateInterval = single ? UpdateInterval.Manual : interval, LastUpdated = DateTimeOffset.Now,
        };
        sub.KeepUnverifiedOutOfAuto(sub.Servers);
        // An app deep link (happ://add/https://…) is stored as the address inside it.
        Secrets.Set(sub.UrlSecretKey, detected is DetectedLink.Subscription s ? s.Url : LinkParser.UnwrapClientLinkText(link) ?? link);
        SaveOutbounds(sub, parsed.Outbounds);
        Edit(d => { d.Subscriptions.Add(sub); d.ActiveVpnId ??= sub.Id; });
        ExpandedSubscriptions.Add(sub.Id);
        return sub;
    }

    public async Task RefreshSubscription(Guid id, bool quiet = false)
    {
        if (!Snapshot.Running || Data.Mode == RoutingMode.Off) { if (!quiet) ExplainOffline(); return; }
        if (Data.Subscriptions.FirstOrDefault(s => s.Id == id) is not { } sub) return;
        Busy.Add($"sub-{id}");
        Notify();
        try
        {
            if (Secrets.Get(sub.UrlSecretKey) is not { } link) return;
            var parsed = await LoadServers(link);
            if (Data.Subscriptions.FirstOrDefault(s => s.Id == id) is not { } now) return;
            // An answer without one usable server must not take the working list away.
            if (now.SupportedServers.Count > 0 && !parsed.Servers.Any(s => s.IsSupported)) throw new NoServersException();
            var old = now.Servers;
            var oldOutbounds = Secrets.Get(now.OutboundsSecretKey) is { } text && JsonValue.TryParse(text)?.Fields is { } f ? f.ToDictionary(p => p.Key, p => p.Value) : [];
            SaveOutbounds(now, parsed.Outbounds);
            Dictionary<string, string> moved = [];
            Edit(_ =>
            {
                moved = now.ReplaceServers(parsed.Servers, parsed.Outbounds, oldOutbounds);
                now.KeepUnverifiedOutOfAuto(parsed.Servers.Where(s => s.IsSupported && old.All(o => o.Name != s.Name)));
                now.LastUpdated = DateTimeOffset.Now;
            });
            ServersMoved(moved, old, id);
            // The keys of a server may change while its name stays: the document looks the same, the config does not.
            if (!oldOutbounds.OrderBy(o => o.Key).Select(o => o.Value.ToJson()).SequenceEqual(parsed.Outbounds.OrderBy(o => o.Key).Select(o => o.Value.ToJson())))
            {
                configPending = true;
                ScheduleApply();
            }
            var added = parsed.Servers.Count(s => s.IsSupported && old.All(o => o.Name != s.Name));
            if (added > 0 && Data.Settings.NotifyNewServers && quiet) Notifier?.NewServers(sub.Name, added);
        }
        catch (Exception e) when (IsExpected(e)) { if (!quiet) LastError = $"{sub.Name}: {e.Message}"; }
        finally { Busy.Remove($"sub-{id}"); Notify(); }
    }

    public void UseVpn(Guid id) => Edit(d =>
    {
        if (d.Subscriptions.FirstOrDefault(s => s.Id == id) is not { } s) return;
        s.IsEnabled = true;
        d.ActiveVpnId = id;
    });

    public void ToggleSubscription(Guid id) => Edit(d =>
    {
        if (d.Subscriptions.FirstOrDefault(s => s.Id == id) is not { } s) return;
        s.IsEnabled = !s.IsEnabled;
        if (!s.IsEnabled && d.ActiveVpnId == id) d.ActiveVpnId = d.Subscriptions.FirstOrDefault(x => x.IsEnabled)?.Id;
    });

    public void ConfirmDeleteSubscription(VpnSubscription s) => Alert = new(LF($"Delete “{s.Name}”?"), L("The subscription link and its servers are removed from this PC."),
        L("Delete"), true, () => Edit(d =>
        {
            Secrets.Delete(s.UrlSecretKey);
            Secrets.Delete(s.OutboundsSecretKey);
            d.Subscriptions.RemoveAll(x => x.Id == s.Id);
            if (d.ActiveVpnId == s.Id) d.ActiveVpnId = d.Subscriptions.FirstOrDefault(x => x.IsEnabled)?.Id;
        }));

    /// <summary>Server choice: switched live, so sing-box is not restarted. The config on disk gets the choice too, for
    /// the next start. Null is Auto; `cleanest`: Auto goes by the IP score instead of the speed.</summary>
    public async Task SelectServer(string? server, bool cleanest, Guid subscription)
    {
        if (Data.Subscriptions.FirstOrDefault(s => s.Id == subscription) is not { } sub) return;
        var live = CanSwitchLive && Data.ActiveVpnId == subscription;
        Edit(_ => { sub.SelectedServer = server; sub.PrefersCleanest = cleanest; });
        if (!live) return;
        await FollowSelection(now: true);
        Notify();
        if (sub.ChoosesCleanest) await RefreshIpScores();
    }

    /// <summary>A choice made in the window. Choosing inside a subscription also starts using it: otherwise the
    /// check mark moves and the traffic stays on the other subscription.</summary>
    public Task PickServer(string? server, bool cleanest, Guid subscription)
    {
        var chosen = SelectServer(server, cleanest, subscription);
        if (Data.ActiveVpnId != subscription) UseVpn(subscription);
        return chosen;
    }

    /// <summary>Lets Auto use a server, or keeps it out. The server can still be chosen by hand. The last automatic server stays in.</summary>
    public void SetAutomatic(bool allowed, VpnServer server, Guid subscription) => Edit(d =>
    {
        if (d.Subscriptions.FirstOrDefault(s => s.Id == subscription) is not { } sub || sub.SetAutomatic(allowed, server)) return;
        if (!allowed && sub.IsAutomatic(server))
            Alert = new(L("At least one server must stay"), LF($"“{server.Name}” is the last server Auto can use. Allow another one first."));
    });

    // MARK: rules

    public RuleSet? RuleSetOf(Guid? id) => Data.Routing.RuleSets.FirstOrDefault(s => s.Id == id);

    public RuleSet AddRuleSet(string name)
    {
        var fresh = new RuleSet { Name = name };
        Edit(d => d.Routing.RuleSets.Insert(0, fresh));
        return fresh;
    }

    public async Task AddRemotePreset(string name, List<string> tags, RouteTarget route)
    {
        var fresh = new RuleSet { Name = name, Remote = new() { Tags = tags, SourceName = "GitHub", Route = route } };
        // The databases first: rules without them would stop the whole config.
        await Run("presets", () => EnsureRuleFiles(tags.Distinct().ToDictionary(t => t, KitExporter.RuleSetUrl), force: true));
        if (LastError is null) Edit(d => { fresh.LastUpdated = DateTimeOffset.Now; d.Routing.RuleSets.Add(fresh); });
    }

    public void DeleteRuleSet(Guid id)
    {
        if (OpenRuleSetId == id) OpenRuleSetId = null;
        Edit(d =>
        {
            d.Routing.RuleSets.RemoveAll(s => s.Id == id);
            if (d.Routing.AppRouteSetId == id) d.Routing.AppRouteSetId = null;
        });
    }

    public void ConfirmDeleteRuleSet(RuleSet s) => Alert = new(LF($"Delete “{s.Name}”?"),
        s.Remote is null ? LF($"Its {s.Rules.Count} rules are removed too.") : L("The preset is removed from your rule sets."), L("Delete"), true, () => DeleteRuleSet(s.Id));

    static void Move<T>(List<T> list, Predicate<T> what, int to)
    {
        var from = list.FindIndex(what);
        if (from < 0) return;
        var item = list[from];
        list.RemoveAt(from);
        list.Insert(Math.Clamp(to, 0, list.Count), item);
    }

    public void SetPriority(Guid id, int index) => Edit(d => Move(d.Routing.RuleSets, s => s.Id == id, index));
    public void MoveRule(Guid rule, Guid setId, int index) => Edit(d => { if (d.Routing.RuleSets.FirstOrDefault(s => s.Id == setId) is { } s) Move(s.Rules, r => r.Id == rule, index); });

    public void DuplicateRuleSet(Guid id) => Edit(d =>
    {
        var i = d.Routing.RuleSets.FindIndex(s => s.Id == id);
        if (i < 0) return;
        var copy = DataStore.Copy(d).Routing.RuleSets[i];
        copy.Id = Guid.NewGuid();
        copy.Name += L(" Copy");
        foreach (var r in copy.Rules) r.Id = Guid.NewGuid();
        d.Routing.RuleSets.Insert(i + 1, copy);
    });

    public void SaveRule(Rule rule, Guid setId, Guid? originalSetId) => Edit(d =>
    {
        if (originalSetId is { } old && old != setId) d.Routing.RuleSets.FirstOrDefault(s => s.Id == old)?.Rules.RemoveAll(r => r.Id == rule.Id);
        if (d.Routing.RuleSets.FirstOrDefault(s => s.Id == setId) is not { } target) return;
        var i = target.Rules.FindIndex(r => r.Id == rule.Id);
        if (i >= 0) target.Rules[i] = rule; else target.Rules.Add(rule);
    });

    public void DeleteRule(Guid rule, Guid setId) => Edit(d => d.Routing.RuleSets.FirstOrDefault(s => s.Id == setId)?.Rules.RemoveAll(r => r.Id == rule));

    public async Task UpdatePresets()
    {
        var urls = new Dictionary<string, string>();
        foreach (var tag in Data.Routing.RuleSets.SelectMany(s => s.Remote?.Tags ?? [])) urls[tag] = KitExporter.RuleSetUrl(tag);
        foreach (var value in Data.Routing.RuleSets.SelectMany(s => s.Rules).SelectMany(r => r.Values.Concat(r.Sites)).Select(v => v.ToLowerInvariant()))
            if (value.StartsWith("geosite:", StringComparison.Ordinal) || value.StartsWith("geoip:", StringComparison.Ordinal))
                urls[value.Replace(':', '-')] = KitExporter.RuleSetUrl(value.Replace(':', '-'));
        await Run("presets", () => EnsureRuleFiles(urls, force: true));
        if (LastError is not null) return;
        Edit(d => { foreach (var s in d.Routing.RuleSets.Where(s => s.Remote is not null)) s.LastUpdated = DateTimeOffset.Now; });
        await ApplyNow();
    }

    static readonly JsonSerializerOptions Pretty = new(DataStore.Options) { WriteIndented = true };

    public async Task ExportRuleSet(RuleSet s)
    {
        if (PickSavePath is null || await PickSavePath($"{s.Name}.bubblezip-preset.json") is not { } path) return;
        try { await File.WriteAllTextAsync(path, JsonSerializer.Serialize(s, Pretty)); }
        catch (Exception e) when (IsExpected(e)) { LastError = LF($"Export failed: {e.Message}"); }
    }

    public async Task ImportRuleSet()
    {
        if (PickOpenPath is null || await PickOpenPath() is not { } path) return;
        try
        {
            var fresh = JsonSerializer.Deserialize<RuleSet>(await File.ReadAllTextAsync(path), DataStore.Options) ?? throw new JsonException();
            if (fresh.Name.Length == 0) throw new JsonException();
            fresh.Id = Guid.NewGuid();
            foreach (var r in fresh.Rules) r.Id = Guid.NewGuid();
            Edit(d => d.Routing.RuleSets.Add(fresh));
        }
        catch (Exception e) when (IsExpected(e)) { LastError = L("This file is not a Bubble Zip preset."); }
    }

    public string RouteTitle(RouteTarget r) => r switch
    {
        RouteTarget.Proxy => Data.ActiveProxy?.Name ?? L("Proxy"),
        RouteTarget.Vpn => Data.ActiveVpn?.Name ?? "VPN",
        RouteTarget.Direct => L("Direct"),
        _ => L("Block"),
    };

    // MARK: settings

    public Action<bool>? RegisterAtLogin { get; set; }

    public void SetOpenAtLogin(bool on)
    {
        Edit(d => d.Settings.OpenAtLogin = on);
        if (IsSandbox) return;
        try { RegisterAtLogin?.Invoke(on); }
        catch (Exception e) when (IsExpected(e) || e is System.Security.SecurityException) { LastError = LF($"Open at login: {e.Message}"); }
    }

    /// <summary>The sandbox never opens anything outside the app; it records the request instead.</summary>
    public void Open(string url)
    {
        if (Engine is SandboxEngine sandbox)
        {
            sandbox.Mutate(w => w.Actions.Add($"[sandbox] would open {url}"));
            Alert = new(L("Sandbox"), LF($"Bubble Zip would open {url} in your browser."));
        }
        else Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })?.Dispose();
    }

    // MARK: service

    public void Reinstall() => Alert = new(L("Start protection again?"),
        L("Bubble Zip puts the wall and the connection up anew and checks them. Your internet drops for a few seconds."), L("Start Again"), false, () => _ = InstallService());

    /// <summary>The safe test of Setup Assistant: only a local port is opened, nothing on the PC changes.</summary>
    public async Task<bool> RunSetupTest(Action<TestStep> update)
    {
        try { return await Engine.RunSafeTest(await BuildConfig(Data.ActiveProxy is null ? RoutingMode.Vpn : RoutingMode.Split, test: true), update); }
        catch (Exception e) when (IsExpected(e)) { update(new(TestStep.StepKind.ProxyResponds, StepState.Failed, e.Message)); return false; }
    }

    /// <summary>Turns protection on for the first time, with a check; returns the error for Setup Assistant.
    /// `fixes`: other VPN programs to turn off. The wall goes up before them, so nothing slips out in between.</summary>
    public async Task<string?> InstallService(IReadOnlyList<CompatibilityFinding>? fixes = null)
    {
        Busy.Add("install");
        // Until the service is up and measured the status reads "connecting": a stale snapshot
        // must never show "no connection" (red) in between.
        Transitioning = true;
        Notify();
        try
        {
            var mode = Data.Mode == RoutingMode.Off ? ModeToTurnOn : Data.Mode;
            var built = DataStore.Copy(Data);
            // Built first: a mistake in the settings must not leave the PC behind the wall.
            var config = await BuildConfig(mode);
            if (fixes is { Count: > 0 })
            {
                await Engine.RaiseWall();
                var errors = await ApplyFixes(fixes);
                if (errors.Count > 0) throw new CoreException(string.Join("\n", errors));
            }
            await Engine.Install(config);
            ConfigApplied(config, built);
            Edit(d => { d.Mode = d.LastActiveMode = mode; d.Pause = null; d.SetupCompleted = true; });
            if (Data.Settings.OpenAtLogin) SetOpenAtLogin(true);
            LastError = null;
        }
        catch (Exception e) when (IsExpected(e))
        {
            LastError = e.Message;
            await Refresh();
            return e.Message;
        }
        finally { Busy.Remove("install"); Transitioning = false; Notify(); }
        await Refresh();
        await MeasureHealth();
        return null;
    }

    public void Uninstall() => Alert = new(L("Remove protection?"),
        L("The wall and the connection are removed and the internet becomes direct. All apps and sites will see your real IP address. Your connections and rules stay on this PC."),
        L("Remove"), true, async () =>
        {
            await Run("uninstall", Engine.Uninstall);
            Edit(d => { d.Mode = RoutingMode.Off; d.Pause = null; });
            await Refresh();
            if (LastError is not null || IsSandbox) return;
            Alert = new(L("Protection is removed"),
                L("Programs that Bubble Zip had turned off are as they were and the internet is direct. To remove the app too, open Windows Settings → Apps."),
                L(OperatingSystem.IsLinux() ? "Done" : "Open Settings"), false, () => { if (OperatingSystem.IsWindows()) Open("ms-settings:appsfeatures"); });
        });

    // MARK: updates

    /// <summary>Requests of the app itself wait for a working connection.</summary>
    public void RunDnsLeakTest() { if (MayUseNetwork) Open("https://www.dnsleaktest.com/"); else ExplainOffline(); }

    public void ExplainOffline() => Alert = new(L("Turn protection on first"),
        L("Bubble Zip goes online only through your proxy or VPN, so your real address is not shown. Choose a mode on Home or end the pause, then try again."));

    string? announcedVersion;

    public async Task CheckForUpdates(bool userInitiated)
    {
        if (!MayUseNetwork) { if (userInitiated) ExplainOffline(); return; }
        Busy.Add("update");
        Notify();
        try
        {
            Release = await Engine.CheckForUpdate(AppVersion);
            Edit(d => d.Settings.LastUpdateCheck = DateTimeOffset.Now);
            if (Release is not { } r)
            {
                if (userInitiated) Alert = new(L("Bubble Zip is up to date"), LF($"You have the latest version, {AppVersion}."));
                return;
            }
            if (!userInitiated && Data.Settings.SkippedVersion == r.Version) return;
            // The window may be closed, so say it in a notification too, once.
            if (!userInitiated && announcedVersion != r.Version) { announcedVersion = r.Version; Notifier?.UpdateAvailable(r.Version); }
            ShowUpdateSheet = true;
        }
        catch (Exception e) when (IsExpected(e)) { if (userInitiated) Alert = new(L("Couldn’t check for updates"), e.Message); }
        finally { Busy.Remove("update"); Notify(); }
    }

    public void SkipRelease()
    {
        Edit(d => d.Settings.SkippedVersion = Release?.Version);
        ShowUpdateSheet = false;
    }

    /// <summary>The wall stands and was not taken down for a pause: an update leaves it so.</summary>
    public bool ProtectionIsOn => Snapshot.WallUp && Data.Mode != RoutingMode.Off && Data.Pause is null;

    /// <summary>Says once after an update that the new version runs, and what is new in it.</summary>
    void AnnounceUpdate()
    {
        var last = Data.Settings.LastRunVersion;
        if (IsSandbox || last == AppVersion) return;
        Edit(d => d.Settings.LastRunVersion = AppVersion);
        if (!UpdateChecker.WasUpdated(last, AppVersion, Data.SetupCompleted)) return;
        using var file = typeof(UpdateChecker).Assembly.GetManifestResourceStream("release-notes.md")!;
        using var text = new StreamReader(file);
        Notifier?.Updated(AppVersion, UpdateChecker.NotesOfInstalled(AppVersion, text.ReadToEnd()));
    }

    void Progress(string? text) { UpdateProgress = text; Notify(); }

    /// <summary>Downloads the installer, checks its signature and hands it to the service, which checks it again and starts it.
    /// The installer closes this app and opens the new one. Only by the button: nothing is ever installed on its own.</summary>
    public async Task InstallUpdate()
    {
        if (Release is not { } r || UpdateProgress is not null) return;
        var folder = Path.Combine(Path.GetTempPath(), $"bz-update-{Guid.NewGuid():N}");
        try
        {
            Progress(L("Downloading…"));
            if (IsSandbox)
            {
                await Task.Delay(1000);
                Progress(L("Installing…"));
                await Task.Delay(1000);
                ShowUpdateSheet = false;
                Alert = new(L("Sandbox"), LF($"Bubble Zip {r.Version} would be installed now and the app restarted. Your connections, rules and settings are kept."));
                return;
            }
            if (OperatingSystem.IsLinux())
            {
                // The package is installed by the person: root's password is theirs to give.
                ShowUpdateSheet = false;
                Open($"https://github.com/{UpdateRepository}/releases/tag/v{r.Version}");
                return;
            }
            if (r.DownloadUrl is null) throw new CoreException(L("The release has no installer for this PC."));
            if (r.SignatureUrl is null) throw new CoreException(L("The release has no signature, so it was not installed."));
            Directory.CreateDirectory(folder);
            var file = Path.Combine(folder, "setup.exe");
            var signature = Encoding.UTF8.GetString(await Engine.Fetch(r.SignatureUrl));
            await Engine.Download(r.DownloadUrl, file, new Progress<double>(p => { if (UpdateProgress is not null) Progress(LF($"Downloading… {(int)(p * 100)}%")); }));
            Progress(L("Checking…"));
            await Task.Run(() => UpdateSignature.Verify(file, r.Version, signature, AppVersion));
            Progress(L("Installing…"));
            await Engine.InstallUpdate(file, r.Version, signature);
            await Task.Delay(TimeSpan.FromMinutes(3), life.Token);
            throw new CoreException(L("The installer did not finish. Try again or download it from the releases page."));
        }
        catch (Exception e) when (IsExpected(e))
        {
            Alert = new(L("The update failed"), e.Message);
        }
        finally
        {
            Progress(null);
            try { if (Directory.Exists(folder)) Directory.Delete(folder, true); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }

    // MARK: what is already on the PC

    public List<CompatibilityFinding> Compatibility { get; private set; } = [];

    public List<CompatibilityFinding> CompatibilityBlockers => [.. Compatibility.Where(f => f.Severity == FindingSeverity.Blocker)];

    public async Task CheckCompatibility()
    {
        Busy.Add("compat");
        Notify();
        try { Compatibility = Filtered(await Engine.InspectCompatibility()); }
        catch (Exception e) when (IsExpected(e)) { }
        finally { Busy.Remove("compat"); Notify(); }
    }

    /// <summary>After a take-over the kit's files stay (its connections are already imported), so the kit is reported again
    /// only if its task came back.</summary>
    List<CompatibilityFinding> Filtered(IReadOnlyList<CompatibilityFinding> list) =>
        [.. list.Where(f => !(Data.Settings.KitTakenOver && f.Kind is FindingKind.Kit { Install.TaskInstalled: false }))];

    /// <summary>Applies the ticked fixes, then checks again. Returns error messages.</summary>
    public async Task<List<string>> ApplyFixes(IReadOnlyList<CompatibilityFinding> findings)
    {
        Busy.Add("compat");
        Notify();
        var errors = new List<string>();
        foreach (var f in findings)
        {
            try
            {
                if (f.Kind is FindingKind.Kit { Install: var kit }) await ImportKit(kit);
                await Engine.Fix(f);
                if (f.Kind is FindingKind.Kit) Edit(d => d.Settings.KitTakenOver = true);
            }
            catch (Exception e) when (IsExpected(e)) { errors.Add($"{f.Title}: {e.Message}"); }
        }
        await Task.Delay(600); // let quitting apps go
        await CheckCompatibility();
        await Refresh();
        return errors;
    }

    /// <summary>Adds the kit's proxy, extra proxies and VPN subscription (skips ones already here).</summary>
    public async Task ImportKit(KitInstall kit)
    {
        var first = Data.Proxies.Count == 0;
        foreach (var (name, url) in (kit.ProxyUrl is { } main ? [(L("Main Proxy"), main)] : Array.Empty<(string, string)>()).Concat(kit.ExtraProxies))
        {
            if (LinkParser.Detect(url) is not DetectedLink.Proxy { Draft: var d } || Data.Proxies.Any(p => p.Host == d.Host && p.Port == d.Port)) continue;
            AddProxy(d, name, first);
            first = false;
        }
        if (kit.SubscriptionUrl is not { } link || Data.Subscriptions.Any(s => Secrets.Get(s.UrlSecretKey) == link)) return;
        try { await AddSubscription(link, "Kit VPN", UpdateInterval.Hour1); }
        catch (Exception e) when (IsExpected(e)) { LastError = LF($"The kit's VPN subscription could not be loaded: {e.Message}"); }
    }

    /// <summary>Home issues from the last check (what can start later: another VPN, sing-box, a proxy, a busy port).</summary>
    IEnumerable<Issue> CompatibilityIssues => Compatibility.Select(f => f.Kind switch
    {
        FindingKind.Tailscale => new Issue("note-tailscale", IssueSeverity.Info, f.Title, f.Message, CanDismiss: true),
        FindingKind.Kit => null,
        _ => new Issue($"compat-{f.Id}", f.Severity == FindingSeverity.Blocker ? IssueSeverity.Danger : IssueSeverity.Warning, f.Title, f.Message,
            f.FixTitle is null ? null : L("Review…"), IssueAct.ReviewCompatibility),
    }).OfType<Issue>();
}
