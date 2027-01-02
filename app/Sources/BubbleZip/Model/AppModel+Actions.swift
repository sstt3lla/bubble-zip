import AppKit
import Foundation
import ServiceManagement
import UniformTypeIdentifiers
import BubbleZipCore

// MARK: - Connections

extension AppModel {
    func useProxy(_ id: UUID) {
        guard let i = data.proxies.firstIndex(where: { $0.id == id }) else { return }
        data.proxies[i].isEnabled = true
        data.activeProxyID = id
        failures(reset: id.uuidString)
    }

    func toggleProxy(_ id: UUID) {
        guard let i = data.proxies.firstIndex(where: { $0.id == id }) else { return }
        data.proxies[i].isEnabled.toggle()
        if !data.proxies[i].isEnabled, data.activeProxyID == id {
            data.activeProxyID = data.proxies.first { $0.isEnabled && $0.id != id }?.id
        }
    }

    func deleteProxy(_ id: UUID) {
        guard let p = data.proxies.first(where: { $0.id == id }) else { return }
        try? secrets.delete(p.secretKey)
        SecretFields.remove(p, secrets: secrets)
        data.proxies.removeAll { $0.id == id }
        if data.activeProxyID == id { data.activeProxyID = data.proxies.first { $0.isEnabled }?.id }
    }

    func confirmDeleteProxy(_ p: ProxyConnection) {
        alert = AppAlert(title: L("Delete “\(p.name)”?"),
                         message: L("Its address and password are removed from this Mac."),
                         confirmTitle: L("Delete"), destructive: true) { [weak self] in self?.deleteProxy(p.id) }
    }

    /// `quiet`: the app checks by itself after an edit, nothing to explain.
    func testProxy(_ id: UUID, quiet: Bool = false) async {
        guard let p = data.proxies.first(where: { $0.id == id }) else { return }
        guard p.id == data.activeProxyID, mayUseNetwork, proxyIsInConfig else {
            latency[id.uuidString] = nil
            guard !quiet else { return }
            alert = AppAlert(title: L("“\(p.name)” was not checked"),
                             message: p.id == data.activeProxyID && !proxyIsInConfig
                                 ? L("In VPN mode everything goes through the VPN and the proxy is not used. Switch to Split or Proxy, then check again.")
                                 : L("A check goes out only through a working connection, so your real address is not shown. Make this proxy active and turn protection on, then check again."))
            return
        }
        latency[id.uuidString] = .testing
        let ms = await engine.latency(tag: KitExporter.proxyTag, host: nil, port: nil)
        latency[id.uuidString] = ms.map { .value($0) } ?? .timeout
    }

    @discardableResult
    func addProxy(_ draft: ProxyDraft, name: String, makeActive: Bool? = nil) throws -> ProxyConnection {
        var p = ProxyConnection(name: name.isEmpty ? (draft.name ?? L("Proxy")) : name, scheme: draft.scheme, host: draft.host,
                                port: draft.port, username: draft.username, hasPassword: !(draft.password ?? "").isEmpty)
        if p.hasPassword { try secrets.set(p.secretKey, draft.password ?? "") }
        p.country = nil
        data.proxies.append(p)
        if makeActive ?? (data.activeProxyID == nil) { data.activeProxyID = p.id }
        connectionEdited(proxy: p.id)
        return p
    }

    func updateProxy(_ p: ProxyConnection, newPassword: String?) {
        guard let i = data.proxies.firstIndex(where: { $0.id == p.id }) else { return }
        var updated = p
        if let pw = newPassword {
            if pw.isEmpty { try? secrets.delete(p.secretKey); updated.hasPassword = false }
            else { try? secrets.set(p.secretKey, pw); updated.hasPassword = true }
        }
        let old = data.proxies[i]
        data.proxies[i] = updated
        if newPassword != nil || old.host != updated.host || old.port != updated.port
            || old.scheme != updated.scheme || old.username != updated.username {
            connectionEdited(proxy: p.id)
        }
    }

