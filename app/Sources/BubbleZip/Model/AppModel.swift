import AppKit
import Foundation
import Observation
import CryptoKit
import BubbleZipCore

struct Issue: Identifiable, Equatable {
    enum Severity: Equatable { case danger, warning, info }
    enum Action: Equatable {
        case useVPNMode, useProxy(UUID), repairLeak, fixDNS, restartService, openSetup, openLoginItems, retry, dismissError, turnOff, reviewCompatibility, showConnections, none
    }
    var id: String
    var severity: Severity
    var title: String
    var message: String
    var actionTitle: String?
    var action: Action = .none
    /// The conscious way out, next to the main button.
    var offersTurnOff = false
    /// A gray note the user can close for good.
    var canDismiss = false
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

    /// Interface language. The windows are rebuilt when it changes (BubbleZipApp).
    private(set) var language: AppLanguage = Localizer.language
    /// nil: the language of the Mac.
    var languageChoice: AppLanguage? = Localizer.choice {
        didSet { Localizer.choice = languageChoice; language = Localizer.language }
    }
    var theme: AppTheme = .saved { didSet { AppTheme.saved = theme; theme.apply() } }
    let options: LaunchOptions
    var isSandbox: Bool { engine.isSandbox }

    // MARK: Persisted
    var data: AppData { didSet { dataChanged(from: oldValue) } }

    // MARK: Live
    var snapshot = SystemSnapshot()
    var latency: [String: LatencyState] = [:]
    var currentVPNServer: String?
    /// The server with the best IP score, when the active VPN chooses by it.
    private(set) var cleanestServerID: String?
    /// Servers that stopped answering are left out for a while, so that a shaky one
    /// does not make the VPN jump back and forth.
    private var serverAvoidUntil: [String: Date] = [:]
    var traffic = TrafficSnapshot()
    var busy: Set<String> = []
    var lastError: String? { didSet { secretsFailed = false } }
    /// The last config could not be built because saved secrets were unreadable or missing.
    private(set) var secretsFailed = false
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
    /// The saved settings are newer than what sing-box runs. Server ids may mean other
    /// servers there, so nothing is switched live until it catches up.
    @ObservationIgnored private var configPending = false
    /// Checks in a row that found no wall.
    private var wallMisses = 0
    @ObservationIgnored private var scoreTask: Task<Void, Never>?
    private var loops: [Task<Void, Never>] = []
    private var notifiedIssues: Set<String> = []
    /// Subscriptions with skipped servers that were already read again since this launch.
    private var rereadSubscriptions: Set<UUID> = []
    private var lastStatus: ProtectionStatus?

    let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.7.2"
    var rulesDirectory: URL { store.rulesDirectory }

    init(options: LaunchOptions = .current) {
        self.options = options
        var refused = false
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
            // An app opened by the installer can carry root's HOME and miss the login keychain.
            UserHome.repair()
            let secrets = KeychainSecretStore()
            self.secrets = secrets
            self.store = DataStore(directory: DataStore.defaultDirectory)
            // Say what macOS is about to ask before it asks.
            KeychainNotice.showIfNeeded(secrets)
            // Reads the keychain once. If macOS refused access, the saved secret stays as it is.
            var clash: String?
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
        if refused {
            lastError = SecretError.unreadable.localizedDescription
            secretsFailed = true
        }
        data.moveDirectRulesToProxy()
        if let tab = options.tab { selectedTab = tab }
        if let name = options.ruleSet { openRuleSetID = data.routing.ruleSets.first { $0.name.lowercased() == name.lowercased() }?.id }
        if let lumen = data.activeVPN { expandedSubscriptions.insert(lumen.id) }
        persist()
    }

    static func newUserData() -> AppData {
        var d = AppData()
        d.routing.ruleSets = SampleData.defaultRuleSets()
        d.settings.directRulesMovedToProxy = true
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
        // A pause keeps the wall up and sing-box running: only the proxy routes are closed.
        if data.mode != .off {
            await applyNow(startIfStopped: true)
        } else if snapshot.serviceRunning {
            // launchd starts the service at boot; honour Off.
            try? await engine.stop()
        }
        await refresh()
    }

