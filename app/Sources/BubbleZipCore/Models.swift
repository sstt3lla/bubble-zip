import Foundation

// MARK: - Routing mode and status

/// Off = protection off; Split = rules decide; Proxy = everything through the
/// active proxy; VPN = everything through the active VPN server (PLAN.md §2).
public enum RoutingMode: String, Codable, CaseIterable, Sendable {
    case off, split, proxy, vpn

    /// Split was called Mixed up to 2.7.3: saved settings and agents may still use that word.
    public init?(name: String) {
        self.init(rawValue: name == "mixed" ? "split" : name)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer(), name = try c.decode(String.self)
        guard let mode = Self(name: name) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unknown mode \(name)")
        }
        self = mode
    }

    public var title: String {
        switch self {
        case .off: L("Off")
        case .split: L("Split")
        case .proxy: L("Proxy")
        case .vpn: "VPN"
        }
    }
}

/// What the user sees on Home and in the menu bar.
public enum ProtectionStatus: Equatable, Sendable {
    case connected(RoutingMode)
    case connecting
    case paused(until: PauseState)
    case noConnection(reason: String)
    case off
    case notInstalled

    public var tagTitle: String {
        switch self {
        case .connected: L("Connected")
        case .connecting: L("Connecting")
        case .paused: L("Paused")
        case .noConnection: L("Error")
        case .off: L("Not Connected")
        case .notInstalled: L("Not Installed")
        }
    }
}

// MARK: - Pause

public enum PauseDuration: String, Codable, CaseIterable, Sendable {
    case minutes15, hour1, untilRestart, untilResume

    public var title: String {
        switch self {
        case .minutes15: L("15 Minutes")
        case .hour1: L("1 Hour")
        case .untilRestart: L("Until Restart")
        case .untilResume: L("Until I Resume")
        }
    }

    public var menuTitle: String {
        switch self {
        case .minutes15: L("For 15 Minutes")
        case .hour1: L("For 1 Hour")
        case .untilRestart: L("Until Restart")
        case .untilResume: L("Until I Resume")
        }
    }

    public var interval: TimeInterval? {
        switch self {
        case .minutes15: 15 * 60
        case .hour1: 60 * 60
        case .untilRestart, .untilResume: nil
        }
    }
}

public enum PauseState: Codable, Hashable, Sendable {
    /// Resume at a moment in time.
    case until(Date)
    /// Resume at the next start of the app / Mac (boot session id stored).
    case untilRestart(bootSession: String)
    case indefinite
}

// MARK: - Connections

public enum ProxyScheme: String, Codable, CaseIterable, Sendable {
    case socks5, http

    public var title: String { self == .socks5 ? "SOCKS5" : "HTTP" }
}

public struct ProxyConnection: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var scheme: ProxyScheme
    public var host: String
    public var port: Int
    public var username: String?
    /// The password lives in the secret store under `secretKey`.
    public var hasPassword: Bool
    public var country: String?
    public var isEnabled: Bool

    public init(id: UUID = UUID(), name: String, scheme: ProxyScheme = .socks5, host: String, port: Int,
                username: String? = nil, hasPassword: Bool = false, country: String? = nil, isEnabled: Bool = true) {
        self.id = id; self.name = name; self.scheme = scheme; self.host = host; self.port = port
        self.username = username; self.hasPassword = hasPassword; self.country = country; self.isEnabled = isEnabled
    }

    public var secretKey: String { "proxy-\(id.uuidString)" }

    /// Host with the last octet masked when it is an IPv4 address (185.143.xxx.12).
    public var maskedHost: String {
        let parts = host.split(separator: ".")
        if parts.count == 4, parts.allSatisfy({ Int($0) != nil }) {
            return "\(parts[0]).\(parts[1]).xxx.\(parts[3])"
        }
        return host
    }
}

public struct VPNServer: Codable, Identifiable, Hashable, Sendable {
    /// Stable tag in the sing-box config (`vless-3-netherlands-2`).
    public var id: String
    public var name: String
    public var isSupported: Bool
    /// Why sing-box cannot use it (for example the quic transport).
    public var unsupportedReason: String?
    /// The provider told not to check who answers. Optional so older saved data still loads.
    public var isUnverified: Bool?

    public init(id: String, name: String, isSupported: Bool = true, unsupportedReason: String? = nil) {
        self.id = id; self.name = name; self.isSupported = isSupported; self.unsupportedReason = unsupportedReason
    }
}

public enum ServerSelection: Codable, Hashable, Sendable {
    case automatic
    case server(String)
}

public enum UpdateInterval: String, Codable, CaseIterable, Sendable {
    case hour1, hours6, day1, manual

