import Foundation

/// The state of the Mac as far as protection is concerned.
public struct SystemSnapshot: Equatable, Sendable {
    public var singBoxAvailable = true
    public var helperReady = true
    public var serviceInstalled = false
    public var serviceRunning = false
    public var tunUp = false
    /// pf is on and holds the wall's rules, as the helper read them from pf.
    public var wallLoaded = false
    /// The helper looked and the wall is not there. No answer is not the same: then both are false.
    public var wallMissing = false
    /// `/etc/pf.conf` still has the anchor line; a macOS update can remove it.
    public var anchorInPFConf = true
    public var systemDNS: [String] = []
    /// Another VPN app or network filter that breaks routing.
    public var otherVPN: String?

    public init() {}

    /// DNS answered by a router address is closed by the wall (install.sh check).
    public var dnsIsLocal: Bool {
        guard let first = systemDNS.first else { return false }
        return SystemSnapshot.isPrivate(first)
    }

    public static func isPrivate(_ ip: String) -> Bool {
        let p = ip.lowercased()
        if p.hasPrefix("10.") || p.hasPrefix("192.168.") || p.hasPrefix("169.254.") || p.hasPrefix("fe80:")
            || p.hasPrefix("fc") || p.hasPrefix("fd") { return true }
        let parts = p.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            if parts[0] == 172, (16...31).contains(parts[1]) { return true }
            if parts[0] == 100, (64...127).contains(parts[1]) { return true }
        }
        return false
    }
}

public struct TrafficSnapshot: Equatable, Sendable {
    /// Bytes per outbound tag (`isp-main`, `vpn-auto`, `direct`) since the service started.
    public var bytes: [String: Int64] = [:]
    /// Distinct app names per outbound.
    public var apps: [String: Set<String>] = [:]
    public init() {}
}

/// One open connection as sing-box sees it (Clash API `/connections`).
public struct LiveConnection: Sendable, Equatable {
    public var process: String
    public var processPath: String?
    public var host: String
    public var destinationIP: String?
    public var port: Int
    public var network: String
    /// The rule that matched, as sing-box names it (`process_name=…`, `final`).
    public var rule: String
    /// Outbound chain from the rule's outbound to the last hop.
    public var chain: [String]
    public var upload: Int64
    public var download: Int64
    public var started: Date?

    public init(process: String, processPath: String? = nil, host: String, destinationIP: String? = nil, port: Int,
                network: String = "tcp", rule: String, chain: [String], upload: Int64 = 0, download: Int64 = 0, started: Date? = nil) {
        self.process = process; self.processPath = processPath; self.host = host; self.destinationIP = destinationIP
        self.port = port; self.network = network; self.rule = rule; self.chain = chain
        self.upload = upload; self.download = download; self.started = started
    }
}

public enum TestStepState: Equatable, Sendable {
    case pending, running, passed(detail: String?), failed(String), skipped
}

public struct TestStep: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case proxyResponds, addressChanges, encryptedDNS }
    public var id: Kind { kind }
    public var kind: Kind
    public var state: TestStepState

    public init(kind: Kind, state: TestStepState = .pending) { self.kind = kind; self.state = state }

    public var title: String {
        switch kind {
        case .proxyResponds: L("The connection responds")
        case .addressChanges: L("Your address changes")
        case .encryptedDNS: L("Encrypted DNS works")
        }
    }
}

public struct ReleaseInfo: Equatable, Sendable {
    public var version: String
    public var notes: [String]
    public var downloadURL: URL?
    /// The `.sig` file next to the package (see `UpdateSignature`).
    public var signatureURL: URL?
    /// The repository is private: files are fetched by the user's own `gh`.
    public var throughGitHubCLI: Bool
    public init(version: String, notes: [String], downloadURL: URL?, signatureURL: URL? = nil, throughGitHubCLI: Bool = false) {
        self.version = version; self.notes = notes; self.downloadURL = downloadURL
        self.signatureURL = signatureURL; self.throughGitHubCLI = throughGitHubCLI
    }
}

