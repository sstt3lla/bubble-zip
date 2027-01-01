using System.Text.Json;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using BubbleZip.Core;
using static BubbleZip.App.Parts;
using static BubbleZip.App.Ui;

namespace BubbleZip.App;

/// <summary>Tab 4. Startup, notifications, network helpers, agents, updates, help, service.</summary>
public static class SettingsView
{
    static AppSettings S => Model.Data.Settings;

    static Control Toggle(string title, string icon, IBrush tint, Func<bool> get, Action<AppSettings, bool> put, string? subtitle = null) =>
        FormRow(title, subtitle, icon, tint, new Switch(get, on => Model.Edit(d => put(d.Settings, on)), title));

    public static Control Build() => V(20,
        Section(L("General"),
        [
            FormRow(L("Open with Windows"), icon: "outline/login-2", tint: Th.Green, accessory: new Switch(() => S.OpenAtLogin, Model.SetOpenAtLogin, L("Open with Windows"))),
            Toggle(L("Show near the clock"), "filled/layout-navbar", Th.Gray, () => S.ShowInTray, (s, on) => s.ShowInTray = on),
            FormRow(L("Default pause length"), L("Used by Ctrl+P and the menu near the clock"), "filled/player-pause", Th.Orange,
                Picker(() => S.DefaultPause, () => [.. Enum.GetValues<PauseDuration>().Select(p => (p, p.Title()))], p => Model.Edit(d => d.Settings.DefaultPause = p), L("Default pause length"))),
        ]),
        Section(L("Preferences"),
        [
            FormRow(L("Language"), icon: "outline/language", tint: Th.Blue, accessory: Picker(() => S.Language?.ToString() ?? "",
                () => [("", L("Auto")), .. Enum.GetValues<AppLanguage>().Select(l => (l.ToString(), l.Title()))], v => Model.Language = Enum.TryParse<AppLanguage>(v, out var l) ? l : null, L("Language"))),
            FormRow(L("Theme"), icon: "filled/contrast", tint: Th.Indigo, accessory: Picker(() => S.Theme ?? "",
                () => [("", L("Auto")), ("light", L("Light")), ("dark", L("Dark"))], v => { Model.Edit(d => d.Settings.Theme = v.Length == 0 ? null : v); Desktop.ApplyTheme(); }, L("Theme"))),
        ]),
        Section(L("Notifications"),
        [
            Toggle(L("Connection problems"), "filled/alert-triangle", Th.Red, () => S.NotifyConnectionProblems, (s, on) => s.NotifyConnectionProblems = on),
            Toggle(L("New VPN servers"), "filled/server", Th.Purple, () => S.NotifyNewServers, (s, on) => s.NotifyNewServers = on),
            Toggle(L("Leak Protection issues"), "filled/lock", Th.Green, () => S.NotifyLeakProtection, (s, on) => s.NotifyLeakProtection = on),
        ]),
        Section(L("Network"),
        [
            FormRow(L("Check for DNS leaks"), L("Opens a test page in your browser"), "outline/world-www", Th.Teal, Capsule(L("Run Test"), Model.RunDnsLeakTest).EnabledWhen(() => Model.MayUseNetwork)),
            FormRow(() => L("Log"), () => L("Every connection and its route") + (Model.Snapshot.LogSize > 0 ? " · " + HomeView.Bytes(Model.Snapshot.LogSize) : ""), "filled/file-text", Th.Gray,
                Capsule(L("Show…"), () => Desktop.Sheet(LogSheet.Build, 500))),
        ]),
        Dyn(() => S.AgentsAllowed, Agents),
        Section(L("Updates"),
        [
            FormRow(() => LF($"Bubble Zip {AppModel.AppVersion}"), UpdateNote, "filled/download", Th.Green, Dyn(() => (Model.Busy.Contains("update"), Model.Release is not null), s =>
                s.Item1 ? new Spinner() : s.Item2 ? Capsule(L("Install…"), () => Model.ShowUpdateSheet = true, Kind.Prominent) : Capsule(L("Check Now"), () => _ = Model.CheckForUpdates(userInitiated: true)))),
            OperatingSystem.IsLinux() ? null : Toggle(L("Install updates automatically"), "outline/refresh-dot", Th.Indigo, () => S.AutoInstallUpdates, (s, on) => s.AutoInstallUpdates = on, L("Connections, rules and settings are kept")),
        ]),
        V(12,
            Section(L("Help"),
            [
                FormRow(L("How to use Bubble Zip"), L("What to press, how to get the internet back, a text for an AI"), "filled/help-circle", Th.Blue, Capsule(L("Open…"), () => Desktop.Sheet(HelpSheet.Build))),
                FormRow(L("Time zone and region tips"), L("For apps and sites that check them"), "filled/map-pin", Th.Orange, Capsule(L("Learn More"), () => Desktop.Sheet(TipsSheet.Build))),
                .. ContactView.Contact.IsEmpty ? Array.Empty<Control>() : [FormRow(L("Contact support"), ContactView.Contact.HasEmail ? L("In Telegram or by email") : L("In Telegram"), "filled/edit", Th.Green, Capsule(L("Write…"), () => Desktop.Sheet(ContactView.Sheet, 380)))],
            ]),
            // Not a text to read but a tool, so it has a card of its own.
            Section(null, [FormRow(L("Setup Assistant"), L("Proxy, VPN and installation again"), "filled/wand", Th.Purple, Capsule(L("Open…"), () => Model.OpenSetupWindow?.Invoke()))])),
        Dyn(() => (Model.Snapshot.Installed, Model.Busy.Contains("install"), Model.Busy.Contains("uninstall")), s => Section(L("Service"),
        [
            FormRow(s.Installed ? L("Start protection again") : L("Set up protection"), s.Installed ? L("If something stopped working") : L("The service and Leak Protection"), "filled/tool", Th.Gray,
                s.Item2 ? new Spinner() : s.Installed ? Capsule(L("Restart…"), Model.Reinstall) : Capsule(L("Set Up…"), () => Model.OpenSetupWindow?.Invoke())),
            FormRow(L("Remove protection"), L("Takes the wall down and stops the service. The internet becomes direct"), "filled/trash", Th.Red,
                s.Item3 ? new Spinner() : Capsule(L("Remove…"), Model.Uninstall, Kind.Destructive).With(b => b.IsEnabled = s.Installed)),
        ])));

