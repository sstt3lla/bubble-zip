using System.Reflection;
using System.Text.RegularExpressions;
using Avalonia;
using Avalonia.Animation;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Presenters;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Templates;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Transformation;
using Avalonia.Styling;
using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>A small way to write views as the Mac app does: plain functions that return controls, and `Watch`, which
/// keeps a property equal to something in the model.</summary>
public static class Ui
{
    /// <summary>The model of the windows now open.</summary>
    public static AppModel Model { get; set; } = null!;

    // MARK: following the model

    /// <summary>Calls `apply` now and again whenever `get` gives another value, while the control is on screen.</summary>
    public static T Watch<T, V>(this T control, Func<V> get, Action<T, V> apply) where T : Control
    {
        var model = Model;
        var last = get();
        apply(control, last);
        void Look()
        {
            var now = get();
            if (EqualityComparer<V>.Default.Equals(now, last)) return;
            last = now;
            apply(control, now);
        }
        control.AttachedToVisualTree += (_, _) => { model.Changed += Look; Look(); };
        control.DetachedFromVisualTree += (_, _) => model.Changed -= Look;
        return control;
    }

    /// <summary>A part of a view that is built anew when `key` changes. Keys are compared as text or values.</summary>
    public static ContentControl Dyn<V>(Func<V> key, Func<V, Control?> build) =>
        new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch, Focusable = false }
            .Watch(key, (c, k) => { c.Content = build(k); c.IsVisible = c.Content is not null; });

    public static T VisibleWhen<T>(this T c, Func<bool> on) where T : Control => c.Watch(on, (x, v) => x.IsVisible = v);
    public static T EnabledWhen<T>(this T c, Func<bool> on) where T : Control => c.Watch(on, (x, v) => x.IsEnabled = v);

    // MARK: layout

    public static T With<T>(this T c, Action<T> change) { change(c); return c; }
    public static T Pad<T>(this T c, double x, double y) where T : Control => c.Pad(x, y, x, y);
    public static T Pad<T>(this T c, double left, double top, double right, double bottom) where T : Control { c.Margin = new(left, top, right, bottom); return c; }
    public static T Align<T>(this T c, HorizontalAlignment? h = null, VerticalAlignment? v = null) where T : Control
    {
        if (h is { } x) c.HorizontalAlignment = x;
        if (v is { } y) c.VerticalAlignment = y;
        return c;
    }
    public static T Tip<T>(this T c, string text) where T : Control { ToolTip.SetTip(c, text); return c; }
    public static T Named<T>(this T c, string text) where T : Control { AutomationProperties.SetName(c, text); return c; }

    public static StackPanel V(double gap, params Control?[] children) => Stack(Orientation.Vertical, gap, children);
    public static StackPanel H(double gap, params Control?[] children)
    {
        var s = Stack(Orientation.Horizontal, gap, children);
        foreach (var c in s.Children) c.VerticalAlignment = VerticalAlignment.Center;
        return s;
    }

    static StackPanel Stack(Orientation o, double gap, Control?[] children)
    {
        var s = new StackPanel { Orientation = o, Spacing = gap };
        s.Children.AddRange(children.OfType<Control>());
        return s;
    }

    /// <summary>A row where the control marked with `Grow` takes the free width.</summary>
    public static Grid Row(double gap, params Control?[] children)
    {
        var g = new Grid { ColumnSpacing = gap };
        foreach (var c in children.OfType<Control>())
        {
            var grows = Growing.Remove(c);
            Grid.SetColumn(c, g.ColumnDefinitions.Count);
            g.ColumnDefinitions.Add(new(grows ? GridLength.Star : GridLength.Auto));
            if (c.VerticalAlignment == VerticalAlignment.Stretch) c.VerticalAlignment = VerticalAlignment.Center;
            g.Children.Add(c);
        }
        return g;
    }
    static readonly HashSet<Control> Growing = new(ReferenceEqualityComparer.Instance);
    public static T Grow<T>(this T c) where T : Control { Growing.Add(c); return c; }
    public static Control Spacer() => new Panel().Grow();

    public static Panel Z(params Control?[] children) { var p = new Panel(); p.Children.AddRange(children.OfType<Control>()); return p; }

    public static Border Box(Control? child, IBrush? fill = null, double radius = 0, Thickness pad = default) =>
        new() { Child = child, Background = fill, CornerRadius = new(radius), Padding = pad };

    // MARK: text

    public static TextBlock Text(string text, double size = 13, FontWeight weight = FontWeight.Normal, IBrush? color = null, bool wrap = false, bool center = false) => new()
    {
        Text = text, FontSize = size, FontWeight = weight, Foreground = color ?? Th.Label, TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap,
        TextTrimming = wrap ? TextTrimming.None : TextTrimming.CharacterEllipsis, TextAlignment = center ? TextAlignment.Center : TextAlignment.Left,
        VerticalAlignment = VerticalAlignment.Center, LineHeight = Math.Round(size * 1.36),
    };
    public static TextBlock Text(Func<string> text, double size = 13, FontWeight weight = FontWeight.Normal, IBrush? color = null, bool wrap = false, bool center = false) =>
        Text("", size, weight, color, wrap, center).Watch(text, (t, v) => t.Text = v);

    public static TextBlock Sub(string text, bool wrap = false) => Text(text, 11, color: Th.Label2, wrap: wrap);
    public static TextBlock Callout(string text) => Text(text, 12, color: Th.Label2, wrap: true);

    // MARK: motion

    public static Transitions Fade(double seconds = .18) => [new DoubleTransition { Property = Visual.OpacityProperty, Duration = TimeSpan.FromSeconds(seconds), Easing = new Avalonia.Animation.Easings.CubicEaseOut() }];

    /// <summary>Comes in softly: from clear and a little lower.</summary>
    public static T Appear<T>(this T c, double seconds = .3, double rise = 4) where T : Control
    {
        if (!Motion) return c;
        c.Opacity = 0;
        c.RenderTransform = TransformOperations.Parse($"translateY({rise.ToString(System.Globalization.CultureInfo.InvariantCulture)}px)");
        c.AttachedToVisualTree += (_, _) => Avalonia.Threading.Dispatcher.UIThread.Post(() =>
        {
            var ease = new Avalonia.Animation.Easings.CubicEaseOut();
            c.Transitions = [new DoubleTransition { Property = Visual.OpacityProperty, Duration = TimeSpan.FromSeconds(seconds), Easing = ease },
                new TransformOperationsTransition { Property = Visual.RenderTransformProperty, Duration = TimeSpan.FromSeconds(seconds), Easing = ease }];
            c.Opacity = 1;
            c.RenderTransform = TransformOperations.Parse("translateY(0px)");
        }, Avalonia.Threading.DispatcherPriority.Loaded);
        return c;
    }

    /// <summary>Off when Windows is told to show no animations, and for pictures of the screens.</summary>
    public static bool Motion { get; set; } = true;
}

