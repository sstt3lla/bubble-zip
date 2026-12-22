import Foundation

/// Swift port of the kit's `scripts/build-config.py` (`build_outbounds` and
/// `build_config`). Input is the kit's own formats: `routes.json` and the
/// resolved `sing-box-proxies.json`. Output is the sing-box 1.14 config.
///
/// The port is checked against the Python original in the tests
/// (`KitParityTests`). Extensions beyond the kit are marked `// app:` and are
/// only active when their key is present in the routes, so kit inputs produce
/// the same config as the Python script.
public struct KitConfigBuilder {
    public enum Mode: String, Sendable { case tun, test }

    public enum BuildError: LocalizedError, Equatable {
        case unknownDefaultOutbound(String, [String])
        case missingRuleSet(String)
        case badProxyURL(String)

        public var errorDescription: String? {
            switch self {
            case .unknownDefaultOutbound(let ob, let tags):
                L("The default route '\(ob)' is not among the active connections: \(tags.joined(separator: ", "))")
            case .missingRuleSet(let path):
                L("Rule database \(path) is missing. Update presets first.")
            case .badProxyURL(let tag): L("The address of \(tag) cannot be read")
            }
        }
    }

    public var rulesDir: String
    /// Reads `socks-from-url-file` entries (the kit keeps the proxy URL in a file).
    public var readURLFile: (String) throws -> String
    public var fileExists: (String) -> Bool

    public init(rulesDir: String,
                readURLFile: @escaping (String) throws -> String = { try String(contentsOfFile: NSString(string: $0).expandingTildeInPath, encoding: .utf8) },
                fileExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        self.rulesDir = rulesDir
        self.readURLFile = readURLFile
        self.fileExists = fileExists
    }

    // MARK: proxies

    /// Port of `parse_socks_url_file` for an already-read URL line.
    public static func parseSocksURL(_ text: String) throws -> (host: String, port: Int, user: String?, pass: String?) {
        var raw = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        guard !raw.isEmpty else { throw BuildError.badProxyURL("isp-main") }
        if let r = raw.range(of: "://") { raw = String(raw[r.upperBound...]) }
        var user: String?, pass: String?
        var hostport = raw
        if let at = raw.range(of: "@", options: .backwards) {
            let userinfo = String(raw[..<at.lowerBound])
            hostport = String(raw[at.upperBound...])
            if let c = userinfo.firstIndex(of: ":") {
                user = String(userinfo[..<c]); pass = String(userinfo[userinfo.index(after: c)...])
            } else {
                user = userinfo; pass = ""
            }
        }
        guard let c = hostport.lastIndex(of: ":"),
              let port = Int(hostport[hostport.index(after: c)...].trimmingCharacters(in: .whitespaces)) else {
            throw BuildError.badProxyURL("isp-main")
        }
        return (String(hostport[..<c]).trimmingCharacters(in: .whitespaces), port, user, pass)
    }

    struct Outbounds {
        var outbounds: [JSONValue] = []
        var activeTags: Set<String> = ["direct"]
        var serverIPs: [String] = []
        var serverDomains: [String] = []
    }

    /// `proxies` keeps the file order: Python dicts are ordered and the order
    /// reaches the config's outbounds list.
    func buildOutbounds(_ proxies: [(String, JSONValue)]) throws -> Outbounds {
        var r = Outbounds()
        for (tag, spec) in proxies {
            guard case .object(let specObj) = spec else { continue }
            // Python: `spec.get("enabled", True)`; a missing key means on, null means off.
            if let enabled = specObj["enabled"], !enabled.isTruthy { continue }
            var ob: [String: JSONValue]
            var host: String
            if specObj["type"]?.stringValue == "socks-from-url-file" {
                let path = specObj["path"]?.stringValue ?? ""
                let parsed = try Self.parseSocksURL(try readURLFile(path))
                host = parsed.host
                ob = ["type": "socks", "tag": .string(tag), "server": .string(parsed.host), "server_port": JSONValue(parsed.port)]
                if let u = parsed.user {
                    ob["username"] = .string(u)
                    ob["password"] = .string(parsed.pass ?? "")
                }
            } else {
                ob = specObj.filter { $0.key != "enabled" && $0.key != "bridge_host" && $0.value != .null }
                ob["tag"] = .string(tag)
                host = ob["server"]?.stringValue ?? ""
            }
            if let detour = specObj["detour"], detour.isTruthy {
                ob["detour"] = detour
            } else {
                ob.removeValue(forKey: "detour")
            }
            // app: `bridge_host` names the real servers behind a local Xray outbound.
            for host in specObj["bridge_host"]?.stringArray ?? [host] where !host.isEmpty {
                if let cidr = Self.hostCIDR(host) {
                    if !r.serverIPs.contains(cidr) { r.serverIPs.append(cidr) }
                } else if !r.serverDomains.contains(host) {
                    r.serverDomains.append(host)
                }
            }
            r.outbounds.append(.object(ob))
            r.activeTags.insert(tag)
        }
        r.outbounds.append(["type": "direct", "tag": "direct"])
        return r
    }

