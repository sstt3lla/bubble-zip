using System.Diagnostics;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using static BubbleZip.App.Ui;

namespace BubbleZip.App;

/// <summary>One property of the mascot over time, as the keyframes of the Mac app. A spring goes on from where the last
/// frame left it, with its speed; it is computed once, in steps of 4 ms.</summary>
public sealed class Track(double start)
{
    const double Step = .004;
    public enum Spring { Smooth, Snappy, Bouncy }
    readonly List<double> samples = [start];
    double speed;
    public double Length => (samples.Count - 1) * Step;
    public double At(double t) => samples[Math.Clamp((int)(t / Step), 0, samples.Count - 1)];

    public Track To(double value, double seconds, Spring spring)
    {
        var damping = spring switch { Spring.Smooth => 1, Spring.Snappy => .85, _ => .7 };
        var w = 2 * Math.PI / .5;
        var x = samples[^1];
        for (var t = 0.0; t < seconds; t += Step)
        {
            speed += (-w * w * (x - value) - 2 * damping * w * speed) * Step;
            samples.Add(x += speed * Step);
        }
        return this;
    }

    public Track Ease(double value, double seconds)
    {
        var from = samples[^1];
        for (var t = Step; t < seconds + Step / 2; t += Step) { var p = Math.Min(t / seconds, 1); samples.Add(from + (value - from) * p * p * (3 - 2 * p)); }
        speed = 0;
        return this;
    }

    public Track Hold(double seconds) => Ease(samples[^1], seconds);
}

public enum Act { None, Connect, ModeSwitch, Error, Pause, Off, Blink, DoubleBlink, GlanceRight, GlanceLeft, Breath, Hop, Doze }

/// <summary>How the mascot moves in one act.</summary>
public sealed class Pose
{
    public readonly Track Sx = new(1), Sy = new(1), Dx = new(0), Dy = new(0), Turn = new(0), EyeX = new(0), EyeY = new(0), Lid = new(1), Eye = new(1), Ring = new(0);
    public double Length => new[] { Sx, Sy, Dx, Dy, Turn, EyeX, EyeY, Lid, Eye, Ring }.Max(t => t.Length);

