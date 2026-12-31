import Foundation

/// The simulated Mac used by the sandbox. It is a JSON file
/// (`<sandbox>/world.json`) that is re-read on every snapshot, so a tester can
/// change it while the app runs (break the proxy, reset Leak Protection…).
public struct SandboxWorld: Codable, Equatable, Sendable {
    public var singBoxAvailable = true
    public var helperReady = true
    public var installed = true
    public var running = false
    public var wallLoaded = false
    public var anchorInPFConf = true
    public var systemDNS = ["1.1.1.1"]
    public var otherVPN: String?
    /// Latency in ms by proxy host or server tag/name; -1 means no answer.
    public var latency: [String: Int] = [:]
    public var directIP = "93.184.xxx.40"
    public var proxyIP = "185.143.xxx.12 · France"
    public var gateway = "192.168.1.1"
    public var failInstall = false
    public var latestVersion: String?
    public var latestNotes: [String] = []
    /// Lines appended to the simulated sing-box log by the engine.
    public var actions: [String] = []

    // Things already on the simulated Mac (scenario "conflicts"). Optional so
    // older world files still load.
    public var kitInstalled: Bool?
    public var foreignSingBox: Bool?
    public var connectedSystemVPN: String?
    public var runningVPNApp: String?
    public var systemProxy: String?
    public var busyPort: Int?
    /// The log was cleared: only what happens after that is in it.
    public var logCleared: Bool?
    public var networkFilter: String?
    public var tailscale: Bool?
    public var dnsBeforeBubbleZip: [String]?
    public var proxyBeforeBubbleZip: String?
    /// IP score: the proxy's exit address looks flagged (scenario "ip-flagged").
    public var proxyIPFlagged: Bool?
    /// Fraud score of a VPN server's address by server name.
    public var serverRisk: [String: Int]?

    public init() {}

    /// The world that matches the Figma mockups.
    public static var demo: SandboxWorld {
        var w = SandboxWorld()
        w.latency = [
            "185.143.0.12": 46,      // Main Proxy
            "91.204.13.7": 120,      // Backup Proxy
            "45.77.200.31": -1,      // Work Proxy: not responding
            "Netherlands 2": 180,
            "Netherlands 1": 210,
            "Germany 1": 860,
            "Finland 1": -1,
            "Poland 1": 95,
            "Poland 2": 140,
            "Latvia 1": 230,
        ]
        w.serverRisk = ["Netherlands 2": 22, "Netherlands 1": 0, "Germany 1": 12]
        w.latestVersion = "9.0"
        w.latestNotes = [
            "Manual server choice inside a subscription",
            "Presets update in the background",
            "Fixed: Leak Protection check after macOS updates",
        ]
        return w
    }
}

public final class SandboxEngine: ProtectionEngine, @unchecked Sendable {
    public let isSandbox = true
    public let directory: URL
    private let lock = NSLock()
    private var config: JSONValue?
    private var startedAt = Date()
    private var trafficBase: [String: Int64] = [:]
    private var selected: [String: String] = [:]
    private var offlineProbeOn = false
    private var checkedServer: String?
    /// Simulated delays, shortened in tests.
    public var delay: Duration

    public var worldURL: URL { directory.appendingPathComponent("world.json") }

    public init(directory: URL, delay: Duration = .milliseconds(450)) {
        self.directory = directory
        self.delay = delay
        if !FileManager.default.fileExists(atPath: worldURL.path) { save(.demo) }
    }

    public func load() -> SandboxWorld {
        lock.withLock {
            guard let data = try? Data(contentsOf: worldURL),
                  let w = try? JSONDecoder().decode(SandboxWorld.self, from: data) else { return .demo }
            return w
        }
    }

    public func save(_ world: SandboxWorld) {
        lock.withLock {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? enc.encode(world).write(to: worldURL, options: .atomic)
        }
    }

    public func mutate(_ change: (inout SandboxWorld) -> Void) {
        var w = load(); change(&w); save(w)
    }

    private func record(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        mutate { w in
            w.actions.append("\(stamp) [sandbox] \(line)")
            if w.actions.count > 300 { w.actions.removeFirst(w.actions.count - 300) }
        }
    }

    private func pause() async { try? await Task.sleep(for: delay) }

    // MARK: ProtectionEngine

