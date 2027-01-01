using System.Text.Json;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using BubbleZip.Core;
using static BubbleZip.App.Parts;
using static BubbleZip.App.Ui;

namespace BubbleZip.App;

/// <summary>Tab 3: the list of rule sets, or one opened rule set.</summary>
public static class RulesView
{
    static List<RuleSet> Sets => Model.Data.Routing.RuleSets;

    public static Control Build() => Dyn(() => Model.RuleSetOf(Model.OpenRuleSetId)?.Id, id => (id is { } open ? One(open) : All()).Appear(.24));

    /// <summary>“‹ Rules”, pinned at the top of the window while a rule set is open.</summary>
    public static Control BackLink() => new Tap(H(2, new Icon("outline/chevron-left", 16, Th.Link), Text(L("Rules"), 13, FontWeight.Medium, Th.Link)), () => Model.OpenRuleSetId = null)
        .Named(L("Rules")).Align(HorizontalAlignment.Left, VerticalAlignment.Top).Pad(24, Th.Titlebar + 10, 0, 0)
        .VisibleWhen(() => Model.SelectedTab == AppTab.Rules && Model.RuleSetOf(Model.OpenRuleSetId) is not null);

    static Control RoutePicker(Func<RouteTarget> value, Action<RouteTarget> change, bool block = true) =>
        Picker(value, () => [.. (block ? Enum.GetValues<RouteTarget>() : [RouteTarget.Proxy, RouteTarget.Vpn, RouteTarget.Direct]).Select(r => (r, Model.RouteTitle(r)))], change, L("Route"));

    static Control Updating(string title) => Dyn(() => Model.Busy.Contains("presets"), busy => busy ? new Spinner() : Capsule(title, () => _ = Model.UpdatePresets()));

    // MARK: the list

    static Control All() => V(20,
        Dyn(() => Model.Data.Mode, m => m is RoutingMode.Proxy or RoutingMode.Vpn ? Text(m == RoutingMode.Proxy
            ? L("Proxy mode is on: everything goes through the proxy. The choices below work in Split mode.")
            : L("VPN mode is on: everything goes through the VPN. The choices below work in Split mode."), 11, color: Th.Orange, wrap: true).Pad(4, 0) : null),
        Dyn(() => (Model.Data.Mode, Model.Data.Pause is not null), state =>
            state.Item2 ? Sub(L("Paused. Proxy traffic is blocked until you resume."), true)
            : state.Mode == RoutingMode.Off ? Sub(L("Protection is off. App rules work in Split mode."), true)
            : state.Mode != RoutingMode.Split ? Capsule(L("Switch to Split"), () => Model.RequestMode(RoutingMode.Split)).Align(HorizontalAlignment.Left) : null),
        Dyn(() => (JsonSerializer.Serialize(Model.Data.Routing.AppRouteSet), Sets.FirstOrDefault()?.Id,
            Model.Data.ActiveProxy?.Id, Model.Data.ActiveVpn?.SupportedServers.Count), _ => AppRoutes()),
        Section(L("Default Route"),
        [
            FormRow(L("Everything else goes through"), accessory: RoutePicker(() => Model.Data.Routing.DefaultRoute, r => Model.Edit(d => d.Routing.DefaultRoute = r), block: false)),
            FormRow(L("Local network goes direct"), accessory: new Switch(() => Model.Data.Routing.LocalNetworkDirect, on => Model.Edit(d => d.Routing.LocalNetworkDirect = on), L("Local network goes direct"))),
            FormRow(L("Block QUIC"), L("Recommended: browsers fall back to HTTPS through the proxy"),
                accessory: new Switch(() => Model.Data.Routing.BlockQuic, on => Model.Edit(d => d.Routing.BlockQuic = on), L("Block QUIC"))),
        ], iconInset: false),
        Dyn(() => JsonSerializer.Serialize(Sets) + Model.Data.ActiveProxy?.Name + Model.Data.ActiveVpn?.Name, _ => List()));

    internal static string RouteName(RouteTarget route) => route switch
    {
        RouteTarget.Proxy => L("Proxy"), RouteTarget.Vpn => "VPN", _ => L("Direct"),
    };

