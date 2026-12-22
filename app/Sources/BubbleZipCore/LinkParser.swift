import Foundation

/// What a pasted string turned out to be (AddConnectionSheet, Setup Assistant).
public enum DetectedLink: Equatable, Sendable {
    case proxy(ProxyDraft)
    case vless(ParsedServer)
    case subscription(URL)
    case invalid(String)

    public var kindTitle: String {
        switch self {
        case .proxy(let p): "\(p.scheme.title) proxy"
        case .vless: L("VLESS server")
        case .subscription: L("VPN subscription")
        case .invalid: L("Not recognized")
        }
    }
}

public struct ProxyDraft: Equatable, Sendable {
    public var scheme: ProxyScheme
    public var host: String
    public var port: Int
    public var username: String?
    public var password: String?
    public var name: String?
}

/// A server parsed from a vless:// link: its sing-box outbound (no tag) or the
/// reason sing-box cannot use it.
public struct ParsedServer: Equatable, Sendable {
    public var name: String
    public var outbound: JSONValue?
    public var unsupportedReason: String?
    /// The link itself is broken, unlike a good one with a transport that is not supported.
    public var isMalformed = false
}

public enum LinkParser {
    /// `proxyScheme` is the type picked in the window: it is used for bare
    /// proxy input (`user:pass@host:port`, `host:port:user:pass`) and
    /// overrides the scheme of a pasted proxy link.
    public static func detect(_ raw: String, proxyScheme: ProxyScheme? = nil) -> DetectedLink {
        let result = detectLink(raw)
        if let proxyScheme, case .proxy(var d) = result {
            d.scheme = proxyScheme
            return .proxy(d)
        }
        return result
    }

