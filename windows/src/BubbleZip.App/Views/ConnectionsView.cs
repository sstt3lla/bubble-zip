using System.Globalization;
using System.Text.Json;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using BubbleZip.Core;
using static BubbleZip.App.Parts;
using static BubbleZip.App.Ui;

namespace BubbleZip.App;

/// <summary>Tab 2. Every proxy and VPN subscription; one of each is active. Row actions are in the menu of the right button.</summary>
public static class ConnectionsView
{
    public static Control Build() => V(20,
        Dyn(() => ProxiesKey(), _ => Proxies()),
        Dyn(() => SubscriptionsKey(), _ => Subscriptions()),
        Section(L("Local Proxy"), [FormRow(L("For apps with manual proxy settings"), L("HTTP and SOCKS5 · this PC only"), accessory:
            H(8, Text($"127.0.0.1:{KitExporter.MixedPort}", 12, color: Th.Label2).With(t => t.FontFamily = Th.Mono), CopyButton(() => $"127.0.0.1:{KitExporter.MixedPort}")))]));

    // MARK: proxies

    static string ProxiesKey() => JsonSerializer.Serialize(Model.Data.Proxies) + Model.Data.ActiveProxyId
        + string.Join(',', Model.Data.Proxies.Select(p => Model.LatencyOf(p.Id.ToString())?.Kind == LatencyKind.Timeout));

    static Control Proxies() => Section(L("Proxies"), Model.Data.Proxies.Count == 0
        ? [FormRow(L("No proxies yet"), L("Paste a SOCKS5 or HTTP proxy address"))] : Model.Data.Proxies.Select(ProxyRow).ToList(),
        actionTitle: L("Add Proxy…"), action: () => AddConnection.Open(vpn: false));

    static Control ProxyRow(ProxyConnection p)
    {
        var active = p.Id == Model.Data.ActiveProxyId;
        LatencyState? Lat() => Model.LatencyOf(p.Id.ToString());
        var down = Lat()?.Kind == LatencyKind.Timeout;
        var subtitle = !p.IsEnabled ? L("Turned off") : down ? L("Not responding") : string.Join(" · ", new[] { p.Country, p.Scheme.Title() }.Where(t => !string.IsNullOrEmpty(t)));
        var row = FormRow(p.Name, subtitle, "filled/server", p.IsEnabled && !down ? Th.Blue : Th.Gray,
            H(8, p.IsEnabled ? Latency(Lat) : Sub(L("Off")), active ? CheckMark().Named(L("Active")) : null), dimmed: !p.IsEnabled,
            tag: p.IsEnabled || Model.IpScoreOf(p.Id) is not null ? ScoreView.Button(ScoreTarget.Proxy(p.Id)) : null);
        row.DoubleTapped += (_, _) => { if (p.IsEnabled) Model.UseProxy(p.Id); };
        return row.Menu(() =>
        [
            .. !active && p.IsEnabled ? new[] { new MenuEntry(LF($"Use {p.Name}"), () => Model.UseProxy(p.Id)) } : [],
            .. active ? new[] { new MenuEntry(L("Test Connection"), () => _ = Model.TestProxy(p.Id), Enabled: p.IsEnabled) } : [],
            new(L("Check IP Score"), () => _ = Model.CheckIpScore(ScoreTarget.Proxy(p.Id))),
            new(L("Edit…"), () => EditConnection.Proxy(p)),
            new(L("Copy Address"), () => Desktop.Copy($"{(p.Scheme == ProxyScheme.Socks5 ? "socks5" : "http")}://{p.Host}:{p.Port}")),
            MenuEntry.Line,
            new(p.IsEnabled ? L("Turn Off") : L("Turn On"), () => Model.ToggleProxy(p.Id)),
            new(L("Delete…"), () => Model.ConfirmDeleteProxy(p), Destructive: true),
        ]);
    }

    // MARK: subscriptions

