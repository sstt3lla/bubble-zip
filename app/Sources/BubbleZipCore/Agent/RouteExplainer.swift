import Foundation

/// Answers "where would this connection go?" from the app's own rules, the
/// way sing-box checks them: fixed rules first, then the rule sets from top
/// to bottom, then the default route. Rule databases (geosite / geoip) cannot
/// be read here, so a rule that depends on one is reported as "possible".
public struct RouteExplainer {
    public struct Query: Sendable {
        public var process: String?
        public var domain: String?
        public var ip: String?
        public var port: Int?
        public init(process: String? = nil, domain: String? = nil, ip: String? = nil, port: Int? = nil) {
            self.process = process; self.domain = domain; self.ip = ip; self.port = port
        }
    }

    public struct Step: Sendable, Equatable {
        public var ruleSet: String
        public var rule: String
        public var route: RouteTarget
        public var certain: Bool
        public var why: String
    }

    public struct Result: Sendable {
        public var route: String
        public var decidedBy: String
        /// Rules before the decision that match only if a database contains the target.
        public var possible: [Step]
    }

    public let data: AppData
    public init(data: AppData) { self.data = data }

    public func explain(_ q: Query) -> Result {
        if let ip = q.ip, SystemSnapshot.isPrivate(ip), data.routing.localNetworkDirect {
            return Result(route: "direct", decidedBy: "Local network goes direct", possible: [])
        }
        func paused(_ route: RouteTarget) -> Bool { route == .proxy && data.pause != nil }
        switch data.mode {
        case .proxy where data.pause != nil:
            return Result(route: "block", decidedBy: "Proxy traffic is paused", possible: [])
        case .proxy: return Result(route: "proxy", decidedBy: "Proxy mode: everything goes through the active proxy", possible: [])
        case .vpn: return Result(route: "vpn", decidedBy: "VPN mode: everything goes through the active VPN", possible: [])
        case .off: return Result(route: "direct", decidedBy: "Protection is off: apps connect directly", possible: [])
        case .split: break
        }
        var possible: [Step] = []
        for set in data.routing.ruleSets where set.isEnabled {
            if let remote = set.remote {
                possible.append(Step(ruleSet: set.name, rule: "preset databases \(remote.tags.joined(separator: ", "))",
                                     route: paused(remote.route) ? .block : remote.route, certain: false,
                                     why: paused(remote.route) ? "proxy paused if the target is in these databases" : "matches if the target is in these databases"))
                continue
            }
            for rule in set.rules where rule.isEnabled {
                let missing = data.routing.missingAppRoute(set, rule, hasProxy: data.activeProxy != nil,
                                                           hasVPN: data.activeVPN?.supportedServers.isEmpty == false)
                let route: RouteTarget = missing || paused(rule.route) ? .block : rule.route
                let reason = missing ? ", connection unavailable" : (paused(rule.route) ? ", proxy paused" : "")
                switch match(rule, q) {
                case .yes(let why):
                    return Result(route: route.rawValue, decidedBy: "\(set.name) → \(rule.name) (\(why)\(reason))", possible: possible)
                case .maybe(let why):
                    possible.append(Step(ruleSet: set.name, rule: rule.name, route: route, certain: false, why: why + reason))
                case .no:
                    continue
                }
            }
        }
        if paused(data.routing.defaultRoute) {
            return Result(route: "block", decidedBy: "No rule matched: the default proxy is paused", possible: possible)
        }
        return Result(route: data.routing.defaultRoute.rawValue, decidedBy: "No rule matched: the default route", possible: possible)
    }

    enum Match { case yes(String), maybe(String), no }

    /// sing-box: destination items (domains, IPs, databases) are OR-ed; the
    /// process and the port, when present, must match as well (AND).
    func match(_ rule: Rule, _ q: Query) -> Match {
        var dest: [String] = []
        var proc: [String] = []
        var ports: [Int] = []
        switch rule.kind {
        case .app: proc = rule.values; dest = rule.sites
        case .website, .ip: dest = rule.values + rule.sites
        case .port: ports = rule.values.compactMap(Int.init)
        }
        var reasons: [String] = []
        if !proc.isEmpty {
            guard let p = q.process else { return .no }
            let hit = proc.contains { v in
                if v.hasPrefix("^") { return (try? NSRegularExpression(pattern: v))?.firstMatch(in: p, range: NSRange(p.startIndex..., in: p)) != nil }
                if v.hasPrefix("/") { return v == p }
                return v == p || v == (p as NSString).lastPathComponent
            }
            guard hit else { return .no }
            reasons.append("process \(p)")
        }
        if !ports.isEmpty {
            guard let port = q.port, ports.contains(port) else { return .no }
            reasons.append("port \(port)")
        }
        if !dest.isEmpty {
            var maybeDB: [String] = []
            var hit: String?
            for v in dest {
                let lower = v.lowercased()
                if lower.hasPrefix("geosite:") || lower.hasPrefix("geoip:") { maybeDB.append(v); continue }
                if v.contains("/") || v.split(separator: ".").allSatisfy({ Int($0) != nil }) || v.contains(":") {
                    if let ip = q.ip, Self.ip(ip, inCIDR: v) { hit = "address \(ip) in \(v)"; break }
                } else if let d = q.domain?.lowercased() {
                    let s = lower.trimmingCharacters(in: CharacterSet(charactersIn: "*."))
                    if d == s || d.hasSuffix("." + s) { hit = "domain \(d) under \(s)"; break }
                }
            }
            if let hit { reasons.append(hit) }
            else if !maybeDB.isEmpty {
                return .maybe("if the target is in \(maybeDB.joined(separator: ", "))" + (reasons.isEmpty ? "" : " and \(reasons.joined(separator: ", "))"))
            } else { return .no }
        }
        return reasons.isEmpty ? .no : .yes(reasons.joined(separator: ", "))
    }

    /// IPv4 and IPv6 CIDR check (a bare address is a /32 or /128).
    public static func ip(_ ip: String, inCIDR cidr: String) -> Bool {
        let parts = cidr.split(separator: "/")
        let base = String(parts[0])
        func bytes(_ s: String) -> [UInt8]? {
            var a4 = in_addr(); var a6 = in6_addr()
            if inet_pton(AF_INET, s, &a4) == 1 { return withUnsafeBytes(of: &a4) { Array($0) } }
            if inet_pton(AF_INET6, s, &a6) == 1 { return withUnsafeBytes(of: &a6) { Array($0) } }
            return nil
        }
        guard let a = bytes(ip), let b = bytes(base), a.count == b.count else { return false }
        let bits = parts.count > 1 ? Int(parts[1]) ?? a.count * 8 : a.count * 8
        var left = bits
        for i in 0..<a.count {
            if left <= 0 { break }
            let mask: UInt8 = left >= 8 ? 0xFF : UInt8(truncatingIfNeeded: 0xFF << (8 - left))
            if a[i] & mask != b[i] & mask { return false }
            left -= 8
        }
        return true
    }
}