    static string UpdateNote()
    {
        if (Model.Release is { } r) return LF($"Version {r.Version} is available");
        if (S.LastUpdateCheck is not { } at) return L("Not checked yet");
        var d = at.ToLocalTime();
        var day = d.Date == DateTime.Today ? L("today") : d.Date == DateTime.Today.AddDays(-1) ? L("yesterday") : d.ToString("d MMM yyyy", ConnectionsView.Culture);
        return LF($"Up to date · checked {day} at {d.ToString("HH:mm")}");
    }

    // MARK: agents

    static Control Agents(bool allowed) => Section(L("AI Agents"),
    [
        FormRow(L("Allow AI agents"), L("Through the Bubble Zip MCP server on this PC"), "outline/robot", Th.Purple,
            new Switch(() => S.AgentsAllowed, on => { Model.Edit(d => d.Settings.AgentsAllowed = on); Model.SyncAgentServer(); }, L("Allow AI agents"))),
        allowed ? FormRow(L("Agents can"), L("Protection itself: only with your approval"), "filled/key", Th.Orange,
            Picker(() => S.AgentPermission, () => [.. Enum.GetValues<AgentPermission>().Select(p => (p, p.Title()))], p => Model.Edit(d => d.Settings.AgentPermission = p), L("Agents can"))) : null,
        allowed ? FormRow(L("Connect an agent"), L("Claude Code, Codex, Claude Desktop, Cursor"), "outline/plug-connected", Th.Blue, Capsule(L("Set Up…"), () => Desktop.Sheet(Connect))) : null,
        allowed ? FormRow(() => L("Activity"), () => Model.AgentActivity is [var last, ..] ? LF($"Changes: {Model.AgentActivity.Count} · last {ConnectionsView.Relative(last.Date)}") : L("No changes by agents yet"),
            "outline/history", Th.Gray, Capsule(L("Show…"), () => Desktop.Sheet(Activity))) : null,
    ], L("Agents see your rules, traffic and logs, never passwords, links, keys or server addresses — Bubble Zip replaces them before answering. Agents can't turn protection on or off, pause it or switch modes and connections: they can only ask, and you approve on Home. Every change is listed in Activity and can be undone."));