    static string SubscriptionsKey() => JsonSerializer.Serialize(Model.Data.Subscriptions) + Model.Data.ActiveVpnId + string.Join(',', Model.ExpandedSubscriptions)
        + string.Join(',', Model.Busy.Where(b => b.StartsWith("sub-", StringComparison.Ordinal))) + Model.ChosenVpnServerId + Model.CleanestServerId + Model.VpnScoreTarget?.Key
        + string.Join(',', Model.Data.Subscriptions.SelectMany(s => s.Servers).Select(s => Model.Latency.GetValueOrDefault(s.Id).Kind == LatencyKind.Timeout ? 1 : 0))
        + string.Join(',', Model.Data.Subscriptions.Select(Measured));

    static int Measured(VpnSubscription s) => s.AutomaticServers.Count(x => Model.IpScoreOf(s, x.Id)?.Score is not null);

    static Control Subscriptions() => Section(L("VPN Subscriptions"), Model.Data.Subscriptions.Count == 0
        ? [FormRow(L("No VPN yet"), L("Paste a server link or a subscription link"))] : Model.Data.Subscriptions.SelectMany(SubscriptionRows).ToList(),
        actionTitle: L("Add Subscription…"), action: () => AddConnection.Open(vpn: true));

    static IEnumerable<Control> SubscriptionRows(VpnSubscription s)
    {
        var expanded = Model.ExpandedSubscriptions.Contains(s.Id);
        var active = s.Id == Model.Data.ActiveVpnId;
        var busy = Model.Busy.Contains($"sub-{s.Id}");
        yield return FormRow(() => s.Name, () => Subtitle(s), "filled/shield-lock", s.IsEnabled ? Th.Purple : Th.Gray,
            H(8, busy ? new Spinner() : null, active ? CheckMark().Named(L("Active")) : s.IsEnabled ? Capsule(L("Use"), () => Model.UseVpn(s.Id)).Tip(LF($"Use {s.Name}")) : null, Chevron(expanded)), dimmed: !s.IsEnabled,
            tag: active && Model.VpnScoreTarget is { } t ? ScoreView.Button(t) : null,
            action: () => { if (!Model.ExpandedSubscriptions.Remove(s.Id)) Model.ExpandedSubscriptions.Add(s.Id); Model.Notify(); })
            .Menu(() =>
            [
                .. !active && s.IsEnabled ? new[] { new MenuEntry(LF($"Use {s.Name}"), () => Model.UseVpn(s.Id)) } : [],
                .. s.Kind == SubscriptionKind.Subscription ? new[] { new MenuEntry(L("Update Now"), () => _ = Model.RefreshSubscription(s.Id)) } : [],
                .. active && Model.VpnScoreTarget is { } now ? new[] { new MenuEntry(L("Check IP Score"), () => _ = Model.CheckIpScore(now)) } : [],
                new(L("Edit…"), () => EditConnection.Subscription(s)),
                MenuEntry.Line,
                new(s.IsEnabled ? L("Turn Off") : L("Turn On"), () => Model.ToggleSubscription(s.Id)),
                new(L("Delete…"), () => Model.ConfirmDeleteSubscription(s), Destructive: true),
            ]).Tip(expanded ? L("Collapse servers") : L("Show servers"));
        if (!expanded || !s.IsEnabled) yield break;
        yield return SelectionRow(s);
        var supported = s.SupportedServers;
        var included = s.AutomaticServers.Select(server => server.Id).ToHashSet();
        if (s.Kind == SubscriptionKind.Subscription)
            yield return FormRow(() => s.IsAutomaticSelection && supported.Count > 0
                ? LF($"Auto uses {included.Count} of {supported.Count} servers") : L("Server list"), () => s.LastUpdated is { } d ? LF($"Updated {Relative(d)}") : L("Not updated yet"),
                accessory: busy ? new Spinner() : Capsule(L("Update Now"), () => _ = Model.RefreshSubscription(s.Id)));
        foreach (var server in supported) yield return ServerRow(server, s, included.Contains(server.Id));
        if (s.UnsupportedServers.Count > 0)
            yield return FormRow(LF($"{s.UnsupportedServers.Count} servers not supported"), WhyUnsupported(s), accessory: Chevron(), action: () => Unsupported(s));
    }