    public func snapshot() async -> SystemSnapshot {
        let w = load()
        var s = SystemSnapshot()
        s.singBoxAvailable = w.singBoxAvailable
        s.helperReady = w.helperReady
        s.serviceInstalled = w.installed
        s.serviceRunning = w.installed && w.running
        s.tunUp = s.serviceRunning
        s.wallLoaded = w.installed && w.wallLoaded && w.anchorInPFConf
        s.wallMissing = w.installed && !w.wallLoaded
        s.anchorInPFConf = !w.installed || w.anchorInPFConf
        s.systemDNS = w.systemDNS
        s.otherVPN = w.otherVPN
        return s
    }

    public func install(config: Data) async throws {
        await pause()
        let w = load()
        guard w.singBoxAvailable else { throw EngineError.singBoxMissing }
        if w.failInstall {
            record("install failed: no internet through sing-box; rolled back")
            throw EngineError.failed("There is no internet through sing-box. Everything was rolled back.")
        }
        self.config = (try? ServiceConfig(decoding: config))?.singBox
        mutate { $0.installed = true; $0.running = true; $0.wallLoaded = true; $0.anchorInPFConf = true }
        startedAt = Date(); trafficBase = [:]
        record("installed the service, the wall and started sing-box")
    }

    public func start(config: Data) async throws {
        await pause()
        guard load().installed else { throw EngineError.notInstalled }
        self.config = (try? ServiceConfig(decoding: config))?.singBox
        mutate { $0.running = true; $0.wallLoaded = true }
        startedAt = Date(); trafficBase = [:]
        record("wall up, sing-box started")
    }

    public func stop() async throws {
        await pause()
        mutate { $0.running = false; $0.wallLoaded = false }
        record("sing-box stopped, wall down")
    }

    public func apply(config: Data) async throws {
        await pause()
        // With Xray the sing-box config sits in an envelope, see `ServiceConfig`.
        let new = (try? ServiceConfig(decoding: config))?.singBox
        if let old = self.config, let new, KitExporter.differsOnlyInServer(old, new) {
            self.config = new
            record("config applied, server switched live")
            return
        }
        self.config = new
        lock.withLock { selected = [:] }   // a restarted sing-box begins with the config's choice
        record("config applied, sing-box restarted, wall kept up")
    }

    public func repairLeakProtection() async throws {
        await pause()
        mutate { $0.anchorInPFConf = true; $0.wallLoaded = $0.running }
        record("anchor line restored in /etc/pf.conf")
    }

    public func setSystemDNS(_ servers: [String]) async throws {
        await pause()
        mutate { w in
            if w.dnsBeforeBubbleZip == nil { w.dnsBeforeBubbleZip = w.systemDNS }
            w.systemDNS = servers
        }
        record("system DNS set to \(servers.joined(separator: ", "))")
    }

    public func log(lines: Int) async throws -> [String] {
        let w = load()
        var out: [String] = []
        let now = Date()
        let fmt = DateFormatter()
        fmt.dateFormat = "Z yyyy-MM-dd HH:mm:ss"
        let samples = [
            ("Telegram", "149.154.167.51:443", "vpn-auto"),
            ("Safari", "ya.ru:443", "direct"),
            ("Claude", "api.anthropic.com:443", "isp-main"),
            ("curl", "api.ipify.org:443", "isp-main"),
            ("ssh", "github.com:22", "vpn-auto"),
            ("Google Chrome", "www.youtube.com:443", "isp-main"),
        ]
        for i in 0..<(w.logCleared == true ? 0 : max(0, lines - w.actions.count)) {
            let s = samples[i % samples.count]
            let t = now.addingTimeInterval(Double(-(lines - i) * 7))
            out.append("\(fmt.string(from: t)) INFO [\(1000 + i)] outbound/\(s.2): process \(s.0) → \(s.1)")
        }
        return out + w.actions.suffix(lines)
    }

    public func logSize() async -> Int64? { load().logCleared == true ? 0 : 52 * 1024 * 1024 }

    public func clearLog() async throws {
        await pause()
        mutate { $0.logCleared = true; $0.actions = [] }
    }

