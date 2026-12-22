import Foundation
import BubbleZipCore

/// IP score of every proxy and of the VPN server in use (the ip-passport skill).
///
/// When: at once after a connection is added or edited; again when the result
/// is a day old; for the connection in use the exit address is also re-read
/// every 30 minutes and the passport redone if it changed. A failed check is
/// repeated after 20 s, 1 min and 5 min. Checks run one at a time.
///
/// The connection in use is measured through the running service, another server
/// of the active VPN through its check port, any other connection through a
/// short-lived sing-box of its own, so the lookups always leave through the
/// connection being judged. With “Auto (cleanest)” every server the choice may
/// use is measured. Only a hash and a masked form of the
/// address are kept.
extension AppModel {
    enum ScoreTarget: Hashable {
        case proxy(UUID)
        case vpn(UUID, server: String)

        var key: String {
            switch self {
            case .proxy(let id): "proxy:\(id.uuidString)"
            case .vpn(let id, let server): "vpn:\(id.uuidString):\(server)"
            }
        }
        var route: RouteTarget { if case .proxy = self { return .proxy }; return .vpn }
    }

    var ipScoresURL: URL { store.directory.appendingPathComponent("ip-scores.json") }

    func loadIPScores() {
        guard let d = try? Data(contentsOf: ipScoresURL) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .deferredToDate
        ipScores = (try? dec.decode([String: IPPassport.Report].self, from: d)) ?? [:]
    }

    func saveIPScores() {
        guard let d = try? JSONEncoder().encode(ipScores) else { return }
        try? d.write(to: ipScoresURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ipScoresURL.path)
    }

    /// The server the active VPN uses right now: pinned, the cleanest or the fastest.
    var chosenVPNServerID: String? {
        guard let vpn = data.activeVPN else { return nil }
        if case .server(let s) = vpn.selection { return s }
        return (vpn.choosesCleanest ? cleanestServerID : nil) ?? currentVPNServer
    }
    var activeVPNServerID: String? { chosenVPNServerID ?? data.activeVPN?.automaticServers.first?.id }

    var proxyScoreTarget: ScoreTarget? { data.activeProxy.map { .proxy($0.id) } }
    var vpnScoreTarget: ScoreTarget? {
        guard let v = data.activeVPN, let s = activeVPNServerID else { return nil }
        return .vpn(v.id, server: s)
    }

    func ipScore(proxy id: UUID) -> IPPassport.Report? { ipScores[ScoreTarget.proxy(id).key] }
    func ipScore(subscription: VPNSubscription, server: String? = nil) -> IPPassport.Report? {
        let s = server ?? (subscription.id == data.activeVPNID ? activeVPNServerID : nil)
        guard let s else { return nil }
        return ipScores[ScoreTarget.vpn(subscription.id, server: s).key]
    }

    /// Protection is on: the lookups of the connection in use go through the running service.
    var canMeasureIPScore: Bool { snapshot.serviceRunning && data.pause == nil && data.mode != .off }

    /// The running service carries the probe of this connection.
    private func isLive(_ t: ScoreTarget) -> Bool {
        guard canMeasureIPScore else { return false }
        switch t {
        case .proxy(let id): return id == data.activeProxyID && proxyIsInConfig
        case .vpn: return t == vpnScoreTarget
        }
    }

    private enum Way: Equatable { case live, server(String), offline }

    /// A check can run now, one way or the other.
    func canCheckIPScore(_ t: ScoreTarget) -> Bool { way(t) != nil }

    /// Another proxy can always be checked on the side, another VPN server only
    /// inside the active VPN and through the running service.
    private func way(_ t: ScoreTarget) -> Way? {
        if isLive(t) { return .live }
        if canMeasureIPScore, case .vpn(let id, let server) = t, let vpn = data.activeVPN, vpn.id == id,
           vpn.supportedServers.contains(where: { $0.id == server }) { return .server(server) }
        // A pause closes what goes through the proxy, checks included.
        guard data.pause == nil, snapshot.singBoxAvailable else { return nil }
        let offline = switch t {
        case .proxy(let id): data.proxies.contains { $0.id == id && $0.isEnabled }
        case .vpn: t == vpnScoreTarget && !snapshot.serviceRunning
        }
        return offline ? .offline : nil
    }