    static string Subtitle(VpnSubscription s)
    {
        if (!s.IsEnabled) return L("Turned off");
        if (s.SelectedServer is { } id && s.Servers.FirstOrDefault(x => x.Id == id) is { } pinned) return LF($"{s.SupportedServers.Count} servers · pinned to {pinned.Name}");
        var works = s.SupportedServers.Count(x => Model.Latency.GetValueOrDefault(x.Id).Kind != LatencyKind.Timeout);
        var text = LF($"{works} of {s.Servers.Count} servers work");
        return s.LastUpdated is { } d ? text + " · " + LF($"updated {Relative(d)}") : text;
    }

    static string WhyUnsupported(VpnSubscription s) => s.UnsupportedServers.Select(x => x.UnsupportedReason).OfType<string>().Distinct().ToList() is [var one] ? one : L("sing-box cannot use them");

    enum Choice { Fastest, Cleanest, Manual }

    static Control SelectionRow(VpnSubscription s)
    {
        Choice Now() => s.SelectedServer is not null ? Choice.Manual : s.ChoosesCleanest ? Choice.Cleanest : Choice.Fastest;
        void Choose(Choice c)
        {
            if (c != Choice.Manual) { _ = Model.PickServer(null, c == Choice.Cleanest, s.Id); return; }
            // Nothing changes for the traffic: the server in use now stays.
            var now = s.Id == Model.Data.ActiveVpnId ? Model.ActiveVpnServerId : null;
            if (s.SelectedServer is null && (now ?? (s.AutomaticServers.FirstOrDefault() ?? s.SupportedServers.FirstOrDefault())?.Id) is { } id) _ = Model.PickServer(id, false, s.Id);
        }
        var note = Now() switch { Choice.Manual => L("Click a server in the list to use it"), Choice.Cleanest => CleanestNote(s), _ => L("Check servers for Auto. Click a name to select it manually.") };
        return FormRow(L("Selection"), note, accessory: Picker(Now, () => [(Choice.Fastest, L("Auto (fastest)")), (Choice.Cleanest, L("Auto (cleanest)")), (Choice.Manual, L("Manual"))], Choose, L("Selection")));
    }

    /// <summary>Until the scores are in, the user sees why the fastest server is in use.</summary>
    static string CleanestNote(VpnSubscription s)
    {
        var (all, measured) = (s.AutomaticServers.Count, Measured(s));
        return measured == 0 ? L("No scores yet, so the fastest server is used")
            : measured < all ? LF($"The best IP score of {measured} checked servers out of {all}")
            : LF($"The best IP score among the servers with a check mark. Changes only for one better by {CleanestServer.Margin} points");
    }