    public var title: String {
        switch self {
        case .hour1: L("1 Hour")
        case .hours6: L("6 Hours")
        case .day1: L("1 Day")
        case .manual: L("Manually")
        }
    }

    public var seconds: TimeInterval? {
        switch self {
        case .hour1: 3600
        case .hours6: 6 * 3600
        case .day1: 86400
        case .manual: nil
        }
    }
}

public struct VPNSubscription: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case subscription, single }

    public var id: UUID
    public var name: String
    public var kind: Kind
    public var servers: [VPNServer]
    public var selection: ServerSelection
    public var updateInterval: UpdateInterval
    public var lastUpdated: Date?
    public var isEnabled: Bool
    /// Names of servers left out of Auto. Names, because the ids
    /// change when the subscription updates. Optional so older saved data still loads.
    public var autoExcludedStored: [String]?
    /// Only same-name siblings need IDs. Replace them on subscription refresh.
    public var autoExcludedIDs: [String]?
    /// Auto goes by the IP score, not the speed. A field of its own and
    /// not a `ServerSelection` case: an older version could not read the saved data then.
    public var prefersCleanestStored: Bool?

    public init(id: UUID = UUID(), name: String, kind: Kind = .subscription, servers: [VPNServer] = [],
                selection: ServerSelection = .automatic, updateInterval: UpdateInterval = .hour1,
                lastUpdated: Date? = nil, isEnabled: Bool = true) {
        self.id = id; self.name = name; self.kind = kind; self.servers = servers; self.selection = selection
        self.updateInterval = updateInterval; self.lastUpdated = lastUpdated; self.isEnabled = isEnabled
    }

    /// Subscription URL (or the single vless link) in the secret store.
    public var urlSecretKey: String { "sub-url-\(id.uuidString)" }
    /// The parsed sing-box outbounds (they hold uuids and keys) in the secret store.
    public var outboundsSecretKey: String { "sub-outbounds-\(id.uuidString)" }

    public var supportedServers: [VPNServer] { servers.filter(\.isSupported) }
    public var unsupportedServers: [VPNServer] { servers.filter { !$0.isSupported } }

    /// Servers Auto may use. Never empty while there are supported
    /// servers: if an update removes the last allowed one, all of them count again.
    public var automaticServers: [VPNServer] {
        let supported = supportedServers
        let names = Set(autoExcludedStored ?? []), ids = Set(autoExcludedIDs ?? [])
        guard !names.isEmpty || !ids.isEmpty else { return supported }
        let allowed = supported.filter { !names.contains($0.name) && !ids.contains($0.id) }
        return allowed.isEmpty ? supported : allowed
    }

    public var choosesCleanest: Bool { selection == .automatic && prefersCleanestStored == true }

    public func isAutomatic(_ server: VPNServer) -> Bool { automaticServers.contains { $0.id == server.id } }

    /// Auto does not take a server that nobody checks, while there are others. The user can allow it.
    public mutating func keepUnverifiedOutOfAuto(_ new: [VPNServer]) {
        guard supportedServers.contains(where: { $0.isUnverified != true }) else { return }
        for s in new where s.isUnverified == true { setAutomatic(false, server: s) }
    }

    /// Takes a new server list. Ids hold the place in the list, so after an update the same
    /// id can be another server: the pinned one is found again by its name, or by its
    /// settings when it was renamed. If it is gone, the choice becomes automatic.
    /// Returns old id → new id of the servers that stayed.
    @discardableResult
    public mutating func replaceServers(_ new: [VPNServer], outbounds: [String: JSONValue],
                                        oldOutbounds: [String: JSONValue]) -> [String: String] {
        var moved: [String: String] = [:]
        var free = new
        func take(_ old: VPNServer, where fits: (VPNServer) -> Bool) {
            guard moved[old.id] == nil, let i = free.firstIndex(where: fits) else { return }
            moved[old.id] = free.remove(at: i).id
        }
        func same(_ a: VPNServer, _ b: VPNServer) -> Bool { oldOutbounds[a.id] != nil && oldOutbounds[a.id] == outbounds[b.id] }
        // The surest match first, so servers with equal names are not mixed up.
        for old in servers { take(old) { $0.name == old.name && same(old, $0) } }
        for old in servers { take(old) { $0.name == old.name } }
        for old in servers { take(old) { same(old, $0) } }
        if case .server(let id) = selection {
            let kept = moved[id].flatMap { id in new.first { $0.id == id && $0.isSupported } }
            selection = kept.map { .server($0.id) } ?? .automatic
        }
        autoExcludedIDs = autoExcludedIDs?.compactMap { moved[$0] }
        servers = new
        return moved
    }

    /// False when nothing changed: the last automatic server cannot be excluded.
    @discardableResult
    public mutating func setAutomatic(_ allowed: Bool, server: VPNServer) -> Bool {
        let supported = supportedServers, pool = automaticServers
        guard supported.contains(where: { $0.id == server.id && $0.name == server.name }),
              allowed || pool.contains(where: { $0.id != server.id }) else { return false }
        var names = autoExcludedStored ?? [], ids = autoExcludedIDs ?? []
        // After a refresh, every survivor may be excluded. Start from the visible pool.
        if pool.count == supported.count {
            names.removeAll { name in supported.contains { $0.name == name } }
            ids.removeAll { id in supported.contains { $0.id == id } }
        }
        let siblings = supported.filter { $0.name == server.name && $0.id != server.id }
        if names.contains(server.name) {
            names.removeAll { $0 == server.name }
            for other in siblings where !ids.contains(other.id) { ids.append(other.id) }
        }
        ids.removeAll { $0 == server.id }
        if !allowed {
            if siblings.isEmpty { names.append(server.name) } else { ids.append(server.id) }
        }
        autoExcludedIDs = ids.isEmpty ? nil : ids
        autoExcludedStored = names.isEmpty ? nil : names
        return true
    }
}

