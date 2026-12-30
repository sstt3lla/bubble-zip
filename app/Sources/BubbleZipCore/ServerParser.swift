import Foundation

/// VPN servers from everything providers hand out: share links, Xray configs, sing-box configs.
///
/// Every form is first brought to one set of names, the parameters of a VLESS share link
/// (`type`, `security`, `sni`, …), and one place (`stream`) makes the outbound from them.
/// Only known fields are taken: a config from outside must not bring a way out of its own.
/// What Bubble Zip cannot connect to stays in the list with the reason.
extension LinkParser {
    /// Schemes of links that hold one server.
    static let serverSchemes = ["vless", "vmess", "trojan", "ss", "hysteria2", "hy2"]
    /// Servers Bubble Zip has no engine settings for. Named, so that the user knows what to ask for.
    static let otherSchemes = ["tuic", "wireguard", "wg", "anytls", "hysteria", "ssr", "naive+https"]

    static func scheme(of link: String) -> String? {
        link.range(of: "://").map { link[..<$0.lowerBound].lowercased() }
    }

    static func isServerLink(_ s: String) -> Bool { scheme(of: s).map(serverSchemes.contains) ?? false }

    public static func parseServer(_ link: String) -> ParsedServer {
        switch scheme(of: link) {
        case "vmess": parseVMess(link)
        case "trojan": parseTrojan(link)
        case "ss": parseShadowsocks(link)
        case "hysteria2", "hy2": parseHysteria2(link)
        case "vless": parseVLESS(link)
        case let other: ParsedServer(name: split(link).name, unsupportedReason: L("\(other ?? "") is not supported"), kind: "VPN")
        }
    }

    // MARK: Links

    struct LinkParts {
        var user: String?
        var host: String
        /// As written: Hysteria2 may name several (`443,20000-30000`).
        var port: String
        var query: [String: String]
        var name: String
    }

    private static func decoded(_ s: some StringProtocol) -> String { String(s).removingPercentEncoding ?? String(s) }

