using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using BubbleZip.Core;
using static BubbleZip.App.Parts;
using static BubbleZip.App.Ui;

namespace BubbleZip.App;

/// <summary>Tab 1. Mascot and status, routing mode, active connections, issues, traffic.</summary>
public static class HomeView
{
    public static Control Build() => V(20,
        V(24, new Mascot(() => Model.Mood, lively: () => Model.SelectedTab == AppTab.Home).Align(HorizontalAlignment.Center),
            V(4, Swap(() => Model.HeaderTitle, 22, FontWeight.Bold, Th.Label), Swap(() => Model.HeaderSubtitle, 12, FontWeight.Normal, Th.Label2)),
            ModePicker()).Pad(20, 0),
        AgentRequest(),
        Issues(),
        Dyn(() => Model.Status.Kind == StatusKind.NotInstalled, no => no
            ? Capsule(L("Open Setup Assistant"), () => Model.OpenSetupWindow?.Invoke(), Kind.Prominent, large: true).Align(HorizontalAlignment.Center) : null),
        Cards(),
        // No traffic while there is no connection.
        Dyn(() => Model.Status.Kind is not (StatusKind.NoConnection or StatusKind.NotInstalled), on => on ? Traffic() : null));

    /// <summary>Text that changes without letting old and new letters mix.</summary>
    static Control Swap(Func<string> text, double size, FontWeight weight, IBrush color) => Dyn(text, t => Text(t, size, weight, color, wrap: true, center: true).Appear());

    static Control Issues() => Dyn(() => string.Join('\n', Model.Issues), key => Model.Issues is { Count: > 0 } issues
        ? V(12, [.. issues.Select(i => Banner(i, () => _ = Model.Perform(i.Act, i.Proxy), () => _ = Model.Perform(IssueAct.TurnOff), () => Model.DismissNote(i.Id)))]) : null);

    /// <summary>An AI agent asks to change protection. Agents can never do it themselves; this is the only place where such a request is carried out.</summary>
    static Control AgentRequest() => Dyn(() => Model.PendingAgentRequest, r =>
    {
        if (r is null) return null;
        StackPanel buttons = null!;
        void Answer(bool yes) { buttons.IsEnabled = false; _ = Model.AnswerAgentRequest(yes); }
        buttons = H(8, Capsule(L("Decline"), () => Answer(false)), Capsule(L("Approve"), () => Answer(true), Kind.Prominent));
        return Notice("filled/info-circle", Th.Blue, LF($"An AI agent asks: {r.Title}"), $"“{r.Reason}”", buttons).Appear();
    });

    // MARK: mode

    static readonly (RoutingMode Mode, string Icon, Func<IBrush> Tint, Func<string> Help)[] Modes =
    [
        (RoutingMode.Off, "outline/power", () => Th.Red, () => L("Protection off: apps connect directly")),
        (RoutingMode.Split, "outline/arrows-shuffle", () => Th.Green, () => L("Your rules decide: proxy, VPN or direct")),
        (RoutingMode.Proxy, "filled/server", () => Th.Blue, () => L("Everything through the active proxy")),
        (RoutingMode.Vpn, "filled/shield-lock", () => Th.Purple, () => L("Everything through the active VPN server")),
    ];

    /// <summary>Off stands apart; Split, Proxy and VPN share one capsule. The latest click wins at once; the service catches up behind it.</summary>
    public static Control ModePicker()
    {
        Control Group(IEnumerable<int> which)
        {
            var row = H(2);
            foreach (var i in which) row.Children.Add(Segment(i));
            return new Border { Child = row, Padding = new(4), Background = Th.Fill3, CornerRadius = new(16) };
        }
        return H(4, Group([0]), Group([1, 2, 3])).Align(HorizontalAlignment.Center).EnabledWhen(() => Model.Snapshot.Installed);
    }

    static Control Segment(int i)
    {
        var (mode, glyph, tint, help) = Modes[i];
        bool On() => (Model.RequestedMode ?? Model.Data.Mode) == mode;
        var icon = new Icon(glyph, 14);
        var text = Text(mode.Title(), 13);
        var spin = Dyn(() => On() && Model.SwitchingMode, busy => busy ? new Spinner(14) : icon).With(c => c.Width = 14);
        var tap = new Tap(H(6, spin, text), () => Model.RequestMode(mode), 12, new(14, 3)) { Dims = false }.Tip(help()).Named(LF($"{mode.Title()} mode"));
        return tap.Watch(On, (t, on) =>
        {
            t.Fills(on ? Th.Segment : Th.Clear, on ? Th.Segment : Th.Fill3, Th.Fill2);
            icon.Color = on ? tint() : Th.Label2;
            text.Foreground = on ? Th.Label : Th.Label2;
            text.FontWeight = on ? FontWeight.Medium : FontWeight.Normal;
        });
    }

