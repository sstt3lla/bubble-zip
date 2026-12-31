import AppKit
import Foundation
import ServiceManagement
import SystemConfiguration

/// The real engine: root steps go to the privileged helper over XPC; status
/// is read without privileges; live data comes from sing-box's Clash API.
public final class SystemEngine: ProtectionEngine, @unchecked Sendable {
    public let isSandbox = false
    private let clash: ClashAPI
    let bundleResources: URL?
    private let updateRepository: String?
    private let workDirectory: URL
    private let lock = NSLock()
    private var trafficMemory = TrafficMemory()
    private var offlineProbe: CheckRun?

    public init(clashSecret: String, bundleResources: URL?, updateRepository: String?, workDirectory: URL) {
        self.clash = ClashAPI(secret: clashSecret)
        self.bundleResources = bundleResources
        self.updateRepository = updateRepository
        self.workDirectory = workDirectory
    }

    // MARK: Helper

    public static var helperService: SMAppService { SMAppService.daemon(plistName: KitPaths.helperPlistName) }

    /// Registers the helper; macOS asks the user to approve it once in
    /// System Settings → Login Items & Extensions.
    /// Installed by the .pkg (no Developer ID): nothing to register.
    public static var helperInstalledByPackage: Bool {
        FileManager.default.fileExists(atPath: KitPaths.helperDaemonPlist)
    }