    /// The random id of this install for subscription providers (made once).
    func subscriptionDeviceID() -> String {
        if let id = data.settings.subscriptionDeviceID, !id.isEmpty { return id }
        let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        data.settings.subscriptionDeviceID = id
        return id
    }

    /// Downloads a subscription (or takes the link of one server), parses it and leaves out
    /// what the engines refuse.
    func loadServers(from link: String) async throws -> LinkParser.Servers {
        switch LinkParser.detect(link) {
        case .server(let server):
            return await checked(LinkParser.numbered([server]))
        case .subscription(let url):
            let body = String(decoding: try await engine.fetchSubscription(url, deviceID: subscriptionDeviceID()), as: UTF8.self)
            return await checked(try LinkParser.servers(fromSubscription: body))
        default:
            throw LinkError.noServers
        }
    }

    func checked(_ parsed: LinkParser.Servers) async -> LinkParser.Servers {
        let refused = await engine.refusedServers(parsed.outbounds)
        var out = parsed
        for i in out.servers.indices {
            guard let why = refused[out.servers[i].id] else { continue }
            out.servers[i].isSupported = false
            out.servers[i].unsupportedReason = why
            out.outbounds[out.servers[i].id] = nil
        }
        return out
    }

    /// The same for the servers saved by a version that did not check them.
    /// Asked once for each saved list: it costs a part of a second.
    func leaveOutRefusedServers(of id: UUID) async throws {
        guard let sub = data.subscriptions.first(where: { $0.id == id }), let text = (try? secrets.get(sub.outboundsSecretKey)) ?? nil,
              !checkedOutbounds.contains(text), let saved = (try? JSONValue.parse(Data(text.utf8)))?.objectValue else { return }
        checkedOutbounds.insert(text)
        let result = await checked((sub.servers, saved))
        guard result.outbounds.count < saved.count, let i = data.subscriptions.firstIndex(where: { $0.id == id }),
              data.subscriptions[i].servers == sub.servers else { return }
        let new = String(decoding: try JSONValue.object(result.outbounds).encoded(pretty: false), as: UTF8.self)
        try secrets.set(sub.outboundsSecretKey, new)
        checkedOutbounds.insert(new)
        data.subscriptions[i].servers = result.servers
    }

    @discardableResult
    func addSubscription(link: String, name: String, interval: UpdateInterval,
                         preloaded: (servers: [VPNServer], outbounds: [String: JSONValue])? = nil) async throws -> VPNSubscription {
        let parsed: (servers: [VPNServer], outbounds: [String: JSONValue])
        if let preloaded { parsed = preloaded } else { parsed = try await loadServers(from: link) }
        let isSingle: Bool = { if case .server = LinkParser.detect(link) { return true }; return false }()
        var sub = VPNSubscription(name: name.isEmpty ? "VPN" : name, kind: isSingle ? .single : .subscription,
                                  servers: parsed.servers, updateInterval: isSingle ? .manual : interval, lastUpdated: Date())
        // An app deep link (happ://add/https://…) is stored as the address inside it.
        var stored = link
        if case .subscription(let url) = LinkParser.detect(link) { stored = url.absoluteString }
        else if case .server = LinkParser.detect(link), let inner = LinkParser.unwrapClientLinkText(link) { stored = inner }
        try secrets.set(sub.urlSecretKey, stored)
        try secrets.set(sub.outboundsSecretKey, String(decoding: try JSONValue.object(parsed.outbounds).encoded(pretty: false), as: UTF8.self))
        sub.keepUnverifiedOutOfAuto(sub.servers)
        data.subscriptions.append(sub)
        if data.activeVPNID == nil { data.activeVPNID = sub.id }
        expandedSubscriptions.insert(sub.id)
        return sub
    }

