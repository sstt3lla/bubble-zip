using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Transformation;
using BubbleZip.Core;
using static BubbleZip.App.Parts;
using static BubbleZip.App.Ui;

namespace BubbleZip.App;

/// <summary>What was found on the PC, with a checkbox per fix. Used by Setup Assistant and by the sheet behind the notes of Home.</summary>
public static class CompatibilityList
{
    /// <summary>By default every fix is ticked.</summary>
    public static HashSet<string> Ticks(IEnumerable<CompatibilityFinding> all) => [.. all.Where(f => f.FixTitle is not null).Select(f => f.Id)];

    public static Control Build(IReadOnlyList<CompatibilityFinding> findings, HashSet<string> ticked, Action changed) => Section(null, findings.Count == 0
        ? [FormRow(L("Nothing will get in the way"), L("No other VPN, proxy or sing-box was found"), "filled/circle-check", Th.Green)]
        : findings.Select(f => Row(f, ticked, changed)));

    static Control Row(CompatibilityFinding f, HashSet<string> ticked, Action changed)
    {
        var (icon, tint) = f.Severity switch
        {
            FindingSeverity.Blocker => ("filled/alert-circle", Th.Red), FindingSeverity.Fixable => ("filled/alert-triangle", Th.Orange), _ => ("filled/info-circle", Th.Blue),
        };
        return Ui.Row(10, IconTile(icon, tint).Align(v: VerticalAlignment.Top), V(2, Text(f.Title, wrap: true), Sub(f.Message, wrap: true),
            f.FixTitle is { } fix ? Tick(fix + (f.RevertedOnUninstall ? L(" · undone if you uninstall Bubble Zip") : ""), ticked.Contains(f.Id),
                on => { if (on) ticked.Add(f.Id); else ticked.Remove(f.Id); changed(); }).Pad(0, 3, 0, 0) : null).Grow()).Pad(12, 9);
    }

    /// <summary>From the note of Home “Review…”.</summary>
    public static Control Sheet(Action close)
    {
        var ticked = Ticks(Model.Compatibility);
        var errors = Text("", 12, color: Th.Red, wrap: true).With(t => t.IsVisible = false);
        var working = false;
        Tap fix = null!;
        void Check() => fix.IsEnabled = ticked.Count > 0 && !working;
        fix = Capsule(L("Fix"), async () =>
        {
            working = true;
            Check();
            var bad = await Model.ApplyFixes([.. Model.Compatibility.Where(f => ticked.Contains(f.Id))]);
            working = false;
            (errors.Text, errors.IsVisible) = (string.Join("\n", bad), bad.Count > 0);
            if (bad.Count == 0 && Model.CompatibilityBlockers.Count == 0) { await Model.Perform(IssueAct.RestartService); close(); } else Check();
        }, Kind.Prominent).Default();
        var list = Dyn(() => string.Join('|', Model.Compatibility.Select(f => f.Id + f.Message)), _ => { ticked.Clear(); ticked.UnionWith(Ticks(Model.Compatibility)); Check(); return Build(Model.Compatibility, ticked, Check); });
        return Shell.Sheet(L("Things that get in the way"), L("Found on this PC. Tick what Bubble Zip should fix; nothing changes until you press Fix."), V(12, list, errors),
            LinkButton(L("Check Again"), () => _ = Model.CheckCompatibility()), Dyn(() => Model.Busy.Contains("compat"), b => b ? new Spinner() : null), Spacer(), Capsule(L("Close"), close), fix);
    }
}

/// <summary>First launch in the safe order: connect, look at the PC, test without touching it, then the wall, then other VPN
/// programs off, then the service.</summary>
public sealed class SetupView
{
    public enum Step { Welcome, Connect, Check, Test, Install }

    Step step;
    readonly ConnectionForm form;
    string? connectError, savedLink, installError;
    bool kitImported, connecting, testing, testPassed, installing, looked;
    HashSet<string> ticked = [];
    readonly Dictionary<TestStep.StepKind, TestStep> steps = [];