    func refresh() async {
        snapshot = await engine.snapshot()
        let expected = snapshot.serviceInstalled && data.mode != .off && !transitioning
        let misses = expected && snapshot.wallMissing ? min(wallMisses + 1, 2) : 0
        if misses != wallMisses { wallMisses = misses }
        if snapshot.serviceRunning {
            if let t = await engine.traffic() { traffic = t }
            currentVPNServer = await engine.currentServer(group: KitExporter.vpnFastestTag)
            await followSelection()
            // It came back by itself, with the settings from before it stopped.
            if serviceDownSince != nil, configPending { scheduleApply() }
            serviceDownSince = nil
        } else if data.mode != .off, snapshot.serviceInstalled, !transitioning {
            serviceDownSince = serviceDownSince ?? Date()
        }
        if case .until(let date)? = data.pause, date <= Date() { await resume() }
        evaluateNotifications()
    }

    /// The wall is expected and two checks in a row did not find it (one can fall between
    /// the steps of a restart).
    var wallIsDown: Bool { wallMisses >= 2 }

    /// Keeps the running sing-box on the chosen server. Switched live, so a new choice
    /// restarts nothing. The cleanest server is never written to the config: after a
    /// restart sing-box begins with the fastest one and this puts the choice back.
    /// `now`: a choice made this moment, with the server list sing-box already runs.
    func followSelection(now: Bool = false) async {
        guard let vpn = data.activeVPN, snapshot.serviceRunning, !transitioning else {
            cleanestServerID = nil
            return
        }
        guard now || !configPending else { return }
        if !vpn.choosesCleanest {
            cleanestServerID = nil
            var target = KitExporter.vpnFastestTag
            if case .server(let id) = vpn.selection { target = id }
            _ = await use(target, of: vpn)
            return
        }
        for s in vpn.automaticServers where isServerDown(s.id) { serverAvoidUntil[s.id] = Date().addingTimeInterval(600) }
        let candidates = vpn.automaticServers.map { s in
            var ms: Int?
            if case .value(let v)? = latency[s.id] { ms = v }
            return CleanestServer.Candidate(id: s.id, score: ipScore(subscription: vpn, server: s.id)?.score,
                                            latency: ms, isDown: (serverAvoidUntil[s.id] ?? .distantPast) > Date())
        }
        let best = CleanestServer.pick(candidates, current: cleanestServerID)
        if await use(best ?? KitExporter.vpnFastestTag, of: vpn) { cleanestServerID = best }
    }

    /// False when sing-box did not switch or the user has chosen something else in the meantime.
    private func use(_ target: String, of vpn: VPNSubscription) async -> Bool {
        guard let current = await engine.currentServer(group: KitExporter.vpnTag) else { return false }
        guard let now = data.activeVPN, now.id == vpn.id, now.selection == vpn.selection,
              now.choosesCleanest == vpn.choosesCleanest, now.servers == vpn.servers else { return false }
        if current == target { return true }
        do { try await engine.selectServer(target, group: KitExporter.vpnTag) } catch { return false }
        return true
    }

    /// A live switch is possible: sing-box runs the server list the user sees.
    var canSwitchLive: Bool { snapshot.serviceRunning && !configPending }

    /// After an update of the server list everything known about a server follows it to its new id.
    func serversMoved(_ moved: [String: String], from old: [VPNServer], in subscription: UUID) {
        guard old.contains(where: { moved[$0.id] != $0.id }) else { return }
        func key(_ id: String) -> String { ScoreTarget.vpn(subscription, server: id).key }
        func move<T>(_ values: inout [String: T], _ name: (String) -> String) {
            let known = old.map { ($0.id, values.removeValue(forKey: name($0.id))) }
            for (id, value) in known { if let new = moved[id], let value { values[name(new)] = value } }
        }
        move(&ipScores, key)
        move(&scoreErrors, key)
        move(&scoreRetry, key)
        move(&scoreExitChecked, key)
        guard subscription == data.activeVPNID else { saveIPScores(); return }
        move(&latency) { $0 }
        move(&failures) { $0 }
        move(&serverAvoidUntil) { $0 }
        cleanestServerID = cleanestServerID.flatMap { moved[$0] }
        currentVPNServer = currentVPNServer.flatMap { moved[$0] }
        saveIPScores()
    }

