import Foundation

/// Turns the app's data into the kit's formats (`routes.json` and the
/// resolved proxies list), which `KitConfigBuilder` then turns into a sing-box
/// config. Keeping the kit's formats in the middle means the app builds the
/// same config the kit would, and the user can still read it with the kit's tools.
public struct KitExporter {
    public static let proxyTag = "isp-main"
    public static let vpnTag = "vpn-auto"
    public static let vpnFastestTag = "vpn-fastest"
    public static let mixedPort = 1088
    public static let testPort = 1089
    public static let clashPort = 19090
    /// Local ports whose traffic always leaves through the proxy (1090) or the
    /// VPN (1091), whatever the rules say. Bubble Zip reads the exit address
    /// and its IP score through them.
    public static let probeProxyPort = 1090
    public static let probeVPNPort = 1091
    /// A third one with a server switch of its own (`vpn-check`): VPN servers that are not
    /// in use are measured through it, and the user's traffic stays where it is.
    public static let checkPort = 1092
    public static let vpnCheckTag = "vpn-check"
    public static let directDNS = "77.88.8.8"
    public static let proxyDNS = "1.1.1.1"

    public struct Output {
        public var routes: JSONValue
        public var proxies: [(String, JSONValue)]
        /// Rule-set tags the config needs, with their download URLs.
        public var ruleSetURLs: [String: String]
        /// Servers Xray carries (see `XrayBridge`), with their real outbounds.
        var bridged: [(String, JSONValue)] = []
    }

    public enum ExportError: LocalizedError, Equatable {
        case noProxy, noVPN, noServers

        public var errorDescription: String? {
            switch self {
            case .noProxy: L("There is no active proxy. Add one in Connections.")
            case .noVPN: L("There is no active VPN. Add a subscription in Connections.")
            case .noServers: L("The active VPN has no working servers.")
            }
        }
    }

    public var data: AppData
    public var secrets: SecretStore
    public var clashSecret: String?

    public init(data: AppData, secrets: SecretStore, clashSecret: String? = nil) {
        self.data = data; self.secrets = secrets; self.clashSecret = clashSecret
    }

    public static func outboundTag(_ route: RouteTarget) -> String {
        switch route {
        case .proxy: proxyTag
        case .vpn: vpnTag
        case .direct: "direct"
        case .block: "block"
        }
    }

    /// True when two sing-box configs differ in the chosen VPN server and nothing else.
    /// The running sing-box is switched live then, so it needs no restart.
    public static func differsOnlyInServer(_ a: JSONValue, _ b: JSONValue) -> Bool {
        func neutral(_ config: JSONValue) -> JSONValue {
            guard case .object(var c) = config, let outbounds = c["outbounds"]?.arrayValue else { return config }
            c["outbounds"] = .array(outbounds.map { outbound in
                guard outbound["tag"]?.stringValue == vpnTag, case .object(var o) = outbound else { return outbound }
                o["default"] = nil
                return .object(o)
            })
            return .object(c)
        }
        return a != b && neutral(a) == neutral(b)
    }

    /// Download URL of a rule-set tag (`geosite-openai`, `geoip-ru`).
    public static func ruleSetURL(_ tag: String) -> String {
        if tag.hasPrefix("geoip-") {
            return "https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/\(tag).srs"
        }
        return "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/\(tag).srs"
    }

    /// `geosite:openai` → `geosite-openai`; nil for a plain value.
    static func ruleSetTag(_ value: String) -> String? {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        for prefix in ["geosite:", "geoip:"] where v.hasPrefix(prefix) {
            let name = v.dropFirst(prefix.count)
            return name.isEmpty ? nil : String(prefix.dropLast()) + "-" + String(name)
        }
        return nil
    }

    static func normalizedCIDR(_ v: String) -> String {
        if v.contains("/") { return v }
        return v.contains(":") ? "\(v)/128" : "\(v)/32"
    }