    static func hostCIDR(_ host: String) -> String? {
        var a4 = in_addr()
        if inet_pton(AF_INET, host, &a4) == 1 {
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &a4, &buf, socklen_t(INET_ADDRSTRLEN))
            return String(cString: buf) + "/32"
        }
        var a6 = in6_addr()
        if inet_pton(AF_INET6, host, &a6) == 1 {
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            inet_ntop(AF_INET6, &a6, &buf, socklen_t(INET6_ADDRSTRLEN))
            return String(cString: buf) + "/128"
        }
        return nil
    }

    // MARK: config

    static let ruleKeys = ["domain", "domain_suffix", "domain_keyword", "domain_regex", "ip_cidr", "rule_set",
                           "process_name", "process_path", "process_path_regex", "port", "network",
                           "protocol"] // app: protocol

    /// The lookup that belongs to one route rule: a direct rule asks the direct
    /// server, any other asks through the proxy. Addresses are not known yet at this
    /// point, so conditions on them are left out. A direct rule that also depends on
    /// a port or protocol gets no lookup of its own: that would open more than the rule does.
    static func dnsRule(for item: JSONValue, activeTags: Set<String>) -> JSONValue? {
        let target = item["outbound"]?.stringValue ?? ""
        guard target == "block" || activeTags.contains(target) else { return nil }
        let direct = target == "direct"
        if direct, ["port", "port_range", "protocol", "network"].contains(where: { item[$0]?.isTruthy ?? false }) { return nil }
        var names: [String: JSONValue] = [:]
        for key in ["domain", "domain_suffix", "domain_keyword", "domain_regex"] {
            if let value = item[key], value.isTruthy { names[key] = value }
        }
        let sites = (item["rule_set"]?.stringArray ?? []).filter { !$0.hasPrefix("geoip-") }
        if !sites.isEmpty { names["rule_set"] = .array(sites.map(JSONValue.string)) }
        let hasAddresses = (item["ip_cidr"]?.isTruthy ?? false) || (item["ip_is_private"]?.isTruthy ?? false)
            || (item["rule_set"]?.stringArray ?? []).contains { $0.hasPrefix("geoip-") }
        // Only an address decides here, so the name says nothing about the route.
        if names.isEmpty, hasAddresses { return nil }
        for key in ["process_name", "process_path", "process_path_regex"] {
            if let value = item[key], value.isTruthy { names[key] = value }
        }
        guard !names.isEmpty else { return nil }
        names["server"] = direct ? "dns-direct" : "dns-proxy"
        return .object(names)
    }

    /// How long a direct lookup may take before the proxy is asked instead.
    static let directLookupTimeout = "500ms"

    /// Some networks block the encrypted direct server. A direct rule asks it first and
    /// asks through the proxy when no usable answer came, so sites keep opening. The
    /// connection itself still goes direct. "No such name" is an answer too.
    /// `tag` must be unique in the config: sing-box refuses to start on a repeated one.
    static func withProxyFallback(_ rule: JSONValue, tag: String) -> [JSONValue] {
        guard case .object(let fields) = rule, fields["server"] == "dns-direct" else { return [rule] }
        var ask = fields
        ask["action"] = "evaluate"
        ask["tag"] = .string(tag)
        ask["timeout"] = .string(directLookupTimeout)
        var fallback = fields
        fallback["server"] = "dns-proxy"
        let answers: [JSONValue] = ["NOERROR", "NXDOMAIN"].map {
            ["match_response": .string(tag), "response_rcode": .string($0), "action": "respond"]
        }
        return [.object(ask)] + answers + [.object(fallback)]
    }

    public func build(routes: JSONValue, proxies: [(String, JSONValue)], mode: Mode) throws -> JSONValue {
        let ob = try buildOutbounds(proxies)
        let activeTags = ob.activeTags

        let defaultOb = routes["default_outbound"]?.stringValue ?? "isp-main"
        // app: "block" refuses everything the rules do not mention.
        let blocksByDefault = defaultOb == "block"
        guard blocksByDefault || activeTags.contains(defaultOb) else {
            throw BuildError.unknownDefaultOutbound(defaultOb, activeTags.sorted())
        }

        let available = routes["rule_sets"]?.objectValue ?? [:]
        var usedRuleSets = Set<String>()
        let rules = routes["rules"]?.arrayValue ?? []
        func enabled(_ item: JSONValue) -> Bool { item["enabled"]?.isTruthy ?? true }

        // DNS
        let dnsCfg = routes["dns"] ?? [:]
        let directDNS = dnsCfg["direct_server"]?.stringValue ?? "77.88.8.8"
        let proxyDNS = dnsCfg["proxy_server"]?.stringValue ?? "1.1.1.1"
        // app: `dns_by_rules`. Names follow the rules and are encrypted on the way.
        let dnsByRules = routes["dns_by_rules"]?.isTruthy ?? false
        let blockedDetour = activeTags.contains("vpn-auto") ? "vpn-auto" : (dnsByRules ? "blocked" : "direct")
        let proxyDetour = activeTags.contains("isp-main") ? "isp-main" : (blocksByDefault ? blockedDetour : defaultOb)
        var dnsServers: [JSONValue] = [["tag": "dns-direct", "type": "udp", "server": .string(directDNS)]]
        if dnsByRules {
            dnsServers = [["tag": "dns-direct", "type": "https", "server": .string(directDNS),
                           "tls": ["enabled": true, "server_name": "common.dot.dns.yandex.net"]]]
            // The proxy's own name cannot be looked up through the proxy, so it gets the
            // plain lookup that works on every network. Nothing else uses this server.
            if !ob.serverDomains.isEmpty {
                dnsServers.append(["tag": "dns-server", "type": "udp", "server": .string(directDNS)])
            }
        }
        if proxyDetour == "direct" {
            dnsServers.append(["tag": "dns-proxy", "type": "https", "server": .string(proxyDNS)])
        } else {
            dnsServers.append(["tag": "dns-proxy", "type": "https", "server": .string(proxyDNS), "detour": .string(proxyDetour)])
        }

        var dnsRules: [JSONValue] = []
        if dnsByRules, !ob.serverDomains.isEmpty {
            dnsRules.append(["domain": .array(Set(ob.serverDomains).sorted().map(JSONValue.string)), "server": "dns-server"])
        }
        var directDomains: [String] = []
        var directSuffixes: [String] = []
        for item in rules where enabled(item) && item["outbound"]?.stringValue == "direct" {
            directDomains += item["domain"]?.stringArray ?? []
            directSuffixes += item["domain_suffix"]?.stringArray ?? []
        }
        directDomains += ob.serverDomains

        let autoRU = routes["auto_ru_direct"]?.isTruthy ?? true
        let dnsRuSets = ["geosite-category-ru", "geosite-yandex"].filter { available[$0] != nil }
        if autoRU, !dnsRuSets.isEmpty {
            dnsRules.append(["rule_set": .array(dnsRuSets.map(JSONValue.string)), "server": "dns-direct"])
            usedRuleSets.formUnion(dnsRuSets)
        }
        // app: names inside a direct domain that must still be looked up through the proxy.
        let protected = routes["dns_protected"]?.stringArray ?? []
        if !protected.isEmpty {
            dnsRules.append(["domain_suffix": .array(protected.map(JSONValue.string)), "server": "dns-proxy"])
        }
        if dnsByRules {
            for item in rules where enabled(item) {
                if let rule = Self.dnsRule(for: item, activeTags: activeTags) {
                    dnsRules.append(rule)
                    usedRuleSets.formUnion(rule["rule_set"]?.stringArray ?? [])
                }
            }
            let suffixes = routes["dns_direct_suffixes"]?.stringArray ?? []
            if !suffixes.isEmpty {
                dnsRules.append(["domain_suffix": .array(suffixes.map(JSONValue.string)), "server": "dns-direct"])
            }
        } else if !directDomains.isEmpty || !directSuffixes.isEmpty {
            var dr: [String: JSONValue] = ["server": "dns-direct"]
            if !directDomains.isEmpty { dr["domain"] = .array(Set(directDomains).sorted().map(JSONValue.string)) }
            if !directSuffixes.isEmpty { dr["domain_suffix"] = .array(Set(directSuffixes).sorted().map(JSONValue.string)) }
            dnsRules.append(.object(dr))
        }
        let dnsFinal = defaultOb == "direct" ? "dns-direct" : "dns-proxy"
        // The fallback needs a way that is neither direct nor closed.
        if dnsByRules, proxyDetour != "direct", proxyDetour != "blocked" {
            if dnsFinal == "dns-direct" { dnsRules.append(["domain_regex": ["."], "server": "dns-direct"]) }
            dnsRules = dnsRules.enumerated().flatMap { Self.withProxyFallback($1, tag: "direct-answer-\($0)") }
        }

        // Inbounds
        let tun = routes["tun"] ?? [:]
        var exclude = tun["exclude_cidr"]?.stringArray ?? []
        for cidr in ob.serverIPs where !exclude.contains(cidr) { exclude.append(cidr) }

        var inbounds: [JSONValue] = []
        if mode == .tun {
            var t: [String: JSONValue] = [
                "type": "tun",
                "tag": "tun-in",
                "address": tun["address"] ?? ["172.19.0.1/30"],
                "stack": tun["stack"] ?? "gvisor",
                "auto_route": .bool(tun["auto_route"]?.isTruthy ?? true),
                "strict_route": .bool(tun["strict_route"]?.isTruthy ?? false),
                "route_exclude_address": .array(exclude.map(JSONValue.string)),
            ]
            let iface = (tun["interface_name"]?.stringValue ?? "utun99").trimmingCharacters(in: .whitespaces)
            if !iface.isEmpty { t["interface_name"] = .string(iface) }
            inbounds.append(.object(t))
        }
        inbounds.append([
            "type": "mixed",
            "tag": "mixed-in",
            "listen": routes["mixed_listen"] ?? "127.0.0.1",
            "listen_port": JSONValue(routes["mixed_port"]?.intValue ?? 1088),
        ])

        // Route rules
        var routeRules: [JSONValue] = [["action": "sniff"], ["protocol": "dns", "action": "hijack-dns"]]
        if routes["block_quic"]?.isTruthy ?? false {
            routeRules.append(["protocol": "quic", "action": "reject"])
        }
        // app: `local_direct` false sends the local network through the rules too.
        if routes["local_direct"]?.isTruthy ?? true {
            routeRules.append(["ip_is_private": true, "outbound": "direct"])
        }
        routeRules.append(["ip_cidr": ["100.64.0.0/10"], "outbound": "direct"])
        if !ob.serverIPs.isEmpty { routeRules.append(["ip_cidr": .array(ob.serverIPs.map(JSONValue.string)), "outbound": "direct"]) }
        // app: `server_domains_direct` false. sing-box reaches its servers by itself.
        if !ob.serverDomains.isEmpty, routes["server_domains_direct"]?.isTruthy ?? true { routeRules.append(["domain": .array(ob.serverDomains.map(JSONValue.string)), "outbound": "direct"]) }

        for item in rules where enabled(item) {
            let target = item["outbound"]?.stringValue ?? ""
            // app: "block" rejects the connection instead of routing it.
            let isBlock = target == "block"
            guard isBlock || activeTags.contains(target) else { continue }
            var r: [String: JSONValue] = [:]
            for k in Self.ruleKeys {
                if let val = item[k], val.isTruthy {
                    r[k] = val
                    if k == "rule_set" { usedRuleSets.formUnion(val.stringArray) }
                }
            }
            if !r.isEmpty {
                if isBlock { r["action"] = "reject" } else { r["outbound"] = .string(target) }
                routeRules.append(.object(r))
            }
        }

        if autoRU {
            let ruSets = ["geosite-category-ru", "geosite-yandex", "geoip-ru"].filter { available[$0] != nil }
            if !ruSets.isEmpty {
                routeRules.append(["rule_set": .array(ruSets.map(JSONValue.string)), "outbound": "direct"])
                usedRuleSets.formUnion(ruSets)
            }
        }

        // app: the reject rule covers TCP and UDP; `final` points at a closed local
        // port, so nothing that slips past the rule can leave directly.
        var outbounds = ob.outbounds
        if dnsByRules {
            outbounds = outbounds.map { item in
                guard case .object(var fields) = item, let host = fields["server"]?.stringValue,
                      ob.serverDomains.contains(host), fields["detour"] == nil else { return item }
                fields["domain_resolver"] = "dns-server"
                return .object(fields)
            }
        }
        if blocksByDefault {
            routeRules.append(["network": ["tcp", "udp"], "action": "reject"])
            outbounds.append(["type": "socks", "tag": "blocked", "server": "127.0.0.1", "server_port": 9])
        }

        var ruleSetDefs: [JSONValue] = []
        for tag in usedRuleSets.sorted() {
            let path = (rulesDir as NSString).appendingPathComponent("\(tag).srs")
            guard fileExists(path) else { throw BuildError.missingRuleSet(path) }
            ruleSetDefs.append(["tag": .string(tag), "type": "local", "format": "binary", "path": .string(path)])
        }

        var routeBlock: [String: JSONValue] = [
            "default_domain_resolver": "dns-direct",
            "auto_detect_interface": true,
            "rules": .array(routeRules),
            "rule_set": .array(ruleSetDefs),
            "final": .string(blocksByDefault ? "blocked" : defaultOb),
        ]
        if mode == .tun { routeBlock["find_process"] = true }

        var config: [String: JSONValue] = [
            "log": ["level": "info", "timestamp": true],
            "dns": ["servers": .array(dnsServers), "rules": .array(dnsRules), "final": .string(dnsFinal)],
            "inbounds": .array(inbounds),
            "outbounds": .array(outbounds),
            "route": .object(routeBlock),
        ]
        // app: Clash API for live traffic, latency and server switching.
        if let clash = routes["clash_api"], case .object = clash {
            config["experimental"] = ["clash_api": clash]
        }
        return .object(config)
    }
}

