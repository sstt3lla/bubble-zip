using System.Diagnostics;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Threading;
using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>The bubble in the top bar with its menu (StatusNotifierItem; Ubuntu shows it out of the box), and the messages
/// of the desktop. The pictures are the ones of Windows.</summary>
sealed class LinuxTray : INotifier, IDisposable
{
    readonly AppModel model;
    readonly TrayIcon icon;
    (TrayArt.Look, string)? drawn;
    string? menuShown;

    public LinuxTray(AppModel model)
    {
        this.model = model;
        icon = new TrayIcon { Menu = [], IsVisible = false };
        // Without this Avalonia makes no icon at all, and says nothing about it.
        TrayIcon.SetIcons(Application.Current!, [icon]);
        icon.Clicked += (_, _) => model.OpenMainWindow?.Invoke();
        model.Changed += Sync;
        Sync();
    }

    void Sync()
    {
        icon.IsVisible = model.Data.Settings.ShowInTray;
        var now = (TrayArt.Of(model.Status.Kind), $"Bubble Zip · {model.Status.TagTitle}");
        if (drawn != now)
        {
            icon.Icon = new WindowIcon(Picture(now.Item1));
            icon.ToolTipText = now.Item2;
            drawn = now;
        }
        // A new menu closes the open one, so it is made again only when it reads differently.
        var items = TrayMenu.Build(model);
        var text = string.Join('\n', Flat(items));
        if (text == menuShown) return;
        menuShown = text;
        icon.Menu!.Items.Clear();
        foreach (var i in items) icon.Menu.Items.Add(Item(i));
    }

    static IEnumerable<string> Flat(IReadOnlyList<TrayItem> items) => items.SelectMany(i => new[] { $"{i.Title}|{i.Checked}|{i.Act is null}" }.Concat(Flat(i.Items ?? [])));

    static NativeMenuItemBase Item(TrayItem i)
    {
        if (ReferenceEquals(i, TrayItem.Line)) return new NativeMenuItemSeparator();
        // An underscore would underline the next letter.
        var item = new NativeMenuItem((i.Checked ? "✓ " : "") + i.Title.Replace("_", "__", StringComparison.Ordinal)) { IsEnabled = i.Act is not null || i.Items is not null };
        if (i.Act is { } act) item.Click += (_, _) => Dispatcher.UIThread.Post(act);
        if (i.Items is { } items)
        {
            item.Menu = [];
            foreach (var x in items) item.Menu.Items.Add(Item(x));
        }
        return item;
    }

    static WriteableBitmap Picture(TrayArt.Look look)
    {
        const int side = 44;
        var b = new WriteableBitmap(new PixelSize(side, side), new Vector(96, 96), PixelFormat.Bgra8888, AlphaFormat.Premul);
        using var frame = b.Lock();
        for (var y = 0; y < side; y++)
            for (var x = 0; x < side; x++)
            {
                // White with a dark edge: the panel may be dark (Ubuntu) or light (Kubuntu), and programs are not told which.
                var (white, edge) = TrayArt.Cover(look, x, y, side);
                var alpha = white + (255 - white) * edge * 7 / (255 * 10);
                System.Runtime.InteropServices.Marshal.WriteInt32(frame.Address, y * frame.RowBytes + x * 4, alpha << 24 | white << 16 | white << 8 | white); // premultiplied
            }
        return b;
    }

    // MARK: messages

    async void Say(string title, string text, Action? open = null)
    {
        if (model.IsSandbox) return;
        try
        {
            static Process Send(params string[] arguments) => Process.Start(new ProcessStartInfo("notify-send", ["--app-name=Bubble Zip", "--icon=bubble-zip", .. arguments]) { UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true })!;
            using var p = Send($"--action=default={L("Open")}", "--wait", "--", title, text);
            _ = p.StandardError.ReadToEndAsync();
            var answer = await p.StandardOutput.ReadToEndAsync();
            await p.WaitForExitAsync();
            // Ubuntu 22.04 has no --action: the message alone, and the window is opened from the icon.
            if (p.ExitCode != 0 && answer.Length == 0) { Send("--", title, text).Dispose(); return; }
            if (answer.Trim() != "default") return;
            open?.Invoke();
            model.OpenMainWindow?.Invoke();
        }
        catch (System.ComponentModel.Win32Exception) { } // no notify-send: the window says the same
    }

    Action Tab(AppTab t) => () => model.SelectedTab = t;

    public void LeakReset() => Say(L("Leak Protection Was Reset"), L("The wall is not up: traffic can go around the proxy and VPN."), Tab(AppTab.Home));
    public void ConnectionLost(string reason) => Say(L("No Connection"), LF($"{reason} Traffic is blocked so nothing leaks."), Tab(AppTab.Home));
    public void UpdateAvailable(string version) => Say(LF($"Bubble Zip {version} Is Available"), L("Your connections, rules and settings are kept."), () => model.ShowUpdateSheet = true);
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

/// <summary>The bubble with its eye, drawn point by point: the same as `Tray.Draw` of Windows.</summary>
static class TrayArt
{
    public enum Look { Filled, Outline, Paused, Alert }

    public static Look Of(StatusKind kind) => kind switch
    {
        StatusKind.Connected or StatusKind.Connecting => Look.Filled, StatusKind.Paused => Look.Paused, StatusKind.NoConnection => Look.Alert, _ => Look.Outline,
    };

    const double Edge = .9;

    /// <summary>How much of a point the picture and its edge cover, 0…255: 4 × 4 samples each.</summary>
    public static (int White, int Edge) Cover(Look look, int x, int y, int side)
    {
        var (white, edge) = (0, 0);
        for (var k = 0; k < 16; k++)
        {
            // The field is 18 × 18 with room for the edge around it.
            double px = (x + (k % 4 + .5) / 4) * 18 / side, py = (y + (k / 4 + .5) / 4) * 18 / side;
            if (Inside(look, px, py)) { white++; edge++; }
            else if (Enumerable.Range(0, 8).Any(i => Inside(look, px + Edge * Math.Cos(i * Math.PI / 4), py + Edge * Math.Sin(i * Math.PI / 4)))) edge++;
        }
        return (white * 255 / 16, edge * 255 / 16);
    }

    static bool Inside(Look look, double x, double y)
    {
        double Far(double cx, double cy) => Math.Sqrt((x - cx) * (x - cx) + (y - cy) * (y - cy));
        var (body, eye) = (Far(9, 9), Far(7.1, 6.7) < 2.1);
        return look switch
        {
            Look.Filled => body < 8 && !eye,
            Look.Paused => body < 8 && !eye && !(y is > 9.6 and < 14.2 && (x is > 9.4 and < 11.2 || x is > 12.4 and < 14.2)),
            Look.Alert => body is > 6.5 and < 8 || eye || Far(13, 13) < 2.2,
            _ => body is > 6.5 and < 8 || eye,
        };
    }
}