    /// Split by hand: URL parsers refuse some passwords and lists of ports.
    static func split(_ link: String) -> LinkParts {
        var rest = link.range(of: "://").map { String(link[$0.upperBound...]) } ?? link
        var name = ""
        if let hash = rest.firstIndex(of: "#") {
            name = decoded(rest[rest.index(after: hash)...]); rest = String(rest[..<hash])
        }
        var query: [String: String] = [:]
        if let mark = rest.firstIndex(of: "?") {
            for pair in rest[rest.index(after: mark)...].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if kv.count == 2, query[decoded(kv[0])] == nil { query[decoded(kv[0])] = decoded(kv[1]) }
            }
            rest = String(rest[..<mark])
        }
        var user: String?
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at]); rest = String(rest[rest.index(after: at)...])
        }
        if user != nil, let slash = rest.firstIndex(of: "/") { rest = String(rest[..<slash]) }
        let address = hostPort(rest)
        return LinkParts(user: user, host: address.host, port: address.port, query: query, name: name.isEmpty ? "server" : name)
    }

    private static func hostPort(_ s: String) -> (host: String, port: String) {
        var host = s, port = ""
        if let colon = s.lastIndex(of: ":"), !s.hasSuffix("]") {
            host = String(s[..<colon]); port = String(s[s.index(after: colon)...])
        }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return (host, port)
    }

    private static func port(_ s: String?) -> Int? { s.flatMap { Int($0) }.flatMap { (1...65535).contains($0) ? $0 : nil } }

    private static func broken(_ name: String, _ kind: String) -> ParsedServer {
        ParsedServer(name: name, unsupportedReason: L("This \(kind) link is not complete"), isMalformed: true, kind: kind)
    }

    /// `vmess://` and base64 of a JSON object; newer apps write it like a VLESS link.
    static func parseVMess(_ link: String) -> ParsedServer {
        let body = String(link.dropFirst("vmess://".count))
        let coded = body.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
        guard let text = base64Texts(coded).first(where: { $0.contains("{") }),
              let json = try? JSONValue.parse(Data(text.utf8)), case .object = json else {
            let p = split(link)
            guard let id = p.user, !id.isEmpty, !p.host.isEmpty, let port = port(p.port) else { return broken(p.name, "VMess") }
            return vmess(name: p.name, host: p.host, port: port, id: decoded(id), cipher: p.query["encryption"], alterID: 0,
                         q: p.query.filter { $0.key != "encryption" })
        }
        let name = json["ps"]?.text.flatMap { $0.isEmpty ? nil : $0 } ?? "server"
        guard let host = json["add"]?.text, !host.isEmpty, let port = port(json["port"]?.text), let id = json["id"]?.text, !id.isEmpty
        else { return broken(name, "VMess") }
        let net = json["net"]?.text ?? "tcp", path = json["path"]?.text, type = json["type"]?.text
        var q: [String: String] = ["type": net]
        q["security"] = json["tls"]?.text
        for (from, to) in [("host", "host"), ("sni", "sni"), ("alpn", "alpn"), ("fp", "fp"), ("insecure", "insecure"), ("allowInsecure", "insecure"),
                           ("pcs", "pcs"), ("vcn", "vcn")] {
            if let v = json[from]?.text, !v.isEmpty { q[to] = v }
        }
        switch net {
        case "grpc": q["serviceName"] = path
        case "kcp", "mkcp": q["seed"] = path; q["headerType"] = type ?? "none"
        case "xhttp", "splithttp": q["path"] = path; q["mode"] = type
        default: q["path"] = path; q["headerType"] = type
        }
        return vmess(name: name, host: host, port: port, id: id, cipher: json["scy"]?.text, alterID: Int(json["aid"]?.text ?? "") ?? 0, q: q)
    }

    static func vmess(name: String, host: String, port: Int, id: String, cipher: String?, alterID: Int, q: [String: String]) -> ParsedServer {
        var ob: [String: JSONValue] = ["type": "vmess", "server": .string(host), "server_port": JSONValue(port), "uuid": .string(id),
                                       "security": .string(cipher.flatMap { $0.isEmpty ? nil : $0 } ?? "auto")]
        if alterID > 0 { ob["alter_id"] = JSONValue(alterID) }
        return stream(ob, q: q, name: name, kind: "VMess")
    }

    static func parseTrojan(_ link: String) -> ParsedServer {
        let p = split(link)
        guard let user = p.user, !user.isEmpty, !p.host.isEmpty, let port = port(p.port) else { return broken(p.name, "Trojan") }
        return trojan(name: p.name, host: p.host, port: port, password: decoded(user), q: p.query)
    }

    static func trojan(name: String, host: String, port: Int, password: String, q: [String: String]) -> ParsedServer {
        var q = q
        // Trojan means TLS unless the link says otherwise.
        if (q["security"] ?? "").isEmpty { q["security"] = "tls" }
        if q["sni"] == nil, let peer = q["peer"] { q["sni"] = peer }
        return stream(["type": "trojan", "server": .string(host), "server_port": JSONValue(port), "password": .string(password)],
                      q: q, name: name, kind: "Trojan")
    }

    /// `ss://base64(method:password)@host:port`, the same in plain text, or all of it in base64.
    static func parseShadowsocks(_ link: String) -> ParsedServer {
        var p = split(link)
        if p.user == nil {
            let coded = link.dropFirst("ss://".count).prefix { $0 != "#" && $0 != "?" }
            guard let text = base64Texts(String(coded)).first, let at = text.lastIndex(of: "@") else { return broken(p.name, "Shadowsocks") }
            p.user = String(text[..<at])
            (p.host, p.port) = hostPort(String(text[text.index(after: at)...]))
        } else if let user = p.user {
            let plain = decoded(user)
            p.user = plain.contains(":") ? plain : base64Texts(plain).first
        }
        guard let user = p.user, let colon = user.firstIndex(of: ":"), !p.host.isEmpty, let port = port(p.port) else { return broken(p.name, "Shadowsocks") }
        return shadowsocks(name: p.name, host: p.host, port: port, method: String(user[..<colon]),
                           password: String(user[user.index(after: colon)...]), plugin: p.query["plugin"], q: p.query)
    }

    static func shadowsocks(name: String, host: String, port: Int, method: String, password: String, plugin: String?,
                            q: [String: String] = [:]) -> ParsedServer {
        var ob: [String: JSONValue] = ["type": "shadowsocks", "server": .string(host), "server_port": JSONValue(port),
                                       "method": .string(method.lowercased()), "password": .string(password)]
        func no(_ why: String) -> ParsedServer { ParsedServer(name: name, unsupportedReason: why, kind: "Shadowsocks") }
        if let plugin, !plugin.isEmpty {
            let parts = plugin.split(separator: ";", maxSplits: 1).map(String.init)
            let id = parts.first == "simple-obfs" ? "obfs-local" : parts.first ?? ""
            guard ["obfs-local", "v2ray-plugin"].contains(id) else { return no(L("They use the \(id) plugin")) }
            ob["plugin"] = .string(id)
            ob["plugin_opts"] = .string(parts.count > 1 ? parts[1] : "")
        }
        let transport = q["type"] ?? "tcp"
        guard ["", "tcp", "raw", "none"].contains(transport) else { return no(L("They use the \(transport) transport")) }
        let security = q["security"] ?? "none"
        guard ["", "none"].contains(security) else { return no(L("They use \(security) security")) }
        return ParsedServer(name: name, outbound: .object(ob), kind: "Shadowsocks")
    }

    static func parseHysteria2(_ link: String) -> ParsedServer {
        let p = split(link), q = p.query
        // `host:443,20000-30000` and `mport=20000-30000` name the ports the client hops over.
        let written = (p.port.isEmpty ? "443" : p.port).split(separator: ",").map(String.init)
        guard let user = p.user, !user.isEmpty, !p.host.isEmpty,
              let port = written.lazy.compactMap({ port($0.split(separator: "-").first.map(String.init)) }).first else { return broken(p.name, "Hysteria2") }
        let hop = (written.count > 1 || written[0].contains("-") ? written : []) + (q["mport"] ?? "").split(separator: ",").map(String.init)
        return hysteria2(name: p.name, host: p.host, port: port, password: decoded(user), hop: hop,
                         obfs: q["obfs"], obfsPassword: q["obfs-password"], q: q)
    }

    static func hysteria2(name: String, host: String, port: Int, password: String, hop: [String], obfs: String?, obfsPassword: String?,
                          q: [String: String]) -> ParsedServer {
        // The first port is always there too: the wall and the bridge go by it.
        var ob: [String: JSONValue] = ["type": "hysteria2", "server": .string(host), "server_port": JSONValue(port), "password": .string(password)]
        var tls: [String: JSONValue] = ["enabled": true]
        if let sni = q["sni"], !sni.isEmpty { tls["server_name"] = .string(sni) }
        certificate(q, into: &tls)
        ob["tls"] = .object(tls)
        if let obfs, !obfs.isEmpty, obfs != "none" {
            guard obfs == "salamander" else { return ParsedServer(name: name, unsupportedReason: L("They use the \(obfs) obfuscation"), kind: "Hysteria2") }
            ob["obfs"] = ["type": "salamander", "password": .string(obfsPassword ?? "")]
        }
        let ranges = hop.compactMap { part -> String? in
            let ends = part.split(separator: "-").map { Self.port($0.trimmingCharacters(in: .whitespaces)) }
            guard (1...2).contains(ends.count), let first = ends[0], let last = ends[ends.count - 1], first <= last else { return nil }
            return "\(first):\(last)"
        }
        if !ranges.isEmpty, tls["pin"] == nil { ob["server_ports"] = .array(ranges.map(JSONValue.string)) }
        return ParsedServer(name: name, outbound: .object(ob), kind: "Hysteria2")
    }

    /// How the server proves itself, when it is not an ordinary certificate.
    /// `pin` and `verify_name` are for Xray (see `XrayBridge.carries`): sing-box has nothing like them.
    static func certificate(_ q: [String: String], into tls: inout [String: JSONValue]) {
        let pin = (q["pcs"] ?? q["pinSHA256"] ?? "").replacingOccurrences(of: ":", with: "").lowercased()
        if !pin.isEmpty { tls["pin"] = .string(pin); return }
        if let v = q["vcn"], !v.isEmpty { tls["verify_name"] = .string(v); return }
        if ["insecure", "allowInsecure", "allow_insecure", "allowinsecure"].contains(where: { ["1", "true"].contains(q[$0]?.lowercased() ?? "") }) {
            tls["insecure"] = true
        }
    }

    // MARK: TLS and transport

    /// VLESS, VMess and Trojan travel the same ways: `ob` gets the TLS and the transport of `q`.
    static func stream(_ base: [String: JSONValue], q: [String: String], name: String, kind: String) -> ParsedServer {
        var ob = base
        func no(_ why: String) -> ParsedServer { ParsedServer(name: name, unsupportedReason: why, kind: kind) }
        func value(_ key: String) -> String? { q[key].flatMap { $0.isEmpty ? nil : $0 } }

        let security = value("security") ?? "none"
        if security == "tls" || security == "reality" {
            var tls: [String: JSONValue] = ["enabled": true]
            if let sni = value("sni") { tls["server_name"] = .string(sni) }
            // REALITY works with a browser's handshake only, and sing-box refuses it without one.
            if let fp = value("fp") ?? (security == "reality" ? "chrome" : nil) { tls["utls"] = ["enabled": true, "fingerprint": .string(fp)] }
            if security == "reality" {
                guard let pbk = value("pbk") else { return no(L("REALITY without a public key")) }
                tls["reality"] = ["enabled": true, "public_key": .string(pbk), "short_id": .string(q["sid"] ?? "")]
            } else {
                certificate(q, into: &tls)
            }
            ob["tls"] = .object(tls)
        } else if security != "none" {
            return no(L("They use \(security) security"))
        }

        let transport = value("type") ?? "tcp"
        let hosts = (value("host") ?? "").split(separator: ",").map { JSONValue.string($0.trimmingCharacters(in: .whitespaces)) }
        switch transport {
        case "ws", "websocket":
            var ws: [String: JSONValue] = ["type": "ws", "path": .string(q["path"] ?? "/")]
            if let h = value("host") { ws["headers"] = ["Host": .string(h)] }
            ob["transport"] = .object(ws)
        case "httpupgrade":
            var up: [String: JSONValue] = ["type": "httpupgrade", "path": .string(q["path"] ?? "/")]
            if let h = value("host") { up["host"] = .string(h) }
            ob["transport"] = .object(up)
        case "h2", "http":
            var h2: [String: JSONValue] = ["type": "http", "path": .string(q["path"] ?? "/")]
            if !hosts.isEmpty { h2["host"] = .array(hosts) }
            ob["transport"] = .object(h2)
        case "xhttp", "splithttp":
            // Carried by Xray, see `XrayBridge`.
            let alpn = (q["alpn"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if alpn == ["h3"] { return no(L("They use the xhttp transport over HTTP/3")) }
            var x: [String: JSONValue] = ["type": "xhttp", "path": .string(q["path"] ?? "/"), "mode": .string(value("mode") ?? "auto")]
            if let h = value("host") { x["host"] = .string(h) }
            if let extra = value("extra") {
                guard let parsed = try? JSONValue.parse(Data(extra.utf8)), case .object = parsed else {
                    return no(L("The xhttp settings in the link cannot be read"))
                }
                x["extra"] = parsed
            }
            ob["transport"] = .object(x)
            if let e = value("encryption") { ob["encryption"] = .string(e) }
            if case .object(var tls)? = ob["tls"] {
                if !alpn.isEmpty { tls["alpn"] = .array(alpn.map(JSONValue.string)) }
                if case .object(var reality)? = tls["reality"] {
                    if let v = value("spx") { reality["spider_x"] = .string(v) }
                    if let v = value("pqv") { reality["mldsa65_verify"] = .string(v) }
                    tls["reality"] = .object(reality)
                }
                ob["tls"] = .object(tls)
            }
        case "grpc", "gun":
            var grpc: [String: JSONValue] = ["type": "grpc", "service_name": .string(q["serviceName"] ?? "")]
            // A name that starts with "/" is Xray's own way to write the whole path.
            if q["serviceName"]?.hasPrefix("/") == true, let a = value("authority") { grpc["authority"] = .string(a) }
            ob["transport"] = .object(grpc)
        case "kcp", "mkcp":
            guard let masks = kcpMasks(q) else { return no(L("They use the \(transport) transport")) }
            ob["transport"] = ["type": "mkcp", "masks": .array(masks)]
        case "tcp", "raw", "none":
            if value("headerType") == "http" {
                ob["transport"] = ["type": "raw-http", "path": .string(value("path") ?? "/"), "host": .array(hosts)]
            }
        default:
            return no(L("They use the \(transport) transport"))
        }
        // VLESS with encryption of its own exists in Xray only.
        if let e = value("encryption"), e != "none" { ob["encryption"] = .string(e) }
        return ParsedServer(name: name, outbound: .object(ob), kind: kind)
    }

    /// Xray took the disguise out of mKCP itself: servers made before that need it as a mask.
    private static func kcpMasks(_ q: [String: String]) -> [JSONValue]? {
        if let fm = q["fm"], !fm.isEmpty { return (try? JSONValue.parse(Data(fm.utf8)))?.arrayValue }
        let seed = q["seed"] ?? "", header = q["headerType"].map { $0 == "none" ? "" : $0 }
        guard header != nil || !seed.isEmpty else { return [] }
        let known = ["": "", "dns": "dns", "dtls": "dtls", "srtp": "srtp", "utp": "utp", "wechat-video": "wechat", "wechat": "wechat", "wireguard": "wireguard"]
        guard let kind = known[header ?? ""], kind.isEmpty || seed.isEmpty else { return nil }
        return [["type": "mkcp-legacy", "settings": ["header": .string(kind), "value": .string(kind == "dns" ? q["host"] ?? "" : seed)]]]
    }

    // MARK: Whole subscriptions

    public typealias Servers = (servers: [VPNServer], outbounds: [String: JSONValue])

    /// Any subscription: links (plain or in base64), Xray's or sing-box's JSON.
    public static func servers(fromSubscription body: String) throws -> Servers {
        let raw = body.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        func isJSON(_ s: String) -> Bool { s.hasPrefix("{") || s.hasPrefix("[") }
        let texts = [raw] + (isJSON(raw) ? [] : base64Texts(raw))
        for text in texts {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isJSON(t), let json = try? JSONValue.parse(Data(t.utf8)) else { continue }
            if !json.stringArray.isEmpty { return servers(fromLinks: try subscriptionLinks(from: json.stringArray.joined(separator: "\n"))) }
            let parsed = servers(fromJSON: json)
            guard !parsed.isEmpty else { throw LinkError.noServers }
            return numbered(parsed)
        }
        if texts.contains(where: { $0.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("proxies:") } }) { throw LinkError.clash }
        return servers(fromLinks: try subscriptionLinks(from: raw))
    }

    static func servers(fromJSON json: JSONValue) -> [ParsedServer] {
        // Shadowsocks' own list (SIP008).
        if let list = json["servers"]?.arrayValue, json["outbounds"] == nil {
            return list.compactMap { s in
                guard let host = s["server"]?.text, let port = port(s["server_port"]?.text), let method = s["method"]?.text else { return nil }
                let plugin = s["plugin"]?.text.map { $0.isEmpty ? "" : "\($0);\(s["plugin_opts"]?.text ?? "")" }
                return shadowsocks(name: s["remarks"]?.text ?? host, host: host, port: port, method: method, password: s["password"]?.text ?? "", plugin: plugin)
            }
        }
        // One config for each server, or one config with many. A config that repeats servers
        // the list has under names of their own ("Auto") adds nothing.
        var found: [(server: ParsedServer, alone: Bool)] = []
        for config in json.arrayValue ?? [json] {
            let isOutbound = config["protocol"] != nil || config["type"] != nil
            let outbounds = config["outbounds"]?.arrayValue ?? (isOutbound ? [config] : [])
            let list = outbounds.contains { $0["protocol"] != nil } ? xray(outbounds) : singBox(outbounds)
            for (i, one) in list.enumerated() {
                var s = one
                if let title = config["remarks"]?.text, !title.isEmpty { s.name = i == 0 ? title : "\(title) \(i + 1)" }
                found.append((s, list.count == 1))
            }
        }
        var seen = Set(found.filter(\.alone).compactMap(\.server.outbound))
        return found.filter { f in
            guard !f.alone, let ob = f.server.outbound else { return true }
            return seen.insert(ob).inserted
        }.map(\.server)
    }

    // MARK: Xray's outbounds

    static func xray(_ outbounds: [JSONValue]) -> [ParsedServer] {
        let own: Set = ["freedom", "direct", "blackhole", "block", "dns", "loopback"]
        let proxies = outbounds.filter { !own.contains($0["protocol"]?.stringValue ?? "freedom") }
        let tags = Set(proxies.compactMap { $0["tag"]?.stringValue })
        func hop(_ o: JSONValue) -> String? {
            [o["proxySettings"]?["tag"], o["streamSettings"]?["sockopt"]?["dialerProxy"]].compactMap { $0?.stringValue }.first(where: tags.contains)
        }
        let hops = Set(proxies.compactMap(hop))
        return proxies.filter { !hops.contains($0["tag"]?.stringValue ?? "") }.map { o in
            var s = xrayServer(o)
            if hop(o) != nil { s.outbound = nil; s.unsupportedReason = L("They go through a chain of servers") }
            return s
        }
    }

    static func xrayServer(_ o: JSONValue) -> ParsedServer {
        let name = o["tag"]?.text ?? "server", proto = o["protocol"]?.stringValue ?? ""
        let settings = o["settings"]
        let to = settings?["vnext"]?.arrayValue?.first ?? settings?["servers"]?.arrayValue?.first ?? settings
        let user = to?["users"]?.arrayValue?.first ?? to
        func no(_ why: String, _ kind: String = "VPN") -> ParsedServer { ParsedServer(name: name, unsupportedReason: why, kind: kind) }
        guard ["vless", "vmess", "trojan", "shadowsocks", "hysteria", "hysteria2"].contains(proto) else { return no(L("\(proto) is not supported")) }
        guard let host = to?["address"]?.text, !host.isEmpty, let port = port(to?["port"]?.text) else { return no(L("The server has no address")) }

        let st = o["streamSettings"]
        var q: [String: String] = [:]
        func set(_ key: String, _ v: JSONValue?) { if let t = v?.text ?? v?.stringArray.joined(separator: ","), !t.isEmpty { q[key] = t } }
        let names = ["raw": "tcp", "websocket": "ws", "splithttp": "xhttp", "mkcp": "kcp", "gun": "grpc"]
        let written = (st?["method"] ?? st?["network"])?.stringValue ?? "tcp"
        let net = names[written] ?? written
        q["type"] = net
        set("security", st?["security"])
        let tls = q["security"] == "reality" ? st?["realitySettings"] : st?["tlsSettings"]
        for (from, key) in [("serverName", "sni"), ("fingerprint", "fp"), ("password", "pbk"), ("publicKey", "pbk"), ("shortId", "sid"), ("spiderX", "spx"),
                            ("mldsa65Verify", "pqv"), ("alpn", "alpn"), ("allowInsecure", "insecure"), ("pinnedPeerCertSha256", "pcs"),
                            ("verifyPeerCertByName", "vcn")] { set(key, tls?[from]) }

        // Masks change every packet: one that is not known here means no connection.
        let mask = st?["finalmask"]
        let udp = mask?["udp"]?.arrayValue ?? []
        if let other = (mask?["tcp"]?.arrayValue ?? []).compactMap({ $0["type"]?.stringValue }).first(where: { $0 != "fragment" }) {
            return no(L("They use the \(other) obfuscation"))
        }

        if proto.hasPrefix("hysteria") {
            guard (settings?["version"]?.intValue ?? 2) == 2 else { return no(L("\("Hysteria 1") is not supported"), "Hysteria") }
            guard net == "hysteria" || st == nil || proto == "hysteria2" else { return no(L("They use the \(net) transport"), "Hysteria2") }
            let hy = st?["hysteriaSettings"]
            var obfs: String?, secret: String?
            for m in udp {
                let type = m["type"]?.stringValue ?? ""
                if type == "noise" { continue }   // sent before the data; the server does not wait for it
                guard type == "salamander", (m["settings"]?["packetSize"]?.text ?? "").isEmpty else { return no(L("They use the \(type) obfuscation"), "Hysteria2") }
                obfs = type; secret = m["settings"]?["password"]?.text
            }
            let hop = mask?["quicParams"]?["udpHop"]?["ports"]?.text ?? hy?["udphop"]?["port"]?.text ?? ""
            return hysteria2(name: name, host: host, port: port, password: hy?["auth"]?.text ?? user?["password"]?.text ?? "",
                             hop: hop.split(separator: ",").map(String.init), obfs: obfs, obfsPassword: secret, q: q)
        }

        if !udp.isEmpty {
            guard net == "kcp", udp.allSatisfy({ ["mkcp-legacy", "salamander"].contains($0["type"]?.stringValue ?? "") }) else {
                return no(L("They use the \(udp.first?["type"]?.stringValue ?? "") obfuscation"))
            }
            let clean = udp.map { m -> JSONValue in
                var keep: [String: JSONValue] = [:]
                for k in ["header", "value", "password"] { if let v = m["settings"]?[k]?.text { keep[k] = .string(v) } }
                return ["type": m["type"] ?? "", "settings": .object(keep)]
            }
            q["fm"] = compact(.array(clean))
        }

        func options(_ key: String) -> JSONValue? { st?["\(key)Settings"] }
        switch net {
        case "ws":
            set("path", options("ws")?["path"])
            set("host", options("ws")?["host"] ?? options("ws")?["headers"]?["Host"] ?? options("ws")?["headers"]?["host"])
        case "httpupgrade": set("path", options("httpupgrade")?["path"]); set("host", options("httpupgrade")?["host"])
        case "grpc": set("serviceName", options("grpc")?["serviceName"]); set("authority", options("grpc")?["authority"])
        case "h2", "http": set("path", options("http")?["path"]); set("host", options("http")?["host"])
        case "kcp":
            set("seed", options("kcp")?["seed"]); set("headerType", options("kcp")?["header"]?["type"])
            set("host", options("kcp")?["header"]?["domain"])
        case "xhttp":
            let x = options("xhttp") ?? options("splithttp")
            for key in ["path", "host", "mode"] { set(key, x?[key]) }
            // The finer settings may stand next to the path or inside `extra`.
            var extra = (x?.objectValue ?? [:]).filter { !["path", "host", "mode", "extra"].contains($0.key) }
            extra.merge(x?["extra"]?.objectValue ?? [:]) { $1 }
            if !extra.isEmpty { q["extra"] = compact(.object(extra)) }
        default:
            let header = (options("raw") ?? options("tcp"))?["header"]
            set("headerType", header?["type"])
            if let request = header?["request"] {
                if let first = request["path"]?.stringArray.first { q["path"] = first }
                set("host", request["headers"]?["Host"])
            }
        }

        switch proto {
        case "vless":
            guard let id = user?["id"]?.text, !id.isEmpty else { return no(L("Invalid vless link: no uuid"), "VLESS") }
            set("flow", user?["flow"]); set("encryption", user?["encryption"])
            return vless(name: name, host: host, port: port, id: id, q: q)
        case "vmess":
            guard let id = user?["id"]?.text, !id.isEmpty else { return no(L("The server has no address"), "VMess") }
            return vmess(name: name, host: host, port: port, id: id, cipher: user?["security"]?.text, alterID: user?["alterId"]?.intValue ?? 0, q: q)
        case "trojan":
            q["security"] = q["security"] ?? "none"   // written out here, unlike in a link
            return trojan(name: name, host: host, port: port, password: user?["password"]?.text ?? "", q: q)
        default:
            return shadowsocks(name: name, host: host, port: port, method: to?["method"]?.text ?? "", password: to?["password"]?.text ?? "", plugin: nil, q: q)
        }
    }

    private static func compact(_ v: JSONValue) -> String? { (try? v.encoded(pretty: false)).map { String(decoding: $0, as: UTF8.self) } }

    // MARK: sing-box's outbounds

    private static let singBoxKinds = ["vless": "VLESS", "vmess": "VMess", "trojan": "Trojan", "shadowsocks": "Shadowsocks", "hysteria2": "Hysteria2"]
    private static let singBoxFields: Set = ["type", "tag", "server", "server_port", "server_ports", "hop_interval", "uuid", "password", "method", "plugin",
        "plugin_opts", "security", "alter_id", "global_padding", "authenticated_length", "flow", "packet_encoding", "network", "obfs", "tls", "transport"]
    private static let singBoxTLS: Set = ["enabled", "disable_sni", "server_name", "insecure", "alpn", "min_version", "max_version", "cipher_suites",
        "certificate", "certificate_public_key_sha256", "fragment", "record_fragment", "utls", "reality"]
    /// Of no consequence for the connection: speed hints, how to look up and open it.
    private static let singBoxIgnored: Set = ["multiplex", "up_mbps", "down_mbps", "domain_strategy", "domain_resolver", "tcp_fast_open", "tcp_multi_path",
        "connect_timeout", "udp_fragment", "udp_over_tcp", "brutal_debug", "network_strategy", "fallback_delay"]

    static func singBox(_ outbounds: [JSONValue]) -> [ParsedServer] {
        let own: Set = ["direct", "block", "dns", "selector", "urltest"]
        return outbounds.compactMap { o in
            guard let type = o["type"]?.stringValue, !own.contains(type), case .object(let all) = o else { return nil }
            let name = o["tag"]?.text ?? "server"
            func no(_ why: String) -> ParsedServer { ParsedServer(name: name, unsupportedReason: why, kind: singBoxKinds[type] ?? "VPN") }
            guard let kind = singBoxKinds[type] else { return no(L("\(type) is not supported")) }
            if o["detour"] != nil { return no(L("They go through a chain of servers")) }
            guard let host = o["server"]?.text, !host.isEmpty else { return no(L("The server has no address")) }
            let unknown = all.keys.filter { !singBoxFields.contains($0) && !singBoxIgnored.contains($0) }
                + (o["tls"]?.objectValue ?? [:]).keys.filter { !singBoxTLS.contains($0) }
            if let first = unknown.min() { return no(L("They use the setting “\(first)”, which Bubble Zip does not know")) }
            var ob = all.filter { singBoxFields.contains($0.key) && $0.key != "tag" }
            if port(o["server_port"]?.text) == nil {
                guard let first = port(o["server_ports"]?.stringArray.first?.split(separator: ":").first.map(String.init)) else { return no(L("The server has no address")) }
                ob["server_port"] = JSONValue(first)
            }
            return ParsedServer(name: name, outbound: .object(ob), kind: kind)
        }
    }
}

extension JSONValue {
    /// A string or a number as text: panels write ports and flags either way.
    var text: String? {
        switch self {
        case .string(let s): s
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let b): b ? "true" : "false"
        default: nil
        }
    }
}