    func refreshSubscription(_ id: UUID, quiet: Bool = false) async {
        guard snapshot.serviceRunning, data.mode != .off else {
            if !quiet { explainOffline() }
            return
        }
        guard let sub = data.subscriptions.first(where: { $0.id == id }),
              let link = (try? secrets.get(sub.urlSecretKey)) ?? nil else { return }
        busy.insert("sub-\(id)")
        defer { busy.remove("sub-\(id)") }
        do {
            let parsed = try await loadServers(from: link)
            // An answer without one usable server must not take the working list away.
            guard sub.supportedServers.isEmpty || parsed.servers.contains(where: \.isSupported) else { throw LinkError.noServers }
            let oldNames = Set(sub.servers.map(\.name))
            let oldOutbounds = ((try? secrets.get(sub.outboundsSecretKey)) ?? nil)
                .flatMap { try? JSONValue.parse(Data($0.utf8)).objectValue } ?? [:]
            try secrets.set(sub.outboundsSecretKey, String(decoding: try JSONValue.object(parsed.outbounds).encoded(pretty: false), as: UTF8.self))
            guard let i = data.subscriptions.firstIndex(where: { $0.id == id }) else { return }
            var updated = data.subscriptions[i]
            let old = updated.servers
            let moved = updated.replaceServers(parsed.servers, outbounds: parsed.outbounds, oldOutbounds: oldOutbounds)
            updated.keepUnverifiedOutOfAuto(parsed.servers.filter { $0.isSupported && !oldNames.contains($0.name) })
            updated.lastUpdated = Date()
            data.subscriptions[i] = updated
            serversMoved(moved, from: old, in: id)
            let added = parsed.servers.filter { $0.isSupported && !oldNames.contains($0.name) }
            if !added.isEmpty, data.settings.notifyNewServers, quiet {
                notifier?.newServers(subscription: sub.name, count: added.count)
            }
        } catch {
            if !quiet { lastError = "\(sub.name): \(error.localizedDescription)" }
        }
    }

    func useVPN(_ id: UUID) {
        guard let i = data.subscriptions.firstIndex(where: { $0.id == id }) else { return }
        data.subscriptions[i].isEnabled = true
        data.activeVPNID = id
    }

    func toggleSubscription(_ id: UUID) {
        guard let i = data.subscriptions.firstIndex(where: { $0.id == id }) else { return }
        data.subscriptions[i].isEnabled.toggle()
        if !data.subscriptions[i].isEnabled, data.activeVPNID == id {
            data.activeVPNID = data.subscriptions.first { $0.isEnabled && $0.id != id }?.id
        }
    }

    func deleteSubscription(_ id: UUID) {
        guard let s = data.subscriptions.first(where: { $0.id == id }) else { return }
        try? secrets.delete(s.urlSecretKey)
        try? secrets.delete(s.outboundsSecretKey)
        data.subscriptions.removeAll { $0.id == id }
        if data.activeVPNID == id { data.activeVPNID = data.subscriptions.first { $0.isEnabled }?.id }
    }

    func confirmDeleteSubscription(_ s: VPNSubscription) {
        alert = AppAlert(title: L("Delete “\(s.name)”?"), message: L("The subscription link and its servers are removed from this Mac."),
                         confirmTitle: L("Delete"), destructive: true) { [weak self] in self?.deleteSubscription(s.id) }
    }

    /// Server choice: switched live through the Clash API, so sing-box is not restarted.
    /// The config on disk gets the choice too, for the next start.
    /// `cleanest`: Auto goes by the IP score instead of the speed.
    func selectServer(_ selection: ServerSelection, cleanest: Bool = false, in subscriptionID: UUID) {
        guard let i = data.subscriptions.firstIndex(where: { $0.id == subscriptionID }) else { return }
        let live = canSwitchLive && data.activeVPNID == subscriptionID
        var sub = data.subscriptions[i]
        sub.selection = selection
        sub.prefersCleanestStored = cleanest ? true : nil
        data.subscriptions[i] = sub
        guard live else { return }
        Task {
            await followSelection(now: true)
            if sub.choosesCleanest { await refreshIPScores() }
        }
    }

    /// A choice made in the window. Choosing inside a subscription also starts using it:
    /// otherwise the check mark moves and the traffic stays on the other subscription.
    func pickServer(_ selection: ServerSelection, cleanest: Bool = false, in subscriptionID: UUID) {
        selectServer(selection, cleanest: cleanest, in: subscriptionID)
        if data.activeVPNID != subscriptionID { useVPN(subscriptionID) }
    }