/// <summary>Tabler icons (MIT), the same files as on the Mac, drawn in one color.</summary>
public sealed partial class Icon : Control
{
    sealed record Shape(IReadOnlyList<Geometry> Paths, bool Outline);
    static readonly Dictionary<string, Shape> Cache = [];

    public static readonly StyledProperty<IBrush?> ColorProperty = AvaloniaProperty.Register<Icon, IBrush?>(nameof(Color));
    public IBrush? Color { get => GetValue(ColorProperty); set => SetValue(ColorProperty, value); }
    string name;
    public string Glyph { get => name; set { name = value; InvalidateVisual(); } }

    static Icon() => AffectsRender<Icon>(ColorProperty);

    public Icon(string glyph, double size = 16, IBrush? color = null)
    {
        name = glyph;
        Width = Height = size;
        Color = color ?? Th.Label;
        VerticalAlignment = VerticalAlignment.Center;
        HorizontalAlignment = HorizontalAlignment.Center;
        IsHitTestVisible = false;
    }

    public static string Resource(string name)
    {
        using var s = Assembly.GetExecutingAssembly().GetManifestResourceStream(name.Replace('/', Path.DirectorySeparatorChar))
            ?? Assembly.GetExecutingAssembly().GetManifestResourceStream(name) ?? Assembly.GetExecutingAssembly().GetManifestResourceStream(name.Replace('/', '\\'))
            ?? throw new FileNotFoundException(name);
        using var r = new StreamReader(s);
        return r.ReadToEnd();
    }

    [GeneratedRegex("""<path\b[^>]*?\sd="([^"]+)"[^>]*>""")] private static partial Regex PathTag();