    static Control Connect(Action close)
    {
        string command = AppModel.McpCommandPath, quoted = JsonSerializer.Serialize(command, new JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
        var args = Model.IsSandbox ? "[\"--sandbox\"]" : "[]";
        (string, string)[] snippets =
        [
            (OperatingSystem.IsLinux() ? "Claude Code" : "Claude Code (PowerShell)", $"claude mcp add --scope user bubble-zip -- \"{command}\"{(Model.IsSandbox ? " --sandbox" : "")}"),
            (OperatingSystem.IsLinux() ? "Codex (~/.codex/config.toml)" : @"Codex (%USERPROFILE%\.codex\config.toml)", $"[mcp_servers.bubble-zip]\ncommand = {quoted}\nargs = {args}"),
            (L("Claude Desktop, Cursor and other JSON configs"), $"{{\n  \"mcpServers\": {{\n    \"bubble-zip\": {{ \"command\": {quoted}, \"args\": {args} }}\n  }}\n}}"),
        ];
        return Shell.Sheet(L("Connect an AI agent"), L("Add Bubble Zip as an MCP server in your agent. It starts Bubble Zip if needed."),
            V(12, [.. snippets.Select(s => V(4, Row(8, Text(s.Item1, 13, FontWeight.SemiBold).Grow(), ConnectionsView.CopyButton(() => s.Item2)), Code(s.Item2)))]),
            Spacer(), Capsule(L("Done"), close, Kind.Prominent).Default());
    }

    public static Control Code(string text) => Box(new SelectableTextBlock { Text = text, FontFamily = Th.Mono, FontSize = 11, Foreground = Th.Label, TextWrapping = TextWrapping.Wrap }, Th.Fill4, 6, new(10));

    static Control Activity(Action close) => Shell.Sheet(L("Agent activity"), L("Changes made by AI agents, newest first. Undo puts the rules back as they were before that change."),
        Dyn(() => string.Join(',', Model.AgentActivity.Select(e => $"{e.Id}{e.Undone}")), _ => Section(null, Model.AgentActivity.Count == 0 ? [FormRow(L("No changes yet"))]
            : Model.AgentActivity.Select(e => FormRow(e.Summary, $"{e.Tool} · {e.Date.ToLocalTime().ToString("d MMM yyyy, HH:mm", ConnectionsView.Culture)}",
                accessory: e.CanUndo ? Capsule(L("Undo"), () => Model.UndoAgent(e)) : e.Undone ? Sub(L("Undone")) : null, dimmed: e.Undone)), iconInset: false)),
        Spacer(), Capsule(L("Done"), close, Kind.Prominent).Default());
}

public static class UpdateSheet
{
    public static Control Build(Action close)
    {
        var r = Model.Release;
        var notes = r?.Notes is { Count: > 0 } list ? Box(V(4, [Text(L("What’s New"), 13, FontWeight.SemiBold).Pad(0, 0, 0, 4), .. list.Select(n => Text($"• {n}", 12, wrap: true))]), Th.Fill4, 12, new(16)) : null;
        return new ScrollViewer
        {
            Content = V(16,
                Row(16, new Image { Source = Desktop.Logo, Width = 72, Height = 72 }.Align(v: VerticalAlignment.Top),
                    V(8, Text(L("A new version of Bubble Zip is available"), 17, FontWeight.Bold, wrap: true),
                        Callout(LF($"Bubble Zip {r?.Version ?? ""} — you have {AppModel.AppVersion}. Your connections, rules and settings are kept."))).Grow()),
                notes,
                OperatingSystem.IsLinux() ? null : Tick(L("Install updates automatically"), Model.Data.Settings.AutoInstallUpdates, on => Model.Edit(d => d.Settings.AutoInstallUpdates = on)),
                Row(8, LinkButton(L("Skip"), Model.SkipRelease), Spacer(), Dyn(() => Model.UpdateProgress, p => p is null
                    ? H(8, Capsule(L("Later"), close), Capsule(L("Install Update"), () => _ = Model.InstallUpdate(), Kind.Prominent).Default()) : H(8, new Spinner(), Callout(p))))).Pad(24, 24),
        };
    }
}

public static class LogSheet
{
    public static Control Build(Action close)
    {
        IReadOnlyList<string> lines = [];
        var filter = "";
        var place = new ContentControl { Height = 360, HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
        IReadOnlyList<string> Shown() => filter.Length == 0 ? lines : [.. lines.Where(l => l.Contains(filter, StringComparison.CurrentCultureIgnoreCase))];
        Tap clear = null!;
        clear = Capsule(L("Clear Log"), () => Model.Alert = new(L("Clear the log?"), L("All recorded connections are deleted. This cannot be undone. Protection keeps working."), L("Clear Log"), true, () => _ = Do(Model.Engine.ClearLog)));

        void Show()
        {
            var list = new StackPanel { Spacing = 2, Margin = new(10) };
            foreach (var l in Shown())
                list.Children.Add(new SelectableTextBlock { Text = l, FontFamily = Th.Mono, FontSize = 10.5, Foreground = l.Contains("ERROR") || l.Contains("FATAL") ? Th.Red : Th.Label, TextWrapping = TextWrapping.Wrap });
            var scroll = new ScrollViewer { Content = list };
            scroll.AttachedToVisualTree += (_, _) => Avalonia.Threading.Dispatcher.UIThread.Post(scroll.ScrollToEnd, Avalonia.Threading.DispatcherPriority.Background);
            place.Content = new Border { Child = scroll, Background = Th.Fill4, CornerRadius = new(12), ClipToBounds = true };
            clear.IsEnabled = lines.Count > 0;
        }

        async Task Do(Func<Task>? first = null)
        {
            clear.IsEnabled = false;
            place.Content = new Spinner(20);
            try
            {
                if (first is not null) await first();
                lines = await Model.Engine.Log(300);
                Show();
            }
            catch (Exception e) when (AppModel.IsExpected(e)) { place.Content = Text(e.Message, color: Th.Red, wrap: true, center: true).Align(HorizontalAlignment.Center); }
        }
        _ = Do();
        return V(12,
            Row(8, Text(L("Log"), 17, FontWeight.Bold).Grow(), Framed(Input("", L("Filter"), t => { filter = t; Show(); })).With(b => b.Width = 170)),
            place, Sub(L("Every connection is logged with its route. The log is readable only by administrators."), wrap: true),
            Row(8, Spacer(), Capsule(L("Copy"), () => Desktop.Copy(string.Join("\n", Shown()))), Capsule(L("Refresh"), () => _ = Do()), clear, Capsule(L("Done"), close, Kind.Prominent).Default())).Pad(24, 20);
    }
}

/// <summary>Does the PC look like it is in the proxy's country? Shows the difference and where to change it. Nothing is changed for the user.</summary>
public static class TipsSheet
{
    static Control Note(string? title, string text) => V(2, title is null ? null : Text(title, 13, FontWeight.SemiBold), Callout(text));

