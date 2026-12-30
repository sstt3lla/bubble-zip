using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Templates;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using BubbleZip.Core;
using static BubbleZip.App.Ui;

namespace BubbleZip.App;

/// <summary>Building blocks of the Mac app (Design/Components.swift).</summary>
public static class Parts
{
    // MARK: buttons

    public enum Kind { Plain, Prominent, Destructive }

    public static Tap Capsule(string title, Action action, Kind kind = Kind.Plain, bool large = false)
    {
        var plain = kind == Kind.Plain;
        var fill = kind switch { Kind.Prominent => Th.Accent, Kind.Destructive => Th.Red, _ => Th.Fill2 };
        return new Tap(Text(title, 13, plain ? FontWeight.Normal : FontWeight.Medium, plain ? Th.Label : Th.White), action, 16, large ? new(20, 6) : new(12, 4)) { Dims = false }
            .Fills(fill, plain ? Th.Fill1 : Th.Faded(fill, .9), plain ? Th.Faded(Th.Label, .18) : Th.Faded(fill, .75)).Named(title);
    }

    public static Tap LinkButton(string title, Action action, IBrush? color = null, double size = 13) =>
        new Tap(Text(title, size, FontWeight.Medium, color ?? Th.Link), action).Named(title);

    public static Tap IconButton(string glyph, string title, Action action, double size = 14, IBrush? color = null) =>
        new Tap(new Icon(glyph, size, color ?? Th.Label2), action, 6, new(5)).Fills(Th.Clear, Th.Fill2, Th.Fill1).Tip(title).Named(title);

    // MARK: sections

    public static Control SectionHeader(string title, string? actionTitle = null, Action? action = null, Control? trailing = null) =>
        Row(8, Text(title, 13, FontWeight.Bold).Grow(), trailing, actionTitle is null ? null : LinkButton(actionTitle, action!)).Pad(4, 0).With(g => g.MinHeight = 28);

    /// <summary>A grouped section: rounded quiet fill, rows separated by hairlines.</summary>
    public static StackPanel Section(string? title, IEnumerable<Control?> rows, string? footer = null, string? actionTitle = null, Action? action = null, bool iconInset = true, Control? trailing = null)
    {
        var body = new StackPanel();
        foreach (var row in rows.OfType<Control>())
        {
            if (body.Children.Count > 0) body.Children.Add(Divider(iconInset));
            body.Children.Add(row);
        }
        return V(6, title is null ? null : SectionHeader(title, actionTitle, action, trailing),
            new Border { Background = Th.Fill4, CornerRadius = new(12), ClipToBounds = true, Child = body },
            footer is null ? null : Sub(footer, wrap: true).Pad(4, 0));
    }

    public static Control Divider(bool iconInset = false) => new Border { Height = 1, Background = Th.Separator, Margin = new(iconInset ? 44 : 12, 0, 0, 0) };

    public static Border IconTile(string glyph, IBrush tint, int box = 22) => new()
    {
        Width = box, Height = box, Background = tint, CornerRadius = new(box switch { 22 => 6, 28 => 8, _ => 10 }),
        Child = new Icon(glyph, box switch { 22 => 14, 28 => 16, _ => 22 }, Th.White), VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center,
    };

    /// <summary>One row of a section: optional icon tile, title, subtitle, accessory.</summary>
    public static Control FormRow(string title, string? subtitle = null, string? icon = null, IBrush? tint = null, Control? accessory = null, bool dimmed = false,
        IBrush? titleColor = null, Control? tag = null, Action? action = null) =>
        FormRow(() => title, subtitle is null ? null : () => subtitle, icon, tint, accessory, dimmed, titleColor, tag, action);

