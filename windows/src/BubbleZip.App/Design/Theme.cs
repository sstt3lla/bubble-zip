using Avalonia;
using Avalonia.Media;
using BubbleZip.Core;

namespace BubbleZip.App;

/// <summary>Colors, sizes and type of the Mac app (Design/Theme.swift). A window is built anew when the theme or the
/// language changes, so everything here is read once per build.</summary>
public static class Th
{
    public static bool Dark { get; set; }

    static readonly Dictionary<uint, IBrush> Brushes = [];
    public static IBrush Rgb(uint hex, double alpha = 1) => Argb((uint)Math.Round(alpha * 255) << 24 | hex);
    static IBrush Argb(uint argb) => Brushes.TryGetValue(argb, out var b) ? b : Brushes[argb] = new Avalonia.Media.Immutable.ImmutableSolidColorBrush(Color.FromUInt32(argb));
    static IBrush Ink(double light, double dark) => Dark ? Rgb(0xFFFFFF, dark) : Rgb(0, light);
    static IBrush Pick(uint light, uint dark) => Rgb(Dark ? dark : light);

    public static IBrush Label => Ink(.85, .85);
    public static IBrush Label2 => Ink(.52, .57);
    public static IBrush Label3 => Ink(.27, .27);
    public static IBrush Fill1 => Ink(.10, .12);
    public static IBrush Fill2 => Ink(.08, .10);
    public static IBrush Fill3 => Ink(.05, .08);
    public static IBrush Fill4 => Ink(.03, .05);
    public static IBrush Separator => Ink(.09, .11);
    public static IBrush Accent => Pick(0x007AFF, 0x0A84FF);
    public static IBrush Link => Pick(0x0068DA, 0x419CFF);
    public static IBrush Window => Pick(0xFFFFFF, 0x1E1E1E);
    public static IBrush Raised => Pick(0xFFFFFF, 0x2A2A2C);
    public static IBrush Field => Pick(0xFFFFFF, 0x161617);
    public static IBrush Segment => Dark ? Rgb(0xFFFFFF, .18) : Rgb(0xFFFFFF);
    public static IBrush White => Rgb(0xFFFFFF);
    public static IBrush Clear => Rgb(0xFFFFFF, 0);

    public static IBrush Green => Pick(0x34C759, 0x30D158);
    public static IBrush Blue => Pick(0x007AFF, 0x0A84FF);
    public static IBrush Orange => Pick(0xFF9500, 0xFF9F0A);
    public static IBrush Red => Pick(0xFF3B30, 0xFF453A);
    public static IBrush Purple => Pick(0xAF52DE, 0xBF5AF2);
    public static IBrush Gray => Pick(0x8E8E93, 0x98989D);
    public static IBrush Indigo => Pick(0x5856D6, 0x5E5CE6);
    public static IBrush Teal => Pick(0x30B0C7, 0x40C8E0);
    public static IBrush Yellow => Pick(0xFFCC00, 0xFFD60A);

    public static Color ColorOf(IBrush b) => ((ISolidColorBrush)b).Color;
    /// <summary>The same color, `k` times as visible.</summary>
    public static IBrush Faded(IBrush b, double k) { var c = ColorOf(b); return Argb((uint)Math.Round(c.A * k) << 24 | (uint)(c.R << 16 | c.G << 8 | c.B)); }

    public static IBrush Route(RouteTarget r) => r switch { RouteTarget.Proxy => Blue, RouteTarget.Vpn => Purple, RouteTarget.Direct => Label3, _ => Red };

    public static readonly FontFamily Font = new("Segoe UI Variable Text, Segoe UI, .AppleSystemUIFont, Ubuntu Sans, Ubuntu, Noto Sans, DejaVu Sans, sans-serif, fonts:Inter#Inter");
    public static readonly FontFamily Mono = new("Cascadia Mono, Consolas, Menlo, Ubuntu Sans Mono, Ubuntu Mono, DejaVu Sans Mono, monospace");

    public const double WindowWidth = 540, WindowHeight = 675, SetupWidth = 620, SetupHeight = 560, SheetWidth = 440, Titlebar = 32, ContentTop = 72;
}

/// <summary>The status palette shared by the mascot, the window glow and the mode picker.</summary>
public static class MoodColors
{
    public static Color Base(this Mood m) => Color.FromUInt32(0xFF000000 | m switch
    {
        Mood.Split => 0x34C759u, Mood.Proxy => 0x007AFFu, Mood.Vpn => 0xAF52DEu, Mood.Paused => 0xFF9500u, Mood.Error => 0xFF3B30u, _ => 0xAEAEB2u,
    });

    /// <summary>Radial highlight at the top left of the body.</summary>
    public static Color Highlight(this Mood m) => Color.FromUInt32(0xFF000000 | m switch
    {
        Mood.Split => 0x007AFFu, Mood.Proxy => 0x5AC8FAu, Mood.Vpn => 0xFF2D55u, Mood.Paused => 0xFFCC00u, Mood.Error => 0xFF8400u, _ => 0x8E8E93u,
    });

    public static Rgba Glow(this Mood m) => m == Mood.Neutral ? new(0x252525, .05) : new(m.Base(), .10);
    /// <summary>A second, quieter tone so the light has depth instead of a flat band.</summary>
    public static Rgba GlowAccent(this Mood m) => m == Mood.Neutral ? new(0x252525, .03) : new(m.Highlight(), .07);
}

/// <summary>A color as plain numbers, for blending two palettes.</summary>
public readonly record struct Rgba(double R, double G, double B, double A)
{
    public Rgba(Color c, double alpha) : this(c.R / 255.0, c.G / 255.0, c.B / 255.0, alpha) { }
    public Rgba(uint hex, double alpha) : this(Color.FromUInt32(0xFF000000 | hex), alpha) { }
    public Rgba Mixed(Rgba o, double t) { t = Math.Clamp(t, 0, 1); return new(R + (o.R - R) * t, G + (o.G - G) * t, B + (o.B - B) * t, A + (o.A - A) * t); }
    /// <summary>What it looks like on top of a solid color.</summary>
    public Rgba Over(Rgba under) => new(under.R * (1 - A) + R * A, under.G * (1 - A) + G * A, under.B * (1 - A) + B * A, 1);
    static byte Byte(double v) => (byte)Math.Round(Math.Clamp(v, 0, 1) * 255);
    public Color Color => new(Byte(A), Byte(R), Byte(G), Byte(B));
}