    public func uninstall() async throws {
        await pause()
        mutate { w in
            w.installed = false; w.running = false; w.wallLoaded = false
            if let dns = w.dnsBeforeBubbleZip { w.systemDNS = dns; w.dnsBeforeBubbleZip = nil }
            if let p = w.proxyBeforeBubbleZip { w.systemProxy = p; w.proxyBeforeBubbleZip = nil }
        }
        record("service, wall and root copies removed; DNS and proxy settings restored")
    }

    public func latency(tag: String, host: String?, port: Int?) async -> Int? {
        try? await Task.sleep(for: .milliseconds(120))
        let w = load()
        let server = tag == KitExporter.proxyTag ? outbound(tag)?["server"]?.stringValue : nil
        for key in [host, server, tag, serverName(tag)].compactMap({ $0 }) {
            if let v = w.latency[key] { return v < 0 ? nil : v }
        }
        if tag == KitExporter.vpnTag || tag == KitExporter.vpnFastestTag, let cur = await vpnServer() {
            return await latency(tag: cur, host: nil, port: nil)
        }
        // Unknown hosts get a stable made-up value.
        let seed = (host ?? tag).unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
        return 40 + seed % 260
    }

    private func outbound(_ tag: String) -> JSONValue? {
        lock.withLock { config?["outbounds"]?.arrayValue?.first { $0["tag"]?.stringValue == tag } }
    }

    private func serverName(_ tag: String) -> String? {
        // vless-3-netherlands-2 → match against latency names.
        let w = load()
        let norm = tag.lowercased()
        return w.latency.keys.first { name in
            let slug = name.lowercased().replacingOccurrences(of: " ", with: "-")
            return norm.hasSuffix(slug)
        }
    }

    public func traffic() async -> TrafficSnapshot? {
        let w = load()
        guard w.running else { return nil }
        let elapsed = Date().timeIntervalSince(startedAt)
        let final = lock.withLock { config?["route"]?["final"]?.stringValue } ?? KitExporter.proxyTag
        let rulesText = lock.withLock { (try? config?["route"]?["rules"]?.encoded(pretty: false)).map { String(decoding: $0, as: UTF8.self) } } ?? ""
        let usesVPN = rulesText.contains(KitExporter.vpnTag)
        var snap = TrafficSnapshot()
        // A believable base (as in the mockups) plus growth while it runs.
        // Built step by step: in VPN mode `final` is the VPN tag itself.
        var base: [String: Int64] = ["direct": 34_000_000]
        if usesVPN { base[KitExporter.vpnTag] = 186_000_000 }
        base[final] = 1_020_000_000
        for (tag, b) in base where b > 0 || tag == final {
            let rate: Double = tag == final ? 420_000 : (tag == "direct" ? 9_000 : 60_000)
            snap.bytes[tag, default: 0] += b + Int64(elapsed * rate)
        }
        if final == KitExporter.vpnTag { snap.bytes[KitExporter.proxyTag] = snap.bytes[KitExporter.proxyTag] ?? 0 }
        snap.apps[final] = Set((1...31).map { "App \($0)" })
        if usesVPN { snap.apps[KitExporter.vpnTag] = ["Telegram", "ssh"] }
        snap.apps["direct"] = ["Safari", "Yandex Music"]
        return snap
    }

    public func liveConnections() async -> [LiveConnection] {
        guard load().running else { return [] }
        let final = lock.withLock { config?["route"]?["final"]?.stringValue } ?? KitExporter.proxyTag
        let vpn = await currentServer(group: KitExporter.vpnFastestTag) ?? "vless-1-netherlands-2"
        let vpnChain = [KitExporter.vpnTag, KitExporter.vpnFastestTag, vpn]
        let proxyChain = final == KitExporter.vpnTag ? vpnChain : [final]
        let now = Date()
        return [
            LiveConnection(process: "Telegram", processPath: "/Applications/Telegram.app/Contents/MacOS/Telegram",
                           host: "149.154.167.51", destinationIP: "149.154.167.51", port: 443, rule: "ip_cidr=149.154.160.0/20",
                           chain: vpnChain, upload: 48_000, download: 1_200_000, started: now.addingTimeInterval(-600)),
            LiveConnection(process: "Google Chrome", processPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                           host: "www.youtube.com", destinationIP: "142.250.74.78", port: 443, rule: "final",
                           chain: proxyChain, upload: 120_000, download: 38_000_000, started: now.addingTimeInterval(-90)),
            LiveConnection(process: "Claude", processPath: "/Applications/Claude.app/Contents/MacOS/Claude",
                           host: "api.anthropic.com", destinationIP: "160.79.104.10", port: 443, rule: "process_name=Claude",
                           chain: proxyChain, upload: 90_000, download: 410_000, started: now.addingTimeInterval(-30)),
            LiveConnection(process: "com.apple.WebKit.Networking",
                           processPath: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking",
                           host: "ya.ru", destinationIP: "77.88.44.242", port: 443, rule: "rule_set=geosite-category-ru",
                           chain: ["direct"], upload: 8_000, download: 240_000, started: now.addingTimeInterval(-15)),
            LiveConnection(process: "ssh", processPath: "/usr/bin/ssh", host: "github.com", destinationIP: "140.82.121.4", port: 22,
                           rule: "port=22", chain: vpnChain, upload: 30_000, download: 52_000, started: now.addingTimeInterval(-300)),
            LiveConnection(process: "Spotify", processPath: "/Applications/Spotify.app/Contents/MacOS/Spotify",
                           host: "audio-fa.scdn.co", destinationIP: "151.101.2.248", port: 443, rule: "final",
                           chain: proxyChain, upload: 4_000, download: 9_800_000, started: now.addingTimeInterval(-200)),
        ]
    }