    static Shape Load(string name)
    {
        if (Cache.TryGetValue(name, out var s)) return s;
        // `F1`: overlapping parts are filled as in SVG.
        var paths = PathTag().Matches(Resource("Icons/" + name)).Where(m => !m.Groups[1].Value.StartsWith("M0 0h24", StringComparison.Ordinal))
            .Select(m => (Geometry)StreamGeometry.Parse("F1 " + m.Groups[1].Value)).ToList();
        return Cache[name] = new(paths, name.StartsWith("outline/", StringComparison.Ordinal));
    }

    public override void Render(DrawingContext ctx) => Draw(ctx, name, new(Bounds.Width / 2, Bounds.Height / 2), Bounds.Width, Color);

    /// <summary>For controls that draw several icons themselves.</summary>
    public static void Draw(DrawingContext ctx, string name, Point center, double size, IBrush? color)
    {
        var shape = Load(name);
        using var _ = ctx.PushTransform(Matrix.CreateScale(size / 24, size / 24) * Matrix.CreateTranslation(center.X - size / 2, center.Y - size / 2));
        var pen = shape.Outline ? new Pen(color, 2, lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round) : null;
        foreach (var p in shape.Paths) ctx.DrawGeometry(shape.Outline ? null : color, pen, p);
    }
}

/// <summary>A button that draws only what it is given: a fill that changes under the pointer.</summary>
public class Tap : Button
{
    protected override Type StyleKeyOverride => typeof(Button);
    public IBrush Normal = Th.Clear, Hover = Th.Clear, Down = Th.Clear;
    /// <summary>For links and icons: the whole thing gets lighter when pressed.</summary>
    public bool Dims = true;

    public Tap(Control? content, Action? action = null, double radius = 6, Thickness pad = default)
    {
        Content = content;
        CornerRadius = new(radius);
        Padding = pad;
        MinWidth = MinHeight = 0;
        BorderThickness = default;
        Background = Normal;
        HorizontalContentAlignment = HorizontalAlignment.Center;
        VerticalContentAlignment = VerticalAlignment.Center;
        VerticalAlignment = VerticalAlignment.Center;
        Cursor = new(StandardCursorType.Arrow);
        FocusAdorner = null;
        Template = new FuncControlTemplate<Tap>((b, _) => new Border
        {
            [!Border.BackgroundProperty] = b[!BackgroundProperty], [!Border.CornerRadiusProperty] = b[!CornerRadiusProperty],
            [!Border.BorderBrushProperty] = b[!BorderBrushProperty], [!Border.BorderThicknessProperty] = b[!BorderThicknessProperty],
            Child = new ContentPresenter
            {
                [!ContentPresenter.ContentProperty] = b[!ContentProperty], [!ContentPresenter.PaddingProperty] = b[!PaddingProperty],
                [!ContentPresenter.HorizontalContentAlignmentProperty] = b[!HorizontalContentAlignmentProperty],
                [!ContentPresenter.VerticalContentAlignmentProperty] = b[!VerticalContentAlignmentProperty],
            },
        });
        // Click bubbles from child buttons too. A server check or IP score
        // must never activate the enclosing row and pin a manual server.
        if (action is not null) Click += (_, e) => { if (ReferenceEquals(e.Source, this)) action(); };
    }

    /// <summary>The button Enter presses: the last such one of the top sheet (see `Shell`).</summary>
    public bool IsMain;
    public Tap Default() { IsMain = true; return this; }

    public Tap Fills(IBrush normal, IBrush hover, IBrush down) { (Normal, Hover, Down) = (normal, hover, down); Paint(); return this; }

    void Paint()
    {
        Background = IsPressed ? Down : IsPointerOver && IsEnabled ? Hover : Normal;
        Opacity = !IsEnabled ? .4 : IsPressed && Dims ? .6 : 1;
        // Shown only for the keyboard, as Windows does.
        BorderBrush = keyboard ? Th.Accent : null;
        BorderThickness = new(keyboard ? 2 : 0);
    }
    bool keyboard;

    protected override void OnGotFocus(FocusChangedEventArgs e) { base.OnGotFocus(e); keyboard = e.NavigationMethod is NavigationMethod.Tab or NavigationMethod.Directional; Paint(); }
    protected override void OnLostFocus(FocusChangedEventArgs e) { base.OnLostFocus(e); keyboard = false; Paint(); }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs e)
    {
        base.OnPropertyChanged(e);
        if (e.Property == IsPointerOverProperty || e.Property == IsPressedProperty || e.Property == IsEnabledProperty) Paint();
    }
}