// MARK: - Rules

public enum RouteTarget: String, Codable, CaseIterable, Sendable {
    case proxy, vpn, direct, block
}

public enum MatchKind: String, Codable, CaseIterable, Sendable {
    case app, website, ip, port

    public var title: String {
        switch self {
        case .app: L("App")
        case .website: L("Website")
        case .ip: "IP"
        case .port: L("Port")
        }
    }
}

public struct Rule: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: MatchKind
    /// App names, domains (or `geosite:name`), IP ranges (or `geoip:name`) or ports.
    public var values: [String]
    /// Optional AND filter: only these websites (domains or `geosite:` / `geoip:` sets).
    public var sites: [String]
    public var route: RouteTarget
    public var isEnabled: Bool

    public init(id: UUID = UUID(), name: String, kind: MatchKind, values: [String], sites: [String] = [],
                route: RouteTarget, isEnabled: Bool = true) {
        self.id = id; self.name = name; self.kind = kind; self.values = values; self.sites = sites
        self.route = route; self.isEnabled = isEnabled
    }
}

public struct RemotePreset: Codable, Hashable, Sendable {
    /// Rule-set tags, for example `geosite-category-ru`.
    public var tags: [String]
    /// Where it comes from, shown in the row (`sing-geosite`, `runetfreedom`).
    public var sourceName: String
    public var route: RouteTarget

    public init(tags: [String], sourceName: String, route: RouteTarget) {
        self.tags = tags; self.sourceName = sourceName; self.route = route
    }
}

public struct RuleSet: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var rules: [Rule]
    /// Set for presets downloaded from GitHub; `nil` for the user's own presets.
    public var remote: RemotePreset?
    public var lastUpdated: Date?

    public init(id: UUID = UUID(), name: String, isEnabled: Bool = true, rules: [Rule] = [],
                remote: RemotePreset? = nil, lastUpdated: Date? = nil) {
        self.id = id; self.name = name; self.isEnabled = isEnabled; self.rules = rules
        self.remote = remote; self.lastUpdated = lastUpdated
    }

    public var isOwn: Bool { remote == nil }
}

public struct RoutingSettings: Codable, Hashable, Sendable {
    public var defaultRoute: RouteTarget
    public var localNetworkDirect: Bool
    public var blockQUIC: Bool
    public var ruleSets: [RuleSet]
    /// Points to an ordinary, visible preset. No separate routing order.
    public var appRouteSetID: UUID?
    public var appRouteSet: RuleSet? { ruleSets.first { $0.id == appRouteSetID && $0.isOwn } }

    func missingAppRoute(_ set: RuleSet, _ rule: Rule, hasProxy: Bool, hasVPN: Bool) -> Bool {
        set.id == appRouteSetID && rule.kind == .app &&
            ((rule.route == .proxy && !hasProxy) || (rule.route == .vpn && !hasVPN))
    }

    public mutating func routeApps(_ apps: [AppTarget], via route: RouteTarget, presetName: String) {
        guard !apps.isEmpty, appRouteSet?.isEnabled != false else { return }
        if appRouteSet == nil {
            let set = RuleSet(name: presetName)
            appRouteSetID = set.id
            ruleSets.insert(set, at: 0)
        }
        guard let i = ruleSets.firstIndex(where: { $0.id == appRouteSetID }) else { return }
        for app in apps {
            let values = app.ruleValues
            if let j = ruleSets[i].rules.firstIndex(where: { $0.kind == .app && $0.sites.isEmpty && $0.values == values }) {
                ruleSets[i].rules[j].route = route
                ruleSets[i].rules[j].isEnabled = true
            } else {
                ruleSets[i].rules.insert(Rule(name: app.name, kind: .app, values: values, route: route), at: 0)
            }
        }
    }