    public func ensureHelper() throws {
        if Self.helperInstalledByPackage { return }
        let svc = Self.helperService
        switch svc.status {
        case .enabled: return
        case .requiresApproval:
            SMAppService.openSystemSettingsLoginItems()
            throw EngineError.helperNeedsApproval
        default:
            do { try svc.register() } catch {
                if svc.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                    throw EngineError.helperNeedsApproval
                }
                throw EngineError.failed(L("The helper could not be registered: \(error.localizedDescription)"))
            }
            if svc.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
                throw EngineError.helperNeedsApproval
            }
        }
    }

    private func withHelper<T>(_ body: @escaping (BubbleZipHelperProtocol, @escaping (Result<T, Error>) -> Void) -> Void) async throws -> T {
        try ensureHelper()
        return try await withCheckedThrowingContinuation { cont in
            let conn = NSXPCConnection(machServiceName: KitPaths.helperLabel, options: .privileged)
            conn.remoteObjectInterface = NSXPCInterface(with: BubbleZipHelperProtocol.self)
            let once = OnceBox()
            conn.resume()
            let proxy = conn.remoteObjectProxyWithErrorHandler { error in
                once.run { cont.resume(throwing: EngineError.failed(L("The helper did not answer: \(error.localizedDescription)"))) }
                conn.invalidate()
            }
            guard let helper = proxy as? BubbleZipHelperProtocol else {
                once.run { cont.resume(throwing: EngineError.helperUnavailable) }
                return
            }
            body(helper) { result in
                once.run { cont.resume(with: result) }
                conn.invalidate()
            }
        }
    }

    func helperCall(_ body: @escaping (BubbleZipHelperProtocol, @escaping (String?) -> Void) -> Void) async throws {
        let _: Void = try await withHelper { helper, done in
            body(helper) { err in done(err.map { .failure(EngineError.failed(HelperText.localized($0))) } ?? .success(())) }
        }
    }

    private func singBoxPath() -> String? {
        KitPaths.singBoxCandidates(bundleResources: bundleResources).first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: Status

    public func snapshot() async -> SystemSnapshot {
        var s = SystemSnapshot()
        s.singBoxAvailable = singBoxPath() != nil
        s.helperReady = Self.helperInstalledByPackage || Self.helperService.status == .enabled
        s.serviceInstalled = FileManager.default.fileExists(atPath: KitPaths.plist)
        s.serviceRunning = ServiceProcess.isRunning()
        let ifaces = Interfaces.current()
        s.tunUp = ifaces.keys.contains(KitPaths.tunInterface)
        let pfConf = (try? String(contentsOfFile: KitPaths.pfConf, encoding: .utf8)) ?? ""
        s.anchorInPFConf = !s.serviceInstalled || pfConf.contains("anchor \"\(KitPaths.label)\"")
        if s.helperReady, s.serviceInstalled {
            let count: Int? = try? await withHelper { h, done in h.wallRuleCount { done(.success($0)) } }
            s.wallLoaded = (count ?? 0) > 0 && s.anchorInPFConf
            s.wallMissing = count == 0
        } else {
            s.wallLoaded = s.serviceRunning && s.anchorInPFConf
        }
        s.systemDNS = Self.systemDNS()
        // Another VPN: a tunnel interface with an IPv4 address other than ours.
        s.otherVPN = ifaces.first { name, addrs in
            (name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp")) && name != KitPaths.tunInterface
                && addrs.contains { !$0.contains(":") }
        }.map { L("Another VPN is active (\($0.key))") }
        return s
    }

    public static func systemDNS() -> [String] {
        guard let store = SCDynamicStoreCreate(nil, "BubbleZip" as CFString, nil, nil),
              let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any],
              let servers = dict["ServerAddresses"] as? [String] else { return [] }
        return servers
    }

    // MARK: Actions

    public func install(config: Data) async throws {
        guard let path = singBoxPath() else { throw EngineError.singBoxMissing }
        try await helperCall { $0.install(config: config, singBoxPath: path, reply: $1) }
        lock.withLock { trafficMemory = TrafficMemory() }
    }

    public func start(config: Data) async throws {
        try await helperCall { $0.start(config: config, reply: $1) }
        lock.withLock { trafficMemory = TrafficMemory() }
    }

    public func stop() async throws { try await helperCall { $0.stop(reply: $1) } }
    public func apply(config: Data) async throws { try await helperCall { $0.apply(config: config, reply: $1) } }
    public func repairLeakProtection() async throws { try await helperCall { $0.repairAnchor(reply: $1) } }
    public func setSystemDNS(_ servers: [String]) async throws { try await helperCall { $0.setDNS(servers: servers, reply: $1) } }
    public func uninstall() async throws { try await helperCall { $0.uninstall(reply: $1) } }

    public func log(lines: Int) async throws -> [String] {
        let text: String = try await withHelper { h, done in
            h.readLog(lines: lines) { text, err in
                if let err { done(.failure(EngineError.failed(err))) } else { done(.success(text ?? "")) }
            }
        }
        return text.split(whereSeparator: \.isNewline).map(String.init)
    }

    public func clearLog() async throws { try await helperCall { $0.clearLog(reply: $1) } }

    public func logSize() async -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: KitPaths.logFile)[.size] as? NSNumber)?.int64Value
    }

    // MARK: Live data

    /// Measured by sing-box only. The app never connects to a proxy by itself:
    /// such a request would leave from the real address.
    public func latency(tag: String, host: String?, port: Int?) async -> Int? {
        // Only a real request through the connection counts: a direct TCP connect
        // would show the real address and measure the wrong thing.
        guard ServiceProcess.isRunning() else { return nil }
        return await clash.delay(tag)
    }

    public func traffic() async -> TrafficSnapshot? {
        var memory = lock.withLock { trafficMemory }
        let snap = await clash.traffic(memory: &memory)
        lock.withLock { trafficMemory = memory }
        return snap
    }

    public func currentServer(group: String) async -> String? { await clash.now(group) }

    public func liveConnections() async -> [LiveConnection] {
        guard ServiceProcess.isRunning() else { return [] }
        return await clash.connections()
    }
    public func selectServer(_ id: String, group: String, closingOld: Bool) async throws {
        try await clash.select(id, group: group)
        if closingOld { await clash.closeConnections(through: group) }
    }

    // MARK: Safe test (Setup Assistant)

    public func runSafeTest(config: Data, hasVPN: Bool, update: @escaping @Sendable (TestStep) -> Void) async -> Bool {
        func step(_ k: TestStep.Kind, _ s: TestStepState) { update(TestStep(kind: k, state: s)) }
        guard let bin = singBoxPath() else {
            step(.proxyResponds, .failed(EngineError.singBoxMissing.localizedDescription)); return false
        }
        step(.proxyResponds, .running)
        let check: CheckRun
        do { check = try startCheck(config, singBox: bin, file: "config-test.json") } catch {
            step(.proxyResponds, .failed(error.localizedDescription)); return false
        }
        defer { check.stop() }
        try? await Task.sleep(for: .seconds(1.5))
        guard check.isRunning else {
            step(.proxyResponds, .failed(L("sing-box stopped right away. The config was rejected."))); return false
        }

        let via = URLSession(configuration: TunnelSession.configuration(port: KitExporter.testPort, timeout: 12))
        defer { via.finishTasksAndInvalidate() }

        let t0 = Date()
        guard let after = try? await String(decoding: via.data(from: URL(string: "https://api.ipify.org")!).0, as: UTF8.self) else {
            step(.proxyResponds, .failed(L("The connection did not answer. Check the address, the password or the link.")))
            return false
        }
        step(.proxyResponds, .passed(detail: L("\(Int(Date().timeIntervalSince(t0) * 1000)) ms")))
        step(.addressChanges, .running)
        // Only the exit address: the real one is never asked for or shown.
        step(.addressChanges, .passed(detail: L("Sites see \(after)")))

        step(.encryptedDNS, .running)
        // A host name through SOCKS is resolved by sing-box over DNS-over-HTTPS.
        if (try? await via.data(from: URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!)) != nil {
            step(.encryptedDNS, .passed(detail: nil))
        } else {
            step(.encryptedDNS, .failed(L("Names could not be resolved through the connection."))); return false
        }
        return true
    }

    // MARK: Misc

    /// The programs inside the app check the servers as the user, without the service or the network.
    public func refusedServers(_ outbounds: [String: JSONValue]) async -> [String: String] {
        guard let singBox = singBoxPath() else { return [:] }
        let xray = KitPaths.bundledXray(resources: Bundle.main.resourceURL)
        func ask(_ bin: String?, _ args: [String], _ config: Data) throws -> String? {
            guard let bin else { throw EngineError.singBoxMissing }
            let r = Shell.run(bin, args, input: config)
            // -1: it did not start at all, and says nothing about the servers.
            guard r.status >= 0 else { throw EngineError.failed(r.reason) }
            return r.status == 0 ? nil : r.reason
        }
        return (try? ServerCheck.refused(outbounds, singBox: { try ask(singBox, ["check", "-c", "stdin"], $0) },
                                         xray: { try ask(xray, ["run", "-test", "-config", "stdin:"], $0) })) ?? [:]
    }

    public func fetch(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("BubbleZip/1.0 (sing-box)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await TunnelSession.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw LinkError.http(http.statusCode) }
        return data
    }

    public func fetchSubscription(_ url: URL, deviceID: String) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 30)
        // Panels (Remnawave, Marzban, 3x-ui…) pick the format from the client name
        // and many refuse unknown clients or ones without a device id.
        req.setValue("Happ/2.7.0", forHTTPHeaderField: "User-Agent")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.setValue(deviceID, forHTTPHeaderField: "x-hwid")
        req.setValue("macOS", forHTTPHeaderField: "x-device-os")
        let v = ProcessInfo.processInfo.operatingSystemVersion
        req.setValue("\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)", forHTTPHeaderField: "x-ver-os")
        req.setValue("Mac", forHTTPHeaderField: "x-device-model")
        let (data, resp) = try await TunnelSession.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw LinkError.http(http.statusCode) }
        return data
    }

    /// The app's own short-lived sing-box (and Xray, if the servers need it).
    private struct CheckRun {
        var singBox: Process
        var xray: Process?
        var config: URL

        var isRunning: Bool { singBox.isRunning }
        func stop() {
            for p in [singBox, xray].compactMap({ $0 }) where p.isRunning { p.terminate() }
            try? FileManager.default.removeItem(at: config)
        }
    }

    /// Runs `config` beside the service. The file holds passwords: it is readable by the
    /// user only and goes away with `stop`.
    private func startCheck(_ config: Data, singBox bin: String, file: String) throws -> CheckRun {
        let fm = FileManager.default
        try? fm.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        let url = workDirectory.appendingPathComponent(file)
        let proc = Process()
        do {
            let service = try ServiceConfig(decoding: config)
            try service.singBox.encoded().write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = ["run", "-c", url.path, "-D", workDirectory.path]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do { try proc.run() } catch { throw EngineError.failed(L("sing-box did not start: \(error.localizedDescription)")) }
            return CheckRun(singBox: proc, xray: try Self.startXray(service.xray), config: url)
        } catch {
            if proc.isRunning { proc.terminate() }
            try? fm.removeItem(at: url)
            throw error
        }
    }

    /// Xray for a check without the service. The config goes in through standard input,
    /// so the server keys are not written to disk.
    private static func startXray(_ config: JSONValue?) throws -> Process? {
        guard let config else { return nil }
        guard let bin = KitPaths.bundledXray(resources: Bundle.main.resourceURL) else {
            throw EngineError.failed(L("Xray is missing from the app. Install Bubble Zip again."))
        }
        let proc = Process(), input = Pipe()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = ["run", "-config", "stdin:"]
        proc.standardInput = input
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        try input.fileHandleForWriting.write(contentsOf: try config.encoded())
        try input.fileHandleForWriting.close()
        return proc
    }

    public func beginOfflineProbe(config: Data) async throws {
        guard let bin = singBoxPath() else { throw EngineError.singBoxMissing }
        let busy = lock.withLock { offlineProbe != nil }
        guard !busy, !Self.isListening(KitExporter.testPort) else {
            throw EngineError.failed(L("Another check is running. Try again in a moment."))
        }
        let check = try startCheck(config, singBox: bin, file: "config-score.json")
        lock.withLock { offlineProbe = check }
        // Ready when the local port answers (up to 4 s).
        for _ in 0..<40 {
            if !check.isRunning { break }
            if Self.isListening(KitExporter.testPort) { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        await endOfflineProbe()
        throw EngineError.failed(L("The check could not start: the connection settings were rejected."))
    }

    public func endOfflineProbe() async {
        lock.withLock { () -> CheckRun? in defer { offlineProbe = nil }; return offlineProbe }?.stop()
    }

    public func probe(_ url: URL, via route: RouteTarget) async throws -> Data {
        let offline = lock.withLock { offlineProbe != nil }
        let port = offline ? KitExporter.testPort : (route == .vpn ? KitExporter.probeVPNPort : KitExporter.probeProxyPort)
        return try await get(url, port: port)
    }

    public func beginServerProbe(_ server: String) async throws {
        try await clash.select(server, group: KitExporter.vpnCheckTag)
    }

    public func probeServer(_ url: URL) async throws -> Data { try await get(url, port: KitExporter.checkPort) }

    private func get(_ url: URL, port: Int) async throws -> Data {
        let session = URLSession(configuration: TunnelSession.configuration(port: port, timeout: 10))
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: url, timeoutInterval: 10)
        // A plain client name: nothing about the user goes into the request.
        req.setValue("Mozilla/5.0 (Macintosh) BubbleZip", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw LinkError.http(http.statusCode) }
        return data
    }

    public func gatewayAddress() async -> String? {
        let out = Shell.run("/sbin/route", ["-n", "get", "default"]).output
        return out.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("gateway:") }
            .map { $0.replacingOccurrences(of: "gateway:", with: "").trimmingCharacters(in: .whitespaces) }
    }

    public func checkForUpdate(currentVersion: String) async throws -> ReleaseInfo? {
        guard let repo = updateRepository, !repo.isEmpty else { return nil }
        return try await UpdateChecker.latest(repository: repo, currentVersion: currentVersion)
    }

    /// Hands a downloaded package to the root helper, which checks it and starts the installer.
    public func installUpdate(package: URL, version: String, signature: String) async throws {
        try await helperCall { $0.installUpdate(packagePath: package.path, version: version, signature: signature, reply: $1) }
    }
}