    internal static string? RouteNote(RouteTarget route, bool saved = false) => route switch
    {
        RouteTarget.Vpn when Model.Data.ActiveVpn?.SupportedServers.Count is not > 0 =>
            saved ? L("This rule blocks traffic until a VPN is selected.") : L("Select a VPN subscription in Connections first."),
        RouteTarget.Proxy when Model.Data.ActiveProxy is null =>
            saved ? L("This rule blocks traffic until a proxy is selected.") : L("Select a proxy in Connections first."),
        RouteTarget.Direct => L("Direct shows your real IP address"),
        _ => null,
    };

    static Control AppRoutes()
    {
        var set = Model.Data.Routing.AppRouteSet;
        if (set is { IsEnabled: false })
            return Section(L("App routes"), [FormRow(set.Name, L("Off"), accessory: Capsule(L("Turn On"), () => Change(set.Id, s => s.IsEnabled = true)))]);
        List<Control> rows = [];
        if (set is not null)
        {
            if (Sets.First().Id != set.Id)
                rows.Add(FormRow(L("Earlier presets may override these routes."), accessory: Capsule(L("Move to top"), () => Model.SetPriority(set.Id, 0))));
            // Group and site-specific rules belong in the full editor.
            foreach (var rule in set.Rules.Where(r => r.IsSingleAppRoute))
            {
                void Update(RouteTarget route)
                {
                    if (route == rule.Route) return;
                    void Apply() => Change(set.Id, s => { if (s.Rules.FirstOrDefault(r => r.Id == rule.Id) is { } current) current.Route = route; });
                    if (route == RouteTarget.Direct) Model.Alert = new(rule.Name, RouteNote(route)!, L("Direct"), false, Apply);
                    else if (RouteNote(route) is { } note) Model.Alert = new(rule.Name, note);
                    else Apply();
                }
                var route = ConnectionForm.Choose(() => rule.Route, AppPicker.Routes, RouteName, Update, L("Route"));
                rows.Add(FormRow(rule.Name, RouteNote(rule.Route, saved: true), accessory: H(10, route,
                    LinkButton(L("Remove rule"), () => Model.DeleteRule(rule.Id, set.Id)))).Tip(string.Join(", ", rule.Values.Select(AppTarget.Label))));
            }
        }
        rows.Add(FormRow(L("Add App…"), L("Choose a running or installed app"), "filled/apps", Th.Blue, Chevron(),
            action: AppPicker.RouteApps));
        return Section(L("App routes"), rows, L("Other traffic follows the remaining rules and the default route."), iconInset: false);
    }

    static Control List()
    {
        var rows = Sets.Select(SetRow).ToList();
        Reorder(rows, (from, to) => { if (from < Sets.Count) Model.SetPriority(Sets[from].Id, to); });
        Tap add = null!;
        add = LinkButton(L("Add…"), () => ShowMenu(add,
        [
            new(L("New Preset…"), () => AskName(L("New Preset"), L("Work, Messengers…"), L("Create"), "", name => Model.OpenRuleSetId = Model.AddRuleSet(name).Id)),
            new(L("Preset from GitHub…"), FromGitHub),
            MenuEntry.Line,
            new(L("Import from File…"), () => _ = Model.ImportRuleSet()),
        ]));
        return Section(L("Rule Sets"), [.. rows, FormRow(L("Update presets"), L("Daily from GitHub"), accessory: Updating(L("Update Now")))],
            L("Checked from top to bottom: the first match wins. Drag to reorder."), iconInset: false, trailing: add);
    }