    public static Pose Of(Act act)
    {
        const Track.Spring smooth = Track.Spring.Smooth, snappy = Track.Spring.Snappy, bouncy = Track.Spring.Bouncy;
        var p = new Pose();
        switch (act)
        {
            case Act.Connect:
                p.Sy.To(.84, .14, snappy).To(1.1, .2, snappy).To(.93, .18, snappy).To(1, .5, bouncy);
                p.Sx.To(1.12, .14, snappy).To(.93, .2, snappy).To(1.05, .18, snappy).To(1, .5, bouncy);
                p.Dy.Hold(.14).To(-18, .22, snappy).To(0, .22, snappy).To(0, .4, smooth);
                p.EyeY.Hold(.2).To(-4, .25, smooth).To(0, .6, smooth);
                p.Lid.Ease(.12, .1).Ease(1, .14);
                p.Ring.Hold(.3).Ease(1, .8);
                break;
            case Act.ModeSwitch:
                p.Sy.To(.95, .18, snappy).To(1.03, .22, snappy).To(1, .5, bouncy);
                p.Sx.To(1.06, .18, snappy).To(.97, .22, snappy).To(1, .5, bouncy);
                p.Turn.To(-9, .18, snappy).To(6, .22, snappy).To(0, .6, bouncy);
                p.EyeX.To(-5, .18, snappy).To(6, .3, snappy).To(0, .5, smooth);
                p.Ring.Hold(.1).Ease(1, .75);
                break;
            case Act.Error:
                p.Sy.To(1.04, .12, snappy).To(1, .5, bouncy);
                p.Dx.Ease(-9, .07).Ease(9, .09).Ease(-7, .09).Ease(6, .09).Ease(-3, .08).To(0, .3, smooth);
                p.Eye.To(1.3, .15, snappy).Hold(.35).To(1, .4, smooth);
                break;
            case Act.Pause:
                p.Sy.To(.92, .35, smooth).Hold(.25).To(1, .7, bouncy);
                p.Sx.To(1.05, .35, smooth).Hold(.25).To(1, .7, bouncy);
                p.Dy.To(7, .35, smooth).Hold(.25).To(0, .7, smooth);
                p.Lid.Ease(.12, .3).Hold(.35).Ease(1, .3);
                break;
            case Act.Off:
                p.Sy.To(.86, .3, smooth).To(1, .7, bouncy);
                p.Sx.To(.9, .3, smooth).To(1, .7, bouncy);
                p.EyeY.To(3, .3, smooth).To(0, .6, smooth);
                p.Lid.Ease(.15, .25).Hold(.2).Ease(1, .35);
                break;
            case Act.Breath:
                p.Sy.Ease(1.035, 1.2).Ease(1, 1.5);
                p.Sx.Ease(1.015, 1.2).Ease(1, 1.5);
                p.EyeY.Ease(-2, 1.2).Ease(0, 1.5);
                break;
            case Act.Doze:
                p.Sy.Ease(.97, .9).Hold(.5).Ease(1, .9);
                p.Sx.Ease(1.02, .9).Hold(.5).Ease(1, .9);
                p.EyeY.Ease(3, .9).Hold(.5).Ease(0, .9);
                p.Lid.Ease(.12, .8).Hold(.6).Ease(1, .6);
                break;
            case Act.Hop:
                p.Sy.To(.94, .18, smooth).To(1.03, .18, snappy).To(.97, .16, snappy).To(1, .5, bouncy);
                p.Sx.To(1.04, .18, smooth).To(.98, .18, snappy).To(1.02, .16, snappy).To(1, .5, bouncy);
                p.Dy.Hold(.18).To(-7, .18, snappy).To(0, .18, snappy).To(0, .4, smooth);
                p.Lid.Ease(.1, .09).Ease(1, .15);
                break;
            case Act.Blink: p.Lid.Ease(.1, .09).Ease(1, .15); break;
            case Act.DoubleBlink: p.Lid.Ease(.1, .09).Ease(1, .13).Hold(.12).Ease(.1, .09).Ease(1, .16); break;
            case Act.GlanceRight or Act.GlanceLeft:
                var side = act == Act.GlanceRight ? 1 : -1;
                // The eye goes first, the body follows. People blink when they move their eyes; so does the mascot, between the sides.
                p.EyeX.Ease(11 * side, .3).Hold(.9).Ease(-7 * side, .45).Hold(.65).Ease(0, .4);
                p.Turn.Hold(.1).Ease(2.5 * side, .45).Hold(.7).Ease(-1.5 * side, .6).Hold(.5).Ease(0, .5);
                p.Lid.Hold(1.25).Ease(.1, .1).Ease(1, .15);
                break;
        }
        return p;
    }

    public static Act Between(Mood old, Mood now) => now switch
    {
        Mood.Error => Act.Error, Mood.Paused => Act.Pause, Mood.Neutral => Act.Off,
        _ => old is Mood.Split or Mood.Proxy or Mood.Vpn ? Act.ModeSwitch : Act.Connect,
    };

    /// <summary>Small acts at rest and their weights: blinks prevail; the bigger the move, the rarer it is.</summary>
    static (Act Act, int Weight)[] Idle(Mood m) => m switch
    {
        // Paused: sleepy. No connection: looks around for it. Off: asleep, only breathes. Connected: calm and curious.
        Mood.Paused => [(Act.Doze, 3), (Act.Breath, 2)],
        Mood.Error => [(Act.Blink, 2), (Act.GlanceRight, 2), (Act.GlanceLeft, 2)],
        Mood.Neutral => [(Act.Breath, 2), (Act.Doze, 2)],
        _ => [(Act.Blink, 4), (Act.DoubleBlink, 2), (Act.GlanceRight, 2), (Act.GlanceLeft, 2), (Act.Breath, 3), (Act.Hop, 1)],
    };

    /// <summary>The next act; never the same one twice in a row.</summary>
    public static Act Next(Mood mood, Act last, Random random)
    {
        var acts = Idle(mood).Where(a => a.Act != last).ToList();
        var n = random.Next(acts.Sum(a => a.Weight));
        foreach (var (act, weight) in acts) { if (n < weight) return act; n -= weight; }
        return Act.Blink;
    }
}

/// <summary>Something that draws itself anew every frame while it moves, and costs nothing at rest.</summary>
public abstract class Animated : Control
{
    static readonly Stopwatch Clock = Stopwatch.StartNew();
    protected static double Now => Clock.Elapsed.TotalSeconds;
    bool asked;

    /// <summary>One frame at `Now`; true while there is more to come.</summary>
    protected abstract bool Tick();

    protected void Move()
    {
        if (asked || TopLevel.GetTopLevel(this) is not { } top) return;
        asked = true;
        top.RequestAnimationFrame(_ => { asked = false; if (Tick()) Move(); });
    }