    static Control ServerRow(VpnServer server, VpnSubscription s, bool included)
    {
        var auto = s.SelectedServer is null;
        var inUse = s.Id == Model.Data.ActiveVpnId;
        var current = auto ? inUse && included && Model.ChosenVpnServerId == server.Id : s.SelectedServer == server.Id;
        var target = ScoreTarget.Vpn(s.Id, server.Id);
        var cleanest = Model.CleanestServerId == server.Id;
        var badge = auto && current ? Box(H(3, new Icon(cleanest ? "filled/trophy" : "filled/bolt", 10), Text(cleanest ? L("Cleanest") : L("Fastest"), 11, FontWeight.SemiBold)),
            Th.Faded(Th.Blue, .14), 10, new(8, 1, 8, 2)).Align(v: VerticalAlignment.Center) : null;
        // On the right, as in Proxies: the server in use, or the servers Auto chooses from.
        Control? mark = auto ? CheckButton(() => included, on => Model.SetAutomatic(on, server, s.Id), LF($"Use {server.Name} in Auto"))
            .With(t => { t.Width = 34; t.Height = 34; }) : current ? CheckMark().Named(L("Active")) : null;
        var name = H(10, Text(server.Name).With(t => t.MaxWidth = 170), auto && !included ? Sub(L("Manual only")) : null, server.IsUnverified ? Sub(L("Not verified")) : null, ScoreView.Button(target));
        var row = Row(10, name.Align(HorizontalAlignment.Left).Grow(), badge, inUse ? Latency(() => Model.Latency.TryGetValue(server.Id, out var l) ? l : null) : null, mark).With(g => g.MinHeight = 20);
        return new Tap(row, () => _ = Model.PickServer(server.Id, false, s.Id), 0, auto ? new(12, 4, 4, 4) : new(12, 11))
        {
            HorizontalContentAlignment = HorizontalAlignment.Stretch, HorizontalAlignment = HorizontalAlignment.Stretch, Dims = false,
        }.Fills(Th.Clear, Th.Fill4, Th.Fill3).Named(server.Name).Menu(() =>
        [
            new(LF($"Use {server.Name}"), () => _ = Model.PickServer(server.Id, false, s.Id)),
            new(L("Check IP Score"), () => _ = Model.CheckIpScore(target)),
            MenuEntry.Line,
            new(L("Auto (fastest)"), () => _ = Model.PickServer(null, false, s.Id)),
            new(L("Auto (cleanest)"), () => _ = Model.PickServer(null, true, s.Id)),
            MenuEntry.Line,
            new(L("Include in Auto"), () => Model.SetAutomatic(!included, server, s.Id), Checked: included),
        ]);
    }

    static void Unsupported(VpnSubscription s) => Desktop.Sheet(close => Shell.Sheet(L("Servers not supported"),
        LF($"Bubble Zip cannot connect to these servers of {s.Name}. The reason is under each name. The other servers work as usual."),
        Section(null, s.UnsupportedServers.Select(x => FormRow(x.Name, x.UnsupportedReason)), iconInset: false), Spacer(), Capsule(L("Done"), close, Kind.Prominent).Default()));

    // MARK: helpers

    public static Control CopyButton(Func<string> text, string? title = null)
    {
        var name = title ?? L("Copy");
        var label = Text(name);
        var tap = Capsule(name, () => { });
        tap.Content = label;
        tap.Click += async (_, _) => { Desktop.Copy(text()); label.Text = L("Copied"); await Task.Delay(1500); label.Text = name; };
        return tap;
    }

    /// <summary>“5 minutes ago”, as macOS writes it.</summary>
    public static string Relative(DateTimeOffset d)
    {
        var s = (DateTimeOffset.Now - d).TotalSeconds;
        if (s < 60) return L("just now");
        var (n, unit) = s < 3600 ? ((int)(s / 60), 0) : s < 86400 ? ((int)(s / 3600), 1) : s < 86400 * 7 ? ((int)(s / 86400), 2) : s < 86400 * 30 ? ((int)(s / 86400 / 7), 3) : s < 86400 * 365 ? ((int)(s / 86400 / 30), 4) : ((int)(s / 86400 / 365), 5);
        if (Localizer.Language != AppLanguage.Ru)
        {
            var word = new[] { "minute", "hour", "day", "week", "month", "year" }[unit];
            return $"{n} {word}{(n == 1 ? "" : "s")} ago";
        }
        var forms = new[] { ("минуту", "минуты", "минут"), ("час", "часа", "часов"), ("день", "дня", "дней"), ("неделю", "недели", "недель"), ("месяц", "месяца", "месяцев"), ("год", "года", "лет") }[unit];
        var form = n % 100 is >= 11 and <= 14 ? forms.Item3 : (n % 10) switch { 1 => forms.Item1, 2 or 3 or 4 => forms.Item2, _ => forms.Item3 };
        return $"{n} {form} назад";
    }

    public static CultureInfo Culture => CultureInfo.GetCultureInfo(Localizer.Language == AppLanguage.Ru ? "ru-RU" : "en-US");
}