    public func currentServer(group: String) async -> String? {
        if let s = lock.withLock({ selected[group] }) { return s }
        if group == KitExporter.vpnTag { return outbound(group)?["default"]?.stringValue }
        guard let members = outbound(group)?["outbounds"]?.stringArray, !members.isEmpty else { return nil }
        let w = load()
        var best: (String, Int)?
        for m in members {
            guard let name = serverName(m), let l = w.latency[name], l >= 0 else { continue }
            if best == nil || l < best!.1 { best = (m, l) }
        }
        return best?.0 ?? members.first
    }

    /// The server the VPN's traffic goes through.
    private func vpnServer() async -> String? {
        if let s = await currentServer(group: KitExporter.vpnTag), s != KitExporter.vpnFastestTag { return s }
        return await currentServer(group: KitExporter.vpnFastestTag)
    }

    public func selectServer(_ id: String, group: String, closingOld: Bool) async throws {
        lock.withLock { selected[group] = id }
        record("selector \(group) → \(id)\(closingOld ? ", old connections closed" : "")")
    }

    public func runSafeTest(config: Data, hasVPN: Bool, update: @escaping @Sendable (TestStep) -> Void) async -> Bool {
        let w = load()
        let cfg = (try? ServiceConfig(decoding: config))?.singBox
        let proxy = cfg?["outbounds"]?.arrayValue?.first { $0["tag"]?.stringValue == KitExporter.proxyTag }
        let host = proxy?["server"]?.stringValue
        func step(_ k: TestStep.Kind, _ s: TestStepState) { update(TestStep(kind: k, state: s)) }

        step(.proxyResponds, .running)
        await pause()
        let ms = await latency(tag: KitExporter.proxyTag, host: host, port: nil)
        guard proxy == nil || ms != nil else {
            step(.proxyResponds, .failed("The connection did not answer. Check the address, the password or the link."))
            return false
        }
        step(.proxyResponds, .passed(detail: ms.map { "\($0) ms" }))
        step(.addressChanges, .running)
        await pause()
        step(.addressChanges, .passed(detail: "\(w.directIP) → \(w.proxyIP)"))
        step(.encryptedDNS, .running)
        await pause()
        step(.encryptedDNS, .passed(detail: nil))
        return true
    }

    public func inspectCompatibility() async -> [CompatibilityFinding] {
        try? await Task.sleep(for: delay)
        let w = load()
        let kit: KitInstall? = w.kitInstalled == true ? KitInstall(
            serviceInstalledByKit: true, secretsDirectory: "~/.secrets/common",
            proxyURL: "socks5://kit:sandbox-kit-password@198.51.100.50:1080",
            subscriptionURL: "https://lumen.example/sub/kit-sandbox-token",
            updaterPlist: "~/Library/LaunchAgents/com.local.singbox.vless-refresh.plist", sbCommand: "/usr/local/bin/sb") : nil
        return CompatibilityReport.findings(
            kit: kit,
            foreignSingBox: w.foreignSingBox == true ? ("homebrew.mxcl.sing-box", false, [Int32(4242)]) : nil,
            systemVPNs: w.connectedSystemVPN.map { [$0] } ?? [],
            vpnApps: w.runningVPNApp.map { [($0, Int32(4343))] } ?? [],
            foreignTunnels: w.otherVPN != nil && w.runningVPNApp == nil ? ["utun5"] : [],
            proxy: w.systemProxy,
            busyPorts: w.busyPort.map { [($0, "Hiddify", Int32(4444))] } ?? [],
            filters: w.networkFilter.map { [$0] } ?? [],
            routerDNS: w.systemDNS.first.map(SystemSnapshot.isPrivate) == true ? w.systemDNS : nil,
            tailscale: w.tailscale == true)
    }

