// Pictures of every screen in the sandbox, without a display: dotnet run --project tests/BubbleZip.Shots -- <folder> [name…]
// Nothing on the PC is read or changed.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Automation;
using Avalonia.Headless;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using Avalonia.VisualTree;
using BubbleZip.App;
using BubbleZip.Core;

var folder = Path.GetFullPath(args.FirstOrDefault() ?? "shots");
var wanted = args.Skip(1).ToList();
AppBuilder.Configure<App>().UseSkia().UseHeadless(new() { UseHeadlessDrawing = false }).SetupWithoutStarting();
Ui.Motion = false;

// --sheet out.png a.png b.png … puts pictures side by side.
if (args.FirstOrDefault() == "--sheet")
{
    var pictures = args.Skip(2).Select(f => new Bitmap(f)).ToList();
    var sheet = new RenderTargetBitmap(new PixelSize(pictures.Sum(b => b.PixelSize.Width + 12), pictures.Max(b => b.PixelSize.Height)));
    using (var ctx = sheet.CreateDrawingContext())
    {
        var x = 0;
        foreach (var b in pictures) { ctx.DrawImage(b, new Rect(b.PixelSize.ToSize(1)), new Rect(x, 0, b.PixelSize.Width, b.PixelSize.Height)); x += b.PixelSize.Width + 12; }
    }
    sheet.Save(args[1], new PngBitmapEncoderOptions());
    Environment.Exit(0);
}