    /// Lets Auto use a server, or keeps it out. The server can
    /// still be chosen by hand. The last automatic server stays in.
    func setAutomatic(_ allowed: Bool, server: VPNServer, in subscriptionID: UUID) {
        guard let i = data.subscriptions.firstIndex(where: { $0.id == subscriptionID }) else { return }
        var sub = data.subscriptions[i]
        if sub.setAutomatic(allowed, server: server) {
            data.subscriptions[i] = sub
        } else if !allowed, sub.isAutomatic(server) {
            alert = AppAlert(title: L("At least one server must stay"),
                             message: L("“\(server.name)” is the last server Auto can use. Allow another one first."))
        }
    }

    private func failures(reset key: String) { latency[key] = nil }

    // MARK: Rules

    func ruleSet(_ id: UUID) -> RuleSet? { data.routing.ruleSets.first { $0.id == id } }

    func updateRuleSet(_ set: RuleSet) {
        guard let i = data.routing.ruleSets.firstIndex(where: { $0.id == set.id }) else { return }
        data.routing.ruleSets[i] = set
    }

    func addRuleSet(name: String) -> RuleSet {
        let set = RuleSet(name: name)
        data.routing.ruleSets.insert(set, at: 0)
        return set
    }

    func addRemotePreset(name: String, tags: [String], route: RouteTarget) async {
        guard linksActive else { showLinksPlaceholder(L("Adding presets from GitHub")); return }
        let set = RuleSet(name: name, remote: RemotePreset(tags: tags, sourceName: "GitHub", route: route))
        data.routing.ruleSets.append(set)
        await run("presets") {
            try await self.ensureRuleFiles(Dictionary(uniqueKeysWithValues: tags.map { ($0, KitExporter.ruleSetURL($0)) }), force: true)
        }
        if let i = data.routing.ruleSets.firstIndex(where: { $0.id == set.id }) { data.routing.ruleSets[i].lastUpdated = Date() }
    }

    func deleteRuleSet(_ id: UUID) {
        data.routing.ruleSets.removeAll { $0.id == id }
        if data.routing.appRouteSetID == id { data.routing.appRouteSetID = nil }
        if openRuleSetID == id { openRuleSetID = nil }
    }

    func confirmDeleteRuleSet(_ set: RuleSet) {
        alert = AppAlert(title: L("Delete “\(set.name)”?"),
                         message: set.isOwn ? L("Its \(set.rules.count) rules are removed too.") : L("The preset is removed from your rule sets."),
                         confirmTitle: L("Delete"), destructive: true) { [weak self] in self?.deleteRuleSet(set.id) }
    }

    func moveRuleSet(_ id: UUID, before target: UUID?) {
        var sets = data.routing.ruleSets
        guard let from = sets.firstIndex(where: { $0.id == id }) else { return }
        let item = sets.remove(at: from)
        if let target, let to = sets.firstIndex(where: { $0.id == target }) { sets.insert(item, at: to) } else { sets.append(item) }
        data.routing.ruleSets = sets
    }

    func setPriority(_ id: UUID, index: Int) {
        var sets = data.routing.ruleSets
        guard let from = sets.firstIndex(where: { $0.id == id }) else { return }
        let item = sets.remove(at: from)
        sets.insert(item, at: min(max(index, 0), sets.count))
        data.routing.ruleSets = sets
    }

    func duplicateRuleSet(_ id: UUID) {
        guard let i = data.routing.ruleSets.firstIndex(where: { $0.id == id }) else { return }
        var copy = data.routing.ruleSets[i]
        copy.id = UUID()
        copy.name += L(" Copy")
        copy.rules = copy.rules.map { var r = $0; r.id = UUID(); return r }
        data.routing.ruleSets.insert(copy, at: i + 1)
    }

