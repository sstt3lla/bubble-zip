import Foundation

/// sing-box's Clash-compatible API on 127.0.0.1 (enabled by the app's config):
/// live traffic, outbound delays and server switching without a restart.
public struct ClashAPI: Sendable {
    public var port: Int
    public var secret: String
    let session: URLSession

    public init(port: Int = KitExporter.clashPort, secret: String) {
        self.port = port
        self.secret = secret
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]   // never through a proxy
        cfg.timeoutIntervalForRequest = 8
        self.session = URLSession(configuration: cfg)
    }

    func request(_ path: String, method: String = "GET", body: JSONValue? = nil) async throws -> JSONValue {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { throw EngineError.failed("bad url") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try body.encoded(pretty: false)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw LinkError.http(code) }
        return data.isEmpty ? .null : try JSONValue.parse(data)
    }

    public func delay(_ tag: String, url: String = "https://www.gstatic.com/generate_204", timeoutMs: Int = 5000) async -> Int? {
        let t = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag
        let u = url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? url
        guard let v = try? await request("/proxies/\(t)/delay?url=\(u)&timeout=\(timeoutMs)") else { return nil }
        return v["delay"]?.intValue
    }

    public func now(_ group: String) async -> String? {
        let g = group.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? group
        return try? await request("/proxies/\(g)")["now"]?.stringValue
    }

    public func select(_ server: String, group: String) async throws {
        let g = group.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? group
        _ = try await request("/proxies/\(g)", method: "PUT", body: ["name": .string(server)])
    }

    public func connections() async -> [LiveConnection] {
        guard let v = try? await request("/connections"), let conns = v["connections"]?.arrayValue else { return [] }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return conns.map { c in
            let m = c["metadata"] ?? [:]
            let path = m["processPath"]?.stringValue
            let host = m["host"]?.stringValue ?? ""
            let ip = m["destinationIP"]?.stringValue
            let rule = [c["rule"]?.stringValue, c["rulePayload"]?.stringValue].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "=")
            return LiveConnection(
                process: path.map { ($0 as NSString).lastPathComponent } ?? (m["process"]?.stringValue ?? "unknown"),
                processPath: path,
                host: host.isEmpty ? (ip ?? "") : host,
                destinationIP: ip,
                port: Int(m["destinationPort"]?.stringValue ?? "") ?? m["destinationPort"]?.intValue ?? 0,
                network: m["network"]?.stringValue ?? "tcp",
                rule: rule.isEmpty ? "final" : rule,
                chain: (c["chains"]?.stringArray ?? []).reversed(),
                upload: Int64(c["upload"]?.intValue ?? 0),
                download: Int64(c["download"]?.intValue ?? 0),
                started: c["start"]?.stringValue.flatMap { iso.date(from: $0) })
        }
    }

    /// Sums connection bytes per first outbound of each chain. Closed
    /// connections are remembered by id so totals only grow.
    public func traffic(memory: inout [String: (outbound: String, bytes: Int64, app: String?)]) async -> TrafficSnapshot? {
        guard let v = try? await request("/connections"), let conns = v["connections"]?.arrayValue else { return nil }
        for c in conns {
            guard let id = c["id"]?.stringValue else { continue }
            let chains = c["chains"]?.stringArray ?? []
            // Chains run from the last hop to the rule's outbound: [server, vpn-fastest, vpn-auto].
            let outbound = chains.last ?? "direct"
            let bytes = Int64((c["upload"]?.intValue ?? 0) + (c["download"]?.intValue ?? 0))
            let process = c["metadata"]?["processPath"]?.stringValue.map { ($0 as NSString).lastPathComponent }
            memory[id] = (outbound, max(bytes, memory[id]?.bytes ?? 0), process)
        }
        var snap = TrafficSnapshot()
        for (_, e) in memory {
            snap.bytes[e.outbound, default: 0] += e.bytes
            if let app = e.app, !app.isEmpty { snap.apps[e.outbound, default: []].insert(app) }
        }
        return snap
    }
}