    public static Control FormRow(Func<string> title, Func<string>? subtitle, string? icon = null, IBrush? tint = null, Control? accessory = null, bool dimmed = false,
        IBrush? titleColor = null, Control? tag = null, Action? action = null)
    {
        var name = Text(title, color: titleColor);
        var lines = V(2, tag is null ? name : Row(6, name, tag.Align(HorizontalAlignment.Left).Grow()));
        if (subtitle is not null)
            lines.Children.Add(Sub("", wrap: true).With(t => { t.MaxLines = 2; t.TextTrimming = TextTrimming.CharacterEllipsis; }).Watch(subtitle, (t, v) => { t.Text = v; t.IsVisible = v.Length > 0; }));
        var row = Row(10, icon is null ? null : IconTile(icon, tint ?? Th.Blue), lines.Grow(), accessory);
        row.MinHeight = 20;
        var pad = new Thickness(12, subtitle is null ? 11 : 9);
        if (dimmed) row.Opacity = .45;
        return action is null ? new Border { Child = row, Padding = pad, Background = Th.Clear }
            : new Tap(row, action, 0, pad) { HorizontalContentAlignment = HorizontalAlignment.Stretch, HorizontalAlignment = HorizontalAlignment.Stretch, Dims = false }.Fills(Th.Clear, Th.Fill4, Th.Fill3).Watch(title, (t, v) => t.Named(v));
    }

    public static Icon Chevron(bool down = false) => new(down ? "outline/chevron-down" : "outline/chevron-right", 14, Th.Label3);

    // MARK: small marks

    public static Border Dot(IBrush color, double size = 8) => new() { Width = size, Height = size, CornerRadius = new(size / 2), Background = color, VerticalAlignment = VerticalAlignment.Center };

    public static IBrush LatencyColor(LatencyState s) => s.Kind != LatencyKind.Value ? Th.Gray : s.Ms < 800 ? Th.Green : s.Ms < 1500 ? Th.Orange : Th.Red;

    public static Control Latency(LatencyState s) => H(4, s.Kind == LatencyKind.Testing ? new Spinner(9) : Dot(LatencyColor(s)), Sub(s.Text));
    public static Control Latency(Func<LatencyState?> s) => Dyn(s, v => v is { } l ? Latency(l) : null);

    /// <summary>Where a rule sends traffic: a tinted capsule with a dot.</summary>
    public static Control RouteTag(string title, IBrush color, string? icon = null)
    {
        var gray = ReferenceEquals(color, Th.Label3);
        return Box(H(4, icon is null ? Dot(color, 7) : new Icon(icon, 10, color), Text(title, 11, FontWeight.SemiBold)), gray ? Th.Fill1 : Th.Faded(color, .14), 10, new(8, 1, 8, 2)).Align(v: VerticalAlignment.Center);
    }

    /// <summary>The one mark of "in use" in every list: a white check on a blue circle; the empty place is a ring.</summary>
    public static Border CheckMark(bool on = true) => new()
    {
        Width = 18, Height = 18, CornerRadius = new(9), Background = on ? Th.Accent : Th.Clear, BorderBrush = on ? null : Th.Label3, BorderThickness = new(on ? 0 : 1.5),
        Child = on ? new Icon("outline/check", 10, Th.White) : null, VerticalAlignment = VerticalAlignment.Center,
    };

    public static Tap CheckButton(Func<bool> on, Action<bool> change, string name) =>
        new Tap(null, null, 9).Watch(on, (t, v) => t.Content = CheckMark(v)).With(t => t.Click += (_, _) => change(!on())).Named(name).Tip(name);

    /// <summary>A small checkbox with its text, for things to tick.</summary>
    public static Control Tick(string text, bool on, Action<bool> change)
    {
        var state = on;
        var box = new Border { Width = 14, Height = 14, CornerRadius = new(4), Margin = new(0, 2, 0, 0), VerticalAlignment = VerticalAlignment.Top };
        void Paint()
        {
            box.Background = state ? Th.Accent : Th.Field;
            box.BorderBrush = Th.Label3;
            box.BorderThickness = new(state ? 0 : 1);
            box.Child = state ? new Icon("outline/check", 10, Th.White) : null;
        }
        Paint();
        return new Tap(Row(7, box, Text(text, 12, wrap: true).Grow()), () => { state = !state; Paint(); change(state); }) { HorizontalAlignment = HorizontalAlignment.Left, Dims = false }.Named(text);
    }