    // MARK: connections

    static (bool Proxy, bool Vpn) InUse()
    {
        var d = Model.Data;
        // On a pause only what goes through the proxy is closed.
        if (!Model.Snapshot.Running || d.Pause is not null && d.Mode == RoutingMode.Proxy) return default;
        if (d.Mode != RoutingMode.Split) return (d.Mode == RoutingMode.Proxy, d.Mode == RoutingMode.Vpn);
        var rules = KitExporter.KitRules(d.Routing);
        bool Used(RouteTarget r, string tag) => d.Routing.DefaultRoute == r || rules.Any(x => x["outbound"]?.Str == tag);
        return (Used(RouteTarget.Proxy, KitExporter.ProxyTag), Used(RouteTarget.Vpn, KitExporter.VpnTag));
    }

    static Control Cards()
    {
        var g = new Grid { ColumnDefinitions = [new(GridLength.Star), new(GridLength.Star)], ColumnSpacing = 12 };
        var vpn = Card("filled/shield-lock", () => Model.Data.ActiveVpn is not null, Th.Purple, () => Model.Data.ActiveVpn?.Name ?? L("Add VPN"),
            () => Model.Data.ActiveVpn is null ? null : InUse().Vpn ? Model.LatencyOf("vpn") ?? LatencyState.Testing : LatencyState.NotInUse,
            () => Model.VpnScoreTarget,
            () => Model.Data.ActiveVpn is { } v ? string.Join(" · ", new[] { Model.CurrentServerName, v.IsAutomaticSelection ? L("Auto") : L("Manual") }.OfType<string>()) : L("Server link or subscription"),
            // With two or more: change over without leaving Home.
            Picker(() => Model.Data.ActiveVpnId ?? Guid.Empty,
                () => [.. Model.Data.Subscriptions.Where(s => s.IsEnabled).Select(s => (s.Id, s.Name))], Model.UseVpn, L("Choose another VPN"), caption: L("Change")).VisibleWhen(() => Model.Data.Subscriptions.Count(s => s.IsEnabled) > 1));
        g.Children.Add(Card("filled/server", () => Model.Data.ActiveProxy is not null, Th.Blue, () => Model.Data.ActiveProxy?.Name ?? L("Add Proxy"),
            () => Model.Data.ActiveProxy is not { } p ? null : InUse().Proxy ? Model.LatencyOf(p.Id.ToString()) ?? LatencyState.Testing : LatencyState.NotInUse,
            () => Model.ProxyScoreTarget,
            () => Model.Data.ActiveProxy is { } p ? string.Join(" · ", new[] { p.Scheme.Title(), p.MaskedHost, p.Country }.OfType<string>()) : L("SOCKS5 or HTTP proxy")));
        Grid.SetColumn(vpn, 1);
        g.Children.Add(vpn);
        return g;
    }

    static Control Card(string glyph, Func<bool> there, IBrush tint, Func<string> title, Func<LatencyState?> latency, Func<ScoreTarget?> score, Func<string> subtitle,
        Control? choice = null)
    {
        var tile = IconTile(glyph, tint, 28).Watch(there, (b, on) => b.Background = on ? tint : Th.Gray);
        var body = V(12, Row(6, tile, Spacer(), choice, Dyn(score, t => t is null ? null : ScoreView.Tag(t)), new Icon("outline/chevron-right", 16, Th.Label3)),
            // A long name or a long state does not fit in one line: the state goes under the name instead of being cut.
            V(2, new WrapPanel { ItemSpacing = 8, Children = { Text(title, 15, FontWeight.SemiBold), Latency(latency).Align(v: VerticalAlignment.Center) } }, Text(subtitle, 11, color: Th.Label2)));
        return new Tap(body, () => Model.SelectedTab = AppTab.Connections, 16, new(20))
        {
            HorizontalContentAlignment = HorizontalAlignment.Stretch, HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Top, Dims = false,
        }.Fills(Th.Fill4, Th.Fill3, Th.Fill2).Watch(() => $"{title()}, {latency()?.Text}, {subtitle()}", (t, v) => t.Named(v));
    }