Directory.CreateDirectory(folder);
RuleSet Own(AppModel m) => m.Data.Routing.RuleSets.First(s => s.Remote is null && s.Rules.Count > 0);
void Tab(AppModel m, AppTab t) => m.SelectedTab = t;
void TwoVpns(AppModel m)
{
    var (servers, outbounds) = LinkParser.Servers(["trojan://p@h.example:443#Germany Trojan", "hy2://p@h.example:443?insecure=1#Germany Hysteria2", "tuic://a:b@h.example:1#Germany TUIC"]);
    var sub = new VpnSubscription { Name = "Second VPN", Servers = servers, LastUpdated = DateTimeOffset.Now };
    sub.KeepUnverifiedOutOfAuto(servers);
    m.Secrets.Set(sub.OutboundsSecretKey, JsonValue.Obj(outbounds).ToJson());
    m.Edit(d => d.Subscriptions.Add(sub));
    m.ExpandedSubscriptions.Clear();
    m.ExpandedSubscriptions.Add(sub.Id);
}
(string Name, string Scenario, Action<AppModel>? Do, int Setup)[] shots =
[
    ("01-home", "demo", null, -1), ("02-home-proxy", "proxy", null, -1), ("03-home-vpn", "vpn", null, -1), ("04-home-error", "error", null, -1), ("05-home-paused", "paused", null, -1),
    // The state does not fit next to these names: it goes under them, whole.
    ("06-home-long-off", "off", m => m.Edit(d => { d.Proxies[0].Name = "Основной прокси"; d.Subscriptions[0].Name = "A very long name of a subscription"; }), -1),
    ("04-home-long-error", "error", m => m.Edit(d => d.Proxies[0].Name = "Основной прокси"), -1),
    ("06-home-off", "off", null, -1), ("07-home-not-installed", "not-installed", null, -1), ("08-home-wall-down", "wall-down", null, -1), ("09-home-flagged", "ip-flagged", null, -1),
    ("09-auto-click", "demo", m => Tab(m, AppTab.Connections), -1),
    ("09-cleanest-click", "demo", m =>
    {
        m.Edit(d => d.ActiveVpn!.PrefersCleanest = true);
        Tab(m, AppTab.Connections);
    }, -1),
    ("10-connections", "demo", m => Tab(m, AppTab.Connections), -1),
    ("10-two-vpns", "vpn", m => TwoVpns(m), -1), ("10-two-vpns-click", "vpn", m => TwoVpns(m), -1), ("10-two-vpns-list", "vpn", m => { TwoVpns(m); Tab(m, AppTab.Connections); }, -1),
    ("11-add-connection", "demo", _ => AddConnection.Open(vpn: true, "https://lumen.example/sub/sandbox-token"), -1),
    ("12-add-proxy", "demo", _ => AddConnection.Open(vpn: false, "alex:sandbox-password@185.143.0.12:1080"), -1),
    ("13-edit-proxy", "demo", m => EditConnection.Proxy(m.Data.ActiveProxy!), -1), ("14-edit-subscription", "demo", m => EditConnection.Subscription(m.Data.ActiveVpn!), -1),
    ("15-passport", "demo", m => Desktop.Sheet(_ => ScoreView.Passport(m.ProxyScoreTarget!), 440), -1),
    ("20-rules", "demo", m => Tab(m, AppTab.Rules), -1), ("21-rule-set", "demo", m => { Tab(m, AppTab.Rules); m.OpenRuleSetId = Own(m).Id; }, -1),
    ("22-rule-editor", "demo", m => { Tab(m, AppTab.Rules); m.OpenRuleSetId = Own(m).Id; RuleEditor.Open(Own(m).Rules[0], Own(m).Id, false); }, -1),
    ("24-app-routes", "demo", m =>
    {
        Tab(m, AppTab.Rules);
        var apps = InstalledApps.Scan(true);
        foreach (var (app, route) in apps.Zip(new[] { RouteTarget.Vpn, RouteTarget.Direct, RouteTarget.Proxy }))
            m.Edit(d => d.Routing.RouteApps([app], route, Localizer.L("App routes")));
    }, -1),
    ("25-app-add", "demo", m => { Tab(m, AppTab.Rules); AppPicker.RouteApps(); }, -1),
    ("26-app-proxy", "proxy", m => Tab(m, AppTab.Rules), -1),
    ("27-app-click", "demo", m => Tab(m, AppTab.Rules), -1),
    ("28-app-running-click", "demo", m => Tab(m, AppTab.Rules), -1),
    ("29-app-missing", "demo", m =>
    {
        Tab(m, AppTab.Rules);
        m.Edit(d =>
        {
            d.Routing.RouteApps([InstalledApps.Scan(true)[1]], RouteTarget.Vpn, Localizer.L("App routes"));
            d.ActiveVpnId = null;
        });
    }, -1),
    ("23-app-picker", "demo", _ => AppPicker.Open([], _ => { }), -1),
    ("30-settings", "demo", m => Tab(m, AppTab.Settings), -1), ("31-log", "demo", _ => Desktop.Sheet(LogSheet.Build, 500), -1), ("32-help", "demo", _ => Desktop.Sheet(HelpSheet.Build), -1),
    ("33-tips", "demo", _ => Desktop.Sheet(TipsSheet.Build), -1), ("34-support", "demo", _ => Desktop.Sheet(SupportView.Sheet, 380), -1), ("38-contact", "demo", _ => Desktop.Sheet(ContactView.Sheet, 380), -1),
    // Two subscriptions: a server chosen in the second one must move the check mark of the subscription too.
    ("39-two-vpns", "demo", m =>
    {
        Tab(m, AppTab.Connections);
        var first = m.Data.ActiveVpn!;
        var second = new VpnSubscription { Name = "Second VPN", Servers = first.Servers };
        m.Edit(d => d.Subscriptions.Add(second));
        _ = m.PickServer(second.SupportedServers[1].Id, false, second.Id);
        if (m.Data.ActiveVpnId != second.Id) throw new InvalidOperationException("The chosen subscription is not in use");
        m.ExpandedSubscriptions.Clear();
    }, -1),
    ("35-update", "update", m => _ = m.CheckForUpdates(true), -1), ("36-turn-off", "demo", m => m.ConfirmTurnOff(), -1), ("37-compatibility", "other-vpn", m => m.ShowCompatibility = true, -1),
    ("40-setup-welcome", "conflicts", null, 0), ("41-setup-connect", "conflicts", null, 1), ("45-setup-back-click", "conflicts", null, 1), ("42-setup-check", "conflicts", null, 2), ("43-setup-test", "demo", null, 3), ("44-setup-install", "demo", null, 4),
];