    // MARK: choices

    /// <summary>A trailing menu (`Main Proxy ⌃⌄`).</summary>
    public static Control Picker<T>(Func<T> value, Func<IReadOnlyList<(T Value, string Title)>> options, Action<T> change, string name, double maxWidth = 210, string? caption = null) where T : notnull
    {
        string Title() => options().FirstOrDefault(o => o.Value.Equals(value())).Title ?? "";
        var label = Text(() => caption ?? Title(), 13).With(t => t.MaxWidth = maxWidth);
        var tap = new Tap(H(5, label, new Icon("outline/selector", 12, Th.Label2)), null, 6, new(9, 3, 6, 3)) { Dims = false }.Fills(Th.Fill3, Th.Fill1, Th.Fill1).Named(name);
        tap.Click += (_, _) => ShowMenu(tap, [.. options().Select(o => new MenuEntry(o.Title, () => change(o.Value), Checked: o.Value.Equals(value())))]);
        return tap;
    }

    public sealed record MenuEntry(string Title, Action? Action = null, string? Icon = null, bool Checked = false, bool Destructive = false, bool Enabled = true, IReadOnlyList<MenuEntry>? Items = null)
    {
        public static readonly MenuEntry Line = new("-");
    }

    public static void ShowMenu(Control target, IReadOnlyList<MenuEntry> entries, bool atPointer = false)
    {
        var menu = new MenuFlyout { Placement = atPointer ? PlacementMode.Pointer : PlacementMode.BottomEdgeAlignedRight };
        foreach (var e in entries) menu.Items.Add(Make(e));
        menu.ShowAt(target, atPointer);

        static Control Make(MenuEntry e)
        {
            if (ReferenceEquals(e, MenuEntry.Line)) return new Separator();
            var item = new MenuItem
            {
                Header = Text(e.Title, 13, color: e.Destructive ? Th.Red : Th.Label), IsEnabled = e.Enabled, MinHeight = 28, Padding = new(8, 4),
                Icon = e.Checked ? new Icon("outline/check", 14) : e.Icon is { } i ? new Icon(i, 14, e.Destructive ? Th.Red : Th.Label2) : null,
            };
            foreach (var sub in e.Items ?? []) item.Items.Add(Make(sub));
            if (e.Action is { } act) item.Click += (_, _) => act();
            return item;
        }
    }

    /// <summary>The menu of the right button (and of the menu key).</summary>
    public static T Menu<T>(this T c, Func<IReadOnlyList<MenuEntry>> entries) where T : Control
    {
        c.ContextRequested += (_, e) => { e.Handled = true; ShowMenu(c, entries(), e.TryGetPosition(c, out Point _)); };
        return c;
    }

    /// <summary>Lets the rows be dragged up and down; `move` gets the row and its new place.</summary>
    public static void Reorder(IReadOnlyList<Control> rows, Action<int, int> move)
    {
        for (var n = 0; n < rows.Count; n++)
        {
            var (row, i, start, dragging) = (rows[n], n, (double?)null, false);
            Visual? Body() => row.Parent as Visual;
            void End() { start = null; dragging = false; row.RenderTransform = null; row.ZIndex = 0; row.Opacity = 1; }
            row.AddHandler(InputElement.PointerPressedEvent, (_, e) => { if (e.GetCurrentPoint(row).Properties.IsLeftButtonPressed) start = e.GetPosition(Body()).Y; }, Avalonia.Interactivity.RoutingStrategies.Tunnel, true);
            row.AddHandler(InputElement.PointerMovedEvent, (_, e) =>
            {
                if (start is not { } from) return;
                var by = e.GetPosition(Body()).Y - from;
                if (!dragging && Math.Abs(by) < 6) return;
                if (!dragging) { dragging = true; row.ZIndex = 1; row.Opacity = .6; }
                row.RenderTransform = new TranslateTransform(0, by);
            }, Avalonia.Interactivity.RoutingStrategies.Tunnel, true);
            row.AddHandler(InputElement.PointerReleasedEvent, (_, e) =>
            {
                if (!dragging) { start = null; return; }
                var y = e.GetPosition(Body()).Y;
                // A drag is not a click.
                e.Handled = true;
                e.Pointer.Capture(null);
                End();
                var to = rows.Count(r => !ReferenceEquals(r, row) && r.Bounds.Center.Y < y);
                if (to != i) move(i, to);
            }, Avalonia.Interactivity.RoutingStrategies.Tunnel, true);
            row.PointerCaptureLost += (_, _) => { if (start is not null) End(); };
        }
    }

