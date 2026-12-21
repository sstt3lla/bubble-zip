import CryptoKit
import Foundation

/// XHTTP is a transport sing-box does not have, so Xray-core carries it as a second
/// process that has no way out of its own:
///
///     program → sing-box → Xray (127.0.0.1) → sing-box → the VPN server
///
/// Xray's only outbound is a SOCKS inbound of sing-box, and sing-box lets that inbound
/// reach the VPN servers' own addresses and nothing else. The firewall does not let Xray
/// out either. If Xray stops, its servers stop answering; nothing goes around them.
public enum XrayBridge {
    public struct Ports: Sendable {
        public var vless: Int
        public var socks: Int
        public static let service = Ports(vless: 19200, socks: 19201)
        /// The safe test runs next to a working service.
        public static let test = Ports(vless: 19210, socks: 19211)
    }

    struct Endpoint: Hashable { var host: String; var port: Int }

    static let inboundTag = "xray-in"

    /// True for a stored outbound that only Xray can carry.
    public static func carries(_ outbound: JSONValue) -> Bool {
        outbound["transport"]?["type"]?.stringValue == "xhttp"
    }

    /// Local credentials come from the server's own secret: the same subscription gives
    /// the same config, and another program cannot guess them.
    static func secret(_ purpose: String, _ seed: String) -> [UInt8] {
        Array(SHA256.hash(data: Data("bubblezip-xray|\(purpose)|\(seed)".utf8)))
    }