    protected static double Smooth(double p) { p = Math.Clamp(p, 0, 1); return p * p * (3 - 2 * p); }
}

/// <summary>The living bubble: a sphere with a highlight and one white eye. Each kind of change has its own short act: it
/// hops when protection connects, rolls when the mode changes, shakes on an error, sinks on pause, deflates when off.
/// The new color flows into the body from the highlight.</summary>
public sealed class Mascot : Animated
{
    readonly double size;
    readonly Func<bool>? lively;
    readonly Random random = new();
    Mood from, to;
    double colorStart = -10, actStart = -10;
    Pose pose = new();
    Act last;
    /// <summary>Where the pointer is, relative to the mascot (-1…1 on each axis). The eye looks that way first, the body leans after it.</summary>
    Vector look, lean;
    double leanAt;

    public Mascot(Func<Mood> mood, double size = 112, Func<bool>? lively = null)
    {
        this.size = size;
        this.lively = lively;
        Width = Height = size;
        ClipToBounds = false;
        IsHitTestVisible = false;
        from = to = mood();
        this.Watch(mood, (_, m) => Change(m));
        AttachedToVisualTree += (_, _) => { Move(); if (lively is not null && Motion) Rest(++life); };
        DetachedFromVisualTree += (_, _) => life++;
    }
    int life;

    void Change(Mood mood)
    {
        if (mood == to) return;
        // A change during a change starts from the color mostly visible.
        if (Now - colorStart > .45) from = to;
        (var old, to) = (to, mood);
        if (!Motion) { from = to; InvalidateVisual(); return; }
        colorStart = Now;
        Play(Pose.Between(old, mood));
        if (lively is not null) Rest(++life);
    }

    public Vector Look { set { look = value; leanAt = Now; Move(); } }

    void Play(Act act) { (pose, actStart, last) = (Pose.Of(act), Now, act); Move(); }

    /// <summary>Rests, plays one small act, rests again. Nobody sees it in a window that is hidden or left.</summary>
    async void Rest(int mine)
    {
        var (low, high) = (2.5, 4.0);
        while (true)
        {
            await Task.Delay(TimeSpan.FromSeconds(low + random.NextDouble() * (high - low)));
            if (mine != life) return;
            if (!lively!() || TopLevel.GetTopLevel(this) is not Window { IsActive: true }) continue;
            Play(Pose.Next(to, last, random));
            (low, high) = (6, 12);
        }
    }

    protected override bool Tick()
    {
        var dt = Math.Clamp(Now - leanAt, 0, .1);
        leanAt = Now;
        lean += (look - lean) * (1 - Math.Exp(-dt / .09));
        var leaning = (look - lean).Length > .002;
        if (!leaning) lean = look;
        InvalidateVisual();
        return leaning || Now - actStart < pose.Length || Now - colorStart < .9;
    }

    public override void Render(DrawingContext ctx)
    {
        var t = Now - actStart;
        double ring = pose.Ring.At(t), sx = pose.Sx.At(t), sy = pose.Sy.At(t);
        if (t > pose.Length) (ring, sx, sy) = (0, 1, 1);
        var middle = new Point(size / 2, size / 2);
        // A ring in the new color that leaves the body and fades.
        if (ring is > 0 and < 1)
        {
            var c = to.Base();
            var r = size / 2 * (1 + ring * .55);
            ctx.DrawEllipse(null, new Pen(new SolidColorBrush(c, .35 * (1 - ring)), 3), middle, r, r);
        }
        var m = Matrix.CreateTranslation(-size / 2, -size) * Matrix.CreateScale(sx, sy) * Matrix.CreateTranslation(size / 2, size)
            * Matrix.CreateTranslation(-size / 2, -size / 2) * Matrix.CreateRotation(pose.Turn.At(t) * Math.PI / 180) * Matrix.CreateTranslation(size / 2, size / 2)
            * Matrix.CreateTranslation(pose.Dx.At(t), pose.Dy.At(t));
        using var _ = ctx.PushTransform(m);

        var body = new Rect(lean.X * size * .03, lean.Y * size * .03, size, size);
        var circle = new RoundedRect(body, size / 2);
        ctx.DrawRectangle(new SolidColorBrush(to.Base()), null, circle, new BoxShadows(new() { OffsetY = 24, Blur = 48, Color = Color.FromArgb(56, 0, 0, 0) }));
        var p = Math.Clamp((Now - colorStart) / .9, 0, 1);
        var eased = 1 - Math.Pow(1 - Smooth(p), 2);
        ctx.DrawRectangle(Fill(p, eased), null, circle);
        var light = new Rgba(from.Highlight(), 1).Mixed(new(to.Highlight(), 1), p >= 1 ? 1 : eased).Color;
        ctx.DrawRectangle(Radial(size * .739, (light, 0), (new Color(0, light.R, light.G, light.B), .78)), null, circle);

        // The eye moves further than the body, so the mascot seems to turn its head.
        // Closing, it gets smaller and only slightly oval, never a slit.
        var open = Math.Clamp((pose.Lid.At(t) - .1) / .9, 0, 1);
        var eye = size * .232 * pose.Eye.At(t);
        var at = new Point(size * .3214 + pose.EyeX.At(t) + lean.X * size * .11, size * .3214 + pose.EyeY.At(t) + lean.Y * size * .11);
        ctx.DrawEllipse(Brushes.White, null, at, eye * (.5 + .5 * open) / 2, eye * (.38 + .62 * open) / 2);
    }