    /// The proxy type written in the link itself, if any (`socks5://`, `http://host:port`).
    public static func explicitProxyScheme(_ raw: String) -> ProxyScheme? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lower.contains("://"), case .proxy(let d) = detectLink(raw) else { return nil }
        return d.scheme
    }

    static func detectLink(_ raw: String) -> DetectedLink {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return .invalid(L("Paste a link")) }
        if s.contains(where: { $0.isWhitespace }) { return .invalid(L("The link contains spaces or line breaks")) }
        let lower = s.lowercased()

        // Links of subscription apps (Happ, v2RayTun, Hiddify, Clash, sing-box…)
        // wrap the real address: happ://add/https://…, clash://install-config?url=…
        switch unwrapClientLink(s) {
        case .some(.encrypted(let app)):
            return .invalid(L("This is an encrypted \(app) link. Only \(app) can read it. Ask your provider for the regular subscription link that starts with https://"))
        case .some(.link(let inner)):
            return detectLink(inner)
        case .none:
            break
        }

        if lower.hasPrefix("vless://") {
            let server = parseVLESS(s)
            if server.isMalformed, let reason = server.unsupportedReason {
                return .invalid(reason)
            }
            return .vless(server)
        }
        if lower.hasPrefix("socks5://") || lower.hasPrefix("socks5h://") || lower.hasPrefix("socks://") {
            return parseProxy(s, scheme: .socks5)
        }
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            // An http URL with a path or query is a subscription; a bare
            // http://user:pass@host:port is an HTTP proxy.
            guard let comps = URLComponents(string: s), let host = comps.host, !host.isEmpty else {
                return .invalid(L("This is not a valid URL"))
            }
            let path = comps.path
            let bare = (path.isEmpty || path == "/") && comps.query == nil
            if lower.hasPrefix("http://"), bare, comps.port != nil {
                return parseProxy(s, scheme: .http)
            }
            guard let url = comps.url else { return .invalid(L("This is not a valid URL")) }
            return .subscription(url)
        }
        if lower.contains("://") { return .invalid(L("Unsupported link type")) }
        // Providers hand out bare addresses; the type comes from the picker.
        return parseBareProxy(s)
    }

    enum ClientLink: Equatable {
        case link(String)
        case encrypted(String)
    }

    /// Deep-link schemes of subscription apps and the name shown to the user.
    static let clientSchemes: [String: String] = [
        "happ": "Happ", "v2raytun": "v2RayTun", "v2rayng": "v2rayNG", "v2rayn": "v2rayN",
        "hiddify": "Hiddify", "clash": "Clash", "clashmeta": "Clash", "flclash": "FlClash", "flclashx": "FlClashX",
        "stash": "Stash", "sing-box": "sing-box", "singbox": "sing-box", "streisand": "Streisand",
        "karing": "Karing", "v2box": "V2Box", "foxray": "FoxRay", "shadowrocket": "Shadowrocket",
    ]

    /// The address inside an app deep link, or a note that it is encrypted
    /// (`happ://crypt3/…`: made for the app's own key, nobody else can open it).
    static func unwrapClientLink(_ s: String) -> ClientLink? {
        guard let sep = s.range(of: "://") else { return nil }
        let scheme = s[..<sep.lowerBound].lowercased()
        guard let app = clientSchemes[scheme] else { return nil }
        var rest = String(s[sep.upperBound...])
        if rest.lowercased().hasPrefix("crypt") { return .encrypted(app) }
        // `…?url=<encoded address>` (Clash, sing-box, v2rayNG, Karing).
        if let q = rest.firstIndex(of: "?"),
           let item = URLComponents(string: "x://x?" + rest[rest.index(after: q)...])?.queryItems?
            .first(where: { ["url", "link", "sub"].contains($0.name.lowercased()) })?.value, !item.isEmpty {
            return .link(item)
        }
        // `…/https://address` or an address with its colons escaped.
        if rest.lowercased().contains("%3a%2f%2f"), let decoded = rest.removingPercentEncoding { rest = decoded }
        let lowered = rest.lowercased()
        let starts = ["https://", "http://", "vless://"].compactMap { lowered.range(of: $0)?.lowerBound }
        guard let first = starts.min() else { return .link(rest) }
        return .link(String(rest[first...]))
    }

    /// The address inside an app deep link (nil for anything else).
    public static func unwrapClientLinkText(_ s: String) -> String? {
        if case .link(let inner)? = unwrapClientLink(s) { return inner }
        return nil
    }

    /// `user:pass@host:port`, `host:port@user:pass`, `host:port:user:pass`,
    /// `user:pass:host:port`, `host:port`.
    static func parseBareProxy(_ s: String) -> DetectedLink {
        func isPort(_ p: Substring) -> Bool { Int(p).map { (1...65535).contains($0) } ?? false }
        func isHost(_ h: Substring) -> Bool {
            !h.isEmpty && (h.contains(".") || h == "localhost") && h.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        }
        if let at = s.lastIndex(of: "@") {
            let left = s[..<at], right = s[s.index(after: at)...]
            // host:port@user:pass — the host part is on the left.
            let lp = left.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let rp = right.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if lp.count == 2, isHost(lp[0]), isPort(lp[1]), !(rp.count == 2 && isPort(rp[1]) && isHost(rp[0])) {
                return parseProxy("socks5://\(right)@\(left)", scheme: .socks5)
            }
            return parseProxy("socks5://" + s, scheme: .socks5)
        }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count >= 4 {
            if isHost(parts[0]), isPort(parts[1]) {
                let pass = parts[3...].joined(separator: ":")
                return proxy(host: parts[0], port: parts[1], user: parts[2], pass: pass)
            }
            let n = parts.count
            if isHost(parts[n - 2]), isPort(parts[n - 1]) {
                let pass = parts[1..<(n - 2)].joined(separator: ":")
                return proxy(host: parts[n - 2], port: parts[n - 1], user: parts[0], pass: pass)
            }
            return .invalid(L("Use user:password@host:port or host:port:user:password"))
        }
        return parseProxy("socks5://" + s, scheme: .socks5)
    }

    private static func proxy(host: Substring, port: Substring, user: Substring, pass: String) -> DetectedLink {
        .proxy(ProxyDraft(scheme: .socks5, host: String(host), port: Int(port) ?? 0,
                          username: user.isEmpty ? nil : String(user), password: pass, name: nil))
    }

    static func parseProxy(_ s: String, scheme: ProxyScheme) -> DetectedLink {
        // Split manually: URLComponents rejects some valid passwords.
        guard let sepRange = s.range(of: "://") else { return .invalid(L("Not a proxy link")) }
        var rest = String(s[sepRange.upperBound...])
        var name: String?
        if let hash = rest.firstIndex(of: "#") {
            name = String(rest[rest.index(after: hash)...]).removingPercentEncoding
            rest = String(rest[..<hash])
        }
        if rest.hasSuffix("/") { rest.removeLast() }
        var user: String?, pass: String?
        var hostPort = rest
        if let at = rest.lastIndex(of: "@") {
            let userinfo = String(rest[..<at])
            hostPort = String(rest[rest.index(after: at)...])
            if let colon = userinfo.firstIndex(of: ":") {
                user = String(userinfo[..<colon]).removingPercentEncoding
                pass = String(userinfo[userinfo.index(after: colon)...]).removingPercentEncoding
            } else {
                user = userinfo.removingPercentEncoding
                pass = ""
            }
        }
        guard let colon = hostPort.lastIndex(of: ":") else {
            return .invalid(L("Add the port: host:port"))
        }
        var host = String(hostPort[..<colon])
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty, let port = Int(hostPort[hostPort.index(after: colon)...]), (1...65535).contains(port) else {
            return .invalid(L("Check the host and the port (1–65535)"))
        }
        return .proxy(ProxyDraft(scheme: scheme, host: host, port: port, username: user, password: pass, name: name))
    }

    /// Port of `parse_vless` in the kit's update-vless.py.
    public static func parseVLESS(_ link: String) -> ParsedServer {
        guard let comps = URLComponents(string: link), comps.scheme?.lowercased() == "vless" else {
            return ParsedServer(name: "server", outbound: nil, unsupportedReason: L("Invalid vless link"), isMalformed: true)
        }
        let name = (comps.fragment?.removingPercentEncoding).flatMap { $0.isEmpty ? nil : $0 } ?? "server"
        guard let uuid = comps.user, !uuid.isEmpty else {
            return ParsedServer(name: name, outbound: nil, unsupportedReason: L("Invalid vless link: no uuid"), isMalformed: true)
        }
        guard let host = comps.host, !host.isEmpty, let port = comps.port else {
            return ParsedServer(name: name, outbound: nil, unsupportedReason: L("Invalid vless link: no host or port"), isMalformed: true)
        }
        var q: [String: String] = [:]
        for item in comps.queryItems ?? [] where q[item.name] == nil {
            if let v = item.value { q[item.name] = v }
        }

        var ob: [String: JSONValue] = [
            "type": "vless",
            "server": .string(host),
            "server_port": JSONValue(port),
            "uuid": .string(uuid),
        ]
        if let flow = q["flow"], !flow.isEmpty { ob["flow"] = .string(flow) }

        let security = q["security"] ?? "none"
        if security == "tls" || security == "reality" {
            var tls: [String: JSONValue] = ["enabled": true]
            if let sni = q["sni"], !sni.isEmpty { tls["server_name"] = .string(sni) }
            if let fp = q["fp"], !fp.isEmpty { tls["utls"] = ["enabled": true, "fingerprint": .string(fp)] }
            if security == "reality" {
                guard let pbk = q["pbk"], !pbk.isEmpty else {
                    return ParsedServer(name: name, outbound: nil, unsupportedReason: L("REALITY without a public key"))
                }
                tls["reality"] = ["enabled": true, "public_key": .string(pbk), "short_id": .string(q["sid"] ?? "")]
            }
            ob["tls"] = .object(tls)
        }

        let transport = q["type"] ?? "tcp"
        switch transport {
        case "ws":
            var ws: [String: JSONValue] = ["type": "ws", "path": .string(q["path"] ?? "/")]
            if let h = q["host"], !h.isEmpty { ws["headers"] = ["Host": .string(h)] }
            ob["transport"] = .object(ws)
        case "xhttp", "splithttp":
            // Carried by Xray, see `XrayBridge`.
            let alpn = (q["alpn"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if alpn == ["h3"] {
                return ParsedServer(name: name, outbound: nil, unsupportedReason: L("They use the xhttp transport over HTTP/3"))
            }
            var x: [String: JSONValue] = ["type": "xhttp", "path": .string(q["path"] ?? "/"), "mode": .string(q["mode"].flatMap { $0.isEmpty ? nil : $0 } ?? "auto")]
            if let h = q["host"], !h.isEmpty { x["host"] = .string(h) }
            if let extra = q["extra"], !extra.isEmpty {
                guard let parsed = try? JSONValue.parse(Data(extra.utf8)), case .object = parsed else {
                    return ParsedServer(name: name, outbound: nil, unsupportedReason: L("The xhttp settings in the link cannot be read"))
                }
                x["extra"] = parsed
            }
            ob["transport"] = .object(x)
            if let e = q["encryption"], !e.isEmpty { ob["encryption"] = .string(e) }
            if case .object(var tls)? = ob["tls"] {
                if !alpn.isEmpty { tls["alpn"] = .array(alpn.map(JSONValue.string)) }
                if case .object(var reality)? = tls["reality"] {
                    if let v = q["spx"], !v.isEmpty { reality["spider_x"] = .string(v) }
                    if let v = q["pqv"], !v.isEmpty { reality["mldsa65_verify"] = .string(v) }
                    tls["reality"] = .object(reality)
                }
                ob["tls"] = .object(tls)
            }
        case "grpc":
            ob["transport"] = ["type": "grpc", "service_name": .string(q["serviceName"] ?? "")]
        case "tcp", "none":
            break
        default:
            return ParsedServer(name: name, outbound: nil, unsupportedReason: L("They use the \(transport) transport"))
        }
        return ParsedServer(name: name, outbound: .object(ob), unsupportedReason: nil)
    }

    /// Decodes a subscription body: plain vless lines or base64 (std or url-safe).
    public static func subscriptionLinks(from body: String) throws -> [String] {
        let raw = body.trimmingCharacters(in: .whitespacesAndNewlines)
        func links(_ text: String) -> [String] {
            text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.lowercased().hasPrefix("vless://") }
        }
        if raw.contains("vless://") { return links(raw) }
        let compact = raw.components(separatedBy: .whitespacesAndNewlines).joined()
        for variant in [compact, compact.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")] {
            let padded = variant + String(repeating: "=", count: (4 - variant.count % 4) % 4)
            if let data = Data(base64Encoded: padded), let text = String(data: data, encoding: .utf8), text.contains("vless://") {
                return links(text)
            }
        }
        // Servers of other kinds: say which, instead of "no servers".
        var seen: [String] = []
        let candidates = [raw] + [compact, compact.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")].compactMap { variant -> String? in
            let padded = variant + String(repeating: "=", count: (4 - variant.count % 4) % 4)
            return Data(base64Encoded: padded).flatMap { String(data: $0, encoding: .utf8) }
        }
        for text in candidates {
            // A link starts a line ("ss://" must not be found inside "vmess://").
            let starts = Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
            for scheme in ["vmess", "trojan", "ss", "hysteria2", "hy2", "tuic", "wireguard"]
            where !seen.contains(scheme) && starts.contains(where: { $0.hasPrefix("\(scheme)://") }) {
                seen.append(scheme)
            }
        }
        if !seen.isEmpty { throw LinkError.otherProtocols(seen) }
        throw LinkError.noServers
    }

    /// Port of `slug` in update-vless.py: `vless-<idx>-<name>`.
    public static func slug(_ name: String, index: Int) -> String {
        var out = ""
        var lastDash = false
        for scalar in name.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar); lastDash = false
            } else if !lastDash {
                out.append("-"); lastDash = true
            }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-")).lowercased()
        let short = String(trimmed.prefix(20))
        return short.isEmpty ? "vless-\(index)" : "vless-\(index)-\(short)"
    }

    /// Parses all links of a subscription into servers and their outbounds.
    public static func servers(fromLinks links: [String]) -> (servers: [VPNServer], outbounds: [String: JSONValue]) {
        var servers: [VPNServer] = []
        var outbounds: [String: JSONValue] = [:]
        for (i, link) in links.enumerated() {
            let parsed = parseVLESS(link)
            let tag = slug(parsed.name, index: i + 1)
            if let ob = parsed.outbound {
                servers.append(VPNServer(id: tag, name: parsed.name))
                outbounds[tag] = ob
            } else {
                servers.append(VPNServer(id: tag, name: parsed.name, isSupported: false,
                                         unsupportedReason: parsed.unsupportedReason))
            }
        }
        return (servers, outbounds)
    }
}

public enum LinkError: LocalizedError, Equatable {
    case noServers
    case otherProtocols([String])
    case http(Int)
    case linksInactive(String)

    public var errorDescription: String? {
        switch self {
        case .noServers: L("The subscription has no vless:// servers")
        case .otherProtocols(let list): L("The subscription has \(list.joined(separator: ", ")) servers only. Bubble Zip supports VLESS: ask your provider for a VLESS subscription.")
        case .http(let code): L("The server answered HTTP \(code)")
        case .linksInactive(let tag): L("The rule database \(tag) is not inside the app, and download links are not active in this build yet.")
        }
    }
}
