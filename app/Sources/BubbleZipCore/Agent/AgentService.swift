import Foundation

/// What agents may do (Settings → AI Agents). Turning protection on or off,
/// pausing it and switching modes or connections is never one of them: an
/// agent can only ask, and the user approves in the window (`request_change`).
public enum AgentPermission: String, Codable, CaseIterable, Sendable {
    case readOnly, rules

    public var title: String {
        switch self {
        case .readOnly: L("Only look")
        case .rules: L("Edit rules")
        }
    }

    /// Earlier builds had "rulesAndModes"; it now means "Edit rules".
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AgentPermission(rawValue: raw) ?? .rules
    }

    func allows(_ level: AgentTool.Level) -> Bool {
        switch level {
        case .read: true
        case .rules: self != .readOnly
        }
    }
}

/// A change of protection an agent asked for. Only the user carries it out,
/// with Approve on Home.
public struct AgentChangeRequest: Codable, Identifiable, Hashable, Sendable {
    public enum Action: String, Codable, CaseIterable, Sendable {
        case setMode = "set_mode", pause, resume, useProxy = "use_proxy", useVPN = "use_vpn", selectServer = "select_server"
    }
    public enum State: String, Codable, Sendable { case pending, approved, declined, expired, replaced, failed }

    public var id = UUID()
    public var date = Date()
    public var action: Action
    public var mode: RoutingMode?
    public var duration: PauseDuration?
    public var proxyID: UUID?
    public var subscriptionID: UUID?
    public var serverID: String?
    /// What the user reads: "Switch to VPN mode".
    public var title: String
    /// The agent's own words, why it asks.
    public var reason: String
    public var state: State = .pending
    public var error: String?

    public init(action: Action, title: String, reason: String) {
        self.action = action; self.title = title; self.reason = reason
    }

    /// Requests left unanswered expire, so an old one is never approved by accident.
    public static let lifetime: TimeInterval = 10 * 60
    public var isExpired: Bool { state == .pending && Date().timeIntervalSince(date) > Self.lifetime }

    var json: JSONValue {
        ["request_id": .string(id.uuidString), "action": .string(action.rawValue), "title": .string(title),
         "status": .string(isExpired ? State.expired.rawValue : state.rawValue),
         "asked_at": .string(ISO8601DateFormatter().string(from: date)),
         "error": error.map(JSONValue.string) ?? .null]
    }
}

/// One change an agent made, shown in Settings → AI Agents → Activity.
public struct AgentActivity: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var date = Date()
    public var tool: String
    public var summary: String
    /// Rules before the change, for Undo.
    public var routingBefore: RoutingSettings?
    public var undone = false

    public init(tool: String, summary: String, routingBefore: RoutingSettings? = nil) {
        self.tool = tool; self.summary = summary; self.routingBefore = routingBefore
    }
}

public struct AgentStatusInfo: Sendable {
    public var status: String
    public var title: String
    public var subtitle: String
    public var issues: [(title: String, message: String)]
    public var serviceInstalled: Bool
    public var serviceRunning: Bool
    public var leakProtectionOn: Bool
    public var appVersion: String
    public var sandbox: Bool

    public init(status: String, title: String, subtitle: String, issues: [(title: String, message: String)],
                serviceInstalled: Bool, serviceRunning: Bool, leakProtectionOn: Bool, appVersion: String, sandbox: Bool) {
        self.status = status; self.title = title; self.subtitle = subtitle; self.issues = issues
        self.serviceInstalled = serviceInstalled; self.serviceRunning = serviceRunning
        self.leakProtectionOn = leakProtectionOn; self.appVersion = appVersion; self.sandbox = sandbox
    }
}

/// The app side of the agent API. Every method returns or takes only data
/// that is safe to share; secrets never cross this boundary.
@MainActor
public protocol AgentHost: AnyObject {
    var agentData: AppData { get }
    var agentPermission: AgentPermission { get }
    func agentStatus() -> AgentStatusInfo
    func agentLatency(_ key: String) -> Int?
    func agentCurrentServer() -> String?
    func agentTraffic() -> TrafficSnapshot
    func agentLiveConnections() async -> [LiveConnection]
    func agentLog(lines: Int) async throws -> [String]
    func agentRedactor() -> Redactor
    /// Applies new rules and records the change (with the old rules for Undo).
    func agentApplyRouting(_ routing: RoutingSettings, tool: String, summary: String) async
    /// Shows the request to the user (Home banner and a notification). The
    /// agent never changes protection itself.
    func agentRequestChange(_ request: AgentChangeRequest) async -> AgentChangeRequest
    /// The latest request and its outcome.
    var agentChangeRequest: AgentChangeRequest? { get }
    func agentTestProxy(_ id: UUID) async -> Int?
    func agentRecord(tool: String, summary: String)
}

