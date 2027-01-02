import AppKit
import Foundation
import Observation
import BubbleZipCore

struct Issue: Identifiable, Equatable {
    enum Severity: Equatable { case danger, warning, info }
    enum Action: Equatable {
        case useVPNMode, useProxy(UUID), repairLeak, fixDNS, restartService, openSetup, openLoginItems, dismissError, turnOff, reviewCompatibility, showConnections, none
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
    /// The VPN of the config the service took last, while a newer choice waits (`keepRunningVPN`).
    @ObservationIgnored var runningVPNID: UUID?
    /// Saved server lists the engines have seen (`leaveOutRefusedServers`).
    @ObservationIgnored var checkedOutbounds: Set<String> = []
    /// The server with the best IP score, when the active VPN chooses by it.
    var cleanestServerID: String?
    /// Servers that stopped answering are left out for a while, so that a shaky one
    /// does not make the VPN jump back and forth.
    var serverAvoidUntil: [String: Date] = [:]
    var traffic = TrafficSnapshot()
    var busy: Set<String> = []
    var lastError: String? { didSet { secretsFailed = false } }
    /// The last config could not be built because saved secrets were unreadable or missing.
    var secretsFailed = false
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
    /// Checks the user asked for: they go first and redo everything.
    @ObservationIgnored var scoreForced: Set<String> = []
    /// One check at a time; the others wait here.
    @ObservationIgnored var scoreTurnTaken = false
    @ObservationIgnored var scoreWaiting: [(key: String, go: CheckedContinuation<Void, Never>)] = []
    @ObservationIgnored var scoreExitChecked: [String: Date] = [:]
    @ObservationIgnored var scoreRetry: [String: (count: Int, at: Date)] = [:]
    /// The latest protection change an agent asked for (shown on Home).
    var agentRequest: AgentChangeRequest?
    /// The mode the user asked for last, shown by the picker until it is applied.
    var requestedMode: RoutingMode?
    /// A mode change is being applied (the picker shows a small spinner).
    var switchingMode = false
    @ObservationIgnored var modeWorker: Task<Void, Never>?
    var compatibility: [CompatibilityFinding] = []
    var showCompatibility = false
    @ObservationIgnored var agentServer: AgentSocketServer?
    @ObservationIgnored var agentService: AgentService?
    var openMainWindow: (() -> Void)?

    var failures: [String: Int] = [:]
    var applyTask: Task<Void, Never>?
    /// The saved settings are newer than what sing-box runs. Server ids may mean other
    /// servers there, so nothing is switched live until it catches up.
    @ObservationIgnored var configPending = false
    /// Checks in a row that found no wall.
    var wallMisses = 0
    @ObservationIgnored var scoreTask: Task<Void, Never>?
    var loops: [Task<Void, Never>] = []
    var notifiedIssues: Set<String> = []
    /// Subscriptions with skipped servers that were already read again since this launch.
    var rereadSubscriptions: Set<UUID> = []
    var lastStatus: ProtectionStatus?

    let appVersion = AppInfo.version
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
        data.settings.autoInstallUpdates = false
        data.moveDirectRulesToProxy()
        data.showHiddenChoices()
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
        announceUpdate()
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
