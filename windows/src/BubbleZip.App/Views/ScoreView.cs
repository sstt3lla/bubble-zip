using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using BubbleZip.Core;
using static BubbleZip.App.Parts;
using static BubbleZip.App.Ui;
using Level = BubbleZip.Core.IpPassport.Level;
using Report = BubbleZip.Core.IpPassport.Report;

namespace BubbleZip.App;

/// <summary>The IP score: a trophy with a number, and the passport that opens under it.</summary>
public static class ScoreView
{
    static IBrush ColorOf(Level l) => l switch { Level.Clean => Th.Green, Level.Good => Th.Blue, Level.Borderline => Th.Yellow, Level.Flagged => Th.Red, _ => Th.Gray };

    static string HelpOf(Report? r, bool checking) => r is null
        ? checking ? L("Checking the address…") : L("The address is not checked yet. Open Connections and press the score.")
        : LF($"Address score {r.Score?.ToString() ?? "—"}: {r.Level.Title()}. {r.Summary}");

    public static Control Tag(ScoreTarget t) => Dyn(() => (Report: Model.IpScores.GetValueOrDefault(t.Key), Checking: Model.Scoring.Contains(t.Key)), s =>
    {
        var level = s.Report?.Level ?? Level.Unknown;
        var color = ColorOf(level);
        var help = HelpOf(s.Report, s.Checking);
        return new Border
        {
            Child = H(4, s.Checking ? new Spinner(10) : new Icon("filled/trophy", 10, color), Text(s.Report?.Score?.ToString() ?? "—", 11, FontWeight.SemiBold)),
            Background = Th.Faded(color, level == Level.Unknown ? .12 : .16), CornerRadius = new(10), Padding = new(8, 1, 8, 2), VerticalAlignment = VerticalAlignment.Center,
            // Older than a day: paler until the next check.
            Opacity = s.Report?.IsFresh == false && !s.Checking ? .55 : 1,
        }.Tip(help).Named(help);
    }).Align(v: VerticalAlignment.Center);

    /// <summary>The tag that opens the passport.</summary>
    public static Control Button(ScoreTarget t)
    {
        var tap = new Tap(Tag(t), null, 10).Named(L("Address score"));
        tap.Click += (_, _) =>
        {
            new Flyout { Content = Passport(t), Placement = PlacementMode.Bottom }.ShowAt(tap);
            // Nothing to show yet: the press itself is the wish to measure.
            if (!Model.IpScores.ContainsKey(t.Key)) _ = Model.CheckIpScore(t);
        };
        return tap;
    }

    // MARK: passport

    public static Control Passport(ScoreTarget t)
    {
        var key = t.Key;
        var sources = false;
        Report? Now() => Model.IpScores.GetValueOrDefault(key);
        bool Checking() => Model.Scoring.Contains(key);
        var head = V(4,
            Row(8, Tag(t), Text(() => Now()?.Level.Title() ?? L("Not checked"), 13, FontWeight.SemiBold).Grow(), Text(() => Now()?.MaskedIp ?? "", 12, color: Th.Label2).With(x => x.FontFamily = Th.Mono)),
            Text(() => Status(Now(), Checking(), Model.ScoreAnswered.GetValueOrDefault(key)?.Count), 11, color: Th.Label2));
        var body = Dyn(() => (Now(), Checking(), Model.ScoreAnswered.GetValueOrDefault(key)?.Count, Model.ScoreErrors.GetValueOrDefault(key)), s => Body(key, s.Item1, s.Item2, s.Item4, sources, on => sources = on));
        var foot = Row(8,
            Dyn(() => Now() is { Level: Level.Flagged, WarningDismissed: false }, on => on ? LinkButton(L("Don’t Warn for This Address"), () => Model.DismissIpWarning(key)) : null), Spacer(),
            Dyn(() => (Checking(), Now() is null), s => Capsule(s.Item1 ? L("Checking…") : s.Item2 ? L("Check Now") : L("Check Again"), () => _ = Model.CheckIpScore(t)).With(b => b.IsEnabled = !s.Item1)));
        return new StackPanel
        {
            Width = 410, Spacing = 12, Margin = new(8, 10),
            Children = { head, new ScrollViewer { Content = body, MaxHeight = 400, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled }, foot },
        };
    }

    static Control Body(string key, Report? r, bool checking, string? error, bool sources, Action<bool> toggled)
    {
        var o = new List<Control?>();
        if (error is not null && !checking) o.Add(Text(r is null ? error : LF($"Last check failed. {error}"), 12, color: Th.Red, wrap: true));
        if (Model.ScoreAnswered.GetValueOrDefault(key) is { } answered)
            o.Add(Section(null, IpPassport.Sources.Select(s => answered.TryGetValue(s, out var row) ? SourceRow(row) : FormRow(IpPassport.Title(s), accessory: new Spinner())), iconInset: false));
        else if (r is not null)
        {
            o.Add(Text(r.Summary, 12, wrap: true));
            o.Add(Facts(r));
            o.Add(Findings(r));
            o.Add(Sites(r));
            var list = Section(null, r.Rows.Select(SourceRow), iconInset: false).With(l => l.IsVisible = sources);
            var arrow = Chevron(sources);
            o.Add(new Tap(H(4, arrow, Text(L("What each service answered"), 11, FontWeight.SemiBold)), () =>
            {
                toggled(list.IsVisible = !list.IsVisible);
                arrow.Glyph = list.IsVisible ? "outline/chevron-down" : "outline/chevron-right";
            }) { HorizontalAlignment = HorizontalAlignment.Left });
            o.Add(list);
            o.Add(Text(L("The score is about the address now, not about your accounts. It is checked again after a day and whenever the address changes."), 11, color: Th.Label3, wrap: true));
        }
        else if (error is null || checking)
            o.Add(Callout(checking ? L("Checking runs through this connection; it takes a few seconds.") : L("Not checked yet. Press Check Now.")));
        return V(12, [.. o]);
    }