    static func localUUID(tag: String, outbound: JSONValue) -> String {
        var b = Array(secret("uuid|\(tag)", outbound["uuid"]?.stringValue ?? "").prefix(16))
        b[6] = (b[6] & 0x0f) | 0x40
        b[8] = (b[8] & 0x3f) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])).uuidString.lowercased()
    }

    static func password(_ servers: [(String, JSONValue)]) -> String {
        secret("socks", servers.map { $0.1["uuid"]?.stringValue ?? "" }.joined(separator: "|"))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// What sing-box gets instead of the real server. `bridge_host` is read by
    /// `KitConfigBuilder`: the real address still needs direct DNS and a TUN exclusion.
    static func localOutbound(tag: String, outbound: JSONValue, ports: Ports) -> JSONValue {
        [
            "enabled": true,
            "type": "vless",
            "server": "127.0.0.1",
            "server_port": JSONValue(ports.vless),
            "uuid": .string(localUUID(tag: tag, outbound: outbound)),
            "packet_encoding": "xudp",
            "bridge_host": .array(endpoints(outbound).map { .string($0.host) }),
        ]
    }

    /// Addresses Xray may open for this server: the server itself and, when the link
    /// has one, the separate download server.
    static func endpoints(_ outbound: JSONValue) -> [Endpoint] {
        var out: [Endpoint] = []
        func add(_ host: String?, _ port: Int?) {
            guard let host, !host.isEmpty, let port else { return }
            let e = Endpoint(host: host.lowercased(), port: port)
            if !out.contains(e) { out.append(e) }
        }
        add(outbound["server"]?.stringValue, outbound["server_port"]?.intValue)
        let down = outbound["transport"]?["extra"]?["downloadSettings"]
        add(down?["address"]?.stringValue, down?["port"]?.intValue)
        return out
    }

    static func streamSettings(_ ob: JSONValue) -> JSONValue {
        let transport = ob["transport"]
        var xhttp: [String: JSONValue] = [
            "path": transport?["path"] ?? "/",
            "mode": transport?["mode"] ?? "auto",
        ]
        if let host = transport?["host"] { xhttp["host"] = host }
        if case .object(var extra)? = transport?["extra"] {
            // The download half must not find its own way out.
            if case .object(var down)? = extra["downloadSettings"] {
                down["sockopt"] = ["dialerProxy": "via"]
                extra["downloadSettings"] = .object(down)
            }
            xhttp["extra"] = .object(extra)
        }
        var stream: [String: JSONValue] = [
            "network": "xhttp",
            "security": "none",
            "xhttpSettings": .object(xhttp),
            "sockopt": ["dialerProxy": "via"],
        ]
        if let tls = ob["tls"], tls["enabled"]?.isTruthy == true {
            var settings: [String: JSONValue] = [:]
            if let sni = tls["server_name"] { settings["serverName"] = sni }
            settings["fingerprint"] = tls["utls"]?["fingerprint"] ?? "chrome"
            if let reality = tls["reality"] {
                settings["publicKey"] = reality["public_key"]
                settings["shortId"] = reality["short_id"] ?? ""
                if let v = reality["spider_x"] { settings["spiderX"] = v }
                if let v = reality["mldsa65_verify"] { settings["mldsa65Verify"] = v }
                stream["security"] = "reality"
                stream["realitySettings"] = .object(settings)
            } else {
                if let alpn = tls["alpn"] { settings["alpn"] = alpn }
                stream["security"] = "tls"
                stream["tlsSettings"] = .object(settings)
            }
        }
        return .object(stream)
    }

    /// Xray's config: one local VLESS inbound, a user per server, a route per user.
    /// The first outbound is a black hole, so an unmatched connection dies.
    static func config(servers: [(String, JSONValue)], ports: Ports) -> JSONValue {
        var clients: [JSONValue] = []
        var outbounds: [JSONValue] = [["tag": "drop", "protocol": "blackhole"]]
        var rules: [JSONValue] = []
        for (tag, ob) in servers {
            clients.append(["id": .string(localUUID(tag: tag, outbound: ob)), "email": .string(tag)])
            var user: [String: JSONValue] = ["id": ob["uuid"] ?? "", "encryption": ob["encryption"] ?? "none"]
            if let flow = ob["flow"] { user["flow"] = flow }
            outbounds.append([
                "tag": .string(tag),
                "protocol": "vless",
                "settings": ["vnext": [[
                    "address": .string((ob["server"]?.stringValue ?? "").lowercased()),
                    "port": ob["server_port"] ?? 443,
                    "users": [.object(user)],
                ]]],
                "streamSettings": streamSettings(ob),
            ])
            rules.append(["type": "field", "user": [.string(tag)], "outboundTag": .string(tag)])
        }
        outbounds.append([
            "tag": "via",
            "protocol": "socks",
            "settings": ["servers": [[
                "address": "127.0.0.1",
                "port": JSONValue(ports.socks),
                "users": [["user": "xray", "pass": .string(password(servers))]],
            ]]],
        ])
        return [
            "log": ["loglevel": "warning", "access": "none"],
            "inbounds": [[
                "tag": "from-sing-box",
                "listen": "127.0.0.1",
                "port": JSONValue(ports.vless),
                "protocol": "vless",
                "settings": ["clients": .array(clients), "decryption": "none"],
            ]],
            "outbounds": .array(outbounds),
            "routing": ["domainStrategy": "AsIs", "rules": .array(rules)],
        ]
    }

    /// sing-box's side: the SOCKS inbound for Xray and the rules that allow it the
    /// servers' addresses only. The rules go before everything else in the route.
    static func addingReturnPath(_ config: JSONValue, servers: [(String, JSONValue)], ports: Ports) -> JSONValue {
        guard !servers.isEmpty, case .object(var c) = config, var inbounds = c["inbounds"]?.arrayValue,
              case .object(var route)? = c["route"], let rules = route["rules"]?.arrayValue else { return config }
        inbounds.append([
            "type": "socks", "tag": .string(inboundTag), "listen": "127.0.0.1", "listen_port": JSONValue(ports.socks),
            "users": [["username": "xray", "password": .string(password(servers))]],
        ])
        var own: [JSONValue] = []
        var seen = Set<Endpoint>()
        for e in servers.flatMap({ endpoints($0.1) }) where seen.insert(e).inserted {
            var rule: [String: JSONValue] = ["inbound": [.string(inboundTag)], "port": [JSONValue(e.port)], "outbound": "direct"]
            if let cidr = KitConfigBuilder.hostCIDR(e.host) { rule["ip_cidr"] = [.string(cidr)] } else { rule["domain"] = [.string(e.host)] }
            own.append(.object(rule))
        }
        own.append(["inbound": [.string(inboundTag)], "action": "reject"])
        route["rules"] = .array(own + rules)
        c["inbounds"] = .array(inbounds)
        c["route"] = .object(route)
        return .object(c)
    }
}

/// Everything the service runs from: sing-box's config and, when a server needs it, Xray's.
public struct ServiceConfig: Equatable, Sendable {
    public var singBox: JSONValue
    public var xray: JSONValue?

    public init(singBox: JSONValue, xray: JSONValue? = nil) {
        self.singBox = singBox
        // JSONValue takes a nil literal as JSON null; null means "no Xray" here.
        self.xray = xray == .some(.null) ? nil : xray
    }

    /// What travels to the helper. Without Xray it is the plain sing-box config;
    /// with it both sit in one envelope, which an older helper refuses as a whole.
    public func encoded() throws -> Data {
        guard let xray else { return try singBox.encoded() }
        return try JSONValue.object(["sing_box": singBox, "xray": xray]).encoded()
    }

    public init(decoding data: Data) throws {
        let v = try JSONValue.parse(data)
        if let s = v["sing_box"] { self.init(singBox: s, xray: v["xray"]) } else { self.init(singBox: v) }
    }
}
