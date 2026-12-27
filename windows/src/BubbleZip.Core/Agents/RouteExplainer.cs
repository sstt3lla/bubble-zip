using System.Globalization;
using System.Text.RegularExpressions;

namespace BubbleZip.Core;

/// <summary>
/// Answers "where would this connection go?" from the app's own rules, the way sing-box checks them: fixed
/// rules first, then the rule sets from top to bottom, then the default route. Rule databases (geosite /
/// geoip) cannot be read here, so a rule that depends on one is reported as "possible".
/// </summary>
public sealed class RouteExplainer(AppData data)
{
    public sealed record Query(string? Process = null, string? Domain = null, string? Ip = null, int? Port = null);
    public sealed record Step(string RuleSet, string Rule, RouteTarget Route, string Why);
    /// <summary>Possible holds the rules before the decision that match only if a database contains the target.</summary>
    public sealed record Result(RouteTarget Route, string DecidedBy, List<Step> Possible);

    static readonly string[] Private = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "127.0.0.0/8", "100.64.0.0/10", "fe80::/10", "fc00::/7", "::1/128"];
    public static bool IsPrivate(string ip) => Private.Any(net => Contains(net, ip));

    public Result Explain(Query q)
    {
        if (q.Ip is { } ip && IsPrivate(ip) && data.Routing.LocalNetworkDirect) return new(RouteTarget.Direct, "Local network goes direct", []);
        bool Paused(RouteTarget route) => route == RouteTarget.Proxy && data.Pause is not null;
        switch (data.Mode)
        {
            case RoutingMode.Proxy when data.Pause is not null: return new(RouteTarget.Block, "Proxy traffic is paused", []);
            case RoutingMode.Proxy: return new(RouteTarget.Proxy, "Proxy mode: everything goes through the active proxy", []);
            case RoutingMode.Vpn: return new(RouteTarget.Vpn, "VPN mode: everything goes through the active VPN", []);
            case RoutingMode.Off: return new(RouteTarget.Direct, "Protection is off: apps connect directly", []);
        }
        var possible = new List<Step>();
        foreach (var group in data.Routing.RuleSets.Where(s => s.IsEnabled))
        {
            if (group.Remote is { } remote)
            {
                possible.Add(new(group.Name, $"preset databases {string.Join(", ", remote.Tags)}", Paused(remote.Route) ? RouteTarget.Block : remote.Route,
                    Paused(remote.Route) ? "proxy paused if the target is in these databases" : "matches if the target is in these databases"));
                continue;
            }
            foreach (var rule in group.Rules.Where(r => r.IsEnabled))
            {
                var (hit, why) = Match(rule, q);
                var missing = data.Routing.MissingAppRoute(group, rule, data.ActiveProxy is not null, data.ActiveVpn?.SupportedServers.Count > 0);
                var route = missing || Paused(rule.Route) ? RouteTarget.Block : rule.Route;
                if (missing) why += ", connection unavailable";
                else if (Paused(rule.Route)) why += ", proxy paused";
                if (hit == true) return new(route, $"{group.Name} → {rule.Name} ({why})", possible);
                if (hit is null) possible.Add(new(group.Name, rule.Name, route, why));
            }
        }
        if (Paused(data.Routing.DefaultRoute)) return new(RouteTarget.Block, "No rule matched: the default proxy is paused", possible);
        return new(data.Routing.DefaultRoute, "No rule matched: the default route", possible);
    }

    static bool IsProgram(string program, string value)
    {
        var pattern = KitExporter.ProgramPattern(value);
        return Regex.IsMatch(program, pattern) || Regex.IsMatch(program + ".exe", pattern);
    }

    /// <summary>sing-box: destination items (domains, IPs, databases) are OR-ed; the process and the port, when
    /// present, must match as well (AND). Null means "maybe".</summary>
    internal static (bool? Hit, string Why) Match(Rule rule, Query q)
    {
        var targets = rule.Kind switch { MatchKind.App => rule.Sites, MatchKind.Port => [], _ => [.. rule.Values, .. rule.Sites] };
        var reasons = new List<string>();
        if (rule.Kind == MatchKind.App)
        {
            if (q.Process is not { } p || !rule.Values.Any(v => IsProgram(p, v))) return (false, "");
            reasons.Add($"process {p}");
        }
        if (rule.Kind == MatchKind.Port)
        {
            if (q.Port is not { } port || !rule.Values.Contains(port.ToString(CultureInfo.InvariantCulture))) return (false, "");
            reasons.Add($"port {port}");
        }
        if (targets.Count == 0) return (reasons.Count > 0, string.Join(", ", reasons));
        var databases = new List<string>();
        string? hit = null;
        foreach (var v in targets.Select(v => v.ToLowerInvariant()))
        {
            if (v.StartsWith("geosite:", StringComparison.Ordinal) || v.StartsWith("geoip:", StringComparison.Ordinal)) { databases.Add(v); continue; }
            if (RuleValidation.IsValid(v, MatchKind.Ip))
            {
                if (q.Ip is { } ip && Contains(v, ip)) { hit = $"address {ip} in {v}"; break; }
            }
            else if (q.Domain?.ToLowerInvariant() is { } d)
            {
                var s = v.Trim('*', '.');
                if (d == s || d.EndsWith("." + s, StringComparison.Ordinal)) { hit = $"domain {d} under {s}"; break; }
            }
        }
        if (hit is not null) return (true, string.Join(", ", reasons.Append(hit)));
        if (databases.Count == 0) return (false, "");
        return (null, $"if the target is in {string.Join(", ", databases)}" + (reasons.Count == 0 ? "" : $" and {string.Join(", ", reasons)}"));
    }

    /// <summary>A bare address is a /32 or /128.</summary>
    public static bool Contains(string cidr, string ip)
    {
        var parts = cidr.Split('/');
        if (RuleValidation.ParseIp(parts[0]) is not { } network || RuleValidation.ParseIp(ip) is not { } address || network.AddressFamily != address.AddressFamily) return false;
        byte[] a = network.GetAddressBytes(), b = address.GetAddressBytes();
        var left = parts.Length > 1 && int.TryParse(parts[1], out var bits) ? bits : a.Length * 8;
        for (var i = 0; i < a.Length && left > 0; i++, left -= 8)
        {
            var mask = left >= 8 ? 0xFF : 0xFF << (8 - left) & 0xFF;
            if ((a[i] & mask) != (b[i] & mask)) return false;
        }
        return true;
    }
}