    /// <summary>One circle whose fill sweeps from the new color (at the highlight) to the old one (at the far rim).</summary>
    IBrush Fill(double p, double eased)
    {
        if (p >= 1) return new SolidColorBrush(to.Base());
        var front = eased * 1.48 - .24;
        var (a, b) = (Math.Clamp(front, 0, 1), Math.Clamp(front + .24, 0, 1));
        return Radial(size * .77, (to.Base(), 0), (to.Base(), a), (from.Base(), b), (from.Base(), 1));
    }

    static RadialGradientBrush Radial(double radius, params (Color Color, double At)[] stops)
    {
        var center = new RelativePoint(.36, .27, RelativeUnit.Relative);
        var b = new RadialGradientBrush { Center = center, GradientOrigin = center, RadiusX = new(radius, RelativeUnit.Absolute), RadiusY = new(radius, RelativeUnit.Absolute) };
        foreach (var (c, at) in stops) b.GradientStops.Add(new(c, at));
        return b;
    }
}

/// <summary>The colored light at the top of the window: status color in the middle, a quieter second tone at the sides,
/// fading out by 46 % of the height. On a change the new color spreads from the middle to the sides.</summary>
public sealed class Glow : Animated
{
    Mood from, to;
    double start = -10;
    static readonly LinearGradientBrush Down = MakeDown();

    public Glow(Func<Mood> mood)
    {
        IsHitTestVisible = false;
        from = to = mood();
        this.Watch(mood, (_, m) =>
        {
            if (m == to) return;
            if (Now - start > .7) from = to;
            to = m;
            if (Motion) start = Now; else from = to;
            InvalidateVisual();
            Move();
        });
    }

    protected override bool Tick() { InvalidateVisual(); return Now - start < 1.4; }

    static LinearGradientBrush MakeDown()
    {
        var b = new LinearGradientBrush { StartPoint = new(0, 0, RelativeUnit.Relative), EndPoint = new(0, 1, RelativeUnit.Relative) };
        for (var i = 0; i <= 16; i++) { var t = i / 16.0; b.GradientStops.Add(new(Color.FromArgb((byte)Math.Round(255 * Math.Pow(1 - t * t, 1.5)), 0, 0, 0), t * .46)); }
        return b;
    }

    public override void Render(DrawingContext ctx)
    {
        var p = Smooth((Now - start) / 1.4);
        var window = new Rgba(Th.ColorOf(Th.Window), 1);
        var across = new LinearGradientBrush { StartPoint = new(0, 0, RelativeUnit.Relative), EndPoint = new(1, 0, RelativeUnit.Relative) };
        for (var i = 0; i <= 16; i++)
        {
            var side = Math.Abs(i / 16.0 - .5) * 2;
            var tone = Smooth(side);
            // The middle starts at once, the sides up to 45 % later. Mixed with the window's own color here, not by
            // transparency: a color at 7–10 % is rounded so coarsely on screen that it shows as stripes.
            var glow = from.Glow().Mixed(from.GlowAccent(), tone).Mixed(to.Glow().Mixed(to.GlowAccent(), tone), Smooth((p - side * .45) / .55));
            across.GradientStops.Add(new(glow.Over(window).Color, i / 16.0));
        }
        var all = new Rect(Bounds.Size);
        using (ctx.PushOpacityMask(Down, all)) ctx.DrawRectangle(across, null, all);
    }
}