    static Control SetRow(RuleSet set)
    {
        string Subtitle()
        {
            var parts = new List<string>();
            if (set.Remote is { } r) { parts.Add(r.SourceName); if (set.LastUpdated is { } d) parts.Add(LF($"updated {ConnectionsView.Relative(d)}")); }
            else { parts.Add(L("Your preset")); parts.Add(LF($"Rules: {set.Rules.Count}")); }
            if (!set.IsEnabled) parts.Add(L("turned off"));
            return string.Join(" · ", parts);
        }
        var tag = !set.IsEnabled ? RouteTag(L("Off"), Th.Label3) : set.Remote is { } remote ? RouteTag(Model.RouteTitle(remote.Route), Th.Route(remote.Route)) : null;
        return FormRow(() => set.Name, Subtitle, accessory: H(8, tag, Chevron()), dimmed: !set.IsEnabled, action: () => Model.OpenRuleSetId = set.Id).Menu(() =>
        [
            new(LF($"Open {set.Name}"), () => Model.OpenRuleSetId = set.Id),
            new(set.IsEnabled ? L("Turn Off") : L("Turn On"), () => Change(set.Id, s => s.IsEnabled = !s.IsEnabled)),
            .. set.Remote is null ? new[] { new MenuEntry(L("Rename…"), () => AskName(L("Rename Preset"), set.Name, L("Rename"), set.Name, name => Change(set.Id, s => s.Name = name))) } : [],
            new(L("Duplicate"), () => Model.DuplicateRuleSet(set.Id)),
            MenuEntry.Line,
            new(L("Delete…"), () => Model.ConfirmDeleteRuleSet(set), Destructive: true),
        ]);
    }

    static void Change(Guid id, Action<RuleSet> change) => Model.Edit(d => { if (d.Routing.RuleSets.FirstOrDefault(s => s.Id == id) is { } s) change(s); });

    // MARK: one rule set

    static Control One(Guid id)
    {
        RuleSet Set() => Model.RuleSetOf(id) ?? new RuleSet();
        int Index() => Math.Max(Sets.FindIndex(s => s.Id == id), 0);
        string Position()
        {
            string[] ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"];
            var i = Index();
            return i < ordinals.Length ? LF($"checked {Localizer.L(ordinals[i])}") : LF($"checked #{i + 1}");
        }
        var own = Set().Remote is null;
        var name = Input(Set().Name, "", t => { if (t.Trim().Length > 0 && t != Set().Name) Change(id, s => s.Name = t); }, trailing: true).With(t => { t.Width = 220; t.Foreground = Th.Label2; }).Named(L("Name"));
        return V(20,
            V(4, Text(() => Set().Name, 26, FontWeight.Bold), Text(() => own ? LF($"Your preset · {Set().Rules.Count} rules · {Position()}") : LF($"{Set().Remote?.SourceName ?? "GitHub"} preset · {Position()}"), 12, color: Th.Label2)).Pad(4, 24, 4, 0),
            Section(L("Preset"),
            [
                FormRow(L("On"), L("Turns all rules of this preset on or off"), accessory: new Switch(() => Set().IsEnabled, on => Change(id, s => s.IsEnabled = on), L("On"))),
                FormRow(L("Name"), accessory: name),
                FormRow(L("Priority"), L("Rule sets are checked from top to bottom"), accessory: Picker(Index, () =>
                {
                    var others = Sets.Where(s => s.Id != id).ToList();
                    return [.. Enumerable.Range(0, Sets.Count).Select(i => (i, LF($"{i + 1} of {Sets.Count} · {(i == 0 ? L("first") : LF($"after {others[i - 1].Name}"))}")))];
                }, i => Model.SetPriority(id, i), L("Priority"))),
                own ? null : FormRow(L("Route"), accessory: RoutePicker(() => Set().Remote?.Route ?? RouteTarget.Direct, r => Change(id, s => { if (s.Remote is { } x) x.Route = r; }))),
                own ? null : FormRow(L("Rule databases"), string.Join(", ", Set().Remote!.Tags)),
                own ? null : FormRow(() => L("Updated"), () => Set().LastUpdated is { } d ? ConnectionsView.Relative(d) : L("Never"), accessory: Updating(L("Update Now"))),
            ], iconInset: false),
            own ? Dyn(() => JsonSerializer.Serialize(Set().Rules) + Model.Data.ActiveProxy?.Name + Model.Data.ActiveVpn?.Name, _ => Rules(id, Set().Rules)) : null,
            Section(L("Share"),
            [
                FormRow(L("Duplicate preset"), accessory: Capsule(L("Duplicate"), () => Model.DuplicateRuleSet(id))),
                FormRow(L("Export as a file"), L("Share the preset or keep a backup"), accessory: Capsule(L("Export…"), () => _ = Model.ExportRuleSet(Set()))),
                FormRow(L("Delete preset"), own ? L("Its rules are removed too") : L("Only this preset is removed"), accessory: Capsule(L("Delete…"), () => Model.ConfirmDeleteRuleSet(Set()), Kind.Destructive)),
            ], iconInset: false));
    }