public struct AgentTool: Sendable {
    public enum Level: String, Sendable { case read, rules }
    public var name: String
    public var description: String
    public var level: Level
    public var schema: JSONValue
    public var destructive = false

    public var mcpDefinition: JSONValue {
        [
            "name": .string(name),
            "description": .string(description + (level == .read ? "" : " Needs the “Edit rules” permission in Bubble Zip.")),
            "inputSchema": schema,
            "annotations": ["readOnlyHint": .bool(level == .read), "destructiveHint": .bool(destructive),
                            "idempotentHint": .bool(level == .read), "openWorldHint": false],
        ]
    }
}

public enum AgentError: LocalizedError {
    case notAllowed(String), badInput(String), notFound(String)
    public var errorDescription: String? {
        switch self {
        case .notAllowed(let s), .badInput(let s), .notFound(let s): s
        }
    }
}

/// Answers the agent API: tool definitions and tool calls. Output is
/// redacted twice (structure, then text) before it leaves the app.
@MainActor
public final class AgentService {
    public weak var host: AgentHost?
    public init(host: AgentHost?) { self.host = host }

    // MARK: Socket protocol: {"method": "describe" | "call", "params": {...}}

    public func handle(_ request: JSONValue) async -> JSONValue {
        guard let host else { return ["ok": false, "error": "Bubble Zip is shutting down"] }
        let redactor = host.agentRedactor()
        let response: JSONValue
        switch request["method"]?.stringValue {
        case "describe":
            response = ["ok": true, "result": [
                "instructions": .string(AgentGuide.instructions),
                "tools": .array(AgentTools.all.map(\.mcpDefinition)),
                "permission": .string(host.agentPermission.rawValue),
            ]]
        case "call":
            let name = request["params"]?["name"]?.stringValue ?? ""
            let args = request["params"]?["arguments"] ?? [:]
            do {
                response = ["ok": true, "result": try await call(name, args, host: host)]
            } catch {
                response = ["ok": false, "error": .string(error.localizedDescription)]
            }
        default:
            response = ["ok": false, "error": "Unknown method"]
        }
        return redactor.redact(response)
    }

    // MARK: Tools

