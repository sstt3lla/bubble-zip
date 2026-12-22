import AppKit
import Foundation
import Observation
import CryptoKit
import BubbleZipCore

struct Issue: Identifiable, Equatable {
    enum Severity: Equatable { case danger, warning, info }
    enum Action: Equatable {
        case useVPNMode, useProxy(UUID), repairLeak, fixDNS, restartService, openSetup, openLoginItems, retry, dismissError, reviewCompatibility, showConnections, none
    }
    var id: String
    var severity: Severity
    var title: String
    var message: String
    var actionTitle: String?
    var action: Action = .none
}

struct AppAlert: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var confirmTitle: String?
    var destructive = false
    var onConfirm: (() -> Void)?
}

/// The whole app state. Views read it; every change goes through its methods.
@Observable
@MainActor
final class AppModel {
    // MARK: Dependencies
    let engine: ProtectionEngine
    let store: DataStore
    let secrets: SecretStore
    let options: LaunchOptions
    var isSandbox: Bool { engine.isSandbox }

    // MARK: Persisted
    var data: AppData { didSet { dataChanged(from: oldValue) } }

    // MARK: Live
    var snapshot = SystemSnapshot()
    var latency: [String: LatencyState] = [:]
    var currentVPNServer: String?
    var traffic = TrafficSnapshot()
    var busy: Set<String> = []
    var lastError: String?
    var transitioning = false
    var outboundDown = false
    var serviceDownSince: Date?
    var release: ReleaseInfo?
    var showUpdateSheet = false
    @ObservationIgnored var checkedForUpdateSinceLaunch = false
    @ObservationIgnored var announcedVersion: String?
    var updateProgress: String?
    var alert: AppAlert?
    var selectedTab: AppTab = .home
    var openRuleSetID: UUID?
    var expandedSubscriptions: Set<UUID> = []
    var notifier: Notifier?
    var openSetupWindow: (() -> Void)?
    var agentActivity: [AgentActivity] = []
    /// IP score reports by connection key (ip-scores.json).
    var ipScores: [String: IPPassport.Report] = [:]
    /// Keys being checked right now.
    var scoring: Set<String> = []
    /// Why a score could not be measured, by target key.
    var scoreErrors: [String: String] = [:]
    /// Lookups that have answered in the check now running, by target key.
    var scoreAnswered: [String: [IPPassport.Source: IPPassport.Row]] = [:]
    @ObservationIgnored var scoreChain: Task<Void, Never>?
    @ObservationIgnored var scoreExitChecked: [String: Date] = [:]
    @ObservationIgnored var scoreRetry: [String: (count: Int, at: Date)] = [:]
    /// The latest protection change an agent asked for (shown on Home).
    var agentRequest: AgentChangeRequest?
    var compatibility: [CompatibilityFinding] = []
    var showCompatibility = false
    @ObservationIgnored var agentServer: AgentSocketServer?
    @ObservationIgnored var agentService: AgentService?
    var openMainWindow: (() -> Void)?

