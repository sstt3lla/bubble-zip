using System.Text.Json;
using BubbleZip.Core;

namespace BubbleZip.App;

public enum IssueSeverity { Danger, Warning, Info }

public enum IssueAct { None, UseVpnMode, UseProxy, RepairLeak, RestartService, DismissError, TurnOff, ReviewCompatibility, ShowConnections }

/// <summary>OffersTurnOff: the conscious way out, next to the main button. CanDismiss: a gray note the user can close for good.</summary>
public sealed record Issue(string Id, IssueSeverity Severity, string Title, string Message, string? ActionTitle = null,
    IssueAct Act = IssueAct.None, Guid? Proxy = null, bool OffersTurnOff = false, bool CanDismiss = false);

public sealed record AppAlert(string Title, string Message, string? ConfirmTitle = null, bool Destructive = false, Action? OnConfirm = null);

public enum AppTab { Home, Connections, Rules, Settings }

public enum LatencyKind { Value, NotInUse, Timeout, Testing }

public readonly record struct LatencyState(LatencyKind Kind, int Ms = 0)
{
    public static LatencyState Of(int? ms) => ms is { } v ? new(LatencyKind.Value, v) : new(LatencyKind.Timeout);
    public static readonly LatencyState Testing = new(LatencyKind.Testing);
    public static readonly LatencyState NotInUse = new(LatencyKind.NotInUse);

    public string Text => Kind switch
    {
        LatencyKind.Value => LF($"{Ms} ms"),
        LatencyKind.NotInUse => L("Not in use"),
        LatencyKind.Timeout => L("Timeout"),
        _ => L("Testing"),
    };
}

/// <summary>What the app says outside its window.</summary>
public interface INotifier
{
    void LeakReset();
    void ConnectionLost(string reason);
    void UpdateAvailable(string version);
    void Updated(string version, IReadOnlyList<string> notes);
    void NewServers(string subscription, int count);
    void IpFlagged(string name);
    void AgentAsks(string title, string reason);
}

/// <summary>The whole state of the app, as AppModel on the Mac. Views read it; every change goes through its methods.
/// It lives on the thread of the window. Every change ends in `Notify`, and the views look again.</summary>
public sealed partial class AppModel
{
    public IProtectionEngine Engine { get; }
    public DataStore Store { get; }
    public ISecretStore Secrets { get; }
    public LaunchOptions Options { get; }
    public bool IsSandbox => Engine.IsSandbox;

    /// <summary>Raised once for any number of changes made in one go.</summary>
    public event Action? Changed;

    // Persisted. Change it only through `Edit`.
    public AppData Data { get; private set; }

    // Live
    public SystemSnapshot Snapshot { get; private set; } = new();
    /// <summary>The service answered at least once, so the snapshot means something.</summary>
    public bool Loaded { get; private set; }
    public Dictionary<string, LatencyState> Latency { get; } = [];
    public string? CurrentVpnServer { get; private set; }
    public TrafficSnapshot Traffic { get; private set; } = new();
    public HashSet<string> Busy { get; } = [];
    public string? LastError { get => lastError; set { lastError = value; SecretsFailed = false; Notify(); } }
    string? lastError;
    /// <summary>The last config could not be built because saved secrets were unreadable or missing.</summary>
    public bool SecretsFailed { get; private set; }
    public bool Transitioning { get; private set; }
    public bool OutboundDown { get; private set; }
    public ReleaseInfo? Release { get; private set; }
    public string? UpdateProgress { get; private set; }

    // Window
    public AppAlert? Alert { get => alert; set { alert = value; Notify(); } }
    AppAlert? alert;
    public bool ShowUpdateSheet { get => showUpdate; set { showUpdate = value; Notify(); } }
    bool showUpdate;
    public bool ShowCompatibility { get => showCompatibility; set { showCompatibility = value; Notify(); } }
    bool showCompatibility;
    public AppTab SelectedTab { get => selectedTab; set { selectedTab = value; Notify(); } }
    AppTab selectedTab;
    public Guid? OpenRuleSetId { get => openRuleSetId; set { openRuleSetId = value; Notify(); } }
    Guid? openRuleSetId;
    public HashSet<Guid> ExpandedSubscriptions { get; } = [];
    public INotifier? Notifier { get; set; }
    public Action? OpenMainWindow { get; set; }
    public Action? OpenSetupWindow { get; set; }
    /// <summary>Asks for a file name to save under or a file to open; null when the person cancels.</summary>
    public Func<string, Task<string?>>? PickSavePath { get; set; }
    public Func<Task<string?>>? PickOpenPath { get; set; }
    /// <summary>Whether the person is in the window now.</summary>
    public Func<bool> IsActive { get; set; } = () => false;

