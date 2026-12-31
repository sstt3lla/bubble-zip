import BubbleZipCore
import CryptoKit
import Foundation

/// From the saved settings to the config the service runs.
extension AppModel {
    func buildConfig(mode: RoutingMode? = nil, test: Bool = false, proxy: UUID? = nil,
                     vpn: (id: UUID, server: String)? = nil) async throws -> Data {
        if proxy == nil, let id = vpn?.id ?? data.activeVPN?.id { try await leaveOutRefusedServers(of: id) }
        var source = data
        // A check of another proxy: a config with that proxy alone.
        if let proxy { source.activeProxyID = proxy; source.activeVPNID = nil }
        // The same for one VPN server, whichever subscription it belongs to.
        if let vpn, let i = source.subscriptions.firstIndex(where: { $0.id == vpn.id }) {
            source.activeVPNID = vpn.id
            source.subscriptions[i].isEnabled = true
            source.subscriptions[i].selection = .server(vpn.server)
        }
        let effective = mode ?? (data.mode == .off ? data.lastActiveMode : data.mode)
        try SecretFields.check(source, mode: effective == .off ? .split : effective, secrets: secrets)
        let exporter = KitExporter(data: source, secrets: secrets, clashSecret: clashSecret)
        let out = try exporter.export(mode: effective == .off ? .split : effective, testMode: test)
        try await ensureRuleFiles(out.ruleSetURLs)
        return try exporter.buildService(mode: effective == .off ? .split : effective,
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
            keepRunningVPN(because: error)
        }
        await refresh()
        // Cleared only after the fresh snapshot is in, unless a caller holds it.
        if !outerTransition { transitioning = false }
    }

    /// The service keeps its old config when it refuses a new one. So the window goes back to the VPN
    /// that really runs, instead of showing the one that was refused.
    private func keepRunningVPN(because error: Error) {
        guard snapshot.serviceRunning, let refused = data.activeVPN, let id = runningVPNID, id != refused.id,
              let running = data.subscriptions.first(where: { $0.id == id && $0.isEnabled }) else { return }
        data.activeVPNID = id
        alert = AppAlert(title: L("“\(refused.name)” could not be turned on"),
                         message: L("“\(running.name)” keeps working. Reason: \(error.localizedDescription)"))
    }

    func dataChanged(from old: AppData) {
        persist()
        // Until a change is applied, the service runs the VPN from before the first change.
        if old.activeVPNID != data.activeVPNID, !configPending { runningVPNID = old.activeVPNID }
        let configChanged = old.proxies != data.proxies || old.subscriptions != data.subscriptions
            || old.activeProxyID != data.activeProxyID || old.activeVPNID != data.activeVPNID || old.routing != data.routing
        let connectionChanged = old.activeProxyID != data.activeProxyID || old.activeVPNID != data.activeVPNID
            || old.activeVPN?.selection != data.activeVPN?.selection
        if old.activeProxyID != data.activeProxyID {
            for id in [old.activeProxyID, data.activeProxyID].compactMap({ $0 }) { latency[id.uuidString] = nil }
        }
        // Servers of two subscriptions may have the same ids: what was measured belongs to the old one.
        if old.activeVPNID != data.activeVPNID {
            let ids = data.subscriptions.filter { [old.activeVPNID, data.activeVPNID].contains($0.id) }.flatMap(\.servers).map(\.id)
            for id in ids + ["vpn"] { latency[id] = nil; failures[id] = nil; serverAvoidUntil[id] = nil }
            currentVPNServer = nil
            cleanestServerID = nil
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

    func scheduleApply() {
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
        SHA256.hash(data: d + Data(AppInfo.version.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
