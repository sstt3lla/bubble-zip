// Pictures of every screen in the sandbox, without a display: dotnet run --project tests/BubbleZip.Shots -- <folder> [name…]
// Nothing on the PC is read or changed.
using Avalonia;
using Avalonia.Controls;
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
(string Name, string Scenario, Action<AppModel>? Do, int Setup)[] shots =
[
    ("01-home", "demo", null, -1), ("02-home-proxy", "proxy", null, -1), ("03-home-vpn", "vpn", null, -1), ("04-home-error", "error", null, -1), ("05-home-paused", "paused", null, -1),
    ("06-home-off", "off", null, -1), ("07-home-not-installed", "not-installed", null, -1), ("08-home-wall-down", "wall-down", null, -1), ("09-home-flagged", "ip-flagged", null, -1),
    ("10-connections", "demo", m => Tab(m, AppTab.Connections), -1),
    ("11-add-connection", "demo", _ => AddConnection.Open(vpn: true, "https://lumen.example/sub/sandbox-token"), -1),
    ("12-add-proxy", "demo", _ => AddConnection.Open(vpn: false, "alex:sandbox-password@185.143.0.12:1080"), -1),
    ("13-edit-proxy", "demo", m => EditConnection.Proxy(m.Data.ActiveProxy!), -1), ("14-edit-subscription", "demo", m => EditConnection.Subscription(m.Data.ActiveVpn!), -1),
    ("15-passport", "demo", m => Desktop.Sheet(_ => ScoreView.Passport(m.ProxyScoreTarget!), 440), -1),
    ("20-rules", "demo", m => Tab(m, AppTab.Rules), -1), ("21-rule-set", "demo", m => { Tab(m, AppTab.Rules); m.OpenRuleSetId = Own(m).Id; }, -1),
    ("22-rule-editor", "demo", m => { Tab(m, AppTab.Rules); m.OpenRuleSetId = Own(m).Id; RuleEditor.Open(Own(m).Rules[0], Own(m).Id, false); }, -1),
    ("23-app-picker", "demo", _ => AppPicker.Open([], _ => { }), -1),
    ("30-settings", "demo", m => Tab(m, AppTab.Settings), -1), ("31-log", "demo", _ => Desktop.Sheet(LogSheet.Build, 500), -1), ("32-help", "demo", _ => Desktop.Sheet(HelpSheet.Build), -1),
    ("33-tips", "demo", _ => Desktop.Sheet(TipsSheet.Build), -1), ("34-support", "demo", _ => Desktop.Sheet(SupportView.Sheet, 380), -1),
    ("35-update", "update", m => _ = m.CheckForUpdates(true), -1), ("36-turn-off", "demo", m => m.ConfirmTurnOff(), -1), ("37-compatibility", "other-vpn", m => m.ShowCompatibility = true, -1),
    ("40-setup-welcome", "conflicts", null, 0), ("41-setup-connect", "conflicts", null, 1), ("42-setup-check", "conflicts", null, 2), ("43-setup-test", "demo", null, 3), ("44-setup-install", "demo", null, 4),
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
        model.Start();
        Pump(.3);
        shot.Do?.Invoke(model);
        Pump(shot.Setup == 3 ? 1.5 : .4);
        window.CaptureRenderedFrame()!.Save(Path.Combine(folder, name + ".png"), new PngBitmapEncoderOptions());
        // A page longer than the window: its lower part too.
        var scroll = window.GetVisualDescendants().OfType<ScrollViewer>().Where(s => s.IsEffectivelyVisible && s.Extent.Height > s.Viewport.Height + 4 && s.Viewport.Height > 150).LastOrDefault();
        for (var part = 2; scroll is not null && part < 5 && scroll.Offset.Y + scroll.Viewport.Height < scroll.Extent.Height - 4; part++)
        {
            scroll.Offset = new(0, scroll.Offset.Y + scroll.Viewport.Height - 40);
            Pump(.1);
            window.CaptureRenderedFrame()!.Save(Path.Combine(folder, $"{name}-{part}.png"), new PngBitmapEncoderOptions());
        }
        window.Close();
        model.Shutdown();
        Directory.Delete(data, true);
        Console.WriteLine(name);
    }
Environment.Exit(0);