    private var scoreTargets: [ScoreTarget] {
        // The connections in use first.
        let proxies = data.proxies.filter(\.isEnabled).sorted { a, _ in a.id == data.activeProxyID }
        let inUse = proxies.map { ScoreTarget.proxy($0.id) } + [vpnScoreTarget].compactMap { $0 }
        guard let vpn = data.activeVPN, vpn.choosesCleanest else { return inUse }
        // A server that does not answer would only hold up the others.
        return inUse + vpn.automaticServers.filter { !isServerDown($0.id) }.map { .vpn(vpn.id, server: $0.id) }
            .filter { $0 != vpnScoreTarget }
    }

    private func isDue(_ t: ScoreTarget) -> Bool {
        if let retry = scoreRetry[t.key] { return Date() >= retry.at }
        guard let report = ipScores[t.key], report.isFresh else { return true }
        guard isLive(t) else { return false }
        return Date().timeIntervalSince(scoreExitChecked[t.key] ?? .distantPast) >= IPPassport.exitCheckEvery
    }

    /// The background pass: whatever is due, one after another.
    /// Only behind a running protection: on its own the app never goes out directly.
    func refreshIPScores() async {
        guard mayUseNetwork else { return }
        for target in scoreTargets where isDue(target) && scoreTargets.contains(target) { await checkIPScore(target, force: false) }
    }

    /// A new or edited proxy: its old result goes, ping and score are measured at once.
    func connectionEdited(proxy id: UUID) {
        let key = ScoreTarget.proxy(id).key
        ipScores[key] = nil
        scoreErrors[key] = nil
        scoreRetry[key] = nil
        latency[id.uuidString] = nil
        saveIPScores()
        Task { [weak self] in await self?.testProxy(id, quiet: true) }
        // The delay lets the service take the new settings first.
        Task { [weak self] in await self?.checkIPScore(.proxy(id), force: false, after: 1.5) }
    }

    /// `force`: the user asked, so the whole passport is redone.
    func checkIPScore(_ target: ScoreTarget, force: Bool = true, after delay: Double = 0) async {
        let key = target.key
        guard canCheckIPScore(target), !scoring.contains(key) else { return }
        scoring.insert(key)
        // Loaders in the passport from the click on.
        if force { scoreAnswered[key] = [:] }
        let previous = scoreChain
        let task = Task { [weak self] in
            await previous?.value
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            await self?.runIPScore(target, force: force)
            self?.scoring.remove(key)
            self?.scoreAnswered[key] = nil
        }
        scoreChain = task
        await task.value
    }

    private func runIPScore(_ target: ScoreTarget, force: Bool) async {
        // While the service is restarting it would answer for the old connection.
        for _ in 0..<60 where transitioning { try? await Task.sleep(for: .milliseconds(300)) }
        // Not asked for by the user: only while the protection works.
        guard force || mayUseNetwork, let way = way(target) else { return }
        let key = target.key
        scoreErrors[key] = nil
        if case .server(let id) = way {
            do { try await engine.beginServerProbe(id) } catch {
                scoreFailed(key, error.localizedDescription)
                return
            }
        }
        if way == .offline {
            do {
                var other: UUID?
                if case .proxy(let id) = target { other = id }
                let config = try await buildConfig(mode: other == nil ? .vpn : .proxy, test: true, proxy: other)
                try await engine.beginOfflineProbe(config: config)
            } catch {
                scoreFailed(key, error.localizedDescription)
                return
            }
        }
        await measureIPScore(target, way: way, force: force)
        if way == .offline { await engine.endOfflineProbe() }
    }

    private func scoreFailed(_ key: String, _ message: String) {
        scoreErrors[key] = message
        let count = (scoreRetry[key]?.count ?? 0) + 1
        let wait: TimeInterval = [20, 60, 300].dropFirst(count - 1).first ?? IPPassport.exitCheckEvery
        scoreRetry[key] = (count, Date().addingTimeInterval(wait))
    }

    private func proxyNow(_ target: ScoreTarget) -> ProxyConnection? {
        if case .proxy(let id) = target { return data.proxies.first { $0.id == id } }
        return nil
    }