    /// Two unanswered checks in a row.
    func isServerDown(_ id: String) -> Bool { (failures[id] ?? 0) >= 2 }

    // MARK: Status

    var status: ProtectionStatus {
        if !snapshot.serviceInstalled { return .notInstalled }
        if data.mode == .off { return .off }
        if transitioning { return .connecting }
        if !snapshot.serviceRunning {
            return .noConnection(reason: L("The protection service stopped. The wall is up: nothing leaves around it."))
        }
        if let p = data.pause { return .paused(until: p) }
        if outboundDown { return .noConnection(reason: L("\(mainOutboundName) isn’t responding. Your real address stays hidden.")) }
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
        case .proxy: data.activeProxy?.name ?? L("The proxy")
        case .vpn: data.activeVPN?.name ?? L("The VPN")
        default: L("The connection")
        }
    }

    var headerTitle: String {
        switch status {
        case .connected: L("Connected")
        case .connecting: L("Connecting…")
        case .paused: L("Paused")
        case .noConnection: L("No Connection")
        case .off: L("Protection Off")
        case .notInstalled: L("Not Set Up")
        }
    }

    var headerSubtitle: String {
        if wallIsDown { return L("The wall is not up: traffic can go around the proxy and VPN.") }
        switch status {
        case .connected(let mode):
            switch mode {
            case .proxy: return L("Everything goes through \(data.activeProxy?.name ?? L("the proxy")). The wall is up.")
            case .vpn:
                let server = currentServerName.map { " · \($0)" } ?? ""
                return L("Everything goes through \((data.activeVPN?.name ?? L("the VPN")) + server). The wall is up.")
            default: return L("Traffic goes by your rules. The wall is up.")
            }
        case .connecting: return L("Raising the wall and starting the connection.")
        case .paused(let p):
            switch p {
            case .until(let d): return L("What goes through the proxy is closed until \(Self.time(d)). VPN and Direct keep working.")
            case .untilRestart: return L("What goes through the proxy is closed until the Mac restarts. VPN and Direct keep working.")
            case .indefinite: return L("What goes through the proxy is closed until you resume. VPN and Direct keep working.")
            }
        case .noConnection(let reason): return reason
        case .off: return L("All apps and sites see your real IP address. Choose a mode to turn protection on.")
        case .notInstalled: return L("Run Setup Assistant to install protection.")
        }
    }

    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    var currentServerName: String? {
        guard let vpn = data.activeVPN else { return nil }
        return vpn.servers.first { $0.id == chosenVPNServerID }?.name ?? vpn.automaticServers.first?.name
    }

    // MARK: Issues (Home)

    var issues: [Issue] {
        var out: [Issue] = []
        // The same repair as for a reset wall below, which explains itself better.
        if wallIsDown, snapshot.anchorInPFConf {
            out.append(Issue(id: "wall", severity: .danger, title: L("The wall is not up"),
                             message: L("The Mac’s firewall does not hold Bubble Zip’s rules. Until you repair it, traffic can go around the proxy and VPN and show your real address."),
                             actionTitle: snapshot.serviceRunning ? L("Repair") : L("Restart"),
                             action: snapshot.serviceRunning ? .repairLeak : .restartService, offersTurnOff: true))
        }
        if !snapshot.singBoxAvailable && !isSandbox {
            out.append(Issue(id: "singbox", severity: .danger, title: L("A part of Bubble Zip is missing"),
                             message: L("Without sing-box nothing can go through the proxy. Install Bubble Zip again."), actionTitle: nil))
        }
        // These say that the wall is up. Without it the notes above and below are what matters.
        if case .noConnection = status, !wallIsDown {
            if !snapshot.serviceRunning {
                out.append(Issue(id: "service", severity: .danger, title: L("No internet: protection stopped"),
                                 message: L("The wall is up, so your real address is hidden, but sites don’t open. Press Restart. If it doesn’t help, turn protection off yourself."),
                                 actionTitle: L("Restart"), action: .restartService, offersTurnOff: true))
            } else {
                var issue = Issue(id: "outbound", severity: .danger, title: L("No internet: \(mainOutboundName) isn’t responding"),
                                  message: mainRoute == .proxy
                                    ? L("Most often the proxy is not paid for or its server is down. The wall is up and your real address is hidden. Switch to another connection or check with the provider.")
                                    : L("The VPN servers don’t answer. The wall is up and your real address is hidden. Update the subscription or switch to another connection."),
                                  offersTurnOff: true)
                if let alt = alternative {
                    issue.actionTitle = alt.title
                    issue.action = alt.action
                } else {
                    issue.actionTitle = L("Open Connections")
                    issue.action = .showConnections
                }
                out.append(issue)
            }
        }
        if snapshot.serviceInstalled && !snapshot.anchorInPFConf {
            out.append(Issue(id: "leak", severity: .danger, title: L("The wall was reset"),
                             message: L("A macOS update replaced the firewall settings. Until you repair it, traffic could leave around the proxy. Press Repair."),
                             actionTitle: L("Repair"), action: .repairLeak))
        }
        if snapshot.serviceInstalled && snapshot.dnsIsLocal {
            out.append(Issue(id: "dns", severity: .warning, title: L("Site names go to your router"),
                             message: L("The wall blocks the router’s DNS, so sites may not open. Press Fix and Bubble Zip sets 1.1.1.1, which works through the proxy."),
                             actionTitle: L("Fix"), action: .fixDNS))
        }
        // Other VPNs, sing-box, system proxies, busy ports (from the compatibility check).
        out += compatibilityIssues
        out += ipScoreIssues
        if !snapshot.helperReady && !isSandbox && snapshot.serviceInstalled {
            out.append(Issue(id: "helper", severity: .warning, title: L("macOS is waiting for your permission"),
                             message: L("Without it Bubble Zip can’t control protection. Open settings and turn on Bubble Zip under Login Items & Extensions."),
                             actionTitle: L("Open Settings"), action: .openLoginItems))
        }
        if let err = lastError {
            // Without the saved secrets the other checks fail too, so their cause goes first.
            out.insert(Issue(id: "error", severity: secretsFailed ? .danger : .warning,
                             title: secretsFailed ? L("Saved passwords are not available") : L("The last action didn’t work"),
                             message: err, actionTitle: L("Dismiss"), action: .dismissError),
                       at: secretsFailed ? 0 : out.count)
        }
        let closed = Set(data.settings.dismissedNotes ?? [])
        return out.filter { !($0.canDismiss && closed.contains($0.id)) }
    }

    func dismissNote(_ id: String) {
        // An address warning comes back with a new address, a note never does.
        if id.hasPrefix("ipscore-") { return dismissIPWarning(String(id.dropFirst("ipscore-".count))) }
        data.settings.dismissedNotes = Array(Set((data.settings.dismissedNotes ?? []) + [id])).sorted()
    }

    /// What to switch to when the main connection is down.
    var alternative: (title: String, action: Issue.Action)? {
        if mainRoute == .proxy {
            if let vpn = data.activeVPN, !vpn.supportedServers.isEmpty { return (L("Use \(vpn.name)"), .useVPNMode) }
            if let p = data.proxies.first(where: { $0.isEnabled && $0.id != data.activeProxyID && latency[$0.id.uuidString] != .timeout
                && scoreErrors[ScoreTarget.proxy($0.id).key] == nil }) {
                return (L("Use \(p.name)"), .useProxy(p.id))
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
            case .turnOff: confirmTurnOff()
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

    /// What the picker shows as the current mode. A pause is not Off: the wall stays.
    var effectiveMode: RoutingMode { data.mode }

    /// The only way to Off: the user reads what it means and confirms.
    /// `evenIfOff`: a failed first setup leaves the wall up while the mode is still off.
    func confirmTurnOff(evenIfOff: Bool = false) {
        guard evenIfOff || data.mode != .off else { return }
        alert = AppAlert(title: L("Turn protection off?"),
                         message: L("The wall comes down and traffic goes straight to the internet. All apps and sites will see your real IP address."),
                         confirmTitle: L("Turn Off"), destructive: true) { [weak self] in
            Task { await self?.setMode(.off) }
        }
    }

    /// Taps never wait: every tap only records the wanted mode. One worker
    /// applies the latest wish and skips the ones tapped over in between.
    func requestMode(_ mode: RoutingMode) {
        if mode == .off { confirmTurnOff(); return }
        requestedMode = mode
        guard modeWorker == nil else { return }
        modeWorker = Task { [weak self] in
            guard let self else { return }
            self.switchingMode = true
            // Let a quick burst of taps settle before touching the service.
            try? await Task.sleep(for: .milliseconds(150))
            while let target = self.requestedMode, target != self.effectiveMode || self.data.pause != nil {
                await self.setMode(target)
                if self.requestedMode == target { break }
            }
            self.requestedMode = nil
            self.switchingMode = false
            self.modeWorker = nil
        }
    }

    /// `.off` takes the wall down: call it only from `confirmTurnOff`.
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

    /// A pause closes the proxy routes, so in VPN mode there is nothing to pause.
    var canPause: Bool { data.mode != .off && data.mode != .vpn && snapshot.serviceInstalled }

    /// The app’s own background requests: only while everything is up and running.
    var mayUseNetwork: Bool { snapshot.serviceRunning && data.mode != .off && data.pause == nil }

    func pause(_ duration: PauseDuration) async {
        guard canPause else { return }
        switch duration {
        case .minutes15, .hour1: data.pause = .until(Date().addingTimeInterval(duration.interval ?? 900))
        case .untilRestart: data.pause = .untilRestart(bootSession: Self.bootSession())
        case .untilResume: data.pause = .indefinite
        }
        // The wall and sing-box stay. Only what goes through the proxy is closed.
        await applyNow(startIfStopped: true)
    }

    func resume() async {
        data.pause = nil
        if data.mode == .off { data.mode = data.lastActiveMode == .off ? .mixed : data.lastActiveMode }
        await applyNow(startIfStopped: true)
    }

    /// ⌘P: pause for the default length from Settings, or resume a pause.
    func togglePause() async {
        if data.pause != nil { await resume() }
        else if canPause { await pause(data.settings.defaultPause) }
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
        let effective = mode ?? (data.mode == .off ? data.lastActiveMode : data.mode)
        try SecretFields.check(source, mode: effective == .off ? .mixed : effective, secrets: secrets)
        let exporter = KitExporter(data: source, secrets: secrets, clashSecret: clashSecret)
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
        alert = AppAlert(title: L("Not available yet"),
                         message: L("\(what) uses links that are not active in this build yet. They arrive in the final release. The rule databases the default rules need are already inside the app."))
    }

    func ensureRuleFiles(_ urls: [String: String], force: Bool = false) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: rulesDirectory, withIntermediateDirectories: true)
        for (tag, urlString) in urls.sorted(by: { $0.key < $1.key }) {
            let dst = rulesDirectory.appendingPathComponent("\(tag).srs")
            if !force, fm.fileExists(atPath: dst.path) { continue }
            // The app ships the databases of its default rules.
            let bytes: Data
            if let bundled = bundledRulesDirectory?.appendingPathComponent("\(tag).srs"), fm.fileExists(atPath: bundled.path),
               !(force && linksActive) {
                bytes = try Data(contentsOf: bundled)
            } else {
                guard linksActive || isSandbox else { throw LinkError.linksInactive(tag) }
                guard let url = URL(string: urlString) else { continue }
                bytes = try await engine.fetch(url)
                guard !bytes.isEmpty else { throw LinkError.http(204) }
            }
            guard fm.contents(atPath: dst.path) != bytes else { continue }
            try bytes.write(to: dst, options: .atomic)
            // The config names the file but not what is in it: the service has to take it again.
            appliedConfigHash = nil
        }
    }

    /// Builds the config and gives it to the service. When the service is
    /// stopped and `startIfStopped`, it starts it (wall first).
    func applyNow(startIfStopped: Bool = false) async {
        applyTask?.cancel()
        applyTask = nil
        guard snapshot.serviceInstalled, data.mode != .off else { return }
        let outerTransition = transitioning
        do {
            // A rule database may take a while to download. If the settings changed meanwhile,
            // the config is built again, so an old one never replaces a newer one.
            var built: AppData, config: Data
            repeat {
                built = data
                config = try await buildConfig()
            } while built != data
            guard data.mode != .off else { return }
            if snapshot.serviceRunning {
                // A live config change restarts sing-box quietly; nothing to do if it is the same.
                if Self.hash(config) != appliedConfigHash { try await engine.apply(config: config) }
                configApplied(config, from: built)
                await followSelection()   // a server chosen while this was pending
            } else if startIfStopped {
                // Only a real start shows "Connecting…" on Home.
                transitioning = true
                try await engine.start(config: config)
                configApplied(config, from: built)
            }
            lastError = nil
        } catch let error as SecretError {
            lastError = error.localizedDescription
            secretsFailed = true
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
        if configChanged {
            configPending = true
            if snapshot.serviceRunning, data.mode != .off { scheduleApply() }
        }
    }

    private func scheduleApply() {
        applyTask?.cancel()
        applyTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            // Its own task from here on: `applyNow` cancels the waiting one, and a
            // cancelled task cannot download anything.
            self?.applyTask = nil
            await self?.applyNow()
        }
    }

    /// The service runs with this config, built from `built`.
    func configApplied(_ config: Data, from built: AppData) {
        appliedConfigHash = Self.hash(config)
        if built == data { configPending = false }
    }

    func persist() {
        do { try store.save(SecretFields.strip(data, secrets: secrets)) } catch { lastError = L("Settings could not be saved: \(error.localizedDescription)") }
    }

    // MARK: Health

    /// VPN mode leaves the proxy out of the config, so nothing can fall back to it.
    var proxyIsInConfig: Bool { data.mode != .vpn }

    func measureHealth() async {
        guard snapshot.serviceRunning, data.mode != .off else {
            latency = [:]; failures = [:]; outboundDown = false
            return
        }
        // Only what sing-box uses is measured. The others read as “not checked”:
        // pinging them directly would show the real address.
        for p in data.proxies where p.id != data.activeProxyID || data.pause != nil || !proxyIsInConfig {
            latency[p.id.uuidString] = nil
            failures[p.id.uuidString] = 0
        }
        await withTaskGroup(of: (String, Int?).self) { group in
            // Right after a switch the service still answers for the old proxy.
            if data.pause == nil, !transitioning, proxyIsInConfig, let p = data.activeProxy, p.isEnabled {
                group.addTask { [engine] in (p.id.uuidString, await engine.latency(tag: KitExporter.proxyTag, host: nil, port: nil)) }
            }
            if snapshot.serviceRunning, let vpn = data.activeVPN {
                for s in vpn.supportedServers {
                    group.addTask { [engine] in (s.id, await engine.latency(tag: s.id, host: nil, port: nil)) }
                }
            }
            for await (key, ms) in group {
                latency[key] = ms.map { .value($0) } ?? .timeout
                failures[key] = ms == nil ? (failures[key] ?? 0) + 1 : 0
            }
        }
        // VPN card: the server in use.
        if data.activeVPN != nil {
            latency["vpn"] = chosenVPNServerID.flatMap { latency[$0] } ?? (snapshot.serviceRunning ? .timeout : nil)
        }
        let threshold = isSandbox ? 1 : 2
        let key: String? = switch mainRoute {
        case .proxy: data.activeProxyID?.uuidString
        case .vpn: activeVPNServerID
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
        if case .noConnection(let reason) = s, !wallIsDown, lastStatus != s, data.settings.notifyConnectionProblems {
            notifier.connectionLost(reason: reason, alternative: alternative?.title)
        }
        if wallIsDown || (snapshot.serviceInstalled && !snapshot.anchorInPFConf) {
            if data.settings.notifyLeakProtection, notifiedIssues.insert("leak").inserted {
                notifier.leakReset(byUpdate: !snapshot.anchorInPFConf)
            }
        } else {
            notifiedIssues.remove("leak")
        }
    }

    // MARK: Background

    func backgroundMaintenance() async {
        guard mayUseNetwork else { return }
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