    func saveRule(_ rule: Rule, in setID: UUID, originalSetID: UUID?) {
        if let old = originalSetID, old != setID, let oi = data.routing.ruleSets.firstIndex(where: { $0.id == old }) {
            data.routing.ruleSets[oi].rules.removeAll { $0.id == rule.id }
        }
        guard let i = data.routing.ruleSets.firstIndex(where: { $0.id == setID }) else { return }
        if let r = data.routing.ruleSets[i].rules.firstIndex(where: { $0.id == rule.id }) {
            data.routing.ruleSets[i].rules[r] = rule
        } else {
            data.routing.ruleSets[i].rules.append(rule)
        }
    }

    func deleteRule(_ ruleID: UUID, in setID: UUID) {
        guard let i = data.routing.ruleSets.firstIndex(where: { $0.id == setID }) else { return }
        data.routing.ruleSets[i].rules.removeAll { $0.id == ruleID }
    }

    func moveRule(_ ruleID: UUID, before target: UUID?, in setID: UUID) {
        guard let i = data.routing.ruleSets.firstIndex(where: { $0.id == setID }) else { return }
        var rules = data.routing.ruleSets[i].rules
        guard let from = rules.firstIndex(where: { $0.id == ruleID }) else { return }
        let item = rules.remove(at: from)
        if let target, let to = rules.firstIndex(where: { $0.id == target }) { rules.insert(item, at: to) } else { rules.append(item) }
        data.routing.ruleSets[i].rules = rules
    }

    func updatePresets() async {
        guard linksActive else { showLinksPlaceholder(L("Updating presets from GitHub")); return }
        var urls: [String: String] = [:]
        for set in data.routing.ruleSets { for t in set.remote?.tags ?? [] { urls[t] = KitExporter.ruleSetURL(t) } }
        for set in data.routing.ruleSets {
            for r in set.rules {
                for v in r.values + r.sites {
                    let lower = v.lowercased()
                    for p in ["geosite:", "geoip:"] where lower.hasPrefix(p) {
                        let tag = String(p.dropLast()) + "-" + lower.dropFirst(p.count)
                        urls[tag] = KitExporter.ruleSetURL(tag)
                    }
                }
            }
        }
        await run("presets") { try await self.ensureRuleFiles(urls, force: true) }
        if lastError == nil {
            for i in data.routing.ruleSets.indices where data.routing.ruleSets[i].remote != nil {
                data.routing.ruleSets[i].lastUpdated = Date()
            }
            await applyNow()
        }
    }