public extension KitConfigBuilder {
    /// Reads a JSON object and keeps its key order (JSONSerialization loses it),
    /// so `sing-box-proxies.json` is processed in file order like in Python.
    static func orderedObject(_ data: Data) throws -> [(String, JSONValue)] {
        let value = try JSONValue.parse(data)
        guard case .object(let dict) = value else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        // Top-level keys appear as `"key": ` at nesting depth 1.
        var order: [String] = []
        var depth = 0, inString = false, escaped = false
        var current = ""
        var lastString: String?
        for ch in text {
            if inString {
                if escaped { escaped = false; current.append(ch); continue }
                if ch == "\\" { escaped = true; current.append(ch); continue }
                if ch == "\"" { inString = false; lastString = current; continue }
                current.append(ch); continue
            }
            switch ch {
            case "\"": inString = true; current = ""
            case "{", "[": depth += 1; lastString = nil
            case "}", "]": depth -= 1; lastString = nil
            case ":":
                if depth == 1, let key = lastString,
                   let decoded = try? JSONDecoder().decode(String.self, from: Data("\"\(key)\"".utf8)) {
                    order.append(decoded)
                }
                lastString = nil
            case ",": lastString = nil
            default: break
            }
        }
        var seen = Set<String>()
        return order.compactMap { k in
            guard seen.insert(k).inserted, let v = dict[k] else { return nil }
            return (k, v)
        }
    }
}