    public static Control MenuButton(string glyph, string name, Func<IReadOnlyList<MenuEntry>> entries)
    {
        Tap tap = null!;
        return tap = IconButton(glyph, name, () => ShowMenu(tap, entries()), 16);
    }

    /// <summary>Two or three choices side by side in one capsule.</summary>
    public static Control Segments<T>(Func<T> value, IReadOnlyList<(T Value, string Title)> options, Action<T> change, bool stretch = false) where T : notnull
    {
        var g = new Grid { ColumnSpacing = 2 };
        foreach (var (v, title) in options)
        {
            var text = Text(title, 12);
            var tap = new Tap(text, () => change(v), 6, new(12, 3)) { Dims = false, HorizontalAlignment = HorizontalAlignment.Stretch }.Named(title);
            tap.Watch(() => v.Equals(value()), (t, on) => { t.Fills(on ? Th.Segment : Th.Clear, on ? Th.Segment : Th.Fill3, Th.Fill2); text.FontWeight = on ? FontWeight.Medium : FontWeight.Normal; });
            Grid.SetColumn(tap, g.ColumnDefinitions.Count);
            g.ColumnDefinitions.Add(new(stretch ? GridLength.Star : GridLength.Auto));
            g.Children.Add(tap);
        }
        return new Border { Child = g, Background = Th.Fill2, CornerRadius = new(8), Padding = new(2), HorizontalAlignment = stretch ? HorizontalAlignment.Stretch : HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
    }

    // MARK: messages

    public static Control Banner(Issue i, Action onAction, Action? onTurnOff = null, Action? onDismiss = null)
    {
        var (icon, color) = i.Severity switch
        {
            IssueSeverity.Danger => ("filled/alert-circle", Th.Red), IssueSeverity.Warning => ("filled/alert-triangle", Th.Orange),
            _ => ("filled/info-circle", i.CanDismiss ? Th.Gray : Th.Blue),
        };
        return Notice(icon, color, i.Title, i.Message,
            i.OffersTurnOff && onTurnOff is not null ? Capsule(L("Turn Off…"), onTurnOff) : null,
            i.ActionTitle is { } t ? Capsule(t, onAction) : null,
            i.CanDismiss && onDismiss is not null ? IconButton("outline/x", L("Close this note"), onDismiss, 12) : null);
    }

    public static Control Notice(string icon, IBrush color, string title, string message, params Control?[] buttons)
    {
        var text = V(2, Text(title, 12, FontWeight.SemiBold, wrap: true), message.Length > 0 ? Callout(message) : null);
        // Two buttons beside a long text leave it no room: they go under it.
        var many = buttons.Count(b => b is Tap { Content: TextBlock }) > 1;
        var body = many ? V(10, text, H(8, buttons)) : (Control)text;
        return Box(Row(10, [new Icon(icon, 16, color), body.Grow(), .. many ? [] : buttons]), Th.Faded(color, .12), 12, new(16)).Named(title);
    }

    // MARK: fields

    public static Border FieldBox(Control child) => new() { Child = child, Background = Th.Field, CornerRadius = new(6), BorderBrush = Th.Faded(Th.Label, .18), BorderThickness = new(1), Padding = new(9, 6) };

    /// <summary>A bare text input without a frame of its own.</summary>
    public static TextBox Input(string text, string prompt, Action<string> change, bool trailing = false, bool mono = false, bool secret = false)
    {
        var t = new TextBox
        {
            Text = text, PlaceholderText = prompt, FontSize = mono ? 12 : 13, FontFamily = mono ? Th.Mono : Th.Font, Foreground = Th.Label, CaretBrush = Th.Label, MinHeight = 0, Padding = default,
            BorderThickness = default, Background = Th.Clear, HorizontalContentAlignment = trailing ? HorizontalAlignment.Right : HorizontalAlignment.Left,
            TextAlignment = trailing ? TextAlignment.Right : TextAlignment.Left, VerticalContentAlignment = VerticalAlignment.Center, PasswordChar = secret ? '•' : default,
        };
        foreach (var state in new[] { "", "PointerOver", "Focused", "Disabled" })
        {
            t.Resources["TextControlBackground" + state] = Th.Clear;
            t.Resources["TextControlBorderBrush" + state] = Th.Clear;
        }
        t.Resources["TextControlBorderThemeThickness"] = t.Resources["TextControlBorderThemeThicknessFocused"] = default(Thickness);
        t.TextChanged += (_, _) => change(t.Text ?? "");
        return t;
    }

    /// <summary>A field in a frame that turns blue while typing.</summary>
    public static Border Framed(TextBox input, Control? before = null, Control? after = null)
    {
        var box = FieldBox(Row(8, before, input.Grow(), after));
        input.GotFocus += (_, _) => { box.BorderBrush = Th.Accent; box.BorderThickness = new(2); box.Padding = new(8, 5); };
        input.LostFocus += (_, _) => { box.BorderBrush = Th.Faded(Th.Label, .18); box.BorderThickness = new(1); box.Padding = new(9, 6); };
        box.PointerPressed += (_, _) => input.Focus();
        return box;
    }
}

/// <summary>The Mac's switch.</summary>
public sealed class Switch : ToggleButton
{
    protected override Type StyleKeyOverride => typeof(ToggleButton);
    readonly Border track = new() { Width = 34, Height = 20, CornerRadius = new(10) };
    readonly Border knob = new() { Width = 16, Height = 16, CornerRadius = new(8), Background = Th.White, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center, BoxShadow = BoxShadows.Parse("0 1 2 0 #40000000") };