    static Control Rules(Guid set, List<Rule> rules)
    {
        var rows = rules.Select(r => RuleRow(r, set)).ToList();
        Reorder(rows, (from, to) => { if (from < rules.Count) Model.MoveRule(rules[from].Id, set, to); });
        return Section(L("Rules"), rows.Count == 0 ? [FormRow(L("No rules yet"), L("Add an app, a website or an address"))] : rows,
            L("Click a rule to see what it matches and edit it. Drag to change the order inside the preset."), L("Add Rule…"),
            () => RuleEditor.Open(new Rule { Route = RouteTarget.Vpn }, set, isNew: true), iconInset: false);
    }

    static Control RuleRow(Rule rule, Guid set)
    {
        var title = rule.Name.Length > 0 ? rule.Name : string.Join(", ", rule.Values.Select(AppTarget.Label));
        return FormRow(title, accessory: rule.IsEnabled ? RouteTag(Model.RouteTitle(rule.Route), Th.Route(rule.Route)) : RouteTag(L("Off"), Th.Label3), dimmed: !rule.IsEnabled,
            action: () => RuleEditor.Open(rule, set, isNew: false)).Menu(() =>
        [
            new(L("Edit…"), () => RuleEditor.Open(rule, set, isNew: false)),
            new(rule.IsEnabled ? L("Turn Off") : L("Turn On"), () => Change(set, s => { if (s.Rules.FirstOrDefault(r => r.Id == rule.Id) is { } r) r.IsEnabled = !r.IsEnabled; })),
            MenuEntry.Line,
            new(L("Delete"), () => Model.DeleteRule(rule.Id, set), Destructive: true),
        ]);
    }

    // MARK: small sheets

    static void AskName(string title, string placeholder, string confirm, string initial, Action<string> done) => Desktop.Sheet(close =>
    {
        var name = initial;
        Tap ok = null!;
        ok = Capsule(confirm, () => { if (name.Trim() is { Length: > 0 } n) { close(); done(n); } }, Kind.Prominent).Default();
        ok.IsEnabled = initial.Length > 0;
        var input = Input(initial, placeholder, t => { name = t; if (ok is not null) ok.IsEnabled = t.Trim().Length > 0; }).Named(title);
        input.AttachedToVisualTree += (_, _) => Avalonia.Threading.Dispatcher.UIThread.Post(() => { input.Focus(); input.SelectAll(); });
        return Shell.Sheet(title, null, Framed(input), Spacer(), Capsule(L("Cancel"), close), ok);
    });

    static void FromGitHub() => Desktop.Sheet(close =>
    {
        var (name, tags, route) = ("", new List<string>(), RouteTarget.Direct);
        var add = Capsule(L("Add"), () => { close(); _ = Model.AddRemotePreset(name.Trim() is { Length: > 0 } n ? n : tags[0], tags, route); }, Kind.Prominent).Default();
        add.IsEnabled = false;
        void Parse(string t)
        {
            tags = [.. t.Split([',', ' ', '\t', '\n'], StringSplitOptions.RemoveEmptyEntries).Select(x => x.ToLowerInvariant())
                .Where(x => RuleValidation.IsValid(x.Replace("geosite-", "geosite:").Replace("geoip-", "geoip:"), MatchKind.Website) && (x.StartsWith("geosite", StringComparison.Ordinal) || x.StartsWith("geoip", StringComparison.Ordinal)))
                .Select(x => x.Replace(':', '-')).Distinct()];
            add.IsEnabled = tags.Count > 0;
        }
        return Shell.Sheet(L("Preset from GitHub"), L("Rule databases from SagerNet/sing-geosite and sing-geoip, for example geosite-netflix or geoip-ru. They update daily."),
            Section(null,
            [
                FormRow(L("Name"), accessory: Input("", L("Streaming"), t => name = t, trailing: true).With(t => t.Width = 220).Named(L("Name"))),
                FormRow(L("Databases"), accessory: Input("", L("geosite-netflix, geoip-ru"), Parse, trailing: true, mono: true).With(t => t.Width = 240).Named(L("Databases"))),
                FormRow(L("Route"), accessory: RoutePicker(() => route, r => { route = r; Model.Notify(); })),
            ], iconInset: false), Spacer(), Capsule(L("Cancel"), close), add);
    });
}

