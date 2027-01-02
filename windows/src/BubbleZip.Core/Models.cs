using System.Net;
using System.Net.Sockets;
using System.Text.Json.Serialization;

namespace BubbleZip.Core;

// Mirrors app/Sources/BubbleZipCore/Models.swift: the same fields and the same rules.

/// <summary>Off = protection off; Split = rules decide; Proxy = everything through the active proxy;
/// Vpn = everything through the active VPN server.</summary>
public enum RoutingMode { Off, Split, Proxy, Vpn }

public enum StatusKind { Connected, Connecting, Paused, NoConnection, Off, NotInstalled }

/// <summary>What the user sees on Home and in the tray.</summary>
public sealed record ProtectionStatus(StatusKind Kind, RoutingMode Mode = RoutingMode.Off, PauseState? Pause = null, string Reason = "")
{
    public static ProtectionStatus Connected(RoutingMode m) => new(StatusKind.Connected, m);
    public static readonly ProtectionStatus Connecting = new(StatusKind.Connecting);
    public static readonly ProtectionStatus Off = new(StatusKind.Off);
    public static readonly ProtectionStatus NotInstalled = new(StatusKind.NotInstalled);
    public static ProtectionStatus Paused(PauseState p) => new(StatusKind.Paused, Pause: p);
    public static ProtectionStatus NoConnection(string reason) => new(StatusKind.NoConnection, Reason: reason);

    public string TagTitle => Kind switch
    {
        StatusKind.Connected => L("Connected"),
        StatusKind.Connecting => L("Connecting"),
        StatusKind.Paused => L("Paused"),
        StatusKind.NoConnection => L("Error"),
        StatusKind.Off => L("Not Connected"),
        _ => L("Not Installed")
    };
}

public enum PauseDuration { Minutes15, Hour1, UntilRestart, UntilResume }

public enum PauseKind { Until, UntilRestart, Indefinite }

/// <summary>Until = resume at a moment; UntilRestart = at the next start of Windows (its boot session is kept).</summary>
public sealed record PauseState(PauseKind Kind, DateTimeOffset? Until = null, string? BootSession = null);

public enum ProxyScheme { Socks5, Http }

public sealed class ProxyConnection
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public ProxyScheme Scheme { get; set; } = ProxyScheme.Socks5;
    public string Host { get; set; } = "";
    public int Port { get; set; }
    public string? Username { get; set; }
    /// <summary>The password lives in the secret store under <see cref="SecretKey"/>.</summary>
    public bool HasPassword { get; set; }
    public string? Country { get; set; }
    public bool IsEnabled { get; set; } = true;

    [JsonIgnore] public string SecretKey => $"proxy-{Id}";
    /// <summary>Host with the third octet masked when it is an IPv4 address (185.143.xxx.12).</summary>
    [JsonIgnore]
    public string MaskedHost => Host.Split('.') is [var a, var b, var c, var d] && new[] { a, b, c, d }.All(p => int.TryParse(p, out _))
        ? $"{a}.{b}.xxx.{d}" : Host;
}

public sealed class VpnServer
{
    /// <summary>Stable tag in the sing-box config (`vless-3-netherlands-2`).</summary>
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public bool IsSupported { get; set; } = true;
    /// <summary>Why the engine cannot use it (for example the quic transport).</summary>
    public string? UnsupportedReason { get; set; }
    /// <summary>The provider told not to check who answers.</summary>
    public bool IsUnverified { get; set; }
}

public enum UpdateInterval { Hour1, Hours6, Day1, Manual }
public enum SubscriptionKind { Subscription, Single }