    public Switch(Func<bool> on, Action<bool> change, string name)
    {
        track.Child = knob;
        MinWidth = MinHeight = 0;
        Padding = default;
        VerticalAlignment = VerticalAlignment.Center;
        FocusAdorner = null;
        Template = new FuncControlTemplate<Switch>((_, _) => track);
        if (Motion) knob.Transitions = [new Avalonia.Animation.ThicknessTransition { Property = MarginProperty, Duration = TimeSpan.FromSeconds(.15) }];
        this.Named(name);
        this.Watch(on, (s, v) => { s.IsChecked = v; s.Paint(); });
        // The model decides: if it keeps the old value, the switch goes back to it.
        Click += (_, _) => { change(IsChecked == true); IsChecked = on(); Paint(); };
        Paint();
    }

    void Paint()
    {
        track.Background = IsChecked == true ? Th.Accent : Th.Faded(Th.Label, .18);
        knob.Margin = new(IsChecked == true ? 16 : 2, 0, 0, 0);
        Opacity = IsEnabled ? 1 : .4;
        track.BorderBrush = Th.Accent;
    }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs e)
    {
        base.OnPropertyChanged(e);
        if (e.Property == IsEnabledProperty && track is not null) Paint();
    }
}

/// <summary>A small turning ring.</summary>
public sealed class Spinner : Control
{
    readonly IBrush color;
    double angle;
    bool on;

    public Spinner(double size = 14, IBrush? color = null)
    {
        Width = Height = size;
        this.color = color ?? Th.Label2;
        VerticalAlignment = VerticalAlignment.Center;
        HorizontalAlignment = HorizontalAlignment.Center;
        AttachedToVisualTree += (_, _) => { on = true; Turn(); };
        DetachedFromVisualTree += (_, _) => on = false;
    }

