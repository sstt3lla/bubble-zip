using System.Diagnostics;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>The bubble in the top bar of Linux with the same menu as on Windows, and the messages of the desktop.</summary>
sealed class LinuxTray : INotifier, IDisposable
{
    readonly AppModel model;
    readonly TrayIcon icon;
    (StatusKind, string, bool)? drawn;
    string? menu;

    /// <summary>The desktop has a place for icons: GNOME of Ubuntu shows them through an extension that can be off.
    /// Without it a closed window would leave no way back.</summary>
    public static bool Available()
    {
        var (code, text) = LinuxDesktop.Run("gdbus", "call", "--session", "--dest", "org.freedesktop.DBus", "--object-path", "/org/freedesktop/DBus",
            "--method", "org.freedesktop.DBus.NameHasOwner", "org.kde.StatusNotifierWatcher");
        return code == 0 && text.Contains("true", StringComparison.Ordinal);
    }

    public LinuxTray(AppModel model)
    {
        this.model = model;
        icon = new() { IsVisible = false };
        icon.Clicked += (_, _) => model.OpenMainWindow?.Invoke();
        TrayIcon.SetIcons(Application.Current!, [icon]);
        model.Changed += Sync;
        Sync();
    }

    void Sync()
    {
        var now = (model.Status.Kind, $"Bubble Zip · {model.Status.TagTitle}", model.Data.Settings.ShowInTray);
        if (drawn != now)
        {
            drawn = now;
            icon.Icon = new WindowIcon(Draw(model.Status.Kind));
            icon.ToolTipText = now.Item2;
            icon.IsVisible = now.ShowInTray;
        }
        // The desktop is told about a new menu only when it is another one: an open menu would close.
        var items = TrayMenu.Build(model);
        var text = Describe(items);
        if (menu == text) return;
        menu = text;
        icon.Menu = Menu(items);
    }

    static string Describe(IEnumerable<TrayItem> items) => string.Join("\n", items.Select(i => $"{i.Title}|{i.Act is null}|{i.Checked}|{(i.Items is null ? "" : Describe(i.Items))}"));

    static NativeMenu Menu(IEnumerable<TrayItem> items)
    {
        var m = new NativeMenu();
        foreach (var i in items)
        {
            if (ReferenceEquals(i, TrayItem.Line)) { m.Items.Add(new NativeMenuItemSeparator()); continue; }
            var item = new NativeMenuItem(i.Title.Replace("_", "__", StringComparison.Ordinal)) { IsEnabled = i.Act is not null || i.Items is not null };
            if (i.Checked) { item.ToggleType = MenuItemToggleType.Radio; item.IsChecked = true; }
            if (i.Items is not null) item.Menu = Menu(i.Items);
            if (i.Act is { } act) item.Click += (_, _) => act();
            m.Items.Add(item);
        }
        return m;
    }

    /// <summary>The sign of the Mac and Windows, white with a dark edge: the top bar of Ubuntu is dark, the panel of Kubuntu is light.</summary>
    static RenderTargetBitmap Draw(StatusKind kind)
    {
        const double k = 64 / 18.0;
        var b = new RenderTargetBitmap(new PixelSize(64, 64));
        using var c = b.CreateDrawingContext();
        Geometry Circle(double x, double y, double r) => new EllipseGeometry(new Rect((x - r) * k, (y - r) * k, 2 * r * k, 2 * r * k));
        Geometry Without(Geometry a, Geometry x) => new CombinedGeometry(GeometryCombineMode.Exclude, a, x);
        var (body, eye, ring) = (Circle(9, 9, 8), Circle(7.1, 6.7, 2.1), Without(Circle(9, 9, 8), Circle(9, 9, 6.5)));
        Geometry Bar(double x) => new RectangleGeometry(new Rect(x * k, 9.6 * k, 1.8 * k, 4.6 * k));
        Geometry[] parts = kind switch
        {
            StatusKind.Connected or StatusKind.Connecting => [Without(body, eye)],
            StatusKind.Paused => [Without(Without(Without(body, eye), Bar(9.4)), Bar(12.4))],
            StatusKind.NoConnection => [ring, eye, Circle(13, 13, 2.2)],
            _ => [ring, eye],
        };
        var edge = new Pen(new SolidColorBrush(Color.FromArgb(0xB3, 0, 0, 0)), 1.8 * k);
        foreach (var p in parts) c.DrawGeometry(null, edge, p);
        foreach (var p in parts) c.DrawGeometry(Brushes.White, null, p);
        return b;
    }

    // MARK: messages

    /// <summary>A click on the message opens the window: notify-send waits for it and prints the name of the action.</summary>
    async void Say(string title, string text, Action? open = null)
    {
        if (model.IsSandbox) return;
        var (code, answer) = await Task.Run(() => LinuxDesktop.Run("notify-send", "--app-name=Bubble Zip", "--icon=bubble-zip", $"--action=default={L("Open Bubble Zip…")}", "--", title, text));
        // Ubuntu 22.04 has no --action: the message alone, and the window is opened from the icon.
        if (code != 0 && answer.Length == 0) await Task.Run(() => LinuxDesktop.Run("notify-send", "--app-name=Bubble Zip", "--icon=bubble-zip", "--", title, text));
        if (answer.Trim() != "default") return;
        open?.Invoke();
        model.OpenMainWindow?.Invoke();
    }

    Action Tab(AppTab t) => () => model.SelectedTab = t;

    public void LeakReset() => Say(L("Leak Protection Was Reset"), L("The wall is not up: traffic can go around the proxy and VPN."), Tab(AppTab.Home));
    public void ConnectionLost(string reason) => Say(L("No Connection"), LF($"{reason} Traffic is blocked so nothing leaks."), Tab(AppTab.Home));
    public void UpdateAvailable(string version) => Say(LF($"Bubble Zip {version} Is Available"), L("Your connections, rules and settings are kept."), () => model.ShowUpdateSheet = true);
    public void Updated(string version, IReadOnlyList<string> notes) => Say(LF($"Bubble Zip Was Updated to {version}"),
        notes.Count == 0 ? L("Your connections, rules and settings are kept.") : string.Join("\n", notes.Take(3).Select(n => "• " + n)), Tab(AppTab.Home));
    public void NewServers(string subscription, int count) => Say(L("New VPN Servers"), LF($"New servers in {subscription}: {count}. Open Connections to use them."), Tab(AppTab.Connections));
    public void IpFlagged(string name) => Say(LF($"{name}: bad address"), L("Sites distrust this address. Open Connections to see why."), Tab(AppTab.Connections));
    /// <summary>An agent's request is approved in the window, never from a message.</summary>
    public void AgentAsks(string title, string reason) => Say(LF($"An AI Agent Asks: {title}"), reason, Tab(AppTab.Home));

    public void Dispose()
    {
        model.Changed -= Sync;
        icon.Dispose();
    }
}