public sealed class VpnSubscription
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public SubscriptionKind Kind { get; set; }
    public List<VpnServer> Servers { get; set; } = [];
    /// <summary>The pinned server; null is automatic.</summary>
    public string? SelectedServer { get; set; }
    public UpdateInterval UpdateInterval { get; set; } = UpdateInterval.Hour1;
    public DateTimeOffset? LastUpdated { get; set; }
    public bool IsEnabled { get; set; } = true;
    /// <summary>Names of servers left out of Auto. Names, because the ids change when the subscription updates.</summary>
    public List<string> AutoExcluded { get; set; } = [];
    // Only same-name siblings need IDs. ReplaceServers remaps these on refresh.
    public List<string> AutoExcludedIds { get; set; } = [];
    /// <summary>Auto goes by the IP score, not the speed.</summary>
    public bool PrefersCleanest { get; set; }

    /// <summary>Subscription URL (or the single link) in the secret store.</summary>
    [JsonIgnore] public string UrlSecretKey => $"sub-url-{Id}";
    /// <summary>The parsed sing-box outbounds (they hold uuids and keys) in the secret store.</summary>
    [JsonIgnore] public string OutboundsSecretKey => $"sub-outbounds-{Id}";

    [JsonIgnore] public bool IsAutomaticSelection => SelectedServer is null;
    [JsonIgnore] public List<VpnServer> SupportedServers => Servers.Where(s => s.IsSupported).ToList();
    [JsonIgnore] public List<VpnServer> UnsupportedServers => Servers.Where(s => !s.IsSupported).ToList();

    /// <summary>Servers Auto may use. Never empty while there are supported servers: if an update
    /// removes the last allowed one, all of them count again.</summary>
    [JsonIgnore]
    public List<VpnServer> AutomaticServers
    {
        get
        {
            var supported = SupportedServers;
            if (AutoExcluded.Count == 0 && AutoExcludedIds.Count == 0) return supported;
            var names = AutoExcluded.ToHashSet();
            var ids = AutoExcludedIds.ToHashSet();
            var allowed = supported.Where(s => !names.Contains(s.Name) && !ids.Contains(s.Id)).ToList();
            return allowed.Count == 0 ? supported : allowed;
        }
    }
    [JsonIgnore] public bool ChoosesCleanest => IsAutomaticSelection && PrefersCleanest;
    public bool IsAutomatic(VpnServer server) => AutomaticServers.Any(s => s.Id == server.Id);

    /// <summary>Auto does not take a server that nobody checks, while there are others. The user can allow it.</summary>
    public void KeepUnverifiedOutOfAuto(IEnumerable<VpnServer> fresh)
    {
        if (SupportedServers.All(s => s.IsUnverified)) return;
        foreach (var s in fresh.Where(s => s.IsUnverified).ToList()) SetAutomatic(false, s);
    }

    /// <summary>Takes a new server list. Ids hold the place in the list, so after an update the same id can be
    /// another server: the pinned one is found again by its name, or by its settings when it was renamed.
    /// If it is gone, the choice becomes automatic. Returns old id → new id of the servers that stayed.</summary>
    public Dictionary<string, string> ReplaceServers(List<VpnServer> fresh, IReadOnlyDictionary<string, JsonValue> outbounds,
        IReadOnlyDictionary<string, JsonValue> oldOutbounds)
    {
        var moved = new Dictionary<string, string>();
        var free = new List<VpnServer>(fresh);
        void Take(VpnServer old, Func<VpnServer, bool> fits)
        {
            if (moved.ContainsKey(old.Id) || free.FindIndex(s => fits(s)) is not (>= 0 and var i)) return;
            moved[old.Id] = free[i].Id;
            free.RemoveAt(i);
        }
        bool Same(VpnServer a, VpnServer b) =>
            oldOutbounds.TryGetValue(a.Id, out var x) && outbounds.TryGetValue(b.Id, out var y) && x == y;
        // The surest match first, so servers with equal names are not mixed up.
        foreach (var old in Servers) Take(old, s => s.Name == old.Name && Same(old, s));
        foreach (var old in Servers) Take(old, s => s.Name == old.Name);
        foreach (var old in Servers) Take(old, s => Same(old, s));
        if (SelectedServer is { } pinned)
            SelectedServer = moved.TryGetValue(pinned, out var id) && fresh.Any(s => s.Id == id && s.IsSupported) ? id : null;
        AutoExcludedIds = AutoExcludedIds.Where(moved.ContainsKey).Select(id => moved[id]).ToList();
        Servers = fresh;
        return moved;
    }

    /// <summary>False when nothing changed: the last automatic server cannot be excluded.</summary>
    public bool SetAutomatic(bool allowed, VpnServer server)
    {
        var supported = SupportedServers;
        var pool = AutomaticServers;
        if (!supported.Any(s => s.Id == server.Id && s.Name == server.Name) ||
            (!allowed && !pool.Any(s => s.Id != server.Id))) return false;
        // A refresh may have left every surviving server excluded. Start from
        // the pool actually shown, preserving exclusions for absent servers.
        if (pool.Count == supported.Count)
        {
            AutoExcluded.RemoveAll(n => supported.Any(s => s.Name == n));
            AutoExcludedIds.RemoveAll(id => supported.Any(s => s.Id == id));
        }
        var siblings = supported.Where(s => s.Name == server.Name && s.Id != server.Id).ToList();
        if (AutoExcluded.Remove(server.Name))
            foreach (var other in siblings)
                if (!AutoExcludedIds.Contains(other.Id)) AutoExcludedIds.Add(other.Id);
        AutoExcludedIds.RemoveAll(id => id == server.Id);
        if (!allowed)
        {
            if (siblings.Count == 0) AutoExcluded.Add(server.Name);
            else AutoExcludedIds.Add(server.Id);
        }
        return true;
    }
}