// MARK: - Small utilities

final class OnceBox: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func run(_ body: () -> Void) {
        let first = lock.withLock { () -> Bool in if done { return false }; done = true; return true }
        if first { body() }
    }
}

public enum Shell {
    public struct Result: Sendable {
        public var status: Int32
        public var output: String
        public var error: String = ""

        /// What to show when the program failed. Most programs explain themselves in stderr.
        public var reason: String {
            let text = error.contains { !$0.isWhitespace } ? error : output
            return text.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    @discardableResult
    public static func run(_ path: String, _ args: [String], input: Data? = nil) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let to = input == nil ? nil : Pipe()
        if let to { p.standardInput = to }
        do { try p.run() } catch { return Result(status: -1, output: "", error: error.localizedDescription) }
        if let to, let input {
            let h = to.fileHandleForWriting
            // A program that quits before it has read everything must not take the app with it.
            _ = fcntl(h.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global().async { try? h.write(contentsOf: input); try? h.close() }
        }
        // Both at once: a program that fills one pipe while the other is being read would hang.
        let errors = DataBox(), done = DispatchGroup()
        DispatchQueue.global().async(group: done) { errors.value = err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        done.wait()
        p.waitUntilExit()
        return Result(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self),
                      error: String(decoding: errors.value, as: UTF8.self))
    }
}

private final class DataBox: @unchecked Sendable { var value = Data() }

/// The sing-box of our service, found by the path of its program: another program's
/// sing-box, or this app's own short-lived check, is not it. No subprocess.
enum ServiceProcess {
    static func isRunning() -> Bool { !pids(path: KitPaths.libexec + "/sing-box").isEmpty }