    static string Name(DeviceRegion.RowKind k) => k switch { DeviceRegion.RowKind.TimeZone => L("Time zone"), DeviceRegion.RowKind.Region => L("Region"), _ => L("Language") };

    static string HowTo(DeviceRegion.RowKind k) => k switch
    {
        DeviceRegion.RowKind.TimeZone => L("Windows Settings → Time & language → Date & time: turn off the automatic time zone and choose the zone of the proxy’s country. The clock then shows that country’s time."),
        DeviceRegion.RowKind.Region => L("Windows Settings → Time & language → Language & region → Country or region: choose the proxy’s country."),
        _ => L("Windows Settings → Time & language → Language & region: put the language of the proxy’s country first. The whole PC switches to it, so decide whether you need this. Then restart the browser."),
    };

    public static Control Build(Action close)
    {
        var report = Model.Data.ActiveProxy is { } p ? Model.IpScoreOf(p.Id) : null;
        var rows = DeviceRegion.Current.Rows(report?.Country, report?.Timezone);
        var table = Section(null, rows.Select(r => FormRow(Name(r.Kind),
            r.Verdict == DeviceRegion.Verdict.Unknown ? LF($"PC: {r.Device}") : LF($"PC: {r.Device} · proxy: {r.Address}"),
            accessory: r.Verdict switch
            {
                DeviceRegion.Verdict.Same => Text(L("Matches"), 12, color: Th.Green), DeviceRegion.Verdict.Differs => Text(L("Does not match"), 12, color: Th.Orange), _ => Text(L("Unknown"), 12, color: Th.Label2),
            })), iconInset: false);
        return Shell.Sheet(L("This PC and the proxy’s country"),
            L("A proxy changes only your address. Sites and apps also see the time zone, region and language of the PC. If they do not match the proxy’s country, it looks suspicious."),
            V(12, [table, report is null ? Note(null, L("The proxy’s country is not known yet. Turn protection on and check the proxy on the Connections tab.")) : null,
                .. rows.Where(r => r.Verdict != DeviceRegion.Verdict.Same).Select(r => Note(Name(r.Kind), HowTo(r.Kind))),
                Note(L("Location Services"), L("The PC finds its place from nearby Wi-Fi networks, and the proxy does not change that. Turn it off: Windows Settings → Privacy & security → Location."))]),
            Spacer(), Capsule(L("Done"), close, Kind.Prominent).Default());
    }
}

public static class HelpSheet
{
    /// <summary>For PowerShell opened as administrator.</summary>
    public static string RescueCommand => OperatingSystem.IsLinux() ? "sudo bubblezip off" : $"& \"{Path.Combine(AppContext.BaseDirectory, "BubbleZipService.exe")}\" off";

