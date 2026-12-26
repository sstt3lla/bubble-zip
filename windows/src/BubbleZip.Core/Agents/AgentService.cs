using System.Globalization;

namespace BubbleZip.Core;

/// <summary>Answers the agent API: tool definitions and tool calls. Output is redacted twice (structure, then
/// text) before it leaves the app. Port of AgentService.swift.</summary>
public sealed class AgentService(IAgentHost host)
{
    internal static string Time(DateTimeOffset t) => t.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ", CultureInfo.InvariantCulture);

    // MARK: protocol: {"method": "describe" | "call", "params": {...}}

    public async Task<JsonValue> Handle(JsonValue request)
    {
        JsonValue answer;
        switch (request["method"]?.Str)
        {
            case "describe":
                answer = JsonValue.Obj(("ok", true), ("result", JsonValue.Obj(
                    ("instructions", AgentGuide.Instructions), ("tools", JsonValue.Arr(AgentTools.All.Select(t => t.McpDefinition))),
                    ("permission", PermissionWord))));
                break;
            case "call":
                try { answer = JsonValue.Obj(("ok", true), ("result", await Call(request["params"]?["name"]?.Str ?? "", request["params"]?["arguments"] ?? JsonValue.Obj()))); }
                catch (Exception e) when (e is AgentException or CoreException) { answer = JsonValue.Obj(("ok", false), ("error", e.Message)); }
                break;
            default:
                answer = JsonValue.Obj(("ok", false), ("error", "Unknown method"));
                break;
        }
        return host.AgentRedactor().Redact(answer);
    }

    string PermissionWord => host.AgentPermission == AgentPermission.ReadOnly ? "readOnly" : "rules";

    // MARK: tools

    internal async Task<JsonValue> Call(string name, JsonValue a)
    {
        var tool = AgentTools.All.FirstOrDefault(t => t.Name == name) ?? throw new AgentException($"No tool named {name}");
        if (tool.Level == AgentLevel.Rules && host.AgentPermission == AgentPermission.ReadOnly)
            throw new AgentException($"Bubble Zip allows agents only to “{host.AgentPermission.Title()}”. Ask the user to change it in Settings → AI Agents if this change is needed.");
        var d = host.AgentData;
        switch (name)
        {
            case "get_guide": return JsonValue.Obj(("guide", AgentGuide.Markdown));
            case "get_status": return Status();
            case "list_connections": return Connections(d);
            case "get_rules": return Rules(d);
            case "get_traffic":
                var t = host.AgentTraffic();
                return JsonValue.Obj(("routes", JsonValue.Arr(new[] { (KitExporter.ProxyTag, "proxy"), (KitExporter.VpnTag, "vpn"), ("direct", "direct") }.Select(r => JsonValue.Obj(
                    ("route", r.Item2), ("bytes", t.Bytes.GetValueOrDefault(r.Item1)), ("apps", JsonValue.Strings((t.Apps.GetValueOrDefault(r.Item1) ?? []).Take(60))))))));
            case "get_live_connections": return await Live(a, d);
            case "get_log":
                var count = Math.Clamp(a["lines"]?.Int ?? 100, 1, 500);
                var text = a["contains"]?.Str;
                IEnumerable<string> lines = await host.AgentLog(count * (text is null ? 1 : 4));
                if (!string.IsNullOrEmpty(text)) lines = lines.Where(l => l.Contains(text, StringComparison.OrdinalIgnoreCase));
                return JsonValue.Obj(("lines", JsonValue.Strings(lines.TakeLast(count))));
            case "explain_route":
                var q = new RouteExplainer.Query(a["process"]?.Str, a["domain"]?.Str, a["ip"]?.Str, a["port"]?.Int);
                if (q == new RouteExplainer.Query()) throw new AgentException("Give at least one of process, domain, ip, port");
                var r = new RouteExplainer(d).Explain(q);
                return JsonValue.Obj(("route", r.Route.Word()), ("route_name", RouteName(r.Route.Word(), d)), ("decided_by", r.DecidedBy),
                    ("earlier_rules_that_may_match", JsonValue.Arr(r.Possible.Select(p => JsonValue.Obj(
                        ("rule_set", p.RuleSet), ("rule", p.Rule), ("route", p.Route.Word()), ("condition", p.Why))))));
            case "test_connection":
                if (Id(a["proxy_id"]) is not { } id || d.Proxies.All(p => p.Id != id)) throw new AgentException("Unknown proxy_id");
                if (id != d.ActiveProxyId)
                    return JsonValue.Obj(("proxy_id", id.ToString()), ("latency_ms", JsonValue.Null), ("reachable", JsonValue.Null), ("note", "Latency is measured only for the proxy in use."));
                var ms = await host.AgentTestProxy(id);
                return JsonValue.Obj(("proxy_id", id.ToString()), ("latency_ms", OrNull(ms)), ("reachable", ms is not null));

            // Protection: agents only ask; the person decides in the window.
            case "request_change":
                var stored = await host.AgentRequestChange(ChangeRequest(a, d));
                host.AgentRecord(name, $"Asked: {stored.Title}");
                return JsonValue.Obj([.. stored.Json, ("message", "The user sees your request on Bubble Zip's Home and approves or declines it. Do not try to change protection another way. Check the outcome later with get_status → change_request.")]);

            default:
                var routing = DataStore.Copy(d).Routing;
                var summary = EditRules(name, a, routing);
                await host.AgentApplyRouting(routing, name, summary);
                return JsonValue.Obj(("done", summary), ("rules", Rules(host.AgentData)), ("note", RulesNote(host.AgentData, host.AgentStatus())));
        }
    }

