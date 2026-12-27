using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using BubbleZip.Core;
using static BubbleZip.App.Parts;
using static BubbleZip.App.Ui;

namespace BubbleZip.App;

/// <summary>The main window: glow at the top, the selected tab, the navigation rail at the left edge.</summary>
public static class RootView
{
    public static string Title(this AppTab t) => t switch { AppTab.Home => L("Home"), AppTab.Connections => L("Connections"), AppTab.Rules => L("Rules"), _ => L("Settings") };
    public static string Glyph(this AppTab t) => t switch { AppTab.Home => "filled/home", AppTab.Connections => "filled/server", AppTab.Rules => "outline/arrows-split-2", _ => "filled/settings" };

    public static Control Build()
    {
        var pages = new Panel();
        foreach (var tab in Enum.GetValues<AppTab>()) pages.Children.Add(Page(tab));
        var top = H(8, Model.IsSandbox ? SandboxBadge() : null, SupportView.Button()).Align(HorizontalAlignment.Left, VerticalAlignment.Top).Pad(16, 6, 0, 0);
        return Z(new Border { Background = Th.Window }, new Glow(() => Model.Mood), pages, new TabRail(), RulesView.BackLink(), top);
    }

    /// <summary>One tab with its own scroll view. All four stay alive. The one that leaves is gone at once; the new one
    /// fades in and rises a little. It is back at its top the next time it is shown.</summary>
    static Control Page(AppTab tab)
    {
        Control Content() => tab switch
        {
            AppTab.Home => HomeView.Build(),
            AppTab.Connections => ConnectionsView.Build(),
            AppTab.Rules => RulesView.Build(),
            _ => SettingsView.Build(),
        };
        // Every section but Home starts with its name; an opened rule set has its own title.
        var title = tab == AppTab.Home ? null : Text(tab.Title(), 26, FontWeight.Bold);
        if (tab == AppTab.Rules) title!.VisibleWhen(() => Model.OpenRuleSetId is null);
        var scroll = new ScrollViewer
        {
            Content = V(20, title, Content()).Pad(24, Th.ContentTop, 24, 32), VerticalScrollBarVisibility = ScrollBarVisibility.Hidden,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            // A page that scrolls fades away under the buttons of the title strip.
            OpacityMask = new LinearGradientBrush
            {
                StartPoint = new(0, 0, RelativeUnit.Absolute), EndPoint = new(0, Th.Titlebar + 16, RelativeUnit.Absolute),
                GradientStops = [new(Colors.Transparent, .45), new(Colors.Black, 1)],
            },
        };
        scroll.Watch(() => Model.SelectedTab == tab, (s, on) =>
        {
            s.IsHitTestVisible = s.IsVisible = on;
            if (!on || !Motion) { s.Offset = default; return; }
            s.Offset = default;
            s.Transitions = null;
            s.Opacity = 0;
            Dispatcher.UIThread.Post(() => { s.Transitions = Fade(); s.Opacity = 1; }, DispatcherPriority.Loaded);
        });
        if (tab == AppTab.Rules) scroll.Watch(() => Model.OpenRuleSetId, (s, _) => s.Offset = default);
        return scroll;
    }

    static Control SandboxBadge() => new Border
    {
        Child = new Icon("outline/flask", 14, Th.Orange), Width = 24, Height = 22, CornerRadius = new(11), Background = Th.Faded(Th.Orange, .14),
    }.Tip(L("Sandbox: a simulated PC. Nothing on this computer is changed.")).Named(L("Sandbox"));
}

/// <summary>
/// Navigation: hidden, it is a small pill at the left edge with one dot per tab. When the pointer reaches the edge, the
/// pill grows into the full rail like a drop of liquid, and each dot turns into its icon on the way. It hides again
/// shortly after the pointer leaves.
/// </summary>
public sealed class TabRail : Animated
{
    const double Item = 60, ItemWidth = 56, Wide = 64, Gap = 2, Dot = 6;
    static readonly AppTab[] Tabs = Enum.GetValues<AppTab>();
    static double FullHeight => Tabs.Length * Item + (Tabs.Length - 1) * Gap + 8;

    bool shown;
    double open, speed, mark, last;
    readonly DispatcherTimer hide = new();
    AppTab? hover;

    public TabRail()
    {
        HorizontalAlignment = HorizontalAlignment.Left;
        VerticalAlignment = VerticalAlignment.Stretch;
        Width = 14;
        Focusable = true;
        FocusAdorner = null;
        mark = (int)Model.SelectedTab;
        hide.Tick += (_, _) => { hide.Stop(); Show(false); };
        PointerEntered += (_, _) => { hide.Stop(); Show(true); };
        PointerExited += (_, _) => { hover = null; HideIn(.45); };
        PointerMoved += (_, e) => { var at = Hit(e.GetPosition(this)); if (at != hover) { hover = at; ToolTip.SetTip(this, at?.Title()); InvalidateVisual(); } };
        PointerPressed += (_, e) => { if (shown && Hit(e.GetPosition(this)) is { } tab) Model.SelectedTab = tab; };
        this.Named(L("Sections"));
        // Ctrl+1…4 flash the rail so the user sees where they are.
        var first = true;
        this.Watch(() => Model.SelectedTab, (_, _) => { if (first) { first = false; return; } if (!shown) { Show(true); HideIn(.9); } Start(); });
    }