    static (string, string)[] Topics =>
    [
        (L("Add a proxy"), L("Connections → Add Proxy… Paste the line from the seller and press Add. Then choose the Proxy mode on the Home tab.")),
        (L("Add a VPN"), L("Connections → Add Subscription… Paste the link from the VPN seller. In the Split mode the proxy is the main route, and the VPN is used by the apps and sites you choose on the Rules tab.")),
        (L("Send an app or a site another way"), L("In Split mode, open Rules and choose Add App. Select one or more apps and choose Proxy, VPN or Direct. Direct shows your real IP address. For a website, open a rule set and choose Add Rule.")),
        (L("There is no internet"), L("The proxy or VPN has most likely stopped, and the wall keeps everything closed so your real IP address stays hidden. The message on the Home tab says what happened and has a button to press. Choose another proxy or renew this one with the seller.")),
        (L("Turn protection off"), L("Home → choose Off in the mode switch and confirm. The wall comes down, and all apps and sites see your real IP address until you turn protection on again. A pause (in the menu near the clock) stops only what goes through the proxy.")),
        (L("Remove the app"), L("Windows Settings → Apps → Bubble Zip → Uninstall. The wall and the service are removed, the programs Bubble Zip had turned off are as they were, and the internet works directly again.")),
    ];

    static string AiText => LF($"Help me with Bubble Zip, a Windows app that sends the PC’s traffic through a proxy or VPN (sing-box inside). Modes: Split, Proxy, VPN. A firewall wall blocks everything that tries to go around the tunnel, so when the proxy stops there is no internet, and this is intended. Tabs: Home, Connections, Rules, Settings. The log is in Settings → Network → Log. If the app does not open, the wall is removed with this command in PowerShell opened as administrator: {RescueCommand}. Explain in simple steps what to press. Do not ask me for proxy passwords, subscription links or my real IP address, and do not suggest turning protection off without a warning that my real IP address becomes visible. My problem: ");

    static Control Block(string title, string text) => V(2, Text(title, 13, FontWeight.SemiBold, wrap: true), Callout(text));

    public static Control Build(Action close) => Shell.Sheet(L("How to use Bubble Zip"), null, V(12,
        [
            .. Topics.Select(t => Block(t.Item1, t.Item2)),
            Block(L("The app does not open and there is no internet"),
                L("Open the Start menu, find “Bubble Zip - turn protection off” and agree to the question of Windows. It takes the wall down and stops the service. Your real IP address becomes visible. The same as a command, in PowerShell opened as administrator:")),
            Row(8, SettingsView.Code(RescueCommand).Grow(), ConnectionsView.CopyButton(() => RescueCommand)),
            Block(L("Ask an AI"), L("Copy the text, paste it into any chat with an AI and add what went wrong. It has no passwords or addresses in it.")),
            ConnectionsView.CopyButton(() => AiText, L("Copy the Text")).Align(HorizontalAlignment.Left),
        ]), Spacer(), Capsule(L("Done"), close, Kind.Prominent).Default());
}