    private var failures: [String: Int] = [:]
    /// Hash of the config the service runs, kept on disk so a relaunch of the
    /// app does not restart sing-box (and drop connections) for nothing.
    var appliedConfigHash: String? {
        get { try? String(contentsOf: store.directory.appendingPathComponent("applied-config.sha256"), encoding: .utf8) }
        set {
            let url = store.directory.appendingPathComponent("applied-config.sha256")
            if let newValue { try? newValue.write(to: url, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// The app version is part of the hash: after an update the service gets the
    /// new wall and programs once, even when the settings did not change.
    static func hash(_ d: Data) -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return SHA256.hash(data: d + Data(version.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private var applyTask: Task<Void, Never>?
    @ObservationIgnored private var scoreTask: Task<Void, Never>?
    private var loops: [Task<Void, Never>] = []
    private var notifiedIssues: Set<String> = []
    /// Subscriptions with skipped servers that were already read again since this launch.
    private var rereadSubscriptions: Set<UUID> = []
    private var lastStatus: ProtectionStatus?

    let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.5.0"
    var rulesDirectory: URL { store.rulesDirectory }

    init(options: LaunchOptions = .current) {
        self.options = options
        if options.sandbox {
            let dir = options.sandboxDirectory ?? DataStore.defaultDirectory.deletingLastPathComponent()
                .appendingPathComponent("Bubble Zip Sandbox", isDirectory: true)
            if options.scenario != nil { try? FileManager.default.removeItem(at: dir) }
            let engine = SandboxEngine(directory: dir)
            self.engine = engine
            self.store = DataStore(directory: dir.appendingPathComponent("data", isDirectory: true))
            self.secrets = FileSecretStore(url: dir.appendingPathComponent("secrets.json"))
            let loaded = (try? store.load()) ?? nil
            self.data = loaded ?? (try? SampleData.make(secrets: secrets)) ?? AppData()
            if let s = options.scenario { Self.apply(scenario: s, to: engine, data: &data, secrets: secrets) }
        } else {
            let secrets = KeychainSecretStore()
            self.secrets = secrets
            self.store = DataStore(directory: DataStore.defaultDirectory)
            // Say what macOS is about to ask before it asks.
            KeychainNotice.showIfNeeded(secrets)
            // Reads the keychain once. If macOS refused access, the saved secret stays as it is.
            var clash: String?
            var refused = false
            do { clash = try secrets.get("clash-api-secret") } catch { refused = true }
            if clash == nil {
                clash = UUID().uuidString + UUID().uuidString
                if !refused { try? secrets.set("clash-api-secret", clash!) }
            }
            let resources = Bundle.main.resourceURL
            let repo = Bundle.main.object(forInfoDictionaryKey: "BZUpdateRepository") as? String
            self.engine = SystemEngine(clashSecret: clash ?? "", bundleResources: resources, updateRepository: repo,
                                       workDirectory: DataStore.defaultDirectory.appendingPathComponent("work"))
            do {
                self.data = try store.load() ?? Self.newUserData()
            } catch {
                store.quarantineDamagedFile()
                self.data = Self.newUserData()
            }
        }
        // Proxy addresses and user names live in the secret store, not in state.json.
        SecretFields.hydrate(&data, secrets: secrets)
        if let tab = options.tab { selectedTab = tab }
        if let name = options.ruleSet { openRuleSetID = data.routing.ruleSets.first { $0.name.lowercased() == name.lowercased() }?.id }
        if let lumen = data.activeVPN { expandedSubscriptions.insert(lumen.id) }
        persist()
    }

    static func newUserData() -> AppData {
        var d = AppData()
        d.routing.ruleSets = SampleData.defaultRuleSets()
        return d
    }

    var clashSecret: String? {
        isSandbox ? "sandbox" : (try? secrets.get("clash-api-secret")) ?? nil
    }

    // MARK: Lifecycle

    func start() {
        guard loops.isEmpty else { return }
        loadAgentActivity()
        loadIPScores()
        syncAgentServer()
        loops.append(Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        })
        loops.append(Task { [weak self] in
            // Things on the Mac that can appear later (a VPN app, a proxy, another sing-box).
            while !Task.isCancelled {
                if self?.snapshot.serviceInstalled == true { await self?.checkCompatibility() }
                try? await Task.sleep(for: .seconds(self?.isSandbox == true ? 8 : 60))
            }
        })
        loops.append(Task { [weak self] in
            await self?.reconcileAtLaunch()
            while !Task.isCancelled {
                await self?.measureHealth()
                try? await Task.sleep(for: .seconds(self?.isSandbox == true ? 6 : 15))
            }
        })
        loops.append(Task { [weak self] in
            // IP score: what is due is decided in `refreshIPScores`.
            try? await Task.sleep(for: .seconds(self?.isSandbox == true ? 4 : 8))
            while !Task.isCancelled {
                await self?.refreshIPScores()
                try? await Task.sleep(for: .seconds(self?.isSandbox == true ? 6 : 20))
            }
        })
        loops.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                await self?.backgroundMaintenance()
                try? await Task.sleep(for: .seconds(15 * 60))
            }
        })
    }

    /// Brings the system in line with the saved state after a launch.
    func reconcileAtLaunch() async {
        await refresh()
        // A pause until restart ends with a new boot session.
        if case .untilRestart(let boot)? = data.pause, boot != Self.bootSession() { data.pause = nil }
        if case .until(let date)? = data.pause, date <= Date() { data.pause = nil }
        guard snapshot.serviceInstalled else { return }
        let wantOn = data.mode != .off && data.pause == nil
        if wantOn {
            await applyNow(startIfStopped: true)
        } else if snapshot.serviceRunning {
            // launchd starts the service at boot; honour Off and Pause.
            try? await engine.stop()
        }
        await refresh()
    }

    func refresh() async {
        snapshot = await engine.snapshot()
        if snapshot.serviceRunning {
            if let t = await engine.traffic() { traffic = t }
            currentVPNServer = await engine.currentServer(group: KitExporter.vpnFastestTag)
            serviceDownSince = nil
        } else if data.mode != .off, data.pause == nil, snapshot.serviceInstalled, !transitioning {
            serviceDownSince = serviceDownSince ?? Date()
        }
        if case .until(let date)? = data.pause, date <= Date() { await resume() }
        evaluateNotifications()
    }

    // MARK: Status

    var status: ProtectionStatus {
        if !snapshot.serviceInstalled { return .notInstalled }
        if let p = data.pause { return .paused(until: p) }
        if data.mode == .off { return .off }
        if transitioning { return .connecting }
        if !snapshot.serviceRunning {
            return .noConnection(reason: "The protection service stopped.")
        }
        if outboundDown { return .noConnection(reason: "\(mainOutboundName) isn’t responding.") }
        return .connected(data.mode)
    }

    var palette: MoodPalette {
        switch status {
        case .connected(let m): m == .proxy ? .proxy : (m == .vpn ? .vpn : .mixed)
        case .connecting: data.mode == .proxy ? .proxy : (data.mode == .vpn ? .vpn : .mixed)
        case .paused: .paused
        case .noConnection: .error
        case .off, .notInstalled: .neutral
        }
    }

    /// The connection the current mode depends on most.
    var mainRoute: RouteTarget {
        switch data.mode {
        case .proxy: .proxy
        case .vpn: .vpn
        default: data.routing.defaultRoute == .vpn ? .vpn : (data.routing.defaultRoute == .direct ? .direct : .proxy)
        }
    }

    var mainOutboundName: String {
        switch mainRoute {
        case .proxy: data.activeProxy?.name ?? "The proxy"
        case .vpn: data.activeVPN?.name ?? "The VPN"
        default: "The connection"
        }
    }

    var headerTitle: String {
        switch status {
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case .paused: "Paused"
        case .noConnection: "No Connection"
        case .off: "Protection Off"
        case .notInstalled: "Not Set Up"
        }
    }

    var headerSubtitle: String {
        switch status {
        case .connected(let mode):
            switch mode {
            case .proxy: return "Everything goes through \(data.activeProxy?.name ?? "the proxy"). Leak Protection is on."
            case .vpn:
                let server = currentServerName.map { " · \($0)" } ?? ""
                return "Everything goes through \(data.activeVPN?.name ?? "the VPN")\(server). Leak Protection is on."
            default: return "Traffic goes through your rules. Leak Protection is on."
            }
        case .connecting: return "Starting sing-box and Leak Protection."
        case .paused(let p):
            switch p {
            case .until(let d): return "Apps connect directly. Protection resumes at \(Self.time(d))."
            case .untilRestart: return "Apps connect directly until the Mac restarts."
            case .indefinite: return "Apps connect directly until you resume protection."
            }
        case .noConnection(let reason): return reason
        case .off: return "Apps connect directly. Choose a mode to turn protection on."
        case .notInstalled: return "Run Setup Assistant to install protection."
        }
    }

    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    var currentServerName: String? {
        guard let vpn = data.activeVPN else { return nil }
        let id: String?
        if case .server(let s) = vpn.selection { id = s } else { id = currentVPNServer }
        return vpn.servers.first { $0.id == id }?.name ?? vpn.automaticServers.first?.name
    }

    // MARK: Issues (Home)

    var issues: [Issue] {
        var out: [Issue] = []
        if !snapshot.singBoxAvailable && !isSandbox {
            out.append(Issue(id: "singbox", severity: .danger, title: "sing-box is missing",
                             message: "Install it with Homebrew: brew install sing-box", actionTitle: nil))
        }
        if case .noConnection = status {
            if !snapshot.serviceRunning {
                out.append(Issue(id: "service", severity: .danger, title: "Protection service stopped",
                                 message: "Traffic is blocked so nothing leaks. Restart the service or pause protection.",
                                 actionTitle: "Restart", action: .restartService))
            } else {
                var issue = Issue(id: "outbound", severity: .danger, title: "\(mainOutboundName) isn’t responding",
                                  message: mainRoute == .proxy
                                    ? "Your proxy plan may have expired. Switch to another connection or check with your provider."
                                    : "The VPN servers don’t answer. Update the subscription or switch to another connection.")
                if let alt = alternative {
                    issue.actionTitle = alt.title
                    issue.action = alt.action
                }
                out.append(issue)
            }
        }
        if snapshot.serviceInstalled && !snapshot.anchorInPFConf {
            out.append(Issue(id: "leak", severity: .danger, title: "Leak Protection was reset",
                             message: "A macOS update replaced the firewall settings. If the proxy drops, traffic could leak.",
                             actionTitle: "Repair", action: .repairLeak))
        }
        if snapshot.serviceInstalled && snapshot.dnsIsLocal {
            out.append(Issue(id: "dns", severity: .warning, title: "System DNS was reset to your router",
                             message: "Leak Protection blocks the router’s DNS, so sites may not open. Set it back to 1.1.1.1.",
                             actionTitle: "Fix DNS", action: .fixDNS))
        }
        // Other VPNs, sing-box, system proxies, busy ports (from the compatibility check).
        out += compatibilityIssues
        out += ipScoreIssues
        if !snapshot.helperReady && !isSandbox && snapshot.serviceInstalled {
            out.append(Issue(id: "helper", severity: .warning, title: "Bubble Zip needs your approval",
                             message: "Allow it in System Settings → General → Login Items & Extensions.",
                             actionTitle: "Open Settings", action: .openLoginItems))
        }
        if let err = lastError {
            out.append(Issue(id: "error", severity: .warning, title: "Something went wrong", message: err,
                             actionTitle: "Dismiss", action: .dismissError))
        }
        return out
    }

    /// What to switch to when the main connection is down.
    var alternative: (title: String, action: Issue.Action)? {
        if mainRoute == .proxy {
            if let vpn = data.activeVPN, !vpn.supportedServers.isEmpty { return ("Use \(vpn.name)", .useVPNMode) }
            if let p = data.proxies.first(where: { $0.isEnabled && $0.id != data.activeProxyID && latency[$0.id.uuidString] != .timeout
                && scoreErrors[ScoreTarget.proxy($0.id).key] == nil }) {
                return ("Use \(p.name)", .useProxy(p.id))
            }
        }
        return nil
    }

    func perform(_ action: Issue.Action) {
        Task {
            switch action {
            case .useVPNMode: await setMode(.vpn)
            case .useProxy(let id): useProxy(id)
            case .repairLeak: await run("repair") { try await self.engine.repairLeakProtection() }
            case .fixDNS: await run("dns") { try await self.engine.setSystemDNS(["1.1.1.1"]) }
            case .restartService: await applyNow(startIfStopped: true)
            case .openSetup: openSetupWindow?()
            case .openLoginItems: SystemEngineLink.openLoginItems()
            case .retry: await applyNow(startIfStopped: true)
            case .dismissError: lastError = nil
            case .reviewCompatibility: showCompatibility = true
            case .showConnections: selectedTab = .connections
            case .none: break
            }
            await refresh()
        }
    }

    // MARK: Mode and pause

    /// The mode the user asked for last, shown by the picker until it is applied.
    var requestedMode: RoutingMode?
    /// A mode change is being applied (the picker shows a small spinner).
    var switchingMode = false
    @ObservationIgnored var modeWorker: Task<Void, Never>?

    /// What the picker shows as the current mode (a pause reads as Off).
    var effectiveMode: RoutingMode { data.pause != nil ? .off : data.mode }

    /// Taps never wait: every tap only records the wanted mode. One worker
    /// applies the latest wish and skips the ones tapped over in between.
    func requestMode(_ mode: RoutingMode) {
        requestedMode = mode
        guard modeWorker == nil else { return }
        modeWorker = Task { [weak self] in
            guard let self else { return }
            self.switchingMode = true
            // Let a quick burst of taps settle before touching the service.
            try? await Task.sleep(for: .milliseconds(150))
            while let target = self.requestedMode, target != self.effectiveMode {
                await self.setMode(target)
                if self.requestedMode == target { break }
            }
            self.requestedMode = nil
            self.switchingMode = false
            self.modeWorker = nil
        }
    }

    func setMode(_ mode: RoutingMode) async {
        if mode == .off {
            data.pause = nil
            data.mode = .off
            await run("mode") { try await self.engine.stop() }
            await refresh()
            return
        }
        guard snapshot.serviceInstalled else { openSetupWindow?(); return }
        // From the first moment until the service is up and the snapshot is fresh,
        // the status is "connecting", not "the service stopped" (red).
        let starting = !snapshot.serviceRunning
        if starting { transitioning = true }
        defer { if starting { transitioning = false } }
        data.pause = nil
        data.mode = mode
        data.lastActiveMode = mode
        outboundDown = false
        failures = [:]
        await applyNow(startIfStopped: true)
        await measureHealth()
    }

    func pause(_ duration: PauseDuration) async {
        guard data.mode != .off else { return }
        switch duration {
        case .minutes15, .hour1: data.pause = .until(Date().addingTimeInterval(duration.interval ?? 900))
        case .untilRestart: data.pause = .untilRestart(bootSession: Self.bootSession())
        case .untilResume: data.pause = .indefinite
        }
        // Pause always does both: service off and wall down (kit rule).
        await run("mode") { try await self.engine.stop() }
        await refresh()
    }

    func resume() async {
        data.pause = nil
        if data.mode == .off { data.mode = data.lastActiveMode == .off ? .mixed : data.lastActiveMode }
        await applyNow(startIfStopped: true)
    }

    /// ⌘P: pause for the default length from Settings, or resume a pause.
    func togglePause() async {
        if data.pause != nil { await resume() }
        else if data.mode != .off, snapshot.serviceInstalled { await pause(data.settings.defaultPause) }
    }

    func turnOn() async { await setMode(data.lastActiveMode == .off ? .mixed : data.lastActiveMode) }

    static func bootSession() -> String {
        var tv = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        sysctl(&mib, 2, &tv, &size, nil, 0)
        return "\(tv.tv_sec)"
    }

    // MARK: Config

    func buildConfig(mode: RoutingMode? = nil, test: Bool = false, proxy: UUID? = nil) async throws -> Data {
        var source = data
        // A check of another proxy: a config with that proxy alone.
        if let proxy { source.activeProxyID = proxy; source.activeVPNID = nil }
        let exporter = KitExporter(data: source, secrets: secrets, clashSecret: clashSecret)
        let effective = mode ?? (data.mode == .off ? data.lastActiveMode : data.mode)
        let out = try exporter.export(mode: effective == .off ? .mixed : effective, testMode: test)
        try await ensureRuleFiles(out.ruleSetURLs)
        return try exporter.buildService(mode: effective == .off ? .mixed : effective,
                                         rulesDir: rulesDirectory.path, test: test).encoded()
    }

    /// GitHub links for app updates and rule databases. Placeholders in this
    /// build (Info.plist `BZLinksActive` = false): the actions explain that
    /// instead of downloading. The user's own VPN subscriptions are not affected.
    var linksActive: Bool { Bundle.main.object(forInfoDictionaryKey: "BZLinksActive") as? Bool ?? false }

    /// Rule databases shipped inside the app (`Contents/Resources/rules`).
    var bundledRulesDirectory: URL? { Bundle.main.resourceURL?.appendingPathComponent("rules", isDirectory: true) }

    func showLinksPlaceholder(_ what: String) {
        alert = AppAlert(title: "Not available yet",
                         message: "\(what) uses links that are not active in this build yet. They arrive in the final release. The rule databases the default rules need are already inside the app.")
    }

    func ensureRuleFiles(_ urls: [String: String], force: Bool = false) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: rulesDirectory, withIntermediateDirectories: true)
        for (tag, urlString) in urls.sorted(by: { $0.key < $1.key }) {
            let dst = rulesDirectory.appendingPathComponent("\(tag).srs")
            if !force, fm.fileExists(atPath: dst.path) { continue }
            // The app ships the databases of its default rules.
            if let bundled = bundledRulesDirectory?.appendingPathComponent("\(tag).srs"), fm.fileExists(atPath: bundled.path),
               !(force && linksActive) {
                try? fm.removeItem(at: dst)
                try fm.copyItem(at: bundled, to: dst)
                continue
            }
            guard linksActive || isSandbox else { throw LinkError.linksInactive(tag) }
            guard let url = URL(string: urlString) else { continue }
            let bytes = try await engine.fetch(url)
            guard !bytes.isEmpty else { throw LinkError.http(204) }
            try bytes.write(to: dst, options: .atomic)
        }
    }