/// <summary>Edit Rule / New Rule: what it matches (App, Website, IP, Port) and where it goes.</summary>
public static class RuleEditor
{
    public static void Open(Rule source, Guid set, bool isNew) => Desktop.Sheet(close =>
    {
        // A copy: Cancel must leave the rule as it was.
        var rule = JsonSerializer.Deserialize<Rule>(JsonSerializer.Serialize(source, DataStore.Options), DataStore.Options)!;
        rule.Id = source.Id;
        var typed = "";
        string Display(string v) => rule.Kind == MatchKind.App ? AppTarget.Label(v) : v;
        string PlaceholderName() => rule.Values.Count > 0 ? Display(rule.Values[0]) : L("New rule");
        // A pasted link becomes the name of its site.
        string Clean(string raw) => rule.Kind == MatchKind.Website ? RuleValidation.SiteName(raw.Trim()) ?? raw.Trim() : raw.Trim();
        bool Valid(string raw) => Clean(raw) is var v && !rule.Values.Contains(v) && RuleValidation.IsValid(v, rule.Kind);

        var body = new StackPanel { Spacing = 12 };
        var name = Input(rule.Name, "", t => rule.Name = t).With(t => t.Width = 230).Named(L("Name"));
        var nameBox = Framed(name);
        Tap save = null!;
        void Check() => save.IsEnabled = rule.Values.Count > 0 || Valid(typed);
        void AddTyped() { if (!Valid(typed)) return; rule.Values.Add(Clean(typed)); typed = ""; Rebuild(focus: true); }

        save = Capsule(L("Save"), () =>
        {
            if (Valid(typed)) rule.Values.Add(Clean(typed));
            if (string.IsNullOrWhiteSpace(rule.Name)) rule.Name = PlaceholderName();
            Model.SaveRule(rule, set, set);
            close();
        }, Kind.Prominent).Default();

        void Rebuild(bool focus = false)
        {
            (nameBox.Parent as Panel)?.Children.Remove(nameBox);
            name.PlaceholderText = PlaceholderName();
            var rows = new List<Control?>
            {
                FormRow(L("Name"), accessory: nameBox),
                // Text typed for one kind of match must not be saved as another, and the values belong to their kind.
                FormRow(L("Match"), accessory: ConnectionForm.Choose(() => rule.Kind, Enum.GetValues<MatchKind>(), k => k.Title(), k => { if (k == rule.Kind) return; if (k == MatchKind.App || rule.Kind == MatchKind.App) rule.Values.Clear(); else rule.Values.RemoveAll(v => !RuleValidation.IsValid(v, k)); (rule.Kind, typed) = (k, ""); Rebuild(); }, L("Match"))),
            };
            foreach (var v in rule.Values.ToList())
                rows.Add(FormRow(Display(v), accessory: LinkButton(L("Remove"), () => { rule.Values.Remove(v); Rebuild(); })).Tip(v));
            if (rule.Kind == MatchKind.App)
                rows.Add(new Panel { Children = { Capsule("", () => AppPicker.Open(rule.Values, apps =>
                {
                    foreach (var v in apps.SelectMany(a => a.RuleValues)) if (!rule.Values.Contains(v)) rule.Values.Add(v);
                    if (rule.Name.Length == 0 && apps.Count > 0) name.Text = apps[0].Name;
                    Rebuild();
                })).With(b => b.Content = H(4, new Icon("outline/plus", 12), Text(L("Add App…")))).Named(L("Add App…")).Align(HorizontalAlignment.Right) } }.Pad(12, 8));
            else
            {
                var add = Capsule(L("Add"), AddTyped);
                add.IsEnabled = false;
                var input = Input("", rule.Kind switch { MatchKind.Website => L("example.com or geosite:openai"), MatchKind.Ip => L("149.154.160.0/20 or geoip:ru"), _ => "22" },
                    t => { typed = t; add.IsEnabled = Valid(t); Check(); }, mono: true).Named(rule.Kind.Title());
                input.KeyDown += (_, e) => { if (e.Key == Avalonia.Input.Key.Enter && Valid(typed)) { e.Handled = true; AddTyped(); } };
                rows.Add(Row(8, Framed(input).Grow(), add).Pad(12, 8));
                if (focus) input.AttachedToVisualTree += (_, _) => Avalonia.Threading.Dispatcher.UIThread.Post(() => input.Focus());
            }
            if (rule.Kind == MatchKind.App && rule.Sites.Count > 0)
                rows.Add(FormRow(L("Only on"), string.Join(", ", rule.Sites), accessory: LinkButton(L("Remove"), () => { rule.Sites = []; Rebuild(); })));
            rows.Add(FormRow(L("Route"), accessory: ConnectionForm.Choose(() => rule.Route, Enum.GetValues<RouteTarget>(), Model.RouteTitle, r => { rule.Route = r; Rebuild(); }, L("Route"))));
            rows.Add(FormRow(L("On"), accessory: new Switch(() => rule.IsEnabled, on => rule.IsEnabled = on, L("On"))));
            body.Children.Clear();
            body.Children.Add(Section(null, rows, iconInset: false));
            if (rule.Route == RouteTarget.Direct) body.Children.Add(Text(L("Direct shows your real IP address"), 11, color: Th.Orange, wrap: true));
            body.Children.Add(Sub(rule.Kind switch
            {
                MatchKind.App => L("A rule covers every program in the folder of the app."),
                MatchKind.Website => L("A domain also matches its subdomains. geosite:name uses a database from GitHub."),
                MatchKind.Ip => L("Use a single address or a range. geoip:country uses a database from GitHub."),
                _ => L("Ports match any app; combine with care."),
            }, wrap: true));
            Check();
        }
        Rebuild();
        return Shell.Sheet(isNew ? L("New Rule") : L("Edit Rule"), null, body,
            isNew ? null : LinkButton(L("Delete"), () => { Model.DeleteRule(rule.Id, set); close(); }, Th.Red), Spacer(), Capsule(L("Cancel"), close), save);
    });
}