    void Turn()
    {
        if (!on || !Motion) return;
        DispatcherTimer.RunOnce(() => { angle = (angle + 24) % 360; InvalidateVisual(); Turn(); }, TimeSpan.FromMilliseconds(50));
    }

    public override void Render(DrawingContext ctx)
    {
        var (r, w) = (Bounds.Width / 2 - 1, Math.Max(1.5, Bounds.Width / 8));
        var c = new Point(Bounds.Width / 2, Bounds.Height / 2);
        ctx.DrawEllipse(null, new Pen(Th.Fill1, w), c, r, r);
        Point At(double deg) => new(c.X + r * Math.Cos(deg * Math.PI / 180), c.Y + r * Math.Sin(deg * Math.PI / 180));
        var arc = new StreamGeometry();
        using (var g = arc.Open()) { g.BeginFigure(At(angle), false); g.ArcTo(At(angle + 100), new Size(r, r), 0, false, SweepDirection.Clockwise); g.EndFigure(false); }
        ctx.DrawGeometry(null, new Pen(color, w, lineCap: PenLineCap.Round), arc);
    }
}

public static class LinkMask
{
    const string Dots = "••••••";

    static string Host(string h) => new ProxyConnection { Host = h }.MaskedHost;
    static string HostPort(string hp) => hp.LastIndexOf(':') is >= 0 and var c ? Host(hp[..c]) + hp[c..] : Host(hp);
    static string User(string u) => u.Length == 0 ? "" : u[..1] + "•••";
    static string Info(string info) => info.IndexOf(':') is >= 0 and var c ? $"{User(info[..c])}:{Dots}" : Dots;

    /// <summary>`socks5://alex:pass@185.143.0.12:1080` → `socks5://a•••:••••••@185.143.xxx.12:1080`;
    /// `https://x/sub/token` → `https://x/sub/••••••••`; vless links keep only host and name.</summary>
    public static string Mask(string s)
    {
        var r = s.IndexOf("://", StringComparison.Ordinal);
        if (r < 0) return s.LastIndexOf('@') is >= 0 and var a ? Info(s[..a]) + "@" + HostPort(s[(a + 1)..]) : HostPort(s);
        var (scheme, rest, tail) = (s[..(r + 3)], s[(r + 3)..], "");
        if (rest.IndexOfAny(['?', '#']) is >= 0 and var q)
        {
            tail = rest[q] == '#' ? rest[q..] : "?" + Dots;
            rest = rest[..q];
        }
        if (rest.LastIndexOf('@') is >= 0 and var at) return scheme + Info(rest[..at]) + "@" + HostPort(rest[(at + 1)..]) + tail;
        var parts = rest.Split('/');
        parts[0] = HostPort(parts[0]);
        if (parts.Length > 1 && parts[^1].Length > 0) parts[^1] = "••••••••";
        return scheme + string.Join('/', parts) + tail;
    }
}

/// <summary>Fields for passwords, addresses and links. They show dots; the eye shows the value in place, and while it is
/// shown, the window is left out of screenshots and screen sharing. Hidden again by itself after 15 seconds without
/// typing or when the window is left.</summary>
public static class SecretFieldsView
{
    /// <summary>Tells Windows to leave the window out of pictures while at least one secret is visible.</summary>
    public static Action<TopLevel, bool>? HideFromCapture { get; set; }
    public static Action<string>? CopySecret { get; set; }
    static readonly Dictionary<TopLevel, int> Shown = [];

    static void Count(TopLevel? window, int change)
    {
        if (window is null) return;
        var n = Shown[window] = Shown.GetValueOrDefault(window) + change;
        HideFromCapture?.Invoke(window, n > 0);
        if (n <= 0) Shown.Remove(window);
    }

