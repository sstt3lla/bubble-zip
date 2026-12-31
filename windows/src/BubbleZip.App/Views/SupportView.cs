using System.Globalization;
using System.Text.RegularExpressions;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using BubbleZip.Core;
using static BubbleZip.App.Parts;
using static BubbleZip.App.Ui;

namespace BubbleZip.App;

/// <summary>“Support project”: a payment address with its code. The rules for both are in `app/SUPPORT_QR.md`.</summary>
public static class SupportView
{
    static readonly Lazy<SupportConfig> Config = new(() => SupportConfig.Parse(Icon.Resource("Support/support.json")));

    public static Control Button() => Capsule(L("Support project"), () => Desktop.Sheet(Sheet, 380), Kind.Prominent).With(b => { b.Padding = new(10, 2); ((TextBlock)b.Content!).FontSize = 12; });

    /// <summary>The card stays light in dark mode too: the code is drawn straight on it and has to scan.</summary>
    public static T Light<T>(Func<T> build)
    {
        var dark = Th.Dark;
        Th.Dark = false;
        try { return build(); } finally { Th.Dark = dark; }
    }

    public static Control Sheet(Action close)
    {
        var config = Config.Value;
        var currency = config.Currencies.FirstOrDefault();
        // Null is “Custom”: the sender chooses the amount in the wallet.
        var amount = currency?.AmountUri is null ? null : config.DefaultAmountUSD;
        var card = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var qr = new QrView { Width = 216, Height = 216 };
        void Rebuild()
        {
            card.Content = null;
            card.Content = Light(() => Card(config, currency, amount, qr, c => { currency = c; if (c.AmountUri is null) amount = null; Rebuild(); }, a => { amount = a; Rebuild(); }));
        }
        Rebuild();
        var body = V(20, V(4, Text(L(config.Title), 17, FontWeight.Bold, wrap: true, center: true), config.Message.Length == 0 ? null : Text(L(config.Message), 12, color: Th.Label2, wrap: true, center: true)).Pad(12, 0), card,
            config.CardURL is { } link ? Capsule(L("Pay by card or SBP in Telegram"), () => Model.Open(link)).Align(HorizontalAlignment.Center) : null);
        return Cornered(body, close);
    }

    /// <summary>A sheet without a footer: the content and a round cross in the corner.</summary>
    public static Control Cornered(Control content, Action close)
    {
        var x = new Tap(new Icon("filled/x", 12, Th.Label2), close, 12) { Width = 24, Height = 24 }.Fills(Th.Fill3, Th.Fill2, Th.Fill1).Tip(L("Close")).Named(L("Close"))
            .Align(HorizontalAlignment.Right, VerticalAlignment.Top).Pad(0, 12, 12, 0);
        return Z(new ScrollViewer { Content = content.Pad(24, 32, 24, 24) }, x);
    }

    static Control Card(SupportConfig config, SupportCurrency? currency, int? amount, QrView qr, Action<SupportCurrency> choose, Action<int?> setAmount)
    {
        Control code = V(8, new Icon("outline/qrcode", 40, Th.Label3), Callout(L("QR code coming soon"))).Align(HorizontalAlignment.Center, VerticalAlignment.Center);
        if (currency is not null && currency.Payload(amount) is { } payload && SupportQr.Version(currency, config.AmountsUSD) is { } version && QrEncoder.Grid(payload, version) is { } grid)
        {
            qr.Set(grid);
            code = Z(qr, new CoinView(currency, 216 * SupportQr.LogoShare));
        }
        Control menu = Text(L("None yet"), color: Th.Label3);
        if (currency is not null)
        {
            var tap = new Tap(H(6, new CoinView(currency, 18), Text(currency.Title, 13, FontWeight.Medium), new Icon("outline/chevron-down", 12, Th.Label2)), null, 14, new(6, 5, 10, 5)) { Dims = false }.Fills(Th.Fill3, Th.Fill2, Th.Fill1).Named(L("Currency"));
            tap.Click += (_, _) => ShowMenu(tap, [.. config.Currencies.Select(c => new MenuEntry(c.Title, () => choose(c), Checked: c == currency))]);
            menu = tap;
        }
        Control? sums = null;
        if (currency?.AmountUri is not null)
        {
            var row = new Grid { ColumnSpacing = 6 };
            foreach (var value in config.AmountsUSD.Cast<int?>().Append(null))
            {
                var on = amount == value;
                var title = value is { } v ? "$" + v.ToString(CultureInfo.InvariantCulture) : L("Custom");
                var tap = new Tap(Text(title, 13, FontWeight.Medium, on ? Th.White : Th.Label), () => setAmount(value), 14) { Height = 28, HorizontalAlignment = HorizontalAlignment.Stretch, Dims = false }
                    .Fills(on ? Th.Accent : Th.Fill3, on ? Th.Accent : Th.Fill2, Th.Fill1).Named(title);
                Grid.SetColumn(tap, row.ColumnDefinitions.Count);
                row.ColumnDefinitions.Add(new(value is null ? GridLength.Star : new GridLength(46)));
                row.Children.Add(tap);
            }
            sums = V(8, Text(L("Amount")), row);
        }
        return new Border
        {
            Background = Th.Rgb(0xF4F4F4), CornerRadius = new(16), Padding = new(16, 24, 16, 16),
            Child = V(20, new Panel { Width = 216, Height = 216, Children = { code } }.Align(HorizontalAlignment.Center), Address(currency?.Address ?? ""), V(12, Row(8, Text(L("Currency")).Grow(), menu), sums)),
        };
    }