public enum RouteTarget { Proxy, Vpn, Direct, Block }
public enum MatchKind { App, Website, Ip, Port }

public sealed class Rule
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public MatchKind Kind { get; set; }
    /// <summary>App names, domains (or `geosite:name`), IP ranges (or `geoip:name`) or ports.</summary>
    public List<string> Values { get; set; } = [];
    /// <summary>Optional AND filter: only these websites (domains or `geosite:` / `geoip:` sets).</summary>
    public List<string> Sites { get; set; } = [];
    public RouteTarget Route { get; set; }
    public bool IsEnabled { get; set; } = true;

    [JsonIgnore] public bool IsSingleAppRoute => IsEnabled && Kind == MatchKind.App &&
        Sites.Count == 0 && Values.Count == 1 && Route != RouteTarget.Block;
}

public sealed class RemotePreset
{
    /// <summary>Rule-set tags, for example `geosite-category-ru`.</summary>
    public List<string> Tags { get; set; } = [];
    /// <summary>Where it comes from, shown in the row (`sing-geosite`, `runetfreedom`).</summary>
    public string SourceName { get; set; } = "";
    public RouteTarget Route { get; set; }
}

public sealed class RuleSet
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public bool IsEnabled { get; set; } = true;
    public List<Rule> Rules { get; set; } = [];
    /// <summary>Present for presets downloaded from GitHub; null for the user's own presets.</summary>
    public RemotePreset? Remote { get; set; }
    public DateTimeOffset? LastUpdated { get; set; }
    [JsonIgnore] public bool IsOwn => Remote is null;
}

public sealed class RoutingSettings
{
    public RouteTarget DefaultRoute { get; set; } = RouteTarget.Proxy;
    public bool LocalNetworkDirect { get; set; } = true;
    public bool BlockQuic { get; set; } = true;
    public List<RuleSet> RuleSets { get; set; } = [];
    // Points to an ordinary, visible preset. No separate routing order.
    public Guid? AppRouteSetId { get; set; }
    [JsonIgnore] public RuleSet? AppRouteSet => RuleSets.FirstOrDefault(s => s.Id == AppRouteSetId && s.IsOwn);

    internal bool MissingAppRoute(RuleSet set, Rule rule, bool hasProxy, bool hasVpn) =>
        set.Id == AppRouteSetId && rule.Kind == MatchKind.App &&
        ((rule.Route == RouteTarget.Proxy && !hasProxy) || (rule.Route == RouteTarget.Vpn && !hasVpn));

    public void RouteApps(IEnumerable<AppTarget> apps, RouteTarget route, string presetName)
    {
        if (AppRouteSet is { IsEnabled: false }) return;
        foreach (var app in apps)
        {
            var set = AppRouteSet;
            if (set is null)
            {
                set = new RuleSet { Name = presetName };
                AppRouteSetId = set.Id;
                RuleSets.Insert(0, set);
            }
            var values = app.RuleValues;
            var rule = set.Rules.FirstOrDefault(r => r.Kind == MatchKind.App && r.Sites.Count == 0 &&
                r.Values.SequenceEqual(values, StringComparer.OrdinalIgnoreCase));
            if (rule is null)
                set.Rules.Insert(0, new Rule { Kind = MatchKind.App, Name = app.Name, Values = [.. values], Route = route });
            else { rule.Route = route; rule.IsEnabled = true; }
        }
    }

    public bool PresetsAutoUpdate { get; set; } = true;
}

/// <summary>What AI agents may do through MCP.</summary>
public enum AgentPermission { ReadOnly, Rules }

public static class AgentPermissionExtensions
{
    public static string Title(this AgentPermission permission) => permission switch
    {
        AgentPermission.ReadOnly => L("Only look"),
        _ => L("Edit rules"),
    };
}