    func call(_ name: String, _ a: JSONValue, host: AgentHost) async throws -> JSONValue {
        guard let tool = AgentTools.all.first(where: { $0.name == name }) else { throw AgentError.notFound("No tool named \(name)") }
        guard host.agentPermission.allows(tool.level) else {
            throw AgentError.notAllowed("Bubble Zip allows agents only to “\(host.agentPermission.title)”. Ask the user to change it in Settings → AI Agents if this change is needed.")
        }
        let d = host.agentData
        switch name {
        case "get_guide":
            return ["guide": .string(AgentGuide.markdown)]
        case "get_status":
            return status(host)
        case "list_connections":
            return connections(d, host)
        case "get_rules":
            return rules(d)
        case "get_traffic":
            let t = host.agentTraffic()
            var routes: [JSONValue] = []
            for (tag, title) in [(KitExporter.proxyTag, "proxy"), (KitExporter.vpnTag, "vpn"), ("direct", "direct")] {
                routes.append(["route": .string(title), "bytes": JSONValue(Int(t.bytes[tag] ?? 0)),
                               "apps": .array((t.apps[tag] ?? []).sorted().prefix(60).map(JSONValue.string))])
            }
            return ["routes": .array(routes)]
        case "get_live_connections":
            return await live(a, d, host)
        case "get_log":
            let n = min(max(a["lines"]?.intValue ?? 100, 1), 500)
            var lines = try await host.agentLog(lines: n * (a["contains"] == nil ? 1 : 4))
            if let f = a["contains"]?.stringValue, !f.isEmpty { lines = lines.filter { $0.localizedCaseInsensitiveContains(f) } }
            return ["lines": .array(lines.suffix(n).map(JSONValue.string))]
        case "explain_route":
            let q = RouteExplainer.Query(process: a["process"]?.stringValue, domain: a["domain"]?.stringValue,
                                         ip: a["ip"]?.stringValue, port: a["port"]?.intValue)
            guard q.process != nil || q.domain != nil || q.ip != nil || q.port != nil else {
                throw AgentError.badInput("Give at least one of process, domain, ip, port")
            }
            let r = RouteExplainer(data: d).explain(q)
            return ["route": .string(r.route), "route_name": .string(routeName(r.route, d)), "decided_by": .string(r.decidedBy),
                    "earlier_rules_that_may_match": .array(r.possible.map {
                        ["rule_set": .string($0.ruleSet), "rule": .string($0.rule), "route": .string($0.route.rawValue), "condition": .string($0.why)]
                    })]
        case "test_connection":
            guard let id = uuid(a["proxy_id"]), d.proxies.contains(where: { $0.id == id }) else { throw AgentError.notFound("Unknown proxy_id") }
            if id != d.activeProxyID {
                return ["proxy_id": .string(id.uuidString), "latency_ms": .null, "reachable": .null,
                        "note": "Latency is measured only for the proxy in use."]
            }
            let ms = await host.agentTestProxy(id)
            return ["proxy_id": .string(id.uuidString), "latency_ms": ms.map { JSONValue($0) } ?? .null, "reachable": .bool(ms != nil)]

        // Protection: agents only ask; the user decides in the window.
        case "request_change":
            let request = try changeRequest(a, d)
            let stored = await host.agentRequestChange(request)
            host.agentRecord(tool: name, summary: "Asked: \(stored.title)")
            var out = stored.json
            if case .object(var o) = out {
                o["message"] = "The user sees your request on Bubble Zip's Home and approves or declines it. Do not try to change protection another way. Check the outcome later with get_status → change_request."
                out = .object(o)
            }
            return out

        // Rules
        default:
            var routing = d.routing
            let summary = try editRules(name, a, &routing, d)
            await host.agentApplyRouting(routing, tool: name, summary: summary)
            var out: [String: JSONValue] = ["done": .string(summary), "rules": rules(host.agentData)]
            if let note = rulesNote(host.agentData, host.agentStatus()) { out["note"] = .string(note) }
            return .object(out)
        }
    }

    /// Rule edits never start or stop protection; say when they wait for it.
    func rulesNote(_ d: AppData, _ s: AgentStatusInfo) -> String? {
        if d.pause != nil { return "Saved. Protection is paused, so the rules apply when the user resumes it. Ask with request_change if needed." }
        if d.mode == .off || !s.serviceRunning { return "Saved. Protection is off, so the rules apply when the user turns it on. Ask with request_change if needed." }
        if d.mode != .mixed { return "Saved. Rules apply only in Mixed mode; the mode is \(d.mode.title). Ask the user with request_change (action set_mode, mode mixed) if they need it now." }
        return nil
    }