/// <summary>The installed apps with a search. Any number of them joins the rule being edited.</summary>
public static class AppPicker
{
    internal static readonly RouteTarget[] Routes = [RouteTarget.Proxy, RouteTarget.Vpn, RouteTarget.Direct];

    public static void RouteApps() => Open([], (apps, route) =>
        Model.Edit(d => d.Routing.RouteApps(apps, route, L("App routes"))), true);

    public static void Open(IReadOnlyList<string> existing, Action<IReadOnlyList<AppTarget>> done) =>
        Open(existing, (apps, _) => done(apps), false);

    static void Open(IReadOnlyList<string> existing, Action<IReadOnlyList<AppTarget>, RouteTarget> done, bool routing) => Desktop.Sheet(close =>
    {
        List<AppTarget>? apps = null;
        var picked = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var route = Model.Data.ActiveVpn?.SupportedServers.Count > 0 ? RouteTarget.Vpn : RouteTarget.Proxy;
        var runningOnly = false;
        var search = "";
        var list = new StackPanel();
        var count = Sub("");
        var note = Text("", 11, color: Th.Orange, wrap: true);
        Tap add = null!;
        add = Capsule(L("Add"), () =>
        {
            if (routing && route != RouteTarget.Direct && RulesView.RouteNote(route) is not null) { Check(); return; }
            var chosen = (apps ?? []).Where(a => picked.Contains(a.Path)).ToList();
            close();
            done(chosen, route);
        }, Kind.Prominent).Default();
        void Check()
        {
            count.Text = picked.Count == 0 ? "" : LF($"Selected: {picked.Count}");
            var warning = routing ? RulesView.RouteNote(route) : null;
            note.Text = warning;
            note.IsVisible = warning is not null;
            add.IsEnabled = picked.Count > 0 && (warning is null || route == RouteTarget.Direct);
        }
        Check();

        void Show()
        {
            var shown = (apps ?? []).Where(a => (!runningOnly || a.Running) && !a.RuleValues.All(existing.Contains) &&
                (a.Name.Contains(search.Trim(), StringComparison.CurrentCultureIgnoreCase) || Path.GetFileName(a.Path).Contains(search.Trim(), StringComparison.CurrentCultureIgnoreCase))).ToList();
            list.Children.Clear();
            if (shown.Count == 0) list.Children.Add(FormRow(apps is null ? L("Looking for apps…") : L("No app with this name")));
            foreach (var app in shown)
            {
                if (list.Children.Count > 0) list.Children.Add(Divider(iconInset: true));
                var mark = new ContentControl { Content = CheckMark(picked.Contains(app.Path)), Focusable = false };
                Control icon = InstalledApps.Icon(app.Path) is { } picture ? new Image { Source = picture, Width = 22, Height = 22 } : IconTile("filled/apps", Th.Gray);
                list.Children.Add(new Tap(Row(10, icon, Text(app.Name).Grow(), app.Running ? Sub(L("Open now")) : null, mark), () =>
                {
                    if (!picked.Remove(app.Path)) picked.Add(app.Path);
                    mark.Content = CheckMark(picked.Contains(app.Path));
                    Check();
                }, 0, new(12, 8)) { HorizontalContentAlignment = HorizontalAlignment.Stretch, HorizontalAlignment = HorizontalAlignment.Stretch, Dims = false }
                    .Fills(Th.Clear, Th.Fill4, Th.Fill3).Tip(app.Path).Named(app.Name));
            }
        }

        async void Load()
        {
            var sandbox = Model.IsSandbox;
            var found = await Task.Run(() => InstalledApps.Scan(sandbox));
            apps = [.. apps ?? [], .. found.Where(f => apps?.Any(a => a.Path.Equals(f.Path, StringComparison.OrdinalIgnoreCase)) != true)];
            Show();
        }
        var input = Input("", L("Find an app"), t => { search = t; Show(); }).Named(L("Find an app"));
        Show();
        Load();
        input.AttachedToVisualTree += (_, _) => Avalonia.Threading.Dispatcher.UIThread.Post(() => input.Focus());
        return Shell.Sheet(L("Add App"), null, V(10,
            routing ? Row(8, Text(L("Route")).Grow(), Segments(() => route,
                [.. Routes.Select(r => (r, RulesView.RouteName(r)))], r => { route = r; Check(); Model.Notify(); })) : null,
            routing ? note : null,
            routing ? Sub(L("A rule covers every program in the folder of the app."), true) : null,
            Row(8, Framed(input, new Icon("outline/search", 14, Th.Label2)).Grow(),
                Segments(() => runningOnly, [(false, L("All apps")), (true, L("Running"))],
                    on => { runningOnly = on; Show(); Model.Notify(); })),
            new Border { Background = Th.Fill4, CornerRadius = new(12), ClipToBounds = true, Height = routing ? 230 : 300, Child = new ScrollViewer { Content = list } }),
            Capsule(L("Other…"), async () =>
            {
                // A program outside the usual places.
                if (await Desktop.PickFile(L("Add App"), OperatingSystem.IsLinux() ? [] : ["*.exe"]) is not { } path) return;
                if (apps?.Any(a => a.Path.Equals(path, StringComparison.OrdinalIgnoreCase)) != true) apps = [InstalledApps.Target(path), .. apps ?? []];
                picked.Add(apps!.First(a => a.Path.Equals(path, StringComparison.OrdinalIgnoreCase)).Path);
                runningOnly = false;
                Check();
                Model.Notify();
                input.Text = "";
                Show();
            }), Spacer(), count, Capsule(L("Cancel"), close), add);
    });
}