void Pump(double seconds)
{
    var frame = new DispatcherFrame();
    DispatcherTimer.RunOnce(() => frame.Continue = false, TimeSpan.FromSeconds(seconds));
    Dispatcher.UIThread.PushFrame(frame);
}

foreach (var (language, dark) in new[] { (AppLanguage.Ru, false), (AppLanguage.En, true) })
    foreach (var shot in shots)
    {
        var name = $"{shot.Name}-{language.ToString().ToLowerInvariant()}{(dark ? "-dark" : "")}";
        if (wanted.Count > 0 && !wanted.Any(w => name.StartsWith(w, StringComparison.Ordinal))) continue;
        if (Environment.GetEnvironmentVariable("LANG_ONLY") is { Length: > 0 } only && !language.ToString().Equals(only, StringComparison.OrdinalIgnoreCase)) continue;
        var data = Directory.CreateTempSubdirectory("bubble-zip-shot").FullName;
        var model = new AppModel(new() { Sandbox = true, DataFolder = data, Scenario = shot.Scenario, Language = language, Dark = dark, SetupStep = shot.Setup > 0 ? shot.Setup : null, EngineDelay = TimeSpan.FromMilliseconds(5) });
        Desktop.Attach(model);
        Desktop.ApplyTheme();
        if (shot.Setup >= 0) SetupView.Restart(shot.Setup);
        var window = shot.Setup >= 0 ? Desktop.SetupWindow() : Desktop.MainWindow();
        window.Show();
        // Long scripted interactions must not be interrupted by the demo update.
        if (shot.Name.EndsWith("-click", StringComparison.Ordinal)) model.Data.Settings.SkippedVersion = "9.0";
        model.Start();
        Pump(.3);
        shot.Do?.Invoke(model);
        Pump(shot.Setup == 3 ? 1.5 : .4);
        Tap Named(string label) => window.GetVisualDescendants().OfType<Tap>()
            .Last(t => t.IsEffectivelyVisible && AutomationProperties.GetName(t) == label);
        void Click(string label, double xOffset = 0)
        {
            Named(label).BringIntoView();
            Pump(.1);
            var tap = Named(label); // the screen may have been drawn anew meanwhile
            Point Middle() => tap.TranslatePoint(new Point(tap.Bounds.Width / 2 + xOffset, tap.Bounds.Height / 2), window)!.Value;
            // Brought into view at the very top, it lies under the fixed title bar.
            if (Middle().Y < Th.ContentTop && tap.FindAncestorOfType<ScrollViewer>() is { } around) { around.Offset = new(0, Math.Max(0, around.Offset.Y - Th.ContentTop)); Pump(.1); }
            var point = Middle();
            window.MouseMove(point);
            window.MouseDown(point, Avalonia.Input.MouseButton.Left);
            window.MouseUp(point, Avalonia.Input.MouseButton.Left);
            Pump(.2);
        }
        // Real pointer events: a model-only test misses Click bubbling to the row.
        if (shot.Name is "09-auto-click" or "09-cleanest-click")
        {
            var vpn = model.Data.ActiveVpn!;
            var first = vpn.SupportedServers.First();
            var label = Localizer.LF($"Use {first.Name} in Auto");
            foreach (var included in new[] { false, true, false })
            {
                Click(label, included ? 12 : 0); // Hit the padding outside the mark as well.
                if (!vpn.IsAutomaticSelection || vpn.ChoosesCleanest != (shot.Name == "09-cleanest-click") || vpn.IsAutomatic(first) != included)
                    throw new InvalidOperationException("Auto checkbox changed the selection or failed to toggle");
            }
            var count = Localizer.LF($"Auto uses {vpn.SupportedServers.Count - 1} of {vpn.SupportedServers.Count} servers");
            if (!window.GetVisualDescendants().OfType<TextBlock>().Any(t => t.IsEffectivelyVisible && t.Text == count))
                throw new InvalidOperationException("Visible server count did not follow the check mark");
        }
        if (shot.Name == "45-setup-back-click")
        {
            // Back from the step with the link and forward again: the servers found stay, Continue works at once.
            window.GetVisualDescendants().OfType<TextBox>().First(t => t.IsEffectivelyVisible).Text = "https://lumen.example/sub/sandbox-token";
            Pump(2);
            if (!Named(Localizer.L("Continue")).IsEnabled) throw new InvalidOperationException("Continue must work when servers are found");
            Click(Localizer.L("Back"));
            Pump(.6);
            Click(Localizer.L("Continue"));
            if (!window.GetVisualDescendants().OfType<TextBox>().Any(t => t.IsEffectivelyVisible)) throw new InvalidOperationException("The step with the link did not open again");
            if (!Named(Localizer.L("Continue")).IsEnabled) throw new InvalidOperationException("Continue is off after Back");
        }
        if (shot.Name == "10-two-vpns-click")
        {
            var first = model.Data.ActiveVpnId!.Value;
            var second = model.Data.Subscriptions.Last();
            Click(Localizer.L("Choose another VPN"));
            if (model.SelectedTab != AppTab.Home) throw new InvalidOperationException("The menu must not open Connections");
            model.UseVpn(second.Id);
            Pump(2);
            if (model.Data.ActiveVpnId != second.Id || model.LastError is not null) throw new InvalidOperationException($"The second VPN did not turn on: {model.LastError}");
            // A list the engine cannot use: the window goes back to the VPN that really runs.
            var broken = new VpnSubscription { Name = "Broken VPN", Servers = [new() { Id = "vless-1", Name = "One" }] };
            model.Secrets.Set(broken.OutboundsSecretKey, "{}");
            model.Edit(d => d.Subscriptions.Add(broken));
            Pump(2);
            model.UseVpn(broken.Id);
            Pump(2);
            if (model.Data.ActiveVpnId != second.Id || model.Alert?.Title.Contains("Broken VPN") != true)
                throw new InvalidOperationException($"A refused VPN must give way to the one that runs: {model.Alert?.Title}");
            model.UseVpn(first);
            Pump(2);
            if (model.Data.ActiveVpnId != first) throw new InvalidOperationException("The first VPN did not come back");
        }
        if (shot.Name.Contains("-app-", StringComparison.Ordinal)) Pump(.8);
        if (shot.Name == "27-app-click")
        {
            Click(Localizer.L("Add App…"));
            Click("Google Chrome");
            Click("Discord");
            Click(Localizer.L("Add"));
            if (model.Data.Routing.AppRouteSet?.Rules.Count != 2 || model.Data.Routing.AppRouteSet.Rules.Any(r => r.Route != RouteTarget.Vpn))
                throw new InvalidOperationException("Multi-select should create two VPN routes");
            var keep = model.Data.Routing.AppRouteSet.Rules.First().Id;
            Click(Localizer.L("Remove rule")); // Named() chooses the last row.
            if (model.Data.Routing.AppRouteSet.Rules.Single().Id != keep)
                throw new InvalidOperationException("Remove must affect only the clicked app");
        }
        if (shot.Name == "28-app-running-click")
        {
            Click(Localizer.L("Add App…"));
            Click(Localizer.L("Running"));
            if (window.GetVisualDescendants().OfType<Tap>().Any(t => t.IsEffectivelyVisible && AutomationProperties.GetName(t) == "Discord"))
                throw new InvalidOperationException("The running filter must hide closed apps");
            Click("Google Chrome");
            Click("Telegram Desktop");
            Click(Localizer.L("Direct"));
            if (!window.GetVisualDescendants().OfType<TextBlock>().Any(t => t.IsEffectivelyVisible && t.Text == Localizer.L("Direct shows your real IP address")))
                throw new InvalidOperationException("Direct must warn before saving");
        }
        window.CaptureRenderedFrame()!.Save(Path.Combine(folder, name + ".png"), new PngBitmapEncoderOptions());
        // A page longer than the window: its lower part too.
        var scroll = window.GetVisualDescendants().OfType<ScrollViewer>().Where(s => s.IsEffectivelyVisible && s.Extent.Height > s.Viewport.Height + 4 && s.Viewport.Height > 150).LastOrDefault();
        for (var part = 2; scroll is not null && part < 5 && scroll.Offset.Y + scroll.Viewport.Height < scroll.Extent.Height - 4; part++)
        {
            scroll.Offset = new(0, scroll.Offset.Y + scroll.Viewport.Height - 40);
            Pump(.1);
            window.CaptureRenderedFrame()!.Save(Path.Combine(folder, $"{name}-{part}.png"), new PngBitmapEncoderOptions());
        }
        if (shot.Name is "09-auto-click" or "09-cleanest-click")
        {
            var vpn = model.Data.ActiveVpn!;
            var first = vpn.SupportedServers.First();
            // The middle of the row can be the button with the score: it depends on the font. A row drawn anew between press and
            // release loses the click, which happens on a slow machine: a row that really does not work fails every time.
            for (var i = 1; i <= 3 && vpn.SelectedServer != first.Id; i++)
            {
                Click(first.Name, 70);
                if (vpn.SelectedServer != first.Id) Console.WriteLine($"note  {name}: click {i} on {first.Name} was lost, selected: {vpn.SelectedServer ?? "Auto"}");
            }
            if (vpn.SelectedServer != first.Id || vpn.IsAutomatic(first))
                throw new InvalidOperationException($"The row must still pin a manual-only server (selected: {vpn.SelectedServer ?? "Auto"}, in Auto: {vpn.IsAutomatic(first)})");
        }
        if (shot.Name == "26-app-proxy")
        {
            // After capturing lower sections, bring the button clear of the fixed title bar.
            if (scroll is not null) { scroll.Offset = default; Pump(.2); }
            Click(Localizer.L("Switch to Split"));
            for (var i = 0; i < 30 && model.SwitchingMode; i++) Pump(.1);
            if (model.Data.Mode != RoutingMode.Split || model.Data.Routing.DefaultRoute != RouteTarget.Proxy)
                throw new InvalidOperationException($"Switch to Split must preserve the default proxy, got {model.Data.Mode} / {model.Data.Routing.DefaultRoute}");
        }
        if (shot.Name == "27-app-click")
        {
            if (scroll is not null) { scroll.Offset = default; Pump(.2); }
            var kept = model.Data.Routing.AppRouteSet!.Rules.Single();
            var id = kept.Id;
            Click(Localizer.L("Add App…"));
            Click(kept.Name);
            Click(Localizer.L("Proxy"));
            Click(Localizer.L("Add"));
            var updated = model.Data.Routing.AppRouteSet!.Rules.Single();
            if (updated.Id != id || updated.Route != RouteTarget.Proxy)
                throw new InvalidOperationException("Re-adding the same app must edit its route without a duplicate");
        }
        if (shot.Name == "28-app-running-click")
        {
            Click(Localizer.L("Add"));
            if (model.Data.Routing.AppRouteSet?.Rules.Count != 2 || model.Data.Routing.AppRouteSet.Rules.Any(r => r.Route != RouteTarget.Direct)
                || model.Data.Routing.DefaultRoute != RouteTarget.Proxy)
                throw new InvalidOperationException("Only the chosen apps should use Direct");
        }
        window.Close();
        model.Shutdown();
        // The model may still be saving its file: Windows does not delete a file in use.
        for (var left = 20; ; left--)
        {
            try { Directory.Delete(data, true); break; }
            catch (Exception e) when (left > 0 && (e is IOException or UnauthorizedAccessException)) { Pump(.1); }
        }
        Console.WriteLine(name);
    }
Environment.Exit(0);
