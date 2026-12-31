import Foundation

/// Removes secrets from everything an AI agent can receive.
///
/// Two layers: the agent API never serializes secret fields at all (no
/// passwords, links, keys or full server addresses), and every outgoing text
/// also goes through `redact`, which replaces the known secret values of this
/// Mac and anything that looks like a credential with placeholders. The
/// second layer catches secrets that reach a log line or an error message.
public struct Redactor: Sendable {
    /// Exact secret values and what to show instead, longest first.
    public private(set) var values: [(secret: String, label: String)] = []

    public init() {}

    public mutating func add(_ secret: String?, label: String) {
        guard let s = secret?.trimmingCharacters(in: .whitespacesAndNewlines), s.count >= 4 else { return }
        if values.contains(where: { $0.secret == s }) { return }
        values.append((s, "‹secret:\(label)›"))
        values.sort { $0.secret.count > $1.secret.count }
    }

    /// Everything secret that this Mac's data holds.
    public static func make(data: AppData, secrets: SecretStore, extra: [String: String] = [:]) -> Redactor {
        var r = Redactor()
        for p in data.proxies {
            r.add((try? secrets.get(p.secretKey)) ?? nil, label: "password")
            r.add(p.username, label: "user")
            r.add(p.host, label: "proxy-address")
        }
        for s in data.subscriptions {
            if let link = (try? secrets.get(s.urlSecretKey)) ?? nil {
                r.add(link, label: "subscription-link")
                if let url = URL(string: link) {
                    if let host = url.host, s.kind == .subscription { r.add(host, label: "subscription-host") }
                    for part in url.path.split(separator: "/") where part.count >= 8 { r.add(String(part), label: "token") }
                    for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
                        r.add(item.value, label: "token")
                    }
                }
            }
            if let text = (try? secrets.get(s.outboundsSecretKey)) ?? nil,
               let obs = try? JSONValue.parse(Data(text.utf8)).objectValue {
                for ob in obs.values.map(XrayBridge.opened) {
                    r.add(ob["server"]?.stringValue, label: "vpn-server")
                    r.add(ob["uuid"]?.stringValue, label: "uuid")
                    r.add(ob["password"]?.stringValue, label: "password")
                    r.add(ob["obfs"]?["password"]?.stringValue, label: "password")
                    r.add(ob["encryption"]?.stringValue, label: "key")
                    for mask in ob["transport"]?["masks"]?.arrayValue ?? [] {
                        for v in mask["settings"]?.objectValue?.values.compactMap(\.stringValue) ?? [] { r.add(v, label: "password") }
                    }
                    r.add(ob["tls"]?["reality"]?["public_key"]?.stringValue, label: "key")
                    r.add(ob["tls"]?["reality"]?["short_id"]?.stringValue, label: "key")
                }
            }
        }
        r.add((try? secrets.get("clash-api-secret")) ?? nil, label: "api-secret")
        for (label, value) in extra { r.add(value, label: label) }
        return r
    }

    /// Credential-looking text, even when its value is not known.
    static let patterns: [(NSRegularExpression, String)] = {
        let list: [(String, String)] = [
            // scheme://user:password@host → scheme://‹secret›@host
            (#"([a-zA-Z][a-zA-Z0-9+.-]*://)[^\s/@"'<>]+@"#, "$1‹secret:credentials›@"),
            // Whole VLESS / VMess / Trojan / SS links
            (#"\b(vless|vmess|trojan|ss|hysteria2?|hy2|tuic)://[^\s"'<>]+"#, "$1://‹secret:link›"),
            // "password": "…", "uuid": "…", "secret": "…" in JSON
            (#"("(?:password|passwd|uuid|secret|token|private_key|public_key|short_id|psk)"\s*:\s*")[^"]*(")"#, "$1‹secret›$2"),
            // Authorization headers
            (#"(?i)(authorization:\s*(?:bearer|basic)\s+)[A-Za-z0-9._~+/=-]+"#, "$1‹secret:token›"),
            // UUIDs
            (#"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#, "‹secret:uuid›"),
            // Long opaque tokens in URLs (subscription paths and query values)
            (#"(https?://[^\s/"'<>]+/(?:[^\s"'<>?]*/)?)[A-Za-z0-9_-]{24,}"#, "$1‹secret:token›"),
            (#"([?&](?:token|key|sub|secret|auth|password|uuid)=)[^\s&"'<>]+"#, "$1‹secret:token›"),
        ]
        return list.compactMap { p in (try? NSRegularExpression(pattern: p.0)).map { ($0, p.1) } }
    }()

    public func redact(_ text: String) -> String {
        var out = text
        for (secret, label) in values where out.contains(secret) {
            out = out.replacingOccurrences(of: secret, with: label)
        }
        for (re, template) in Self.patterns {
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: template)
        }
        return out
    }

    public func redact(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let s): return .string(redact(s))
        case .array(let a): return .array(a.map(redact))
        case .object(let o):
            var r: [String: JSONValue] = [:]
            for (k, v) in o { r[k] = redact(v) }
            return .object(r)
        default: return value
        }
    }
}