    public func fix(_ finding: CompatibilityFinding) async throws {
        await pause()
        switch finding.kind {
        case .kit: mutate { $0.kitInstalled = false }
        case .foreignSingBox: mutate { $0.foreignSingBox = false }
        case .systemVPN: mutate { $0.connectedSystemVPN = nil }
        case .vpnApp: mutate { $0.runningVPNApp = nil; $0.otherVPN = nil }
        case .portBusy: mutate { $0.busyPort = nil }
        case .systemProxy: mutate { $0.proxyBeforeBubbleZip = $0.systemProxy; $0.systemProxy = nil }
        case .routerDNS: try await setSystemDNS(["1.1.1.1"]); return
        default: return
        }
        record("fixed: \(finding.title)")
    }

    public func fetchSubscription(_ url: URL, deviceID: String) async throws -> Data {
        try await fetch(url)
    }

    public func fetch(_ url: URL) async throws -> Data {
        await pause()
        try Task.checkCancellation()   // as URLSession does
        let s = url.absoluteString
        if s.hasSuffix(".srs") { return Data("SRS\u{1}sandbox \(url.lastPathComponent)".utf8) }
        if s.contains("lumen") { return Data(Self.lumenSubscription.utf8) }
        if s.contains("fail") { throw LinkError.http(404) }
        return Data(Self.backupSubscription.utf8)
    }

    /// Simulated lookups for the IP score; nothing leaves the Mac.
    public func beginOfflineProbe(config: Data) async throws {
        await pause()
        lock.withLock { offlineProbeOn = true }
    }

    public func endOfflineProbe() async { lock.withLock { offlineProbeOn = false } }

    public func probe(_ url: URL, via route: RouteTarget) async throws -> Data {
        await pause()
        let w = load()
        guard w.running || lock.withLock({ offlineProbeOn }) else { throw LinkError.http(502) }
        return try lookup(url, vpn: route == .vpn, server: route == .vpn ? await vpnServer() : nil, w)
    }

    public func beginServerProbe(_ server: String) async throws { lock.withLock { checkedServer = server } }

    public func probeServer(_ url: URL) async throws -> Data {
        await pause()
        let w = load()
        guard w.running, let server = lock.withLock({ checkedServer }) else { throw LinkError.http(502) }
        return try lookup(url, vpn: true, server: server, w)
    }