    /// <summary>Rule edits never start or stop protection; say when they wait for it.</summary>
    static string? RulesNote(AppData d, AgentStatusInfo s) =>
        d.Pause is not null ? "Saved. Protection is paused, so the rules apply when the user resumes it. Ask with request_change if needed."
        : d.Mode == RoutingMode.Off || !s.ServiceRunning ? "Saved. Protection is off, so the rules apply when the user turns it on. Ask with request_change if needed."
        : d.Mode != RoutingMode.Split ? $"Saved. Rules apply only in Split mode; the mode is {d.Mode.Title()}. Ask the user with request_change (action set_mode, mode split) if they need it now."
        : null;

    internal static AgentChangeRequest ChangeRequest(JsonValue a, AppData d)
    {
        if (!AgentChangeRequest.Names.TryGetValue(a["action"]?.Str ?? "", out var action)) throw new AgentException("action: set_mode, pause, resume, use_proxy, use_vpn or select_server");
        var reason = (a["reason"]?.Str ?? "").Trim();
        if (reason.Length == 0) throw new AgentException("reason is required: tell the user in one sentence why");
        var r = new AgentChangeRequest(action, "", reason[..Math.Min(reason.Length, 240)]);
        VpnSubscription Vpn() => d.Subscriptions.FirstOrDefault(s => s.Id == Id(a["subscription_id"])) ?? throw new AgentException("Unknown subscription_id");
        switch (action)
        {
            case AgentAction.SetMode:
                var mode = Words.ParseMode(a["mode"]?.Str) ?? throw new AgentException("mode: split, proxy or vpn");
                if (mode == RoutingMode.Off) throw new AgentException("Only the user can turn protection off: it reveals the real IP address. They do it in the Bubble Zip window.");
                return r with { Mode = mode, Title = d.Mode == RoutingMode.Off ? $"Turn protection on in {mode.Title()} mode" : $"Switch to {mode.Title()} mode" };
            case AgentAction.Pause:
                PauseDuration p = a["duration"]?.Str switch
                {
                    "15m" => PauseDuration.Minutes15, "1h" => PauseDuration.Hour1, "restart" => PauseDuration.UntilRestart, "manual" => PauseDuration.UntilResume,
                    _ => throw new AgentException("duration: 15m, 1h, restart or manual"),
                };
                if (d.Mode == RoutingMode.Off) throw new AgentException("Protection is off; there is nothing to pause");
                if (d.Mode == RoutingMode.Vpn) throw new AgentException("A pause closes only what goes through the proxy; in VPN Only mode there is nothing to pause");
                return r with { Duration = p, Title = $"Pause protection {p.MenuTitle().ToLowerInvariant()}" };
            case AgentAction.Resume:
                if (d.Pause is null) throw new AgentException("Protection is not paused");
                return r with { Title = "Resume protection" };
            case AgentAction.UseProxy:
                var proxy = d.Proxies.FirstOrDefault(x => x.Id == Id(a["proxy_id"])) ?? throw new AgentException("Unknown proxy_id");
                if (!proxy.IsEnabled) throw new AgentException("That proxy is turned off");
                return r with { ProxyId = proxy.Id, Title = $"Use the proxy “{proxy.Name}”" };
            case AgentAction.UseVpn:
                return r with { SubscriptionId = Vpn().Id, Title = $"Use the VPN “{Vpn().Name}”" };
            default:
                var s = Vpn();
                var server = a["server_id"]?.Str ?? "automatic";
                var known = s.SupportedServers.FirstOrDefault(x => x.Id == server);
                if (server is not ("automatic" or "cleanest") && known is null) throw new AgentException("Unknown or unsupported server_id");
                return r with { SubscriptionId = s.Id, ServerId = server, Title = $"{s.Name}: use " + server switch { "automatic" => "the fastest server", "cleanest" => "the cleanest server", _ => $"the server “{known!.Name}”" } };
        }
    }