    func exportRuleSet(_ set: RuleSet) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(set.name).bubblezip-preset.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            var copy = set
            copy.lastUpdated = nil
            try enc.encode(copy).write(to: url, options: .atomic)
        } catch { lastError = L("Export failed: \(error.localizedDescription)") }
    }

    func importRuleSet() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var set = try JSONDecoder().decode(RuleSet.self, from: Data(contentsOf: url))
            set.id = UUID()
            set.rules = set.rules.map { var r = $0; r.id = UUID(); return r }
            data.routing.ruleSets.append(set)
        } catch { lastError = L("This file is not a Bubble Zip preset.") }
    }

    // MARK: Names for routes

    func routeTitle(_ r: RouteTarget) -> String {
        switch r {
        case .proxy: data.activeProxy?.name ?? L("Proxy")
        case .vpn: data.activeVPN?.name ?? "VPN"
        case .direct: L("Direct")
        case .block: L("Block")
        }
    }

    // MARK: Settings

    func setOpenAtLogin(_ on: Bool) {
        data.settings.openAtLogin = on
        guard !isSandbox else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            lastError = L("Open at login: \(error.localizedDescription)")
        }
    }

    /// The sandbox never opens anything outside the app; it records the request instead.
    func open(_ url: URL) {
        if let sandbox = engine as? SandboxEngine {
            sandbox.mutate { $0.actions.append("[sandbox] would open \(url.absoluteString)") }
            alert = AppAlert(title: L("Sandbox"), message: L("Bubble Zip would open \(url.absoluteString) in your browser."))
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Service

    func reinstall() {
        alert = AppAlert(title: L("Reinstall the service?"),
                         message: L("macOS asks for your password. Your internet drops for a few seconds while Leak Protection is checked."),
                         confirmTitle: L("Reinstall")) { [weak self] in
            Task { await self?.installService() }
        }
    }

    /// Installs the service with the current config; returns the error for Setup Assistant.
    @discardableResult
    func installService() async -> String? {
        busy.insert("install")
        // Until the service is up and measured the status reads "connecting":
        // a stale snapshot must never show "no connection" (red) in between.
        transitioning = true
        defer { busy.remove("install"); transitioning = false }
        do {
            if snapshot.dnsIsLocal { try await engine.setSystemDNS(["1.1.1.1"]) }
            let mode = data.mode == .off ? (data.lastActiveMode == .off ? .split : data.lastActiveMode) : data.mode
            let built = data
            let config = try await buildConfig(mode: mode)
            try await engine.install(config: config)
            configApplied(config, from: built)
            data.mode = mode
            data.lastActiveMode = mode
            data.pause = nil
            data.setupCompleted = true
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            await refresh()
            return error.localizedDescription
        }
        await refresh()
        await measureHealth()
        return nil
    }

    func uninstall() {
        alert = AppAlert(title: L("Remove Bubble Zip?"),
                         message: L("The wall and the service are removed and the internet becomes direct. All apps and sites will see your real IP address. Your connections and rules stay on this Mac."),
                         confirmTitle: L("Remove"), destructive: true) { [weak self] in
            Task {
                guard let self else { return }
                await self.run("uninstall") { try await self.engine.uninstall() }
                if !self.isSandbox, !SystemEngine.helperInstalledByPackage {
                    try? await SMAppService.daemon(plistName: KitPaths.helperPlistName).unregister()
                }
                self.restoreKitUpdater()
                self.data.mode = .off
                self.data.pause = nil
                await self.refresh()
                guard self.lastError == nil, !self.isSandbox else { return }
                self.alert = AppAlert(title: L("Bubble Zip is removed"),
                                      message: L("Your DNS and proxy settings are back as they were and the internet is direct. Move the app to the Trash too? Your connections stay in the Keychain."),
                                      confirmTitle: L("Move to Trash"), destructive: true) {
                    NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in NSApp.terminate(nil) }
                }
            }
        }
    }

    // MARK: Updates

    /// Requests of the app itself wait for a working connection.
    func runDNSLeakTest() {
        guard mayUseNetwork else { explainOffline(); return }
        open(URL(string: "https://www.dnsleaktest.com/")!)
    }

    func explainOffline() {
        alert = AppAlert(title: L("Turn protection on first"),
                         message: L("Bubble Zip goes online only through your proxy or VPN, so your real address is not shown. Choose a mode on Home or end the pause, then try again."))
    }

    func checkForUpdates(userInitiated: Bool) async {
        guard linksActive else {
            if userInitiated { showLinksPlaceholder(L("Checking for updates")) }
            return
        }
        guard mayUseNetwork else {
            if userInitiated { explainOffline() }
            return
        }
        busy.insert("update")
        defer { busy.remove("update") }
        do {
            let r = try await engine.checkForUpdate(currentVersion: appVersion)
            data.settings.lastUpdateCheck = Date()
            release = r
            if let r {
                if userInitiated || data.settings.skippedVersion != r.version {
                    // The window may be closed, so say it in a notification too, once.
                    if !userInitiated && announcedVersion != r.version {
                        announcedVersion = r.version
                        notifier?.updateAvailable(version: r.version)
                    }
                    showUpdateSheet = true
                }
            } else if userInitiated {
                alert = AppAlert(title: L("Bubble Zip is up to date"), message: L("You have the latest version, \(appVersion)."))
            }
        } catch {
            if userInitiated { alert = AppAlert(title: L("Couldn’t check for updates"), message: error.localizedDescription) }
        }
    }

    func skipRelease() {
        data.settings.skippedVersion = release?.version
        showUpdateSheet = false
    }

    /// Says once after an update that the new version runs, and what is new in it.
    func announceUpdate() {
        guard !isSandbox else { return }
        let last = data.settings.lastRunVersion
        guard last != appVersion else { return }
        data.settings.lastRunVersion = appVersion
        guard UpdateChecker.wasUpdated(from: last, to: appVersion, setupCompleted: data.setupCompleted) else { return }
        let text = Bundle.main.url(forResource: "release-notes", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        notifier?.updated(version: appVersion, notes: UpdateChecker.notes(ofInstalled: appVersion, from: text ?? ""))
    }

    /// Only by the button: nothing is ever installed on its own.
    func installUpdate() async {
        guard let release, updateProgress == nil else { return }
        if isSandbox {
            updateProgress = L("Downloading…")
            try? await Task.sleep(for: .seconds(1))
            updateProgress = L("Installing…")
            try? await Task.sleep(for: .seconds(1))
            updateProgress = nil
            showUpdateSheet = false
            alert = AppAlert(title: L("Sandbox"), message: L("Bubble Zip \(release.version) would be installed now and the app restarted. Your connections, rules and settings are kept."))
            return
        }
        defer { updateProgress = nil }
        do {
            updateProgress = L("Downloading…")
            try await Updater.install(release, engine: engine as? SystemEngine, current: appVersion, progress: { [weak self] s in Task { @MainActor in self?.updateProgress = s } })
        } catch {
            alert = AppAlert(title: L("The update failed"), message: error.localizedDescription)
        }
    }
}

// MARK: - Sandbox scenarios

extension AppModel {
    static func apply(scenario: String, to engine: SandboxEngine, data: inout AppData, secrets: SecretStore) {
        var world = SandboxWorld.demo
        world.running = true
        world.wallLoaded = true
        world.latestVersion = nil
        data = (try? SampleData.make(secrets: secrets)) ?? AppData()
        switch scenario {
        case "proxy": data.mode = .proxy; data.lastActiveMode = .proxy
        case "vpn": data.mode = .vpn; data.lastActiveMode = .vpn
        case "error": world.latency["185.143.0.12"] = -1
        case "vpn-error":
            data.mode = .vpn
            for k in ["Netherlands 2", "Netherlands 1", "Germany 1", "Finland 1"] { world.latency[k] = -1 }
        case "paused":
            data.pause = .until(Date().addingTimeInterval(30 * 60))
            world.running = false; world.wallLoaded = false
        case "off":
            data.mode = .off
            world.running = false; world.wallLoaded = false
        case "leak-reset": world.anchorInPFConf = false
        case "dns-reset": world.systemDNS = ["192.168.1.1"]
        case "other-vpn": world.otherVPN = "Another VPN is active (utun5)"
        case "update": world.latestVersion = "9.0"; world.latestNotes = SandboxWorld.demo.latestNotes
        case "service-stopped": world.running = false
        case "wall-down": world.wallLoaded = false
        case "not-installed":
            world.installed = false; world.running = false; world.wallLoaded = false
        case "cleanest":
            if let i = data.subscriptions.firstIndex(where: { $0.id == data.activeVPNID }) { data.subscriptions[i].prefersCleanestStored = true }
        case "ip-flagged": world.proxyIPFlagged = true
        case "conflicts":
            data = AppModel.newUserData()
            world.installed = false; world.running = false; world.wallLoaded = false
            world.systemDNS = ["192.168.1.1"]
            world.kitInstalled = true
            world.foreignSingBox = true
            world.connectedSystemVPN = "Work VPN"
            world.runningVPNApp = "Hiddify"
            world.systemProxy = "HTTP 127.0.0.1:7890, SOCKS 127.0.0.1:7891"
            world.networkFilter = "Little Snitch Network Extension"
            world.tailscale = true
        case "fresh":
            data = AppModel.newUserData()
            world.installed = false; world.running = false; world.wallLoaded = false
            world.systemDNS = ["192.168.1.1"]
        default: break
        }
        if scenario != "update" { world.latestVersion = nil }
        if scenario == "update" || scenario == "demo" { world.latestVersion = "9.0" }
        if scenario == "demo" { data.settings.lastUpdateCheck = Date() }
        engine.save(world)
    }
}