    // MARK: traffic

    static Control Traffic() => Section(L("Traffic by Route"),
    [
        Route(() => Model.Data.ActiveProxy?.Name ?? L("Proxy"), "filled/server", Th.Blue, KitExporter.ProxyTag, ProxySubtitle),
        Route(() => Model.Data.ActiveVpn?.Name ?? "VPN", "filled/shield-lock", Th.Purple, KitExporter.VpnTag, VpnSubtitle),
        Route(() => L("Direct"), "filled/globe", Th.Gray, "direct", DirectSubtitle),
    ]);

    static Control Route(Func<string> title, string icon, IBrush tint, string tag, Func<string> subtitle) =>
        FormRow(title, subtitle, icon, tint, Text(() => Bytes(Model.Traffic.Bytes.GetValueOrDefault(tag)), 13, color: Th.Label2));

    /// <summary>"Everything · 31 apps", or just "Everything" when nothing was counted yet.</summary>
    static string WithApps(string text, string tag) => Model.Traffic.Apps.GetValueOrDefault(tag)?.Count is > 0 and var n ? LF($"{text} · {n} apps") : text;

    static string ProxySubtitle() => Model.Data.Mode switch
    {
        RoutingMode.Vpn => L("Not in use in VPN mode"),
        RoutingMode.Proxy => WithApps(L("Everything"), KitExporter.ProxyTag),
        _ when Model.Data.Routing.DefaultRoute == RouteTarget.Proxy => WithApps(L("Default route"), KitExporter.ProxyTag),
        _ => RuleNames(RouteTarget.Proxy) is { Length: > 0 } n ? n : L("No rules"),
    };

    static string VpnSubtitle() => Model.Data.Mode switch
    {
        RoutingMode.Proxy => L("Not in use in Proxy mode"),
        RoutingMode.Vpn => WithApps(L("Everything"), KitExporter.VpnTag),
        _ when Model.Data.Routing.DefaultRoute == RouteTarget.Vpn => WithApps(L("Default route"), KitExporter.VpnTag),
        _ => RuleNames(RouteTarget.Vpn) is { Length: > 0 } n ? n : L("No rules"),
    };

    static string DirectSubtitle()
    {
        var local = Model.Data.Routing.LocalNetworkDirect;
        if (Model.Data.Mode != RoutingMode.Split) return local ? L("Local network only") : L("Not in use");
        var text = string.Join(", ", new[] { RuleNames(RouteTarget.Direct), local ? L("local network") : "" }.Where(t => t.Length > 0));
        return text.Length == 0 ? "" : char.ToUpper(text[0]) + text[1..];
    }

    /// <summary>Short names of enabled rules with that route: "Telegram, SSH".</summary>
    static string RuleNames(RouteTarget route)
    {
        var names = new List<string>();
        foreach (var set in Model.Data.Routing.RuleSets.Where(s => s.IsEnabled))
        {
            if (set.Remote is { } r) { if (r.Route == route) names.Add(set.Name); continue; }
            foreach (var rule in set.Rules.Where(r => r.IsEnabled && r.Route == route))
            {
                var brief = rule.Name.Split('(', ',')[0].Trim();
                if (!names.Any(n => brief.StartsWith(n, StringComparison.Ordinal) || n.StartsWith(brief, StringComparison.Ordinal))) names.Add(brief);
            }
        }
        return string.Join(", ", names.Take(3));
    }

    public static string Bytes(long b)
    {
        if (b < 1000) return L("0 KB");
        var units = Localizer.Language == AppLanguage.Ru ? new[] { "КБ", "МБ", "ГБ", "ТБ" } : ["KB", "MB", "GB", "TB"];
        double v = b / 1000.0;
        var i = 0;
        while (v >= 999.5 && i < 3) { v /= 1000; i++; }
        var culture = CultureInfo.GetCultureInfo(Localizer.Language == AppLanguage.Ru ? "ru-RU" : "en-US");
        return $"{v.ToString(i switch { 0 => "0", 1 => v < 100 ? "0.#" : "0", _ => "0.##" }, culture)} {units[i]}";
    }
}