    // MARK: rule edits

    internal static string EditRules(string name, JsonValue a, RoutingSettings r)
    {
        RuleSet FindSet() => r.RuleSets.FirstOrDefault(s => s.Id == Id(a["rule_set_id"])) ?? throw new AgentException("Unknown rule_set_id");
        (RuleSet, int) FindRule()
        {
            foreach (var s in r.RuleSets)
                if (s.Rules.FindIndex(x => x.Id == Id(a["rule_id"])) is >= 0 and var i) return (s, i);
            throw new AgentException("Unknown rule_id");
        }
        RouteTarget Route(JsonValue? v) => Words.Parse<RouteTarget>(v?.Str) ?? throw new AgentException("route: proxy, vpn, direct or block");
        int? Position(int count) => a["position"]?.Int is { } p ? Math.Clamp(p, 1, count) - 1 : null;

        switch (name)
        {
            case "set_default_route":
                var t = Route(a["route"]);
                if (t == RouteTarget.Block) throw new AgentException("The default route cannot be block");
                r.DefaultRoute = t;
                return $"Default route → {t.Word()}";
            case "set_routing_options":
                var parts = new List<string>();
                if (a["local_network_direct"]?.Bool is { } local) { r.LocalNetworkDirect = local; parts.Add($"local network direct {(local ? "on" : "off")}"); }
                if (a["block_quic"]?.Bool is { } quic) { r.BlockQuic = quic; parts.Add($"block QUIC {(quic ? "on" : "off")}"); }
                if (parts.Count == 0) throw new AgentException("Give local_network_direct and/or block_quic");
                var text = string.Join(", ", parts);
                return char.ToUpperInvariant(text[0]) + text[1..];
            case "create_rule_set":
            {
                if (a["name"]?.Str?.Trim() is not { Length: > 0 } n) throw new AgentException("name is required");
                var created = new RuleSet { Name = n, IsEnabled = a["enabled"]?.Bool ?? true };
                var at = Position(r.RuleSets.Count + 1) ?? 0;
                r.RuleSets.Insert(at, created);
                return $"Created rule set “{n}” (id {created.Id}) at position {at + 1}";
            }
            case "update_rule_set":
            {
                var s = FindSet();
                if (a["name"]?.Str is { Length: > 0 } n) s.Name = n;
                if (a["enabled"]?.Bool is { } on) s.IsEnabled = on;
                if (s.Remote is not null && a["route"] is { } route) s.Remote.Route = Route(route);
                if (Position(r.RuleSets.Count) is { } at) { r.RuleSets.Remove(s); r.RuleSets.Insert(at, s); }
                return $"Updated rule set “{s.Name}”";
            }
            case "delete_rule_set":
            {
                var s = FindSet();
                r.RuleSets.Remove(s);
                return $"Deleted rule set “{s.Name}”";
            }
            case "add_rule":
            {
                var s = FindSet();
                if (!s.IsOwn) throw new AgentException("Rules can be added only to the user's own rule sets, not to presets");
                var rule = MakeRule(a, null, Route);
                s.Rules.Insert(Position(s.Rules.Count + 1) ?? s.Rules.Count, rule);
                return $"Added rule “{rule.Name}” (id {rule.Id}) to “{s.Name}”";
            }
            case "update_rule":
            {
                var (s, i) = FindRule();
                s.Rules[i] = MakeRule(a, s.Rules[i], Route);
                return $"Updated rule “{s.Rules[i].Name}”";
            }
            case "delete_rule":
            {
                var (s, i) = FindRule();
                var gone = s.Rules[i].Name;
                s.Rules.RemoveAt(i);
                return $"Deleted rule “{gone}”";
            }
            case "move_rule":
            {
                var (s, i) = FindRule();
                var target = a["rule_set_id"] is null ? s : FindSet();
                if (!target.IsOwn) throw new AgentException("Rules can move only into the user's own rule sets");
                var rule = s.Rules[i];
                s.Rules.RemoveAt(i);
                var at = Position(target.Rules.Count + 1) ?? target.Rules.Count;
                target.Rules.Insert(at, rule);
                return $"Moved rule “{rule.Name}” to “{target.Name}” position {at + 1}";
            }
            default: throw new AgentException($"No tool named {name}");
        }
    }