    static string Status(Report? r, bool checking, int? answered)
    {
        if (checking)
        {
            // The score is out, the last step is still running.
            if (answered is null && r is not null && DateTimeOffset.Now - r.Date < TimeSpan.FromMinutes(1)) return L("Checking which sites open…");
            return answered is > 0 and var n ? LF($"Checking · {n} of {IpPassport.Sources.Length} answered") : L("Checking the exit address…");
        }
        if (r is null) return L("Never checked");
        var when = ConnectionsView.Relative(r.Date);
        var text = r.IsFresh ? LF($"Checked {when}") : LF($"Outdated · checked {when}");
        return r.Confirmed is { } c && c - r.Date > TimeSpan.FromMinutes(1) ? text + LF($" · same address {ConnectionsView.Relative(c)}") : text;
    }

    static Control Value(string title, string value, IBrush? color = null) =>
        FormRow(title, accessory: Text(value, 11, color: color ?? Th.Label2, wrap: true).With(t => { t.MaxWidth = 250; t.TextAlignment = TextAlignment.Right; }));

    /// <summary>Where the address is, whose it is, and whether the clock of the PC agrees.</summary>
    static Control Facts(Report r)
    {
        var unknown = L("Could Not Check");
        var place = string.Join(", ", new[] { r.Country is { } c ? Regions.CountryName(c) : null, r.City }.OfType<string>());
        var clock = Value(L("PC Time Zone"), unknown);
        if (r.Timezone is { } id && TimeZoneInfo.TryFindSystemTimeZoneById(id, out var zone))
        {
            var (here, now) = (TimeZoneInfo.Local, DateTimeOffset.UtcNow);
            var same = here.GetUtcOffset(now) == zone.GetUtcOffset(now);
            clock = Value(L("PC Time Zone"), same ? L("Matches the address") : LF($"Differs: {DeviceRegion.ZoneName(here, now)}, the address is in {DeviceRegion.ZoneName(zone, now)}"), same ? null : Th.Orange);
        }
        return Section(null, [Value(L("Location"), place.Length == 0 ? unknown : place), Value(L("Provider"), r.Provider ?? unknown), Value(L("Address Type"), TypeOf(r)), clock], iconInset: false);
    }

    static string TypeOf(Report r)
    {
        bool Has(params IpPassport.FindingKind[] kinds) => r.Findings.Any(f => kinds.Contains(f.Kind));
        return Has(IpPassport.FindingKind.Hosting, IpPassport.FindingKind.HostingExpected) ? L("Server (data centre)")
            : Has(IpPassport.FindingKind.Mobile) ? L("Mobile") : Has(IpPassport.FindingKind.Home) ? L("Looks like a home one") : L("Could Not Check");
    }

    /// <summary>Every lost point with its reason.</summary>
    static Control? Findings(Report r) => r.Findings.Count == 0 ? null : Section(L("Why This Score"), r.Findings.Select(f =>
        (Control)Row(8, V(2, Text(f.Title, 13, FontWeight.Medium, wrap: true), Sub(f.Meaning, wrap: true)).Grow(),
            Text(f.Cost > 0 ? $"−{f.Cost}" : "✓", 13, FontWeight.Medium, f.Cost >= 26 ? Th.Red : f.Cost > 0 ? Th.Orange : Th.Green).Align(v: VerticalAlignment.Top)).Pad(12, 9)), iconInset: false);

    static Control? Sites(Report r) => r.Sites.Count == 0 ? null : Section(L("Do Sites Open"), r.Sites.Select(s => s switch
    {
        { Ms: { } ms, HttpError: { } code } => Value(s.Name, LF($"answers in {ms} ms, but refused this check ({code}). Try it in a browser"), Th.Orange),
        { Ms: { } ms } => Value(s.Name, LF($"opens, {ms} ms"), ms > 3000 ? Th.Orange : Th.Green),
        _ => Value(s.Name, L("did not answer"), Th.Red),
    }), iconInset: false);

    static Control SourceRow(IpPassport.Row row)
    {
        var value = row.Skipped is { } why ? LF($"could not check: {L(why)}") : string.Join(" · ", new[]
        {
            string.Join(", ", new[] { row.Country, row.City }.OfType<string>()), row.Asn is { } a ? $"AS{a}" : null, row.NetworkType, string.Join(", ", row.Flags),
            // Silent today: the answer about the same address from before.
            row.Answered is { } d && DateTimeOffset.Now - d > TimeSpan.FromDays(1) ? LF($"answered {ConnectionsView.Relative(d)}") : null,
        }.Where(t => !string.IsNullOrEmpty(t)));
        return Value(IpPassport.Title(row.Source), value.Length == 0 ? "—" : value, row.Skipped is not null ? Th.Label3 : row.Flags.Any(f => f != "Anycast") ? Th.Red : Th.Label2);
    }
}