    static Control Address(string address)
    {
        var quiet = Th.Rgb(0, .4);
        // Cut in the middle: both ends are what people compare. Not selectable: a selected line re-cuts the address, and it must never look as if it changed.
        var shown = address.Length == 0 ? L("Coming soon") : address.Length <= 26 ? address : address[..13] + "…" + address[^12..];
        var icon = new Icon("filled/copy", 18, quiet);
        var copy = new Tap(icon, null, 14) { Width = 28, Height = 28, IsEnabled = address.Length > 0 }.Tip(L("Copy Address")).Named(L("Copy Address"));
        copy.Click += async (_, _) =>
        {
            Desktop.Copy(address);
            (icon.Glyph, icon.Color) = ("filled/circle-check", Brushes.Black);
            await Task.Delay(2000);
            (icon.Glyph, icon.Color) = ("filled/copy", quiet);
        };
        return new Border { Background = Th.Rgb(0, .06), CornerRadius = new(20), Height = 40, Padding = new(16, 0, 8, 0), Child = Row(8, Text(shown, 14, color: quiet).With(t => t.FontFamily = Th.Mono).Tip(address).Grow(), copy) };
    }
}

/// <summary>A coin's disc with its network as a small disc on the lower right (no badge for a coin on its own chain).</summary>
public sealed partial class CoinView : Control
{
    sealed record Part(Geometry? Path, IBrush? Fill, Pen? Pen);
    static readonly Dictionary<string, List<Part>?> Cache = [];
    readonly string coin;
    readonly string? badge;

    [GeneratedRegex("<(circle|path)\\b([^>]*)>")] private static partial Regex Shapes();
    [GeneratedRegex("([a-z-]+)=\"([^\"]*)\"|\\b(d)=\"([^\"]*)\"")] private static partial Regex Attribute();

    public CoinView(SupportCurrency c, double size)
    {
        (coin, badge) = (c.Symbol.ToLowerInvariant(), c.IsNative ? null : SupportConfig.Networks.TryGetValue(c.Network, out var n) ? n.Icon : null);
        Width = Height = size;
        IsHitTestVisible = false;
        VerticalAlignment = VerticalAlignment.Center;
        HorizontalAlignment = HorizontalAlignment.Center;
    }

    /// <summary>The files hold one circle of the whole disc and a few filled or stroked paths, nothing else.</summary>
    static List<Part>? Load(string name)
    {
        if (Cache.TryGetValue(name, out var parts)) return parts;
        try
        {
            parts = [];
            foreach (Match m in Shapes().Matches(Icon.Resource($"Support/coin-{name}.svg")))
            {
                var a = Attribute().Matches(m.Groups[2].Value).GroupBy(x => x.Groups[1].Value).ToDictionary(g => g.Key, g => g.First().Groups[2].Value);
                double Number(string key, double other) => a.TryGetValue(key, out var v) ? double.Parse(v, CultureInfo.InvariantCulture) : other;
                IBrush? Paint(string key) => a.TryGetValue(key, out var v) && v != "none" ? new SolidColorBrush(Color.Parse(v), Number(key + "-opacity", 1)) : null;
                var pen = Paint("stroke") is { } s ? new Pen(s, Number("stroke-width", 1), lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round) : null;
                parts.Add(new(a.TryGetValue("d", out var d) ? StreamGeometry.Parse("F1 " + d) : null, Paint("fill"), pen));
            }
        }
        catch (FileNotFoundException) { parts = null; }
        return Cache[name] = parts;
    }