    static Rule MakeRule(JsonValue a, Rule? old, Func<JsonValue?, RouteTarget> route)
    {
        var kind = a["match"]?.Str is { } m ? Words.Parse<MatchKind>(m) ?? throw new AgentException("match: app, website, ip or port")
            : old?.Kind ?? throw new AgentException("match is required");
        var values = a["values"]?.Items is null ? old?.Values ?? [] : a["values"]!.StringItems.Select(v => v.Trim()).Where(v => v.Length > 0).ToList();
        if (values.Count == 0) throw new AgentException("values must list at least one item");
        // Also when only `match` changes: the old values may not fit the new kind.
        if (values.Where(v => !RuleValidation.IsValid(v, kind)).ToList() is { Count: > 0 } bad) throw new AgentException($"Not valid for match {kind.Word()}: {string.Join(", ", bad)}");
        var sites = a["only_sites"]?.Items is null ? old?.Sites ?? [] : a["only_sites"]!.StringItems.Where(v => v.Length > 0).ToList();
        if (sites.Where(v => !RuleValidation.IsValid(v, MatchKind.Website)).ToList() is { Count: > 0 } wrong) throw new AgentException($"only_sites must be domains or geosite:/geoip: names: {string.Join(", ", wrong)}");
        if (a["route"] is null && old is null) throw new AgentException("route is required");
        return new()
        {
            Id = old?.Id ?? Guid.NewGuid(), Kind = kind, Values = values, Sites = sites,
            Route = a["route"] is { } to ? route(to) : old!.Route,
            Name = a["name"]?.Str is { Length: > 0 } n ? n : old?.Name is { Length: > 0 } was ? was : string.Join(", ", values.Take(2).Select(AppTarget.Label)),
            IsEnabled = a["enabled"]?.Bool ?? old?.IsEnabled ?? true,
        };
    }

    // MARK: what an agent reads (the structure carries no secrets)

    static JsonValue OrNull(int? n) => n is { } v ? v : JsonValue.Null;
    static JsonValue OrNull(string? s) => s is null ? JsonValue.Null : s;
    static Guid? Id(JsonValue? v) => Guid.TryParse(v?.Str, out var id) ? id : null;

    JsonValue Status()
    {
        var s = host.AgentStatus();
        var d = host.AgentData;
        return JsonValue.Obj(
            ("status", s.Status), ("title", s.Title), ("subtitle", s.Subtitle), ("mode", d.Mode.Word()),
            ("paused", d.Pause switch
            {
                null => JsonValue.Null, { Kind: PauseKind.Until, Until: { } until } => Time(until),
                { Kind: PauseKind.UntilRestart } => "until restart", _ => "until the user resumes",
            }),
            ("service_installed", s.ServiceInstalled), ("service_running", s.ServiceRunning), ("leak_protection_on", s.LeakProtectionOn),
            ("issues", JsonValue.Arr(s.Issues.Select(i => JsonValue.Obj(("title", i.Title), ("message", i.Message))))),
            ("active_proxy", d.ActiveProxy is { } p ? JsonValue.Obj(("id", p.Id.ToString()), ("name", p.Name)) : JsonValue.Null),
            ("active_vpn", d.ActiveVpn is { } v ? JsonValue.Obj(("id", v.Id.ToString()), ("name", v.Name),
                ("server", OrNull(v.Servers.FirstOrDefault(x => x.Id == host.AgentCurrentServer())?.Name))) : JsonValue.Null),
            ("default_route", d.Routing.DefaultRoute.Word()), ("agent_permission", PermissionWord), ("agent_can_change_protection", false),
            ("change_request", host.AgentChangeRequest is { } c ? JsonValue.Obj(c.Json) : JsonValue.Null),
            ("app_version", s.AppVersion), ("sandbox", s.Sandbox));
    }