    /// <summary>The eye and, while the value is shown, a copy button.</summary>
    static Control Reveal(TextBox input, string title, Func<string?>? saved)
    {
        TopLevel? window = null;
        CancellationTokenSource? wait = null;
        var copy = new Tap(new Icon("filled/copy", 14, Th.Label2), null, 6, new(4)) { IsVisible = false }.Tip(L("Copy. The clipboard is cleared after 30 seconds")).Named(LF($"Copy {title}"));
        var eye = new Tap(new Icon("outline/eye-off", 14, Th.Label2), null, 6, new(4)).Tip(L("Show. Screenshots and screen sharing do not see it")).Named(LF($"Show {title}"));
        void Leave(object? s, EventArgs e) => Show(false);
        async void Restart()
        {
            wait?.Cancel();
            var mine = wait = new();
            try { await Task.Delay(TimeSpan.FromSeconds(15), mine.Token); Show(false); } catch (OperationCanceledException) { }
        }
        void Show(bool on)
        {
            if (on && string.IsNullOrEmpty(input.Text) && saved?.Invoke() is { } value) input.Text = value;
            on = on && !string.IsNullOrEmpty(input.Text);
            if (on == input.RevealPassword) return;
            if (on)
            {
                window = TopLevel.GetTopLevel(input);
                // First out of the pictures, then on the screen.
                Count(window, 1);
                if (window is Window w) w.Deactivated += Leave;
                Restart();
            }
            input.RevealPassword = on;
            copy.IsVisible = on;
            ((Icon)eye.Content!).Glyph = on ? "filled/eye" : "outline/eye-off";
            eye.Tip(on ? L("Hide") : L("Show. Screenshots and screen sharing do not see it")).Named(on ? LF($"Hide {title}") : LF($"Show {title}"));
            if (on) return;
            wait?.Cancel();
            if (window is Window old) old.Deactivated -= Leave;
            Count(window, -1);
            window = null;
        }
        void Enable() => eye.IsEnabled = !string.IsNullOrEmpty(input.Text) || saved is not null;
        eye.Click += (_, _) => Show(!input.RevealPassword);
        copy.Click += async (_, _) =>
        {
            CopySecret?.Invoke(input.Text ?? "");
            ((Icon)copy.Content!).Glyph = "filled/circle-check";
            await Task.Delay(2000);
            ((Icon)copy.Content!).Glyph = "filled/copy";
        };
        input.TextChanged += (_, _) => { Enable(); if (input.RevealPassword) { if (string.IsNullOrEmpty(input.Text)) Show(false); else Restart(); } };
        input.DetachedFromVisualTree += (_, _) => Show(false);
        Enable();
        return H(2, copy, eye);
    }

    /// <summary>A secret in a form row. `saved`: the value kept in the store while the field is empty (“Unchanged”).</summary>
    public static Control InRow(string text, string title, string prompt, Action<string> change, Func<string?>? saved = null)
    {
        var input = Parts.Input(text, prompt, change, trailing: true, mono: true, secret: true).With(t => t.Width = 200).Named(title);
        return H(4, input, Reveal(input, title, saved));
    }

    /// <summary>A link that carries secrets: dots while typing, a masked form at rest.</summary>
    public static (Control View, TextBox Input) Link(string text, string prompt, Action<string> change)
    {
        var input = Parts.Input(text, prompt, change, mono: true, secret: true).Named(L("Link"));
        var masked = Text("", 12).With(t => { t.FontFamily = Th.Mono; t.IsHitTestVisible = false; });
        var reveal = Reveal(input, L("Link"), null);
        void Look()
        {
            var rest = !input.IsFocused && !input.RevealPassword && !string.IsNullOrEmpty(input.Text);
            masked.Text = rest ? LinkMask.Mask(input.Text!.Trim()) : "";
            input.Opacity = rest ? 0 : 1;
            reveal.IsVisible = !string.IsNullOrEmpty(input.Text);
        }
        input.PropertyChanged += (_, e) => { if (e.Property == TextBox.TextProperty || e.Property == TextBox.RevealPasswordProperty || e.Property == InputElement.IsFocusedProperty) Look(); };
        Look();
        var box = Parts.Framed(input, new Icon("filled/key", 14, Th.Label2), reveal);
        var g = (Grid)box.Child!;
        Grid.SetColumn(masked, 1);
        g.Children.Add(masked);
        return (box, input);
    }
}
