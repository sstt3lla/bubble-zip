using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using BubbleZip.Core;
using Microsoft.Win32;

namespace BubbleZip.App;

/// <summary>The bubble near the clock with its menu, and the messages of Windows that come from it.</summary>
[SupportedOSPlatform("windows")]
sealed class Tray : INotifier, IDisposable
{
    enum Look { Filled, Outline, Paused, Alert }
    const uint Callback = 0x8001, Add = 0, Change = 1, Remove = 2, SetVersion = 4;
    const uint ContextMenu = 0x7B, Select = 0x400, KeySelect = 0x401, BalloonClicked = 0x405;

    readonly AppModel model;
    readonly Win32.WindowProc procedure; // kept, or the collector takes it away from Windows
    readonly nint window;
    readonly uint taskbarCreated = Win32.RegisterWindowMessage("TaskbarCreated");
    nint icon;
    bool shown;
    (Look, bool, string)? drawn;
    Action? clicked;
    /// <summary>With the icon turned off it appears only for the time of a message.</summary>
    int messages;

    public Tray(AppModel model)
    {
        this.model = model;
        procedure = Procedure;
        var instance = Win32.GetModuleHandle(0);
        var c = new Win32.WindowClass { Size = Marshal.SizeOf<Win32.WindowClass>(), Procedure = Marshal.GetFunctionPointerForDelegate(procedure), Instance = instance, ClassName = "BubbleZipTray" };
        Win32.RegisterClassEx(ref c);
        // A plain hidden window and not a message-only one: that would not hear that the taskbar was started again.
        window = Win32.CreateWindowEx(0, c.ClassName, "Bubble Zip", 0, 0, 0, 0, 0, 0, 0, instance, 0);
        model.Changed += Sync;
        Sync();
    }

    Win32.NotifyIconData Data(uint flags) => new() { Size = Marshal.SizeOf<Win32.NotifyIconData>(), Window = window, Id = 1, Flags = flags, CallbackMessage = Callback, Icon = icon, Tip = "", Info = "", InfoTitle = "" };

    static bool LightTaskbar => Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "SystemUsesLightTheme", 0) is 1;

    void Sync()
    {
        if (!model.Data.Settings.ShowInTray && messages == 0) { Hide(); return; }
        var look = model.Status.Kind switch
        {
            StatusKind.Connected or StatusKind.Connecting => Look.Filled, StatusKind.Paused => Look.Paused, StatusKind.NoConnection => Look.Alert, _ => Look.Outline,
        };
        var now = (look, LightTaskbar, $"Bubble Zip · {model.Status.TagTitle}");
        if (shown && drawn == now) return;
        var old = icon;
        icon = Draw(look, now.Item2);
        var data = Data(1 | 2 | 4 | 0x80); // message, icon, tip, and the tip shown by Windows itself
        data.Tip = now.Item3;
        if (!shown)
        {
            // Right after sign-in the taskbar may not be there yet: the next change tries again.
            shown = Win32.NotifyIcon(Add, ref data);
            data.Version = 4;
            Win32.NotifyIcon(SetVersion, ref data);
        }
        else Win32.NotifyIcon(Change, ref data);
        if (shown) drawn = now;
        if (old != 0) Win32.DestroyIcon(old);
    }

    void Hide()
    {
        if (!shown) return;
        var data = Data(0);
        Win32.NotifyIcon(Remove, ref data);
        (shown, drawn) = (false, null);
    }

    nint Procedure(nint w, uint message, nint wp, nint lp)
    {
        if (message == taskbarCreated) { shown = false; Sync(); }
        else if (message == 0x1A) Sync(); // light or dark taskbar
        else if (message == Callback)
        {
            switch ((uint)lp & 0xFFFF)
            {
                case ContextMenu or Select or KeySelect: ShowMenu(); break;
                case BalloonClicked: clicked?.Invoke(); break;
            }
            return 0;
        }
        return Win32.DefWindowProc(w, message, wp, lp);
    }

    // MARK: menu

    void ShowMenu()
    {
        var acts = new List<Action>();
        nint Make(IReadOnlyList<TrayItem> items)
        {
            var menu = Win32.CreatePopupMenu();
            foreach (var i in items)
            {
                // An ampersand would underline the next letter.
                var title = i.Title.Replace("&", "&&", StringComparison.Ordinal);
                if (ReferenceEquals(i, TrayItem.Line)) Win32.AppendMenu(menu, 0x800, 0, null);
                else if (i.Items is not null) Win32.AppendMenu(menu, 0x10, (nuint)Make(i.Items), title);
                else if (i.Act is null) Win32.AppendMenu(menu, 0x2, 0, title);
                else { acts.Add(i.Act); Win32.AppendMenu(menu, i.Checked ? 0x8u : 0, (nuint)acts.Count, title); }
            }
            return menu;
        }
        var root = Make(TrayMenu.Build(model));
        Win32.GetCursorPos(out var p);
        // Without these two the menu stays open when the person clicks elsewhere.
        Win32.SetForegroundWindow(window);
        var picked = Win32.TrackPopupMenuEx(root, 0x100 | 0x2, p.X, p.Y, window, 0);
        Win32.PostMessage(window, 0, 0, 0);
        Win32.DestroyMenu(root);
        if (picked > 0) acts[(int)picked - 1]();
    }

    // MARK: picture

    /// <summary>The bubble with its eye in the color of the taskbar's signs, drawn point by point: 4 × 4 samples each.</summary>
    static nint Draw(Look look, bool light)
    {
        var n = Math.Max(Win32.GetSystemMetrics(49), 16);
        var ink = light ? (byte)0 : (byte)255;
        // A picture as in an .ico file: header, colors from the bottom row up, then an empty mask.
        var mask = (n + 31) / 32 * 4 * n;
        var bits = new byte[40 + n * n * 4 + mask];
        BitConverter.TryWriteBytes(bits.AsSpan(0), 40);
        BitConverter.TryWriteBytes(bits.AsSpan(4), n);
        BitConverter.TryWriteBytes(bits.AsSpan(8), n * 2);
        bits[12] = 1;
        bits[14] = 32;
        for (var y = 0; y < n; y++)
            for (var x = 0; x < n; x++)
            {
                var hits = 0;
                for (var k = 0; k < 16; k++) if (Inside(look, (x + (k % 4 + .5) / 4) * 18 / n, (y + (k / 4 + .5) / 4) * 18 / n)) hits++;
                var at = 40 + ((n - 1 - y) * n + x) * 4;
                bits[at] = bits[at + 1] = bits[at + 2] = ink;
                bits[at + 3] = (byte)(hits * 255 / 16);
            }
        return Win32.CreateIconFromResourceEx(bits, (uint)bits.Length, true, 0x30000, n, n, 0);
    }

    /// <summary>On a field of 18 × 18, as the Mac's sign, with y down.</summary>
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

    // MARK: messages

    async void Say(string title, string text, Action? open = null)
    {
        if (model.IsSandbox) return;
        messages++;
        Sync();
        static string Cut(string s, int n) => s.Length < n ? s : s[..(n - 1)];
        var data = Data(0x10);
        data.InfoTitle = Cut(title, 64);
        data.Info = Cut(text, 256);
        data.InfoFlags = 4 | 0x20; // our own icon, the large one
        clicked = () => { open?.Invoke(); model.OpenMainWindow?.Invoke(); };
        Win32.NotifyIcon(Change, ref data);
        await Task.Delay(TimeSpan.FromSeconds(15));
        messages--;
        Sync();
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
        Hide();
        if (icon != 0) Win32.DestroyIcon(icon);
        Win32.DestroyWindow(window);
    }
}