    func changeRequest(_ a: JSONValue, _ d: AppData) throws -> AgentChangeRequest {
        guard let action = a["action"]?.stringValue.flatMap(AgentChangeRequest.Action.init(rawValue:)) else {
            throw AgentError.badInput("action: set_mode, pause, resume, use_proxy, use_vpn or select_server")
        }
        let reason = String((a["reason"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
        guard !reason.isEmpty else { throw AgentError.badInput("reason is required: tell the user in one sentence why") }
        var r = AgentChangeRequest(action: action, title: "", reason: reason)
        switch action {
        case .setMode:
            guard let m = a["mode"]?.stringValue.flatMap(RoutingMode.init(rawValue:)) else { throw AgentError.badInput("mode: mixed, proxy or vpn") }
            guard m != .off else { throw AgentError.badInput("Only the user can turn protection off: it reveals the real IP address. They do it in the Bubble Zip window.") }
            r.mode = m
            r.title = (d.mode == .off ? "Turn protection on in \(m.title) mode" : "Switch to \(m.title) mode")
        case .pause:
            let map: [String: PauseDuration] = ["15m": .minutes15, "1h": .hour1, "restart": .untilRestart, "manual": .untilResume]
            guard let p = a["duration"]?.stringValue.flatMap({ map[$0] }) else { throw AgentError.badInput("duration: 15m, 1h, restart or manual") }
            guard d.mode != .off else { throw AgentError.badInput("Protection is off; there is nothing to pause") }
            guard d.mode != .vpn else { throw AgentError.badInput("A pause closes only what goes through the proxy; in VPN Only mode there is nothing to pause") }
            r.duration = p
            r.title = "Pause protection \(p.menuTitle.lowercased())"
        case .resume:
            guard d.pause != nil else { throw AgentError.badInput("Protection is not paused") }
            r.title = "Resume protection"
        case .useProxy:
            guard let id = uuid(a["proxy_id"]), let p = d.proxies.first(where: { $0.id == id }) else { throw AgentError.notFound("Unknown proxy_id") }
            guard p.isEnabled else { throw AgentError.badInput("That proxy is turned off") }
            r.proxyID = id
            r.title = "Use the proxy “\(p.name)”"
        case .useVPN:
            guard let id = uuid(a["subscription_id"]), let s = d.subscriptions.first(where: { $0.id == id }) else { throw AgentError.notFound("Unknown subscription_id") }
            r.subscriptionID = id
            r.title = "Use the VPN “\(s.name)”"
        case .selectServer:
            guard let id = uuid(a["subscription_id"]), let s = d.subscriptions.first(where: { $0.id == id }) else { throw AgentError.notFound("Unknown subscription_id") }
            let server = a["server_id"]?.stringValue ?? "automatic"
            if !["automatic", "cleanest"].contains(server) {
                guard s.supportedServers.contains(where: { $0.id == server }) else { throw AgentError.notFound("Unknown or unsupported server_id") }
            }
            r.subscriptionID = id
            r.serverID = server
            r.title = "\(s.name): use \(server == "automatic" ? "the fastest server" : server == "cleanest" ? "the cleanest server" : "the server “\(s.servers.first { $0.id == server }?.name ?? server)”")"
        }
        return r
    }

    // MARK: Rule edits

    func editRules(_ name: String, _ a: JSONValue, _ r: inout RoutingSettings, _ d: AppData) throws -> String {
        func setIndex(_ key: String) throws -> Int {
            guard let id = uuid(a[key]), let i = r.ruleSets.firstIndex(where: { $0.id == id }) else { throw AgentError.notFound("Unknown \(key)") }
            return i
        }
        func findRule(_ id: UUID?) throws -> (Int, Int) {
            for (si, s) in r.ruleSets.enumerated() {
                if let ri = s.rules.firstIndex(where: { $0.id == id }) { return (si, ri) }
            }
            throw AgentError.notFound("Unknown rule_id")
        }
        func route(_ v: JSONValue?) throws -> RouteTarget {
            guard let s = v?.stringValue, let t = RouteTarget(rawValue: s) else { throw AgentError.badInput("route: proxy, vpn, direct or block") }
            return t
        }
        func position(_ v: JSONValue?, count: Int) -> Int? {
            v?.intValue.map { min(max($0, 1), count) - 1 }
        }
        switch name {
        case "set_default_route":
            let t = try route(a["route"])
            guard t != .block else { throw AgentError.badInput("The default route cannot be block") }
            r.defaultRoute = t
            return "Default route → \(t.rawValue)"
        case "set_routing_options":
            var parts: [String] = []
            if let v = a["local_network_direct"]?.boolValue { r.localNetworkDirect = v; parts.append("local network direct \(v ? "on" : "off")") }
            if let v = a["block_quic"]?.boolValue { r.blockQUIC = v; parts.append("block QUIC \(v ? "on" : "off")") }
            guard !parts.isEmpty else { throw AgentError.badInput("Give local_network_direct and/or block_quic") }
            return parts.joined(separator: ", ").capitalizedFirstLetter
        case "create_rule_set":
            guard let n = a["name"]?.stringValue?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { throw AgentError.badInput("name is required") }
            let set = RuleSet(name: n, isEnabled: a["enabled"]?.boolValue ?? true)
            let pos = position(a["position"], count: r.ruleSets.count + 1) ?? 0
            r.ruleSets.insert(set, at: pos)
            return "Created rule set “\(n)” (id \(set.id.uuidString)) at position \(pos + 1)"
        case "update_rule_set":
            let i = try setIndex("rule_set_id")
            var set = r.ruleSets[i]
            if let n = a["name"]?.stringValue, !n.isEmpty { set.name = n }
            if let e = a["enabled"]?.boolValue { set.isEnabled = e }
            if set.remote != nil, let rt = a["route"] { set.remote?.route = try route(rt) }
            r.ruleSets[i] = set
            if let p = position(a["position"], count: r.ruleSets.count) {
                let item = r.ruleSets.remove(at: i)
                r.ruleSets.insert(item, at: p)
            }
            return "Updated rule set “\(set.name)”"
        case "delete_rule_set":
            let i = try setIndex("rule_set_id")
            let n = r.ruleSets[i].name
            r.ruleSets.remove(at: i)
            return "Deleted rule set “\(n)”"
        case "add_rule":
            let i = try setIndex("rule_set_id")
            guard r.ruleSets[i].isOwn else { throw AgentError.badInput("Rules can be added only to the user's own rule sets, not to presets") }
            let rule = try makeRule(a, base: nil, route: route)
            let pos = position(a["position"], count: r.ruleSets[i].rules.count + 1) ?? r.ruleSets[i].rules.count
            r.ruleSets[i].rules.insert(rule, at: pos)
            return "Added rule “\(rule.name)” (id \(rule.id.uuidString)) to “\(r.ruleSets[i].name)”"
        case "update_rule":
            let (si, ri) = try findRule(uuid(a["rule_id"]))
            let rule = try makeRule(a, base: r.ruleSets[si].rules[ri], route: route)
            r.ruleSets[si].rules[ri] = rule
            return "Updated rule “\(rule.name)”"
        case "delete_rule":
            let (si, ri) = try findRule(uuid(a["rule_id"]))
            let n = r.ruleSets[si].rules[ri].name
            r.ruleSets[si].rules.remove(at: ri)
            return "Deleted rule “\(n)”"
        case "move_rule":
            let (si, ri) = try findRule(uuid(a["rule_id"]))
            let rule = r.ruleSets[si].rules.remove(at: ri)
            var target = si
            if a["rule_set_id"] != nil {
                target = try setIndex("rule_set_id")
                guard r.ruleSets[target].isOwn else { throw AgentError.badInput("Rules can move only into the user's own rule sets") }
            }
            let pos = position(a["position"], count: r.ruleSets[target].rules.count + 1) ?? r.ruleSets[target].rules.count
            r.ruleSets[target].rules.insert(rule, at: pos)
            return "Moved rule “\(rule.name)” to “\(r.ruleSets[target].name)” position \(pos + 1)"
        default:
            throw AgentError.notFound("No tool named \(name)")
        }
    }

    func makeRule(_ a: JSONValue, base: Rule?, route: (JSONValue?) throws -> RouteTarget) throws -> Rule {
        var rule = base ?? Rule(name: "", kind: .app, values: [], route: .proxy)
        if let m = a["match"]?.stringValue {
            guard let k = MatchKind(rawValue: m) else { throw AgentError.badInput("match: app, website, ip or port") }
            rule.kind = k
        } else if base == nil { throw AgentError.badInput("match is required") }
        if let vals = a["values"]?.arrayValue {
            let list = vals.compactMap(\.stringValue).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let bad = list.filter { !RuleValidation.isValid($0, kind: rule.kind) }
            guard bad.isEmpty else { throw AgentError.badInput("Not valid for match \(rule.kind.rawValue): \(bad.joined(separator: ", "))") }
            rule.values = list
        }
        guard !rule.values.isEmpty else { throw AgentError.badInput("values must list at least one item") }
        if let sites = a["only_sites"]?.arrayValue {
            let list = sites.compactMap(\.stringValue).filter { !$0.isEmpty }
            let bad = list.filter { !RuleValidation.isValid($0, kind: .website) }
            guard bad.isEmpty else { throw AgentError.badInput("only_sites must be domains or geosite:/geoip: names: \(bad.joined(separator: ", "))") }
            rule.sites = list
        }
        if a["route"] != nil { rule.route = try route(a["route"]) } else if base == nil { throw AgentError.badInput("route is required") }
        if let n = a["name"]?.stringValue, !n.isEmpty { rule.name = n }
        if rule.name.isEmpty { rule.name = rule.values.prefix(2).joined(separator: ", ") }
        if let e = a["enabled"]?.boolValue { rule.isEnabled = e }
        return rule
    }

    // MARK: Read models (structure carries no secrets)

    func status(_ host: AgentHost) -> JSONValue {
        let s = host.agentStatus()
        let d = host.agentData
        var paused: JSONValue = .null
        if case .until(let date)? = d.pause { paused = .string(ISO8601DateFormatter().string(from: date)) }
        if case .untilRestart? = d.pause { paused = "until restart" }
        if case .indefinite? = d.pause { paused = "until the user resumes" }
        return [
            "status": .string(s.status), "title": .string(s.title), "subtitle": .string(s.subtitle),
            "mode": .string(d.mode.rawValue), "paused": paused,
            "service_installed": .bool(s.serviceInstalled), "service_running": .bool(s.serviceRunning),
            "leak_protection_on": .bool(s.leakProtectionOn),
            "issues": .array(s.issues.map { ["title": .string($0.title), "message": .string($0.message)] }),
            "active_proxy": d.activeProxy.map { ["id": .string($0.id.uuidString), "name": .string($0.name)] } ?? .null,
            "active_vpn": d.activeVPN.map { v in ["id": .string(v.id.uuidString), "name": .string(v.name),
                                                 "server": host.agentCurrentServer().flatMap { id in v.servers.first { $0.id == id }?.name }.map(JSONValue.string) ?? .null] } ?? .null,
            "default_route": .string(d.routing.defaultRoute.rawValue),
            "agent_permission": .string(host.agentPermission.rawValue),
            "agent_can_change_protection": false,
            "change_request": host.agentChangeRequest?.json ?? .null,
            "app_version": .string(s.appVersion), "sandbox": .bool(s.sandbox),
        ]
    }

    func connections(_ d: AppData, _ host: AgentHost) -> JSONValue {
        let proxies: [JSONValue] = d.proxies.map { p in
            [
                "id": .string(p.id.uuidString), "name": .string(p.name), "type": .string(p.scheme.title),
                "country": p.country.map(JSONValue.string) ?? .null,
                // The address, user and password stay in Bubble Zip.
                "address": "‹hidden›", "has_credentials": .bool(p.username != nil || p.hasPassword),
                "enabled": .bool(p.isEnabled), "active": .bool(p.id == d.activeProxyID),
                "latency_ms": host.agentLatency(p.id.uuidString).map { JSONValue($0) } ?? .null,
            ]
        }
        let current = host.agentCurrentServer()
        let subs: [JSONValue] = d.subscriptions.map { s in
            var selection: JSONValue = s.choosesCleanest ? "cleanest" : "automatic"
            if case .server(let id) = s.selection { selection = .string(id) }
            return [
                "id": .string(s.id.uuidString), "name": .string(s.name), "kind": .string(s.kind.rawValue),
                "link": "‹hidden›", "enabled": .bool(s.isEnabled), "active": .bool(s.id == d.activeVPNID),
                "selection": selection,
                "current_server": (s.id == d.activeVPNID ? current : nil).map(JSONValue.string) ?? .null,
                "update_every": .string(s.updateInterval.title),
                "last_updated": s.lastUpdated.map { .string(ISO8601DateFormatter().string(from: $0)) } ?? .null,
                "servers": .array(s.servers.map { sv in
                    ["id": .string(sv.id), "name": .string(sv.name), "supported": .bool(sv.isSupported),
                     "unsupported_reason": sv.unsupportedReason.map(JSONValue.string) ?? .null,
                     "latency_ms": host.agentLatency(sv.id).map { JSONValue($0) } ?? .null]
                }),
            ]
        }
        return ["proxies": .array(proxies), "vpn_subscriptions": .array(subs),
                "local_proxy": .string("127.0.0.1:\(KitExporter.mixedPort) (HTTP and SOCKS5, this Mac only)"),
                "note": "Adding or editing connections needs secrets, so only the user can do it in the Bubble Zip window."]
    }

    func rules(_ d: AppData) -> JSONValue {
        [
            "mode": .string(d.mode.rawValue),
            "default_route": .string(d.routing.defaultRoute.rawValue),
            "local_network_direct": .bool(d.routing.localNetworkDirect),
            "block_quic": .bool(d.routing.blockQUIC),
            "routes": ["proxy": .string(d.activeProxy?.name ?? "none"), "vpn": .string(d.activeVPN?.name ?? "none"),
                       "direct": "no proxy", "block": "connection refused"],
            "rule_sets": .array(d.routing.ruleSets.enumerated().map { i, s in
                var o: [String: JSONValue] = [
                    "id": .string(s.id.uuidString), "position": JSONValue(i + 1), "name": .string(s.name),
                    "enabled": .bool(s.isEnabled), "kind": .string(s.isOwn ? "own" : "preset"),
                ]
                if let r = s.remote {
                    o["preset"] = ["databases": .array(r.tags.map(JSONValue.string)), "source": .string(r.sourceName), "route": .string(r.route.rawValue)]
                } else {
                    o["rules"] = .array(s.rules.enumerated().map { j, rule in
                        [
                            "id": .string(rule.id.uuidString), "position": JSONValue(j + 1), "name": .string(rule.name),
                            "match": .string(rule.kind.rawValue), "values": .array(rule.values.map(JSONValue.string)),
                            "only_sites": .array(rule.sites.map(JSONValue.string)),
                            "route": .string(rule.route.rawValue), "enabled": .bool(rule.isEnabled),
                        ]
                    })
                }
                return .object(o)
            }),
        ]
    }

    func live(_ a: JSONValue, _ d: AppData, _ host: AgentHost) async -> JSONValue {
        var list = await host.agentLiveConnections()
        if let p = a["process"]?.stringValue, !p.isEmpty { list = list.filter { $0.process.localizedCaseInsensitiveContains(p) } }
        if let h = a["host"]?.stringValue, !h.isEmpty { list = list.filter { $0.host.localizedCaseInsensitiveContains(h) } }
        list.sort { ($0.upload + $0.download) > ($1.upload + $1.download) }
        let limit = min(max(a["limit"]?.intValue ?? 100, 1), 500)
        return [
            "count": JSONValue(list.count),
            "connections": .array(list.prefix(limit).map { c in
                let tag = c.chain.first ?? "direct"
                return [
                    "process": .string(c.process), "process_path": c.processPath.map(JSONValue.string) ?? .null,
                    "host": .string(c.host), "ip": c.destinationIP.map(JSONValue.string) ?? .null,
                    "port": JSONValue(c.port), "network": .string(c.network),
                    "matched_rule": .string(c.rule), "route": .string(routeName(tag, d)),
                    "via": .string(c.chain.last ?? tag),
                    "bytes": JSONValue(Int(c.upload + c.download)),
                ]
            }),
            "note": "Traffic sent to the local proxy 127.0.0.1:1088 has no process name; only domain and IP rules apply to it.",
        ]
    }

    func routeName(_ tagOrRoute: String, _ d: AppData) -> String {
        switch tagOrRoute {
        case KitExporter.proxyTag, "proxy": "proxy (\(d.activeProxy?.name ?? "none"))"
        case KitExporter.vpnTag, KitExporter.vpnFastestTag, "vpn": "vpn (\(d.activeVPN?.name ?? "none"))"
        case "direct": "direct"
        case "block": "block"
        default: tagOrRoute.hasPrefix("vless-") ? "vpn (\(d.activeVPN?.name ?? "none"))" : tagOrRoute
        }
    }

    func uuid(_ v: JSONValue?) -> UUID? { v?.stringValue.flatMap(UUID.init(uuidString:)) }
}

extension String {
    var capitalizedFirstLetter: String { prefix(1).uppercased() + dropFirst() }
}

/// What a rule value may be, shared by the rule editor and the agent API.
public enum RuleValidation {
    public static func isValid(_ raw: String, kind: MatchKind) -> Bool {
        let v = raw.trimmingCharacters(in: .whitespaces)
        guard !v.isEmpty, !v.contains("\n") else { return false }
        switch kind {
        case .app: return v.count <= 200
        case .website:
            let l = v.lowercased()
            if l.hasPrefix("geosite:") || l.hasPrefix("geoip:") {
                return l.range(of: #"^geo(site|ip):[a-z0-9!@._-]+$"#, options: .regularExpression) != nil
            }
            return l.range(of: #"^[a-z0-9*]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$"#, options: .regularExpression) != nil
        case .ip:
            if v.lowercased().hasPrefix("geoip:") { return v.range(of: #"^geoip:[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil }
            let parts = v.split(separator: "/")
            guard parts.count <= 2 else { return false }
            let ip = String(parts[0])
            var a4 = in_addr(), a6 = in6_addr()
            let is4 = inet_pton(AF_INET, ip, &a4) == 1, is6 = inet_pton(AF_INET6, ip, &a6) == 1
            guard is4 || is6 else { return false }
            if parts.count == 2 { guard let b = Int(parts[1]), b >= 0, b <= (is4 ? 32 : 128) else { return false } }
            return true
        case .port: return Int(v).map { (1...65535).contains($0) } ?? false
        }
    }
}