    void HideIn(double seconds) { hide.Stop(); hide.Interval = TimeSpan.FromSeconds(seconds); hide.Start(); }

    /// <summary>For pictures of the screens too.</summary>
    public void Show(bool on)
    {
        if (shown == on) return;
        shown = on;
        // The whole width answers to the pointer only while the rail is there.
        Width = on ? 22 + Wide + 12 : 14;
        if (!Motion) { open = on ? 1 : 0; InvalidateVisual(); return; }
        Start();
    }

    void Start() { last = Now; if (!Motion) { mark = (int)Model.SelectedTab; InvalidateVisual(); } else Move(); }

    protected override bool Tick()
    {
        var dt = Math.Clamp(Now - last, 0, .05);
        last = Now;
        // A spring that overshoots a little and settles.
        var (target, w) = (shown ? 1.0 : 0, 2 * Math.PI / .34);
        for (var left = dt; left > 0; left -= .002) { speed += (-w * w * (open - target) - 2 * .62 * w * speed) * .002; open += speed * .002; }
        mark += ((int)Model.SelectedTab - mark) * (1 - Math.Exp(-dt / .05));
        var moving = Math.Abs(open - target) > .001 || Math.Abs(speed) > .01 || Math.Abs(mark - (int)Model.SelectedTab) > .002;
        if (!moving) (open, speed, mark) = (target, 0, (int)Model.SelectedTab);
        InvalidateVisual();
        return moving;
    }

    AppTab? Hit(Point p)
    {
        if (p.X < 22 || p.X > 22 + Wide) return null;
        var i = (int)Math.Floor((p.Y - (Bounds.Height - FullHeight) / 2 - 4) / (Item + Gap));
        return i >= 0 && i < Tabs.Length ? Tabs[i] : null;
    }

    public override void Render(DrawingContext ctx)
    {
        ctx.DrawRectangle(Th.Clear, null, new Rect(Bounds.Size));
        double Mix(double a, double b) => a + (b - a) * open;
        var (w, h, x) = (Math.Max(Mix(14, Wide), 8), Math.Max(Mix(52, FullHeight), 30), Mix(6, 22));
        var middle = Bounds.Height / 2;
        var box = new RoundedRect(new Rect(x, middle - h / 2, w, h), w / 2);
        var fade = Math.Clamp(open, 0, 1);
        var shadow = new BoxShadow { OffsetY = Mix(1, 8), Blur = Math.Max(Mix(8, 30), 0), Color = Color.FromArgb(40, 0, 0, 0) };
        ctx.DrawRectangle(Th.Dark ? Th.Rgb(0x2C2C2E) : Th.Rgb(0xFAFAFB), new Pen(Th.Faded(Th.Label, .10), 1), box, new BoxShadows(shadow));
        using var clip = ctx.PushClip(box);
        double Y(double i) => middle + (i - (Tabs.Length - 1) / 2.0) * Mix(Dot + 6, Item + Gap);
        var center = x + w / 2;
        using (ctx.PushOpacity(fade))
        {
            void Pill(double i, IBrush fill, BoxShadows shade = default)
            {
                var k = Mix(Dot / ItemWidth, 1);
                ctx.DrawRectangle(fill, null, new RoundedRect(new Rect(center - ItemWidth * k / 2, Y(i) - Item * k / 2, Math.Max(ItemWidth * k, 0), Math.Max(Item * k, 0)), ItemWidth * k / 2), shade);
            }
            if (hover is { } over && over != Model.SelectedTab) Pill((int)over, Th.Fill4);
            Pill(mark, Th.Segment, new BoxShadows(new() { OffsetY = 1, Blur = 3, Color = Color.FromArgb(31, 0, 0, 0) }));
        }
        for (var i = 0; i < Tabs.Length; i++)
        {
            var color = Tabs[i] == Model.SelectedTab ? Th.Accent : Th.Label2;
            using (ctx.PushOpacity(Math.Clamp(1 - open * 5, 0, 1))) ctx.DrawEllipse(color, null, new Point(center, Y(i)), Dot / 2, Dot / 2);
            using (ctx.PushOpacity(fade)) Icon.Draw(ctx, Tabs[i].Glyph(), new Point(center, Y(i)), 24 * Math.Max(Mix(Dot / 24, 1), 0), color);
        }
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        var i = (int)Model.SelectedTab + e.Key switch { Key.Down => 1, Key.Up => -1, _ => 0 };
        if (i == (int)Model.SelectedTab || i < 0 || i >= Tabs.Length) return;
        Model.SelectedTab = Tabs[i];
        e.Handled = true;
    }

    protected override void OnGotFocus(FocusChangedEventArgs e) { base.OnGotFocus(e); if (e.NavigationMethod != NavigationMethod.Pointer) { hide.Stop(); Show(true); } }
    protected override void OnLostFocus(FocusChangedEventArgs e) { base.OnLostFocus(e); if (!IsPointerOver) HideIn(.45); }
}