    private func measureIPScore(_ target: ScoreTarget, way: Way, force: Bool) async {
        let key = target.key, route = target.route, before = proxyNow(target), name = scoreName(target)
        // The connection was edited or switched under the check: drop the result.
        func outdated() -> Bool {
            // An update of the server list can give the id to another server.
            if case .vpn = target, scoreName(target) != name { return true }
            return switch way {
            case .live: proxyNow(target) != before || !isLive(target)
            case .server: transitioning || self.way(target) == nil
            case .offline: proxyNow(target) != before
            }
        }
        let probe: @Sendable (URL) async throws -> Data = { [engine] url in
            if case .server = way { return try await engine.probeServer(url) }
            return try await engine.probe(url, via: route)
        }

        // 1. The exit address, through the connection.
        let selfAnswer: Data
        do { selfAnswer = try await probe(IPPassport.selfLookup) }
        catch {
            if !outdated() { scoreFailed(key, L("No answer through this connection (\(error.localizedDescription)). Check that the proxy or VPN works.")) }
            return
        }
        guard !outdated() else { return }
        guard let ip = IPPassport.exitIP(from: selfAnswer) else {
            scoreFailed(key, L("The connection answered, but the exit address could not be read."))
            return
        }
        scoreExitChecked[key] = Date()
        let old = ipScores[key]
        if !force, let old, old.ipHash == IPPassport.hash(ip), old.isFresh {
            scoreRetry[key] = nil
            ipScores[key]?.confirmed = Date()
            saveIPScores()
            return
        }

        // 2. The other lookups, through the same connection, shown as they come in.
        scoreAnswered[key] = [:]
        var answers: [IPPassport.Source: Data] = [:]
        var failures: [IPPassport.Source: String] = [:]
        await withTaskGroup(of: (IPPassport.Source, Result<Data, Error>).self) { group in
            for source in IPPassport.Source.allCases {
                group.addTask {
                    do { return (source, .success(try await probe(source.url(ip)))) }
                    catch { return (source, .failure(error)) }
                }
            }
            for await (source, result) in group {
                switch result {
                case .success(let d): answers[source] = d
                case .failure(let e): failures[source] = e.localizedDescription
                }
                let partial = IPPassport.evaluate(ip: ip, answers: answers, failures: failures, expectHosting: route == .vpn)
                scoreAnswered[key]?[source] = partial.rows.first { $0.source == source }
            }
        }
        guard !outdated() else { return }
        var report = IPPassport.evaluate(ip: ip, answers: answers, failures: failures, expectHosting: route == .vpn)
        report.sites = await checkSites(probe)
        // A warning the user hid stays hidden for the same address.
        if let old, old.ipHash == report.ipHash { report.warningDismissed = old.warningDismissed }
        scoreRetry[key] = nil
        ipScores[key] = report
        saveIPScores()
        let inUse = target == proxyScoreTarget || target == vpnScoreTarget
        if inUse, report.level == .flagged, old?.level != .flagged || old?.ipHash != report.ipHash, !report.warningDismissed {
            notifier?.ipFlagged(name: scoreName(target), score: report.score)
        }
    }

    /// Opens a few well-known sites through the connection. Any HTTP answer
    /// means the site is reachable; the score does not depend on it.
    private func checkSites(_ probe: @escaping @Sendable (URL) async throws -> Data) async -> [IPPassport.SiteCheck] {
        var out: [String: IPPassport.SiteCheck] = [:]
        await withTaskGroup(of: IPPassport.SiteCheck.self) { group in
            for site in IPPassport.sites {
                group.addTask {
                    let clock = ContinuousClock(), start = clock.now
                    func ms() -> Int { Int((clock.now - start) / .milliseconds(1)) }
                    do {
                        _ = try await probe(site.url)
                        return .init(name: site.name, ms: ms())
                    } catch LinkError.http(let code) {
                        return .init(name: site.name, ms: ms(), httpError: code)
                    } catch { return .init(name: site.name, ms: nil) }
                }
            }
            for await r in group { out[r.name] = r }
        }
        return IPPassport.sites.compactMap { out[$0.name] }
    }

    func scoreName(_ t: ScoreTarget) -> String {
        switch t {
        case .proxy(let id): return data.proxies.first { $0.id == id }?.name ?? L("The proxy")
        case .vpn(let id, let server):
            let s = data.subscriptions.first { $0.id == id }
            return [s?.name, s?.servers.first { $0.id == server }?.name].compactMap { $0 }.joined(separator: " · ")
        }
    }

    func dismissIPWarning(_ key: String) {
        ipScores[key]?.warningDismissed = true
        saveIPScores()
    }

    /// Home: a flagged address of a connection in use.
    var ipScoreIssues: [Issue] {
        var out: [Issue] = []
        for t in [proxyScoreTarget, vpnScoreTarget].compactMap({ $0 }) {
            guard let r = ipScores[t.key], r.level == .flagged, !r.warningDismissed else { continue }
            out.append(Issue(id: "ipscore-\(t.key)", severity: .warning,
                             title: L("\(scoreName(t)): bad address"),
                             message: r.findings.first.map { "\($0.title). \($0.meaning)" } ?? r.summary,
                             actionTitle: L("Details"), action: .showConnections, canDismiss: true))
        }
        return out
    }
}