public enum EngineError: LocalizedError, Equatable {
    case helperUnavailable
    case helperNeedsApproval
    case singBoxMissing
    case notInstalled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .helperUnavailable: L("The background service helper is not available.")
        case .helperNeedsApproval: L("Allow Bubble Zip in System Settings → General → Login Items & Extensions.")
        case .singBoxMissing: L("sing-box was not found. Install it with Homebrew: brew install sing-box")
        case .notInstalled: L("The protection service is not installed. Run Setup Assistant.")
        case .failed(let s): s
        }
    }
}

/// Everything that touches the system goes through an engine. The real one
/// talks to the privileged helper and sing-box; the sandbox simulates the
/// whole world so states can be tested without changing the Mac.
public protocol ProtectionEngine: AnyObject, Sendable {
    var isSandbox: Bool { get }

    func snapshot() async -> SystemSnapshot
    /// Installs the service and the wall (install.sh), then starts it.
    func install(config: Data) async throws
    /// Wall up, service on (`sb on`), with a fresh config.
    func start(config: Data) async throws
    /// Service off, wall down (`sb off`). Never one without the other.
    func stop() async throws
    /// New config, wall stays up (`sb reload`). The service restarts, unless only the chosen
    /// VPN server differs: that one is switched live.
    func apply(config: Data) async throws
    /// Puts the anchor line back into /etc/pf.conf and reloads the wall.
    func repairLeakProtection() async throws
    func setSystemDNS(_ servers: [String]) async throws
    func log(lines: Int) async throws -> [String]
    func logSize() async -> Int64?
    /// Empties the log (asks the helper; the sandbox forgets its lines).
    func clearLog() async throws
    func uninstall() async throws

    /// Delay through an outbound when the service runs; TCP connect otherwise.
    func latency(tag: String, host: String?, port: Int?) async -> Int?
    func traffic() async -> TrafficSnapshot?
    /// Open connections right now (for agents building rules).
    func liveConnections() async -> [LiveConnection]
    /// The server a group currently uses (`vpn-fastest` → `vless-3-…`).
    func currentServer(group: String) async -> String?
    /// Switches the group live. Open connections stay on the old server unless `closingOld`.
    func selectServer(_ id: String, group: String, closingOld: Bool) async throws

    /// Setup Assistant: runs sing-box on a local test port only.
    func runSafeTest(config: Data, hasVPN: Bool, update: @escaping @Sendable (TestStep) -> Void) async -> Bool

    /// What already on the Mac would clash with Bubble Zip.
    func inspectCompatibility() async -> [CompatibilityFinding]
    /// Applies the fix of one finding (only after the user ticked it).
    func fix(_ finding: CompatibilityFinding) async throws

    func fetch(_ url: URL) async throws -> Data
    /// Servers the engines would refuse, with the reasons. Empty when they could not be asked.
    func refusedServers(_ outbounds: [String: JSONValue]) async -> [String: String]
    /// Downloads a VPN subscription the way subscription apps do (Happ-style
    /// client name and device headers), so panels that check them answer.
    func fetchSubscription(_ url: URL, deviceID: String) async throws -> Data
    /// GET through one connection only (the probe ports), for the IP score.
    func probe(_ url: URL, via route: RouteTarget) async throws -> Data
    /// The same through one VPN server that need not be in use. One server at a time.
    func beginServerProbe(_ server: String) async throws
    func probeServer(_ url: URL) async throws -> Data
    /// While protection is off there is no connection to probe through. This
    /// starts a short-lived sing-box as the user (local port only, no system
    /// changes) from a test config, and `probe` then goes through it.
    func beginOfflineProbe(config: Data) async throws
    func endOfflineProbe() async
    func gatewayAddress() async -> String?
    func checkForUpdate(currentVersion: String) async throws -> ReleaseInfo?
}

extension ProtectionEngine {
    public func refusedServers(_ outbounds: [String: JSONValue]) async -> [String: String] { [:] }
}