    static void Draw(DrawingContext ctx, string name, Rect r)
    {
        using var _ = ctx.PushTransform(Matrix.CreateScale(r.Width / 32, r.Width / 32) * Matrix.CreateTranslation(r.X, r.Y));
        foreach (var p in Load(name) ?? [])
            if (p.Path is null) ctx.DrawEllipse(p.Fill, null, new Point(16, 16), 16, 16); else ctx.DrawGeometry(p.Fill, p.Pen, p.Path);
    }

    public override void Render(DrawingContext ctx)
    {
        var w = Bounds.Width;
        if (badge is null || Load(badge) is null) { Draw(ctx, coin, new(0, 0, w, w)); return; }
        // The badge hangs a little past the coin, to the right and down.
        var side = w * .95;
        Draw(ctx, coin, new(0, 0, side, side));
        var d = side * .46;
        // A white ring keeps the two discs apart, whatever their colours.
        ctx.DrawEllipse(Brushes.White, null, new Point(w - d / 2, w - d / 2), d / 2 + w * .05, d / 2 + w * .05);
        Draw(ctx, badge, new(w - d, w - d, d, d));
    }
}

/// <summary>The code, drawn module by module. When it changes it flows for a second: new modules run out of their dark
/// neighbours, the ones that leave soak into theirs, and everything both codes share does not move.</summary>
public sealed class QrView : Animated
{
    static readonly IBrush Ink = Th.Rgb(0x121217);
    bool[,]? grid, from;
    double start = -10;

    public QrView() { ClipToBounds = false; this.Named(L("QR code of the payment address")); }

    /// <summary>`next[y, x]` is dark.</summary>
    public void Set(bool[,] next)
    {
        // Another currency can have another grid: then there is nothing to flow from.
        from = Motion && grid?.Length == next.Length ? grid : null;
        grid = next;
        start = from is null ? -10 : Now;
        InvalidateVisual();
        Move();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e) { base.OnAttachedToVisualTree(e); Move(); }
    protected override bool Tick() { InvalidateVisual(); return Now - start < 1; }

    public override void Render(DrawingContext ctx)
    {
        if (grid is not { } g) return;
        int n = g.GetLength(0);
        double m = Bounds.Width / n, t = Math.Clamp(Now - start, 0, 1);
        void Square(double x, double y, double scale)
        {
            var s = m * .92 * scale;
            ctx.DrawRectangle(Ink, null, new RoundedRect(new Rect((x + .5) * m - s / 2, (y + .5) * m - s / 2, s, s), s * .41));
        }
        bool Skipped(int x, int y) => SupportQr.IsCorner(x, y, n) || SupportQr.IsUnderLogo(x, y, n);
        bool Dark(bool[,] of, int x, int y) => x >= 0 && y >= 0 && x < n && y < n && of[y, x] && !Skipped(x, y);
        for (var y = 0; y < n; y++)
            for (var x = 0; x < n; x++)
            {
                if (Skipped(x, y)) continue;
                var now = g[y, x];
                var old = t < 1 && from is not null ? from[y, x] : now;
                if (now && old) { Square(x, y, 1); continue; }
                if (!now && !old) continue;
                // The wave starts in the middle and reaches the edges a bit later.
                var far = Math.Min(1, Math.Sqrt((x - n / 2.0) * (x - n / 2.0) + (y - n / 2.0) * (y - n / 2.0)) / (n * .7));
                var e = Smooth((t - far * .35) / .65);
                var source = now ? from! : g;
                var (ox, oy) = new[] { (x - 1, y), (x, y - 1), (x + 1, y), (x, y + 1) }.Where(c => Dark(source, c.Item1, c.Item2)).Append((x, y)).First();
                var (away, scale) = now ? (1 - e, e) : (e, 1 - e);
                if (scale > .02) Square(x + (ox - x) * away, y + (oy - y) * away, scale);
            }
        foreach (var (cx, cy) in SupportQr.Corners(n))
        {
            ctx.DrawRectangle(null, new Pen(Ink, m), new RoundedRect(new Rect((cx + .5) * m, (cy + .5) * m, 6 * m, 6 * m), 1.8 * m));
            ctx.DrawRectangle(Ink, null, new RoundedRect(new Rect((cx + 2) * m, (cy + 2) * m, 3 * m, 3 * m), .9 * m));
        }
    }
}
