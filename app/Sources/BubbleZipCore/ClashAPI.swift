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

    /// Closes the open connections that go through the group; the programs open new ones.
    public func closeConnections(through group: String) async {
        let open = (try? await request("/connections"))?["connections"]?.arrayValue ?? []
        for id in Self.connectionIDs(through: group, in: open) {
            _ = try? await request("/connections/\(id)", method: "DELETE")
        }
    }

    static func connectionIDs(through group: String, in connections: [JSONValue]) -> [String] {
        connections.filter { $0["chains"]?.stringArray.contains(group) == true }.compactMap { $0["id"]?.stringValue }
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

    /// Bytes per outbound since the service started.
    public func traffic(memory: inout TrafficMemory) async -> TrafficSnapshot? {
        guard let v = try? await request("/connections"), let conns = v["connections"]?.arrayValue else { return nil }
        return memory.update(conns)
    }
}

/// Counts bytes per first outbound of each chain. sing-box lists open connections only:
/// one that is gone from the list is added to the totals and forgotten.
public struct TrafficMemory: Sendable {
    private struct Entry { var outbound: String, bytes: Int64 }
    private var open: [String: Entry] = [:]
    private var closed: [String: Int64] = [:]
    private var apps: [String: Set<String>] = [:]

    public init() {}
    var openCount: Int { open.count }

    public mutating func update(_ connections: [JSONValue]) -> TrafficSnapshot {
        var now: [String: Entry] = [:]
        for c in connections {
            guard let id = c["id"]?.stringValue else { continue }
            // Chains run from the last hop to the rule's outbound: [server, vpn-fastest, vpn-auto].
            let outbound = c["chains"]?.stringArray.last ?? "direct"
            let bytes = Int64((c["upload"]?.intValue ?? 0) + (c["download"]?.intValue ?? 0))
            now[id] = Entry(outbound: outbound, bytes: max(bytes, open[id]?.bytes ?? 0))
            if let path = c["metadata"]?["processPath"]?.stringValue, !path.isEmpty {
                apps[outbound, default: []].insert((path as NSString).lastPathComponent)
            }
        }
        for (id, e) in open where now[id] == nil { closed[e.outbound, default: 0] += e.bytes }
        open = now
        var snap = TrafficSnapshot()
        snap.bytes = closed
        for e in open.values { snap.bytes[e.outbound, default: 0] += e.bytes }
        snap.apps = apps
        return snap
    }
}