    readonly SynchronizationContext? ui = SynchronizationContext.Current;
    readonly CancellationTokenSource life = new();
    bool notifying;
    int serviceMisses;
    /// <summary>Checks in a row that found no wall.</summary>
    int wallMisses;

    public static string AppVersion => UpdateChecker.CurrentVersion;
    public string RulesDirectory => Path.Combine(Store.Folder, "rules");

    public AppModel(LaunchOptions options)
    {
        Options = options;
        var refused = false;
        string? noKeyring = null;
        if (options.Sandbox)
        {
            // Sample subscriptions include translated reasons for unsupported servers.
            Localizer.Choice = options.Language;
            var folder = options.DataFolder ?? DataStore.SandboxDirectory;
            if (options.Scenario is not null && Directory.Exists(folder) && File.Exists(Path.Combine(folder, "world.json"))) Directory.Delete(folder, recursive: true);
            var engine = new SandboxEngine(folder, options.EngineDelay);
            Engine = engine;
            Store = new(Path.Combine(folder, "data"));
            // Made-up links only, so they need no protection; it also lets the sandbox run on any system.
            Secrets = new FileSecretStore(Path.Combine(folder, "secrets.dat"), b => b, b => b);
            Data = TryLoad() ?? SampleData.Make(Secrets);
            if (options.Scenario is { } scenario) Data = Scenarios.Apply(scenario, engine, Secrets);
        }
        else
        {
            Store = new(options.DataFolder ?? DataStore.DefaultDirectory);
            Secrets = FileSecretStore.ForCurrentUser(Store.SecretsPath);
            string? clash = null;
            try { clash = Secrets.Get(ClashSecretName); } catch (CoreException e) { refused = true; if (e is not SecretsUnreadableException) noKeyring = e.Message; }
            if (clash is null)
            {
                clash = Guid.NewGuid().ToString("N") + Guid.NewGuid().ToString("N");
                // On Linux the keyring may be locked or missing: say so in the window instead of not opening at all.
                if (!refused) try { Secrets.Set(ClashSecretName, clash); } catch (CoreException e) { (refused, noKeyring) = (true, e.Message); }
            }
            Engine = new SystemEngine(clash, Path.Combine(AppContext.BaseDirectory, "engines"), UpdateRepository,
                Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
            Data = TryLoad() ?? NewUserData();
        }
        SecretFields.Hydrate(Data, Secrets);
        Localizer.Choice = options.Language ?? Data.Settings.Language;
        if (refused) { lastError = noKeyring ?? new SecretsUnreadableException().Message; SecretsFailed = true; }
        if (options.Tab is { } tab) selectedTab = tab;
        if (options.RuleSet is { } name) openRuleSetId = Data.Routing.RuleSets.FirstOrDefault(s => s.Name.Equals(name, StringComparison.OrdinalIgnoreCase))?.Id;
        if (Data.ActiveVpn is { } vpn) ExpandedSubscriptions.Add(vpn.Id);
        Persist();
    }

    public const string ClashSecretName = "clash-api-secret";
    public const string UpdateRepository = "sstt3lla/bubble-zip";

    AppData? TryLoad()
    {
        try { return Store.Load(); }
        catch (JsonException) { Store.QuarantineDamagedFile(); return null; }
    }

    public static AppData NewUserData() => new() { Routing = { RuleSets = SampleData.DefaultRuleSets() } };

    string? ClashSecret => IsSandbox ? "sandbox" : Secrets.Get(ClashSecretName);

    // MARK: changes

    public void Notify()
    {
        if (notifying) return;
        notifying = true;
        void Raise(object? _) { notifying = false; Changed?.Invoke(); }
        if (ui is null) Raise(null); else ui.Post(Raise, null);
    }

    /// <summary>The one way to change what is saved.</summary>
    public void Edit(Action<AppData> change)
    {
        var old = DataStore.Copy(Data);
        change(Data);
        DataChanged(old);
        Notify();
    }

    /// <summary>The documents are plain objects; two of them are equal when they are written the same.</summary>
    static bool Same<T>(T a, T b) => JsonSerializer.Serialize(a) == JsonSerializer.Serialize(b);

    public AppLanguage? Language
    {
        get => Data.Settings.Language;
        set { Localizer.Choice = value; Edit(d => d.Settings.Language = value); LanguageChanged?.Invoke(); }
    }
    /// <summary>The windows are built anew in the other language.</summary>
    public event Action? LanguageChanged;

    // MARK: lifecycle

    /// <summary>A loop that a surprise in one pass does not end.</summary>
    async void Loop(TimeSpan first, TimeSpan every, Func<Task> pass)
    {
        try
        {
            if (first > TimeSpan.Zero) await Task.Delay(first, life.Token);
            while (true)
            {
                try { await pass(); }
                catch (Exception e) when (e is not OperationCanceledException) { AppLog.Write(e); }
                await Task.Delay(every, life.Token);
            }
        }
        catch (OperationCanceledException) { }
    }

    bool started;

    public void Start()
    {
        if (started) return;
        started = true;
        AnnounceUpdate();
        LoadAgentActivity();
        LoadIpScores();
        SyncAgentServer();
        TimeSpan Every(double sandbox, double real) => TimeSpan.FromSeconds(IsSandbox ? sandbox : real);
        Loop(default, TimeSpan.FromSeconds(2), Refresh);
        // Things on the PC that can appear later (a VPN app, a proxy, another sing-box).
        Loop(default, Every(8, 60), async () => { if (Snapshot.Installed) await CheckCompatibility(); });
        var reconciled = false;
        Loop(default, Every(6, 15), async () =>
        {
            if (!reconciled) { reconciled = true; await ReconcileAtLaunch(); }
            await MeasureHealth();
        });
        Loop(Every(4, 8), Every(6, 20), RefreshIpScores);
        Loop(TimeSpan.FromSeconds(3), TimeSpan.FromMinutes(15), BackgroundMaintenance);
    }

    public void Shutdown() => life.Cancel();

    /// <summary>Brings the system in line with the saved state after a launch.</summary>
    public async Task ReconcileAtLaunch()
    {
        await Refresh();
        // A pause until restart ends with a new boot session.
        if (Data.Pause is { Kind: PauseKind.UntilRestart } p && !SameBoot(p.BootSession)) Edit(d => d.Pause = null);
        if (Data.Pause is { Kind: PauseKind.Until } u && u.Until <= DateTimeOffset.Now) Edit(d => d.Pause = null);
        if (!Snapshot.Installed) return;
        // A pause keeps the wall up and sing-box running: only the proxy routes are closed.
        if (Data.Mode != RoutingMode.Off) await ApplyNow(startIfStopped: true);
        // The service keeps protection as it was left; honour Off.
        else if (Snapshot.TurnedOn) await Run("mode", Engine.Stop);
        await Refresh();
    }

    public async Task Refresh()
    {
        var fresh = await Engine.Snapshot();
        // The service restarts by itself after a failure; one missed answer says nothing.
        serviceMisses = fresh.ServiceReady ? 0 : serviceMisses + 1;
        if (fresh.ServiceReady || serviceMisses >= 2 || !Loaded) Snapshot = fresh;
        Loaded = true;
        var expected = Snapshot.Installed && Data.Mode != RoutingMode.Off && !Transitioning;
        wallMisses = expected && Snapshot.WallMissing ? Math.Min(wallMisses + 1, 2) : 0;
        if (Snapshot.Running)
        {
            if (await Engine.Traffic() is { } t) Traffic = t;
            CurrentVpnServer = await Engine.CurrentServer(KitExporter.VpnFastestTag);
            await FollowSelection();
            // It came back by itself, with the settings from before it stopped.
            if (serviceWasDown && configPending) ScheduleApply();
            serviceWasDown = false;
        }
        else if (Data.Mode != RoutingMode.Off && Snapshot.Installed && !Transitioning) serviceWasDown = true;
        if (Data.Pause is { Kind: PauseKind.Until } p && p.Until <= DateTimeOffset.Now) await Resume();
        EvaluateNotifications();
        Notify();
    }
    bool serviceWasDown;

    /// <summary>The wall is expected and two checks in a row did not find it (one can fall between the steps of a restart).</summary>
    public bool WallIsDown => wallMisses >= 2;

    public async Task Run(string key, Func<Task> body)
    {
        Busy.Add(key);
        Notify();
        try { await body(); LastError = null; }
        catch (Exception e) when (IsExpected(e)) { LastError = e.Message; }
        finally { Busy.Remove(key); Notify(); }
    }

    /// <summary>Failures of the network, the disk and the service: they are told to the person, everything else is a bug.</summary>
    public static bool IsExpected(Exception e) => e is CoreException or HttpRequestException or IOException or UnauthorizedAccessException
        or TaskCanceledException or TimeoutException or System.Net.Sockets.SocketException or JsonException or FormatException or InvalidOperationException;
}

/// <summary>Unexpected failures, next to the data. No addresses or links are written: only the kind of failure and the place.</summary>
public static class AppLog
{
    public static string? Folder { get; set; }

    public static void Write(Exception e)
    {
        try
        {
            if (Folder is null) return;
            var file = Path.Combine(Folder, "app.log");
            if (File.Exists(file) && new FileInfo(file).Length > 1_000_000) File.Delete(file);
            File.AppendAllText(file, $"{DateTimeOffset.Now:yyyy-MM-dd HH:mm:ss} {e.GetType().Name}\n{e.StackTrace}\n");
        }
        catch (Exception x) when (x is IOException or UnauthorizedAccessException) { }
    }
}