    JsonValue Connections(AppData d)
    {
        var current = host.AgentCurrentServer();
        return JsonValue.Obj(
            ("proxies", JsonValue.Arr(d.Proxies.Select(p => JsonValue.Obj(
                ("id", p.Id.ToString()), ("name", p.Name), ("type", p.Scheme.Title()), ("country", OrNull(p.Country)),
                // The address, user and password stay in Bubble Zip.
                ("address", "‹hidden›"), ("has_credentials", p.Username is not null || p.HasPassword),
                ("enabled", p.IsEnabled), ("active", p.Id == d.ActiveProxyId), ("latency_ms", OrNull(host.AgentLatency(p.Id.ToString()))))))),
            ("vpn_subscriptions", JsonValue.Arr(d.Subscriptions.Select(s => JsonValue.Obj(
                ("id", s.Id.ToString()), ("name", s.Name), ("kind", s.Kind.Word()), ("link", "‹hidden›"), ("enabled", s.IsEnabled), ("active", s.Id == d.ActiveVpnId),
                ("selection", s.SelectedServer ?? (s.PrefersCleanest ? "cleanest" : "automatic")),
                ("current_server", OrNull(s.Id == d.ActiveVpnId ? current : null)),
                ("update_every", s.UpdateInterval.Title()), ("last_updated", s.LastUpdated is { } at ? Time(at) : JsonValue.Null),
                ("servers", JsonValue.Arr(s.Servers.Select(v => JsonValue.Obj(
                    ("id", v.Id), ("name", v.Name), ("supported", v.IsSupported), ("unsupported_reason", OrNull(v.UnsupportedReason)), ("latency_ms", OrNull(host.AgentLatency(v.Id))))))))))),
            ("local_proxy", $"127.0.0.1:{KitExporter.MixedPort} (HTTP and SOCKS5, this PC only)"),
            ("note", "Adding or editing connections needs secrets, so only the user can do it in the Bubble Zip window."));
    }

    static JsonValue Rules(AppData d) => JsonValue.Obj(
        ("mode", d.Mode.Word()), ("default_route", d.Routing.DefaultRoute.Word()),
        ("local_network_direct", d.Routing.LocalNetworkDirect), ("block_quic", d.Routing.BlockQuic),
        ("routes", JsonValue.Obj(("proxy", d.ActiveProxy?.Name ?? "none"), ("vpn", d.ActiveVpn?.Name ?? "none"), ("direct", "no proxy"), ("block", "connection refused"))),
        ("rule_sets", JsonValue.Arr(d.Routing.RuleSets.Select((s, i) => JsonValue.Obj(
            ("id", s.Id.ToString()), ("position", i + 1), ("name", s.Name), ("enabled", s.IsEnabled), ("kind", s.IsOwn ? "own" : "preset"),
            ("preset", s.Remote is { } r ? JsonValue.Obj(("databases", JsonValue.Strings(r.Tags)), ("source", r.SourceName), ("route", r.Route.Word())) : null),
            ("rules", s.Remote is not null ? null : JsonValue.Arr(s.Rules.Select((rule, j) => JsonValue.Obj(
                ("id", rule.Id.ToString()), ("position", j + 1), ("name", rule.Name), ("match", rule.Kind.Word()), ("values", JsonValue.Strings(rule.Values)),
                ("only_sites", JsonValue.Strings(rule.Sites)), ("route", rule.Route.Word()), ("enabled", rule.IsEnabled))))))))));

    async Task<JsonValue> Live(JsonValue a, AppData d)
    {
        IEnumerable<LiveConnection> all = await host.AgentLiveConnections();
        if (a["process"]?.Str is { Length: > 0 } p) all = all.Where(c => c.Process.Contains(p, StringComparison.OrdinalIgnoreCase));
        if (a["host"]?.Str is { Length: > 0 } h) all = all.Where(c => c.Host.Contains(h, StringComparison.OrdinalIgnoreCase));
        var list = all.OrderByDescending(c => c.Upload + c.Download).ToList();
        return JsonValue.Obj(
            ("count", list.Count),
            ("connections", JsonValue.Arr(list.Take(Math.Clamp(a["limit"]?.Int ?? 100, 1, 500)).Select(c => JsonValue.Obj(
                ("process", c.Process), ("process_path", OrNull(c.ProcessPath)), ("host", c.Host), ("ip", OrNull(c.DestinationIp)), ("port", c.Port), ("network", c.Network),
                ("matched_rule", c.Rule), ("route", RouteName(c.Chain.FirstOrDefault() ?? "direct", d)), ("via", c.Chain.LastOrDefault() ?? "direct"), ("bytes", c.Upload + c.Download))))),
            ("note", "Traffic sent to the local proxy 127.0.0.1:1088 has no process name; only domain and IP rules apply to it."));
    }

    static string RouteName(string route, AppData d) => route switch
    {
        KitExporter.ProxyTag or "proxy" => $"proxy ({d.ActiveProxy?.Name ?? "none"})",
        KitExporter.VpnTag or KitExporter.VpnFastestTag or "vpn" => $"vpn ({d.ActiveVpn?.Name ?? "none"})",
        _ => route.StartsWith("vless-", StringComparison.Ordinal) ? $"vpn ({d.ActiveVpn?.Name ?? "none"})" : route,
    };
}