    private func lookup(_ url: URL, vpn: Bool, server: String?, _ w: SandboxWorld) throws -> Data {
        // Each VPN server has an address and a fraud score of its own.
        let risk = server.flatMap(serverName).flatMap { w.serverRisk?[$0] } ?? 8
        let flagged = !vpn && w.proxyIPFlagged == true
        let ip = vpn ? "45.140.12.\(risk == 8 ? 7 : 100 + risk)" : "185.143.0.12"
        let (cc, city, asn, org) = vpn ? ("NL", "Amsterdam", 60068, "Datacamp Limited") : ("FR", "Paris", 12876, "Example Telecom SAS")
        let host = url.host ?? ""
        let path = url.absoluteString
        func json(_ v: JSONValue) -> Data { (try? v.encoded(pretty: false)) ?? Data() }
        if url == IPPassport.selfLookup || host == "api.ipapi.is" {
            return json(["ip": .string(ip), "location": ["country_code": .string(cc), "city": .string(city)],
                         "asn": ["asn": JSONValue(asn), "org": .string(org)], "company": ["name": .string(org), "type": vpn ? "hosting" : "isp"]])
        }
        if host == "stat.ripe.net" {
            if path.contains("network-info") { return json(["data": ["prefix": .string(vpn ? "45.140.12.0/24" : "185.143.0.0/22"), "asns": [.string(String(asn))]]]) }
            if path.contains("prefix-overview") { return json(["data": ["asns": [["asn": JSONValue(asn), "holder": .string(org)]]]]) }
            return json(["data": ["records": [[["key": "netname", "value": .string(vpn ? "DATACAMP-NL" : "EXAMPLE-FR")], ["key": "country", "value": .string(cc)]]]]])
        }
        if host == "api.ip2location.io" {
            return json(["ip": .string(ip), "country_code": .string(cc), "city_name": .string(city), "asn": .string(String(asn)),
                         "as": .string(org), "is_proxy": .bool(flagged)])
        }
        if host == "proxycheck.io" {
            return json(["status": "ok", ip: ["network": ["asn": .string("AS\(asn)"), "provider": .string(org), "type": vpn || flagged ? "Hosting" : "Residential"],
                                              "location": ["country_code": .string(cc), "city_name": .string(vpn ? "Rotterdam" : city),
                                                           "timezone": .string(vpn ? "Europe/Amsterdam" : "Europe/Paris")],
                                              "detections": ["vpn": .bool(vpn || flagged), "proxy": .bool(flagged), "tor": false, "compromised": false,
                                                             "hosting": .bool(vpn || flagged)]]])
        }
        if host == "api.ipquery.io" {
            return json(["ip": .string(ip), "isp": ["asn": .string("AS\(asn)"), "org": .string(org)],
                         "location": ["country_code": .string(cc), "city": .string(city), "timezone": .string(vpn ? "Europe/Amsterdam" : "Europe/Paris")],
                         "risk": ["is_mobile": false, "is_vpn": .bool(flagged), "is_tor": false, "is_proxy": false, "is_datacenter": .bool(vpn)]])
        }
        if host == "api.stopforumspam.org" {
            return json(["success": 1, "ip": ["value": .string(ip), "appears": 0, "asn": JSONValue(asn), "country": .string(cc.lowercased())]])
        }
        if host == "ipinfo.io" {
            return json(["ip": .string(ip), "city": .string(city), "country": .string(cc), "org": .string("AS\(asn) \(org)")])
        }
        if host == "scamalytics.com" {
            let score = flagged ? 64 : (vpn ? risk : 3)
            return Data("<html><script>{\"ip\":\"\(ip)\",\"score\":\"\(score)\",\"risk\":\"\(score > 34 ? "High" : score > 10 ? "Medium" : "Low")\",\"is_blacklisted_external\":false}</script></html>".utf8)
        }
        throw LinkError.http(404)
    }

    public func gatewayAddress() async -> String? { load().gateway }

    public func checkForUpdate(currentVersion: String) async throws -> ReleaseInfo? {
        await pause()
        let w = load()
        guard let v = w.latestVersion, UpdateChecker.isNewer(v, than: currentVersion) else { return nil }
        return ReleaseInfo(version: v, notes: w.latestNotes, downloadURL: nil)
    }

    // MARK: Fake subscriptions (made-up keys, documentation addresses)

    static func vless(_ name: String, _ host: String, transport: String = "tcp") -> String {
        let n = name.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? name
        return "vless://00000000-0000-4000-8000-000000000000@\(host):443?security=reality&sni=www.example.com&fp=chrome&pbk=SANDBOXpublicKEYsandboxPUBLICkeySANDBOXpk&sid=01&type=\(transport)&flow=xtls-rprx-vision#\(n)"
    }

    static var lumenSubscription: String {
        var lines = [vless("Netherlands 2", "203.0.113.2"), vless("Netherlands 1", "203.0.113.1"),
                     vless("Germany 1", "203.0.113.11"), vless("Finland 1", "203.0.113.21")]
        for (i, n) in ["Sweden 1", "Sweden 2", "France 1", "France 2", "Spain 1", "Italy 1", "Austria 1", "Estonia 1", "Latvia 2"].enumerated() {
            lines.append(vless(n, "203.0.113.\(100 + i)", transport: "quic"))
        }
        return Data(lines.joined(separator: "\n").utf8).base64EncodedString()
    }

    static var backupSubscription: String {
        [vless("Poland 1", "198.51.100.1"), vless("Poland 2", "198.51.100.2"), vless("Latvia 1", "198.51.100.3")]
            .joined(separator: "\n")
    }
}