    public var presetsAutoUpdate: Bool
    /// Optional so older saved data still loads.
    public var appleDirectStored: Bool?

    public init(defaultRoute: RouteTarget = .proxy, localNetworkDirect: Bool = true, blockQUIC: Bool = true,
                ruleSets: [RuleSet] = [], presetsAutoUpdate: Bool = true) {
        self.defaultRoute = defaultRoute; self.localNetworkDirect = localNetworkDirect; self.blockQUIC = blockQUIC
        self.ruleSets = ruleSets; self.presetsAutoUpdate = presetsAutoUpdate
    }

    /// Apple's own system services reach Apple's servers without the proxy.
    public var appleDirect: Bool {
        get { appleDirectStored ?? true }
        set { appleDirectStored = newValue }
    }
}

// MARK: - Settings

public struct AppSettings: Codable, Hashable, Sendable {
    public var openAtLogin: Bool = true
    public var showInMenuBar: Bool = true
    public var defaultPause: PauseDuration = .minutes15
    public var notifyConnectionProblems: Bool = true
    public var notifyNewServers: Bool = true
    public var notifyLeakProtection: Bool = true
    /// Not used since 2.7.8: updates are installed only by the button. 2.7.7 and older cannot
    /// read the file without it, so it stays, turned off.
    public var autoInstallUpdates: Bool = false
    public var skippedVersion: String?
    public var lastUpdateCheck: Date?
    /// The version that ran last, to say once that the app was updated.
    public var lastRunVersion: String?
    /// AI agents (MCP). Optional so older saved data still loads.
    public var agentsAllowedStored: Bool?
    public var agentPermissionStored: AgentPermission?
    /// The kit was taken over (its connections imported, updater and `sb` moved aside).
    public var kitTakenOver: Bool?
    /// 2.5.0 moved the old “go direct” rules to the proxy, once.
    public var directRulesMovedToProxy: Bool?
    /// Notes the user closed (compatibility, proxy score), by id.
    public var dismissedNotes: [String]?
    /// A random id of this install, sent to subscription providers as `x-hwid`
    /// (subscriptions that limit devices, as Happ and v2RayTun users know them,
    /// refuse a client without one). Not derived from the hardware.
    public var subscriptionDeviceID: String?

    public var agentsAllowed: Bool {
        get { agentsAllowedStored ?? true }
        set { agentsAllowedStored = newValue }
    }
    public var agentPermission: AgentPermission {
        get { agentPermissionStored ?? .rules }
        set { agentPermissionStored = newValue }
    }

    public init() {}
}

extension AppData {
    /// Everything goes through the proxy unless the user chooses otherwise. Rules an
    /// older version sent around it change once; later choices stay as they are.
    public mutating func moveDirectRulesToProxy() {
        guard settings.directRulesMovedToProxy != true else { return }
        settings.directRulesMovedToProxy = true
        let target: RouteTarget = proxies.isEmpty && !subscriptions.isEmpty ? .vpn : .proxy
        for i in routing.ruleSets.indices {
            for j in routing.ruleSets[i].rules.indices where routing.ruleSets[i].rules[j].route == .direct {
                routing.ruleSets[i].rules[j].route = target
            }
            if routing.ruleSets[i].remote?.route == .direct { routing.ruleSets[i].remote?.route = target }
        }
        if routing.defaultRoute == .direct { routing.defaultRoute = target }
    }
}

// MARK: - Whole persisted document

public struct AppData: Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public var version: Int = AppData.currentVersion
    public var setupCompleted: Bool = false
    public var mode: RoutingMode = .off
    /// The mode to return to when protection is turned back on.
    public var lastActiveMode: RoutingMode = .split
    public var pause: PauseState?
    public var proxies: [ProxyConnection] = []
    public var subscriptions: [VPNSubscription] = []
    public var activeProxyID: UUID?
    public var activeVPNID: UUID?
    public var routing = RoutingSettings()
    public var settings = AppSettings()

    public init() {}

    public var activeProxy: ProxyConnection? {
        proxies.first { $0.id == activeProxyID && $0.isEnabled }
    }

    public var activeVPN: VPNSubscription? {
        subscriptions.first { $0.id == activeVPNID && $0.isEnabled }
    }
}