    /// Builds the config and gives it to the service. When the service is
    /// stopped and `startIfStopped`, it starts it (wall first).
    func applyNow(startIfStopped: Bool = false) async {
        applyTask?.cancel()
        guard snapshot.serviceInstalled, data.mode != .off, data.pause == nil else { return }
        let outerTransition = transitioning
        do {
            let config = try await buildConfig()
            let hash = Self.hash(config)
            if snapshot.serviceRunning {
                // A live config change restarts sing-box quietly; nothing to do if it is the same.
                if hash != appliedConfigHash { try await engine.apply(config: config) }
            } else if startIfStopped {
                // Only a real start shows "Connecting…" on Home.
                transitioning = true
                try await engine.start(config: config)
            }
            appliedConfigHash = hash
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        await refresh()
        // Cleared only after the fresh snapshot is in, unless a caller holds it.
        if !outerTransition { transitioning = false }
    }

    private func dataChanged(from old: AppData) {
        persist()
        let configChanged = old.proxies != data.proxies || old.subscriptions != data.subscriptions
            || old.activeProxyID != data.activeProxyID || old.activeVPNID != data.activeVPNID || old.routing != data.routing
        let connectionChanged = old.activeProxyID != data.activeProxyID || old.activeVPNID != data.activeVPNID
            || old.activeVPN?.selection != data.activeVPN?.selection
        if old.activeProxyID != data.activeProxyID {
            for id in [old.activeProxyID, data.activeProxyID].compactMap({ $0 }) { latency[id.uuidString] = nil }
        }
        if connectionChanged {
            // A new connection gets its score once sing-box runs with it.
            scoreExitChecked = [:]
            scoreRetry = [:]
            scoreTask?.cancel()
            scoreTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await self?.refreshIPScores()
            }
        }
        if configChanged, snapshot.serviceRunning, data.mode != .off, data.pause == nil {
            applyTask?.cancel()
            applyTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                await self?.applyNow()
            }
        }
    }

    func persist() {
        do { try store.save(SecretFields.strip(data, secrets: secrets)) } catch { lastError = "Settings could not be saved: \(error.localizedDescription)" }
    }

    // MARK: Health

    func measureHealth() async {
        // A ping is shown only for the connection in use: a request through it
        // while sing-box runs, a TCP handshake while it does not. Other proxies
        // get no number; with sing-box off they are only checked for an answer,
        // with it on nothing honest can be measured.
        let activeKey = data.activeProxyID?.uuidString
        await withTaskGroup(of: (String, Int?).self) { group in
            for p in data.proxies where p.isEnabled {
                let active = p.id == data.activeProxyID
                if snapshot.serviceRunning && !active {
                    latency[p.id.uuidString] = nil
                    failures[p.id.uuidString] = 0
                    continue
                }
                // Right after a switch the service still answers for the old proxy.
                if snapshot.serviceRunning && transitioning { continue }
                let tag = snapshot.serviceRunning ? KitExporter.proxyTag : p.id.uuidString
                group.addTask { [engine] in (p.id.uuidString, await engine.latency(tag: tag, host: p.host, port: p.port)) }
            }
            if snapshot.serviceRunning, let vpn = data.activeVPN {
                for s in vpn.supportedServers {
                    group.addTask { [engine] in (s.id, await engine.latency(tag: s.id, host: nil, port: nil)) }
                }
            }
            for await (key, ms) in group {
                let otherProxy = key != activeKey && data.proxies.contains { $0.id.uuidString == key }
                latency[key] = ms.map { otherProxy ? nil : .value($0) } ?? .timeout
                failures[key] = ms == nil ? (failures[key] ?? 0) + 1 : 0
            }
        }
        // VPN card: the server in use.
        if let vpn = data.activeVPN {
            let id: String? = { if case .server(let s) = vpn.selection { return s }; return currentVPNServer }()
            latency["vpn"] = id.flatMap { latency[$0] } ?? (snapshot.serviceRunning ? .timeout : nil)
        }
        let threshold = isSandbox ? 1 : 2
        let key: String? = switch mainRoute {
        case .proxy: data.activeProxyID?.uuidString
        case .vpn: data.activeVPN.flatMap { vpn in
                if case .server(let s) = vpn.selection { return s }
                return currentVPNServer ?? vpn.automaticServers.first?.id
            }
        default: nil
        }
        let down = key.map { (failures[$0] ?? 0) >= threshold } ?? false
        outboundDown = snapshot.serviceRunning && data.mode != .off && down
        if mainRoute == .vpn, let vpn = data.activeVPN, case .automatic = vpn.selection {
            // Automatic choice: down only when every server is down.
            outboundDown = snapshot.serviceRunning && !vpn.automaticServers.isEmpty
                && vpn.automaticServers.allSatisfy { (failures[$0.id] ?? 0) >= threshold }
        }
        evaluateNotifications()
    }

    func latencyState(forProxy p: ProxyConnection) -> LatencyState? {
        if !p.isEnabled { return nil }
        return latency[p.id.uuidString]
    }

    // MARK: Notifications

    private func evaluateNotifications() {
        let s = status
        defer { lastStatus = s }
        guard let notifier else { return }
        if case .noConnection(let reason) = s, lastStatus != s, data.settings.notifyConnectionProblems {
            notifier.connectionLost(reason: reason, alternative: alternative?.title)
        }
        if snapshot.serviceInstalled && !snapshot.anchorInPFConf {
            if data.settings.notifyLeakProtection, notifiedIssues.insert("leak").inserted { notifier.leakReset() }
        } else {
            notifiedIssues.remove("leak")
        }
    }

    // MARK: Background

    func backgroundMaintenance() async {
        // Subscriptions on their interval; applied automatically only when the
        // server list is the same or the user turned it on — new servers are announced.
        for sub in data.subscriptions where sub.isEnabled && sub.kind == .subscription {
            // A newer app may support servers an older one skipped: read the list again once per launch.
            if sub.servers.contains(where: { !$0.isSupported }), rereadSubscriptions.insert(sub.id).inserted {
                await refreshSubscription(sub.id, quiet: true)
                continue
            }
            guard let every = sub.updateInterval.seconds else { continue }
            if Date().timeIntervalSince(sub.lastUpdated ?? .distantPast) >= every {
                await refreshSubscription(sub.id, quiet: true)
            }
        }
        guard linksActive else { return }
        if data.routing.presetsAutoUpdate {
            let oldest = data.routing.ruleSets.compactMap { $0.remote != nil ? ($0.lastUpdated ?? .distantPast) : nil }.min()
            if let oldest, Date().timeIntervalSince(oldest) > 86400 { await updatePresets() }
        }
        // Once at every launch, then every few hours while the app runs.
        if !checkedForUpdateSinceLaunch || Date().timeIntervalSince(data.settings.lastUpdateCheck ?? .distantPast) > 6 * 3600 {
            checkedForUpdateSinceLaunch = true
            await checkForUpdates(userInitiated: false)
        }
    }

    // MARK: Helpers

    func run(_ key: String, _ body: @escaping () async throws -> Void) async {
        busy.insert(key)
        defer { busy.remove(key) }
        do {
            try await body()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }
}

enum SystemEngineLink {
    static func openLoginItems() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
