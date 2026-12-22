import Foundation

/// The app’s own requests (subscriptions, rule databases, updates) go through the
/// proxy or the VPN while the service runs, never around them.
public enum TunnelSession {
    static func configuration(port: Int?, timeout: TimeInterval = 30) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        if let port {
            cfg.connectionProxyDictionary = ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": port]
        }
        cfg.timeoutIntervalForRequest = timeout
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        return cfg
    }

    /// Proxy first, then the VPN. Direct only when sing-box does not run: before the
    /// first setup or after the user turned protection off. If the service stopped by
    /// itself, the wall blocks a direct request anyway.
    static func ports(serviceRunning: Bool) -> [Int?] {
        serviceRunning ? [KitExporter.probeProxyPort, KitExporter.probeVPNPort] : [nil]
    }

    private static func attempt<T>(_ body: (URLSession) async throws -> T) async throws -> T {
        let running = Shell.run("/usr/bin/pgrep", ["-x", "sing-box"]).status == 0
        var last: Error = URLError(.cannotConnectToHost)
        for port in ports(serviceRunning: running) {
            let session = URLSession(configuration: configuration(port: port))
            defer { session.finishTasksAndInvalidate() }
            do { return try await body(session) } catch {
                if Task.isCancelled { throw error }
                last = error
            }
        }
        throw last
    }

    public static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await attempt { try await $0.data(for: request) }
    }

    public static func download(from url: URL) async throws -> (URL, URLResponse) {
        try await attempt { try await $0.download(from: url) }
    }
}