    readonly ContentControl page = new() { HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
    readonly ContentControl foot = new() { HorizontalContentAlignment = HorizontalAlignment.Stretch };
    readonly Glow glow;
    Mascot? mascot;

    /// <summary>The step stays when the windows are built anew in another language.</summary>
    static Step kept;
    public static void Restart(int? at = null) => kept = (Step)Math.Clamp(at ?? 0, 0, 4);

    public SetupView()
    {
        step = kept;
        form = new("user:password@host:port", showInterval: false);
        form.Changed += () => { connectError = null; if (step == Step.Connect) Footer(); };
        glow = new(() => step switch { Step.Welcome => Mood.Proxy, Step.Install => installError is null ? Mood.Split : Mood.Error, _ => Mood.Neutral });
        if (Model.IsSandbox && Model.Options.SetupStep is > 0) form.Fill("socks5://alex:sandbox-password@185.143.0.12:1080");
    }

    public Control Build()
    {
        var body = new Grid { RowDefinitions = [new(GridLength.Star), new(GridLength.Auto)], Margin = new(0, 36, 0, 20) };
        Grid.SetRow(foot, 1);
        body.Children.AddRange([page, foot]);
        var all = Z(new Border { Background = Th.Window }, glow, body);
        // The mascot of the first page follows the pointer.
        all.PointerMoved += (_, e) =>
        {
            if (mascot is null) return;
            var d = e.GetPosition(mascot) - new Point(mascot.Width / 2, mascot.Height / 2);
            var length = Math.Max(Math.Sqrt(d.X * d.X + d.Y * d.Y), 1);
            var strength = Math.Min(length / 200, 1);
            mascot.Look = new Vector(d.X / length * strength, d.Y / length * strength);
        };
        all.PointerExited += (_, _) => { if (mascot is not null) mascot.Look = default; };
        Show(0);
        return all;
    }

    void Go(Step s) { var side = s > step ? 1 : -1; step = kept = s; Show(side); Model.Notify(); }

    void Show(int side)
    {
        mascot = null;
        var c = step switch { Step.Welcome => Welcome(), Step.Connect => Connect(), Step.Check => Check(), Step.Test => Test(), _ => Install() };
        page.Content = new ScrollViewer { Content = c.Pad(56, 0, 56, 12), HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled }.With(s => { if (side != 0) Slide(s, side); });
        Footer();
        if (step == Step.Check) _ = Look();
        if (step == Step.Connect && Model.Compatibility.Count == 0) _ = Model.CheckCompatibility();
        if (step == Step.Test && !testPassed) _ = RunTest();
    }

    static void Slide(Control c, int side)
    {
        if (!Motion) return;
        c.Opacity = 0;
        c.RenderTransform = TransformOperations.Parse($"translateX({side * 60}px)");
        c.AttachedToVisualTree += (_, _) => Avalonia.Threading.Dispatcher.UIThread.Post(() =>
        {
            var (time, ease) = (TimeSpan.FromSeconds(.35), new Avalonia.Animation.Easings.CubicEaseOut());
            c.Transitions = [new Avalonia.Animation.DoubleTransition { Property = Visual.OpacityProperty, Duration = time, Easing = ease },
                new Avalonia.Animation.TransformOperationsTransition { Property = Visual.RenderTransformProperty, Duration = time, Easing = ease }];
            c.Opacity = 1;
            c.RenderTransform = TransformOperations.Parse("translateX(0px)");
        }, Avalonia.Threading.DispatcherPriority.Loaded);
    }

    // MARK: pages

    static Control Title(string title, string text) => V(8, Text(title, 26, FontWeight.Bold, wrap: true, center: true), Text(text, 12, color: Th.Label2, wrap: true, center: true));

    Control Welcome() => V(16,
        mascot = new Mascot(() => Mood.Proxy, 88, () => true).Align(HorizontalAlignment.Center),
        Title(L("Welcome to Bubble Zip"), L("Your PC’s traffic goes through your own proxy or VPN. If it drops, nothing gets out.")),
        Segments(() => Localizer.Language, [(AppLanguage.Ru, "RU"), (AppLanguage.En, "EN")], l => Model.Language = l).Align(HorizontalAlignment.Center).Named(L("Language")),
        Section(null,
        [
            FormRow(L("Everything through your proxy or VPN"), L("No per-app setup: browsers, apps and the command line all follow"), "filled/server", Th.Blue),
            FormRow(L("Both at once"), L("In Split mode, rules decide which apps and sites use the proxy and which the VPN"), "filled/shield-lock", Th.Purple),
            FormRow(L("Leak Protection"), L("If the connection drops, traffic stops too: your home IP stays hidden"), "filled/lock", Th.Green),
        ]));

    static bool HasConnection => Model.Data.ActiveProxy is not null || Model.Data.ActiveVpn is not null;

    /// <summary>The field and its box live as long as the window. After Back they still sit on the page built before: take them off it.</summary>
    static Control Again(Control c)
    {
        (c.Parent as Panel)?.Children.Remove(c);
        return c;
    }

    Control Connect() => V(16,
        IconTile("filled/server", Th.Blue, 40),
        Title(L("Add Your First Connection"), L("Paste your proxy as the provider gave it, a VPN server link or a subscription link (a Happ link works too).")),
        Dyn(() => kitImported ? null : Model.Compatibility.Select(f => f.Kind).OfType<FindingKind.Kit>().Select(k => k.Install).FirstOrDefault(k => k.HasConnections), kit => kit is null ? null
            : Notice("filled/info-circle", Th.Blue, L("The old Bubble Zip is on this PC"), L("Import its proxy and VPN subscription instead of pasting them again."), Capsule(L("Import"), async () =>
            {
                await Model.ImportKit(kit);
                kitImported = true;
                if (HasConnection) Go(Step.Check); else Model.Notify();
            }))),
        Again(form.Field), Again(form.Preview),
        Text(() => connectError ?? (HasConnection && form.Link.Length == 0 ? L("You already have a connection. Continue with it or add another one.") : L("Stored encrypted on this PC. You can add more proxies and VPN subscriptions later.")), 11, color: Th.Label2, wrap: true, center: true)
            .Watch(() => connectError is null, (t, ok) => t.Foreground = ok ? Th.Label2 : Th.Red));

    Control Check() => V(16,
        IconTile("filled/shield-check", Th.Blue, 40),
        Title(L("Check This PC"), L("Other VPNs, proxies and sing-box get in the way. Tick what Bubble Zip should turn off. It happens at the last step, after the wall is up, so nothing slips past.")),
        Dyn(() => (looked, string.Join('|', Model.Compatibility.Select(f => f.Id + f.Message))), s => s.looked ? CompatibilityList.Build(Model.Compatibility, ticked, Footer) : new Spinner(20)),
        Dyn(() => looked ? string.Join("; ", Unsolved.Select(f => f.Title)) : "", t => t.Length == 0 ? null : Text(LF($"Bubble Zip cannot turn on while these remain: {t}."), 12, color: Th.Red, wrap: true)),
        Dyn(() => looked, on => on ? LinkButton(L("Check Again"), () => _ = Look()).Align(HorizontalAlignment.Center) : null));

    /// <summary>Blockers that will not be fixed at the last step.</summary>
    IEnumerable<CompatibilityFinding> Unsolved => Model.CompatibilityBlockers.Where(f => !ticked.Contains(f.Id));

    async Task Look()
    {
        looked = false;
        Footer();
        Model.Notify();
        await Model.CheckCompatibility();
        ticked = CompatibilityList.Ticks(Model.Compatibility);
        looked = true;
        Footer();
        Model.Notify();
    }

    Control Test() => V(16,
        IconTile("outline/refresh", Th.Blue, 40),
        Title(L("Testing Without Changing Your PC"), L("Only a local test port is opened. If something is wrong, we stop here.")),
        Dyn(() => string.Join('|', steps.Values), _ => Section(null, Enum.GetValues<TestStep.StepKind>().Select(k => TestRow(steps.GetValueOrDefault(k) ?? new(k))))));

    static Control TestRow(TestStep s)
    {
        Control mark = s.State switch
        {
            StepState.Passed => IconTile("filled/circle-check", Th.Green), StepState.Failed => IconTile("filled/circle-x", Th.Red), StepState.Skipped => IconTile("filled/circle-check", Th.Gray),
            _ => new Border { Width = 22, Height = 22, CornerRadius = new(6), Background = Th.Fill2, VerticalAlignment = VerticalAlignment.Center, Child = s.State == StepState.Running ? new Spinner(12) : null },
        };
        var failed = s.State == StepState.Failed;
        var beside = s is { State: StepState.Passed, Kind: TestStep.StepKind.ProxyResponds };
        var detail = s.State == StepState.Skipped ? L("Skipped") : failed || s.State == StepState.Passed && !beside ? s.Detail : null;
        return Row(10, mark, V(2, Text(s.Title, color: s.State == StepState.Pending ? Th.Label3 : Th.Label), detail is null ? null : Text(detail, 11, color: failed ? Th.Red : Th.Label2, wrap: true)).Grow(),
            beside && s.Detail is { } d ? Callout(d) : null).Pad(12, 9);
    }

    async Task RunTest()
    {
        if (testing) return;
        (testing, testPassed) = (true, false);
        steps.Clear();
        Footer();
        Model.Notify();
        var ui = SynchronizationContext.Current;
        testPassed = await Model.RunSetupTest(s =>
        {
            void Put(object? _) { steps[s.Kind] = s; Model.Notify(); }
            if (ui is null || SynchronizationContext.Current == ui) Put(null); else ui.Post(Put, null);
        });
        testing = false;
        Footer();
        Model.Notify();
    }

    Control Install()
    {
        var off = Model.Compatibility.Where(f => ticked.Contains(f.Id)).ToList();
        return V(16,
            new Mascot(() => installError is null ? Mood.Split : Mood.Error, 88).Align(HorizontalAlignment.Center),
            Title(L("Turn On Protection"), L("Everything is ready. You can turn protection off at any time on Home.")),
            Section(null, new[]
            {
                L("Puts up the wall: Leak Protection"), off.Count == 0 ? null : LF($"Turns off what gets in the way: {off.Count}"), L("Starts the background service"), L("Encrypts DNS requests"), L("Checks that the connection works"),
            }.OfType<string>().Select(t => FormRow(t, icon: "filled/circle-check", tint: Th.Green))),
            Dyn(() => installError, e => e is null
                ? Notice("filled/info-circle", Th.Blue, L("Your internet drops for a few seconds"), L("Leak Protection turns on first, then the connection is checked. If it does not answer, the internet stays closed and your address stays hidden."))
                : Notice("filled/alert-circle", Th.Red, L("Protection didn’t turn on"),
                    e + "\n" + L("If there is no internet now, that is Leak Protection hiding your address. Try again, go back and add another connection, or turn protection off."),
                    Capsule(L("Turn Off…"), () => Model.ConfirmTurnOff(evenIfOff: true)))));
    }

    // MARK: footer

    void Footer()
    {
        var dots = H(6);
        foreach (var s in Enum.GetValues<Step>()) dots.Children.Add(Dot(s == step ? Th.Accent : Th.Fill1, 7));
        dots.Named(LF($"Step {(int)step + 1} of {Enum.GetValues<Step>().Length}"));
        var busy = installing || testing || connecting;
        var back = step == Step.Welcome ? null : Capsule(L("Back"), () => Go(step - 1), large: true).With(b => b.IsEnabled = !busy);
        Tap Main(string title, Action act, bool on = true) => Capsule(title, act, Kind.Prominent, large: true).Default().With(b => b.IsEnabled = on);
        var main = step switch
        {
            Step.Welcome => Main(L("Continue"), () => Go(Step.Connect)),
            Step.Connect => Main(L("Continue"), () => _ = SaveConnection(), !connecting && (form.Ready || form.Link.Length == 0 && HasConnection)),
            Step.Check => Main(looked ? L("Continue") : L("Checking…"), () => Go(Step.Test), looked && !Unsolved.Any()),
            Step.Test when !testing && !testPassed => Main(L("Try Again"), () => _ = RunTest()),
            Step.Test => Main(L("Continue"), () => Go(Step.Install), testPassed),
            _ => Main(installing ? L("Turning on…") : installError is null ? L("Turn On") : L("Try Again"), () => _ = RunInstall(), !installing),
        };
        foot.Content = Row(8, dots, Spacer(), installing || connecting ? new Spinner(16) : null, back, main).Pad(22, 0);
    }

    // MARK: actions

    async Task SaveConnection()
    {
        connectError = null;
        var link = form.Link.Trim();
        var key = $"{form.Scheme} {link}";
        if (link.Length == 0 && HasConnection || key == savedLink) { Go(Step.Check); return; }
        connecting = true;
        Footer();
        try
        {
            if (await form.Save(makeActive: true) is { } vpn)
            {
                Model.UseVpn(vpn.Id);
                if (Model.Data.ActiveProxy is null) Model.Edit(d => d.Routing.DefaultRoute = RouteTarget.Vpn);
            }
            else Model.Edit(d => d.Routing.DefaultRoute = RouteTarget.Proxy);
            savedLink = key;
            steps.Clear();
            testPassed = false;
            connecting = false;
            Go(Step.Check);
        }
        catch (Exception e) when (AppModel.IsExpected(e)) { connectError = e.Message; }
        finally { connecting = false; Footer(); Model.Notify(); }
    }

    async Task RunInstall()
    {
        (installing, installError) = (true, null);
        Footer();
        Model.Notify();
        installError = await Model.InstallService([.. Model.Compatibility.Where(f => ticked.Contains(f.Id))]);
        installing = false;
        Footer();
        Model.Notify();
        if (installError is not null) return;
        kept = Step.Welcome;
        Model.SelectedTab = AppTab.Home;
        Desktop.SetupDone();
    }
}