    /// One kit rule item for one app rule.
    static func kitRule(_ rule: Rule, comment: String) -> JSONValue? {
        var item: [String: JSONValue] = [
            "enabled": .bool(rule.isEnabled),
            "comment": .string(comment),
            "outbound": .string(outboundTag(rule.route)),
        ]
        var ruleSets: [String] = []
        var suffixes: [String] = []
        func addSites(_ values: [String]) {
            for v in values {
                if let t = ruleSetTag(v) { ruleSets.append(t) }
                else {
                    let d = v.trimmingCharacters(in: .whitespaces).lowercased()
                        .replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/*."))
                    if !d.isEmpty { suffixes.append(d) }
                }
            }
        }
        let values = rule.values.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        switch rule.kind {
        case .app:
            // "/path" is an exact path, "^regex" a path pattern (the kit's Safari rule), else a process name.
            let paths = values.filter { $0.hasPrefix("/") }
            let regexes = values.filter { $0.hasPrefix("^") }
            let names = values.filter { !$0.hasPrefix("/") && !$0.hasPrefix("^") }
            if [names, paths, regexes].filter({ !$0.isEmpty }).count > 1 {
                // sing-box wants every process_* kind of a rule to match at once, so a rule with
                // a name and an app picked from the list would match nothing: one kind for all.
                let patterns = values.map { v in
                    if v.hasPrefix("^") { return v }
                    return v.hasPrefix("/") ? "^\(AppTarget.escape(v))$" : "/\(AppTarget.escape(v))$"
                }
                item["process_path_regex"] = .array(patterns.map(JSONValue.string))
            } else if !names.isEmpty {
                item["process_name"] = .array(names.map(JSONValue.string))
            } else if !paths.isEmpty {
                item["process_path"] = .array(paths.map(JSONValue.string))
            } else if !regexes.isEmpty {
                item["process_path_regex"] = .array(regexes.map(JSONValue.string))
            }
            addSites(rule.sites)
        case .website:
            addSites(values)
        case .ip:
            var cidrs: [String] = []
            for v in values {
                if let t = ruleSetTag(v) { ruleSets.append(t) } else { cidrs.append(normalizedCIDR(v)) }
            }
            if !cidrs.isEmpty { item["ip_cidr"] = .array(cidrs.map(JSONValue.string)) }
            addSites(rule.sites)
        case .port:
            let ports = values.compactMap { Int($0) }.filter { (1...65535).contains($0) }
            if !ports.isEmpty { item["port"] = .array(ports.map { JSONValue($0) }) }
        }
        if !suffixes.isEmpty { item["domain_suffix"] = .array(suffixes.map(JSONValue.string)) }
        if !ruleSets.isEmpty { item["rule_set"] = .array(ruleSets.map(JSONValue.string)) }
        let conditions = ["process_name", "process_path", "process_path_regex", "domain_suffix", "rule_set", "ip_cidr", "port"]
        return conditions.contains(where: { item[$0] != nil }) ? .object(item) : nil
    }

    /// The kit's rule list for the Split mode: rule sets from top to bottom.
    public static func kitRules(_ routing: RoutingSettings, hasProxy: Bool = true, hasVPN: Bool = true) -> [JSONValue] {
        var out: [JSONValue] = []
        for set in routing.ruleSets where set.isEnabled {
            if let remote = set.remote {
                guard !remote.tags.isEmpty else { continue }
                out.append([
                    "enabled": true,
                    "comment": .string("Preset: \(set.name)"),
                    "outbound": .string(outboundTag(remote.route)),
                    "rule_set": .array(remote.tags.map(JSONValue.string)),
                ])
            } else {
                for rule in set.rules where rule.isEnabled {
                    // An explicit app route must not fall through to Direct if its connection disappears.
                    var rule = rule
                    if routing.missingAppRoute(set, rule, hasProxy: hasProxy, hasVPN: hasVPN) { rule.route = .block }
                    if let item = kitRule(rule, comment: "\(set.name): \(rule.name)") { out.append(item) }
                }
            }
        }
        return out
    }

    public func export(mode: RoutingMode, testMode: Bool = false) throws -> Output {
        var proxies: [(String, JSONValue)] = []
        var bridged: [(String, JSONValue)] = []
        let ports: XrayBridge.Ports = testMode ? .test : .service

        // VPN only: the proxy stays out of the config, so nothing can fall back to it.
        if let p = data.activeProxy, mode != .vpn {
            var ob: [String: JSONValue] = [
                "enabled": true,
                "type": .string(p.scheme == .socks5 ? "socks" : "http"),
                "server": .string(p.host),
                "server_port": JSONValue(p.port),
            ]
            if let user = p.username, !user.isEmpty {
                ob["username"] = .string(user)
                ob["password"] = .string((try? secrets.get(p.secretKey)) ?? "")
            }
            proxies.append((Self.proxyTag, .object(ob)))
        }

        if let vpn = data.activeVPN {
            let stored = (try? secrets.get(vpn.outboundsSecretKey)).flatMap { try? JSONValue.parse(Data($0.utf8)) }
            var tags: [String] = []
            var automatic: [String] = []
            let eligible = Set(vpn.automaticServers.map(\.id))
            for server in vpn.supportedServers {
                guard let outbound = stored?[server.id].map(XrayBridge.opened), case .object(var ob) = outbound else { continue }
                if XrayBridge.carries(outbound) {
                    bridged.append((server.id, outbound))
                    proxies.append((server.id, XrayBridge.localOutbound(tag: server.id, outbound: outbound, ports: ports)))
                } else {
                    ob["enabled"] = true
                    proxies.append((server.id, .object(ob)))
                }
                tags.append(server.id)
                if eligible.contains(server.id) { automatic.append(server.id) }
            }
            // Missing connection data must never put a manual-only server back into Auto.
            let pinned: String?
            if case .server(let id) = vpn.selection, tags.contains(id) { pinned = id } else { pinned = nil }
            if !automatic.isEmpty {
                // Fastest server, tested against web.telegram.org as in the kit.
                proxies.append((Self.vpnFastestTag, [
                    "enabled": true,
                    "type": "urltest",
                    "outbounds": .array(automatic.map(JSONValue.string)),
                    "url": "https://web.telegram.org/",
                    "interval": "2m",
                    "tolerance": 150,
                ]))
                tags.insert(Self.vpnFastestTag, at: 0)
            }
            if !automatic.isEmpty || pinned != nil {
                // A selector on top lets the app switch servers live through the Clash API.
                // Neither group drops open connections: a switch nobody asked for must not break
                // a download. When the user picks a server, the app closes them itself.
                proxies.append((Self.vpnTag, [
                    "enabled": true,
                    "type": "selector",
                    "outbounds": .array(tags.map(JSONValue.string)),
                    "default": .string(pinned ?? Self.vpnFastestTag),
                ]))
            } else if mode == .vpn {
                throw ExportError.noServers
            }
        }

        let hasProxy = proxies.contains { $0.0 == Self.proxyTag }
        let hasVPN = proxies.contains { $0.0 == Self.vpnTag }
        var defaultOutbound: String
        var rules: [JSONValue]
        switch mode {
        case .proxy:
            guard hasProxy else { throw ExportError.noProxy }
            defaultOutbound = Self.proxyTag; rules = []
        case .vpn:
            guard hasVPN else { throw ExportError.noVPN }
            defaultOutbound = Self.vpnTag; rules = []
        case .split, .off:
            defaultOutbound = Self.outboundTag(data.routing.defaultRoute)
            if defaultOutbound == Self.proxyTag, !hasProxy { throw ExportError.noProxy }
            if defaultOutbound == Self.vpnTag, !hasVPN { throw ExportError.noVPN }
            rules = Self.kitRules(data.routing, hasProxy: hasProxy, hasVPN: hasVPN)
        }
        // A pause closes the proxy's traffic instead of letting it out directly.
        // What goes through the VPN or directly keeps working. The proxy outbound
        // stays only to look up names, so those lookups do not leak either.
        let paused = data.pause != nil && !testMode
        if paused {
            if defaultOutbound == Self.proxyTag { defaultOutbound = "block" }
            rules = rules.map { rule in
                guard rule["outbound"]?.stringValue == Self.proxyTag, case .object(var r) = rule else { return rule }
                r["outbound"] = "block"
                return .object(r)
            }
        }
        // After the user's rules: those decide first. With everything direct there
        // is nothing to separate. "Proxy only" and "VPN only" mean exactly that.
        let appleDirect = data.routing.appleDirect && mode != .proxy && mode != .vpn && defaultOutbound != "direct"
        if appleDirect {
            rules += AppleDirect.rules(defaultOutbound: defaultOutbound)
        }

        var used = Set<String>()
        for r in rules { used.formUnion(r["rule_set"]?.stringArray ?? []) }
        var ruleSetURLs: [String: String] = [:]
        for tag in used { ruleSetURLs[tag] = Self.ruleSetURL(tag) }

        var exclude: [JSONValue] = ["100.64.0.0/10"]
        if data.routing.localNetworkDirect { exclude += ["192.168.0.0/16", "10.0.0.0/8", "172.16.0.0/12"] }

        var routes: [String: JSONValue] = [
            "default_outbound": .string(defaultOutbound),
            "auto_ru_direct": false,
            // Any program could name the VPN server's domain and slip out directly.
            "server_domains_direct": false,
            "dns_protected": .array(appleDirect ? AppleDirect.relayDomains.map(JSONValue.string) : []),
            // Names follow the same rules as connections, and never travel in clear text.
            "dns_by_rules": true,
            "dns_direct_suffixes": .array(appleDirect ? AppleDirect.domains.map(JSONValue.string) : []),
            "block_quic": .bool(data.routing.blockQUIC),
            "local_direct": .bool(data.routing.localNetworkDirect),
            "mixed_listen": "127.0.0.1",
            "mixed_port": JSONValue(testMode ? Self.testPort : Self.mixedPort),
            "tun": [
                "interface_name": "utun99",
                "address": ["172.19.0.1/30"],
                "stack": "gvisor",
                "auto_route": true,
                "strict_route": false,
                "exclude_cidr": .array(exclude),
            ],
            "dns": ["direct_server": .string(Self.directDNS), "proxy_server": .string(Self.proxyDNS)],
            "rule_sets": .object(ruleSetURLs.mapValues(JSONValue.string)),
            "rules": .array(rules),
        ]
        if let secret = clashSecret, !testMode {
            routes["clash_api"] = ["external_controller": .string("127.0.0.1:\(Self.clashPort)"), "secret": .string(secret)]
        }
        return Output(routes: .object(routes), proxies: proxies, ruleSetURLs: ruleSetURLs, bridged: bridged)
    }

    /// Ready configs for the service (`tun`) or for the safe test (`test`).
    public func buildService(mode: RoutingMode, rulesDir: String, test: Bool = false,
                             fileExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> ServiceConfig {
        let out = try export(mode: mode, testMode: test)
        let ports: XrayBridge.Ports = test ? .test : .service
        let builder = KitConfigBuilder(rulesDir: rulesDir, fileExists: fileExists)
        var config = try builder.build(routes: out.routes, proxies: out.proxies, mode: test ? .test : .tun)
        config = XrayBridge.addingReturnPath(config, servers: out.bridged, ports: ports)
        return ServiceConfig(singBox: test ? config : Self.addingProbes(config, proxyPaused: data.pause != nil),
                             xray: out.bridged.isEmpty ? Optional<JSONValue>.none : XrayBridge.config(servers: out.bridged, ports: ports))
    }

    /// The sing-box half of `buildService`.
    public func buildConfig(mode: RoutingMode, rulesDir: String, test: Bool = false,
                            fileExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> JSONValue {
        try buildService(mode: mode, rulesDir: rulesDir, test: test, fileExists: fileExists).singBox
    }

    /// Probe inbounds on 127.0.0.1 for the IP score, routed before any rule.
    static func addingProbes(_ config: JSONValue, proxyPaused: Bool = false) -> JSONValue {
        guard case .object(var c) = config, var inbounds = c["inbounds"]?.arrayValue,
              case .object(var route)? = c["route"], var rules = route["rules"]?.arrayValue else { return config }
        var tags = Set((c["outbounds"]?.arrayValue ?? []).compactMap { $0["tag"]?.stringValue })
        if proxyPaused { tags.remove(proxyTag) }
        var probeRules: [JSONValue] = []
        for (tag, port, outbound) in [("probe-proxy", probeProxyPort, proxyTag), ("probe-vpn", probeVPNPort, vpnTag)] where tags.contains(outbound) {
            inbounds.append(["type": "mixed", "tag": .string(tag), "listen": "127.0.0.1", "listen_port": JSONValue(port)])
            probeRules.append(["inbound": [.string(tag)], "outbound": .string(outbound)])
        }
        if var outbounds = c["outbounds"]?.arrayValue,
           let servers = outbounds.first(where: { $0["tag"]?.stringValue == vpnTag })?["outbounds"]?.stringArray
            .filter({ $0 != vpnFastestTag }), let first = servers.first {
            outbounds.append(["type": "selector", "tag": .string(vpnCheckTag), "outbounds": .array(servers.map(JSONValue.string)),
                              "default": .string(first), "interrupt_exist_connections": true])
            c["outbounds"] = .array(outbounds)
            inbounds.append(["type": "mixed", "tag": "probe-check", "listen": "127.0.0.1", "listen_port": JSONValue(checkPort)])
            probeRules.append(["inbound": ["probe-check"], "outbound": .string(vpnCheckTag)])
        }
        rules.insert(contentsOf: probeRules, at: 0)
        route["rules"] = .array(rules)
        c["inbounds"] = .array(inbounds)
        c["route"] = .object(route)
        return .object(c)
    }
}