public sealed class AppSettings
{
    public bool OpenAtLogin { get; set; } = true;
    public bool ShowInTray { get; set; } = true;
    public PauseDuration DefaultPause { get; set; } = PauseDuration.Minutes15;
    public bool NotifyConnectionProblems { get; set; } = true;
    public bool NotifyNewServers { get; set; } = true;
    public bool NotifyLeakProtection { get; set; } = true;
    public string? SkippedVersion { get; set; }
    public DateTimeOffset? LastUpdateCheck { get; set; }
    /// <summary>The version that ran last, to say once that the app was updated.</summary>
    public string? LastRunVersion { get; set; }
    public bool AgentsAllowed { get; set; } = true;
    public AgentPermission AgentPermission { get; set; } = AgentPermission.Rules;
    /// <summary>The script install was taken over (its proxy imported, its tasks and wall removed).</summary>
    public bool KitTakenOver { get; set; }
    /// <summary>Notes the user closed (compatibility, proxy score), by id.</summary>
    public List<string> DismissedNotes { get; set; } = [];
    /// <summary>A random id of this install, sent to subscription providers as `x-hwid`. Not derived from the hardware.</summary>
    public string? SubscriptionDeviceId { get; set; }
    /// <summary>The language the user chose; null follows Windows.</summary>
    public AppLanguage? Language { get; set; }
    /// <summary>Light or dark; null follows Windows.</summary>
    public string? Theme { get; set; }
}

public sealed class AppData
{
    public const int CurrentVersion = 1;
    public int Version { get; set; } = CurrentVersion;
    public bool SetupCompleted { get; set; }
    public RoutingMode Mode { get; set; } = RoutingMode.Off;
    /// <summary>The mode to return to when protection is turned back on.</summary>
    public RoutingMode LastActiveMode { get; set; } = RoutingMode.Split;
    public PauseState? Pause { get; set; }
    public List<ProxyConnection> Proxies { get; set; } = [];
    public List<VpnSubscription> Subscriptions { get; set; } = [];
    public Guid? ActiveProxyId { get; set; }
    public Guid? ActiveVpnId { get; set; }
    public RoutingSettings Routing { get; set; } = new();
    public AppSettings Settings { get; set; } = new();

    [JsonIgnore] public ProxyConnection? ActiveProxy => Proxies.FirstOrDefault(p => p.Id == ActiveProxyId && p.IsEnabled);
    [JsonIgnore] public VpnSubscription? ActiveVpn => Subscriptions.FirstOrDefault(s => s.Id == ActiveVpnId && s.IsEnabled);
}

public static class ModelText
{
    public static string Title(this RoutingMode m) => m switch
    {
        RoutingMode.Off => L("Off"),
        RoutingMode.Split => L("Split"),
        RoutingMode.Proxy => L("Proxy"),
        _ => "VPN"
    };
    public static string Title(this PauseDuration d) => d switch
    {
        PauseDuration.Minutes15 => L("15 Minutes"),
        PauseDuration.Hour1 => L("1 Hour"),
        PauseDuration.UntilRestart => L("Until Restart"),
        _ => L("Until I Resume")
    };
    public static string MenuTitle(this PauseDuration d) => d switch
    {
        PauseDuration.Minutes15 => L("For 15 Minutes"),
        PauseDuration.Hour1 => L("For 1 Hour"),
        _ => d.Title()
    };
    public static TimeSpan? Interval(this PauseDuration d) => d switch
    {
        PauseDuration.Minutes15 => TimeSpan.FromMinutes(15),
        PauseDuration.Hour1 => TimeSpan.FromHours(1),
        _ => null
    };
    public static string Title(this ProxyScheme s) => s == ProxyScheme.Socks5 ? "SOCKS5" : "HTTP";
    public static string Title(this UpdateInterval i) => i switch
    {
        UpdateInterval.Hour1 => L("1 Hour"),
        UpdateInterval.Hours6 => L("6 Hours"),
        UpdateInterval.Day1 => L("1 Day"),
        _ => L("Manually")
    };
    public static TimeSpan? Interval(this UpdateInterval i) => i switch
    {
        UpdateInterval.Hour1 => TimeSpan.FromHours(1),
        UpdateInterval.Hours6 => TimeSpan.FromHours(6),
        UpdateInterval.Day1 => TimeSpan.FromDays(1),
        _ => null
    };
    public static string Title(this MatchKind k) => k switch
    {
        MatchKind.App => L("App"),
        MatchKind.Website => L("Website"),
        MatchKind.Ip => "IP",
        _ => L("Port")
    };
}