    static func pids(path: String) -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var all = [pid_t](repeating: 0, count: Int(count) + 64)   // room for the ones started meanwhile
        let found = proc_listallpids(&all, Int32(all.count * MemoryLayout<pid_t>.size))
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        return all.prefix(Int(max(found, 0))).filter { pid in
            proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 && String(cString: buffer) == path
        }
    }
}

enum Interfaces {
    /// Interface name → addresses, from getifaddrs (no subprocess).
    static func current() -> [String: [String]] {
        var result: [String: [String]] = [:]
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return result }
        defer { freeifaddrs(head) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let name = String(cString: ptr.pointee.ifa_name)
            var addrs = result[name] ?? []
            if let sa = ptr.pointee.ifa_addr {
                let family = Int32(sa.pointee.sa_family)
                if family == AF_INET || family == AF_INET6 {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let len = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
                    if getnameinfo(sa, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                        addrs.append(String(cString: host))
                    }
                }
            }
            result[name] = addrs
        }
        return result
    }
}

// MARK: - Compatibility

extension SystemEngine {
    static let ports = [KitExporter.mixedPort, KitExporter.testPort, KitExporter.clashPort, KitExporter.probeProxyPort, KitExporter.probeVPNPort, KitExporter.checkPort]

    /// True when a program is really listening on 127.0.0.1:port.
    ///
    /// A plain `bind` test said "busy" for a port that nobody listens on: the
    /// app itself polls the Clash API on 19090, and after sing-box stops the
    /// closed connections stay in TIME_WAIT for up to 30 s, which makes `bind`
    /// fail without SO_REUSEADDR. A connect only succeeds when a listener answers.
    static func isListening(_ port: Int) -> Bool {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        var noSigPipe: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        // Loopback answers at once: success (listener) or ECONNREFUSED (nobody).
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }

    /// launchd jobs that run a sing-box other than ours: (label, system domain).
    static func foreignSingBoxJobs() -> [(label: String, system: Bool)] {
        let fm = FileManager.default
        var out: [(String, Bool)] = []
        for (dir, system) in [("/Library/LaunchDaemons", true), (NSHomeDirectory() + "/Library/LaunchAgents", false)] {
            for file in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where file.hasSuffix(".plist") {
                let label = String(file.dropLast(6))
                guard label != KitPaths.label, label != KitPaths.helperLabel, label != KitPaths.kitUpdaterLabel,
                      let text = try? String(contentsOfFile: dir + "/" + file, encoding: .utf8),
                      text.contains("sing-box") else { continue }
                out.append((label, system))
            }
        }
        return out
    }

    public func inspectCompatibility() async -> [CompatibilityFinding] {
        let fm = FileManager.default
        let procs = CompatibilityParsers.processes(Shell.run("/bin/ps", ["-axo", "pid=,comm="]).output)
        let serviceInstalled = fm.fileExists(atPath: KitPaths.plist)
        let ours = fm.fileExists(atPath: KitPaths.ownershipMarker)
        let kit = CompatibilityParsers.kitInstall(home: NSHomeDirectory(), serviceInstalled: serviceInstalled, serviceIsOurs: ours)

        let ownPaths = [KitPaths.libexec + "/sing-box"] + KitPaths.singBoxCandidates(bundleResources: bundleResources).prefix(1)
        let pids = CompatibilityParsers.foreignSingBoxPIDs(procs, ownPaths: ownPaths)
        let job = Self.foreignSingBoxJobs().first
        let foreign: (label: String?, system: Bool, pids: [Int32])? =
            (job != nil || !pids.isEmpty) ? (job?.label, job?.system ?? false, pids) : nil

        let vpns = CompatibilityParsers.connectedVPNs(Shell.run("/usr/sbin/scutil", ["--nc", "list"]).output)
        let apps = CompatibilityParsers.vpnApps(
            procs, ownPaths: [KitPaths.libexec + "/xray"] + (bundleResources.map { [$0.appendingPathComponent("xray").path] } ?? []))
        let tailscale = procs.contains { ["tailscaled", "Tailscale", "io.tailscale.ipn.macsys.network-extension"].contains(($0.path as NSString).lastPathComponent) }
        let tunnels = Interfaces.current().filter { name, addrs in
            (name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp")) && name != KitPaths.tunInterface
                && addrs.contains { !$0.contains(":") && !CompatibilityParsers.isTailscaleRange($0) }
        }.keys.sorted()

        var proxy: String?
        if let store = SCDynamicStoreCreate(nil, "BubbleZip" as CFString, nil, nil),
           let d = SCDynamicStoreCopyValue(store, "State:/Network/Global/Proxies" as CFString) as? [String: Any] {
            proxy = CompatibilityParsers.systemProxy(d)
        }

        let running = ServiceProcess.isRunning() && ours
        var busy: [(Int, String?, Int32?)] = []
        let checking = lock.withLock { offlineProbe != nil }
        for port in Self.ports where !(running && port != KitExporter.testPort) && !(checking && port == KitExporter.testPort) && Self.isListening(port) {
            let owner = CompatibilityParsers.lsofOwner(Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"]).output)
            busy.append((port, owner?.command, owner?.pid))
        }

        let filters = CompatibilityParsers.networkExtensions(Shell.run("/usr/bin/systemextensionsctl", ["list"]).output)
            .filter { !$0.localizedCaseInsensitiveContains("tailscale") }
        let dns = Self.systemDNS()
        let routerDNS = dns.first.map(SystemSnapshot.isPrivate) == true ? dns : nil

        return CompatibilityReport.findings(kit: kit, foreignSingBox: foreign, systemVPNs: vpns, vpnApps: apps,
                                            foreignTunnels: tunnels, proxy: proxy, busyPorts: busy, filters: filters,
                                            routerDNS: routerDNS, tailscale: tailscale)
    }

    public func fix(_ finding: CompatibilityFinding) async throws {
        let uid = getuid()
        switch finding.kind {
        case .kit(let k):
            if let plist = k.updaterPlist {
                Shell.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(KitPaths.kitUpdaterLabel)"])
                let disabled = plist + ".disabled-by-bubblezip"
                try? FileManager.default.removeItem(atPath: disabled)
                try FileManager.default.moveItem(atPath: plist, toPath: disabled)
            }
            if k.sbCommand != nil { try await helperCall { $0.setKitCommand(enabled: false, reply: $1) } }
        case .foreignSingBox(let label, let system, let pids):
            if let label {
                if system {
                    try await helperCall { $0.stopForeignDaemon(label: label, reply: $1) }
                } else {
                    Shell.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
                    Shell.run("/bin/launchctl", ["disable", "gui/\(uid)/\(label)"])
                }
            }
            for pid in pids { kill(pid, SIGTERM) }
        case .systemVPN(let name):
            let r = Shell.run("/usr/sbin/scutil", ["--nc", "stop", name])
            if r.status != 0 { throw EngineError.failed(L("“\(name)” could not be disconnected. Turn it off in System Settings → VPN.")) }
        case .vpnApp(_, let pid), .portBusy(_, _, let pid?):
            await MainActor.run {
                if let app = NSRunningApplication(processIdentifier: pid) { app.terminate() } else { kill(pid, SIGTERM) }
            }
        case .systemProxy:
            try await helperCall { $0.disableSystemProxies(reply: $1) }
        case .routerDNS:
            try await setSystemDNS(["1.1.1.1"])
        case .foreignTunnel, .networkFilter, .tailscale, .portBusy:
            break
        }
    }
}
