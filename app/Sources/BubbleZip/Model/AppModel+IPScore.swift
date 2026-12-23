import Foundation
import BubbleZipCore

/// IP score of every proxy and of the VPN server in use (the ip-passport skill).
///
/// When: at once after a connection is added or edited; again when the result
/// is a day old; for the connection in use the exit address is also re-read
/// every 30 minutes and the passport redone if it changed. A failed check is
/// repeated after 20 s, 1 min and 5 min. Checks run one at a time, the ones the
/// user asked for first.
///
/// The proxy in use is measured through the running service. A server of the active
/// VPN always goes through the check port, also when it is the one in use: there it is
/// held in place, while “Auto” may move the traffic to another server at any moment.
/// Everything else is measured through a short-lived sing-box of its own. So the lookups
/// always leave through the connection being judged. Connections with the same exit
/// address share one result. Only a hash and a masked form of the address are kept.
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
        let saved = (try? dec.decode([String: IPPassport.Report].self, from: d)) ?? [:]
        ipScores = Dictionary(uniqueKeysWithValues: saved.map { key, report in
            (key, IPPassport.rescored(report, expectHosting: key.hasPrefix("vpn:")))
        })
        // The same address was measured more than once: the newest result is right for all.
        for key in Array(ipScores.keys) { shareIPScore(key) }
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

    /// The connection carries traffic now, so its exit address is watched.
    private func isLive(_ t: ScoreTarget) -> Bool {
        guard canMeasureIPScore else { return false }
        switch t {
        case .proxy(let id): return id == data.activeProxyID && proxyIsInConfig
        case .vpn: return t == vpnScoreTarget
        }
    }

    private enum Way: Equatable { case live, server(String), offline }

    /// How to reach the connection, or nil and `whyNot` says the reason.
    private func way(_ t: ScoreTarget) -> Way? {
        if case .proxy = t, isLive(t) { return .live }
        // A pause closes what goes through the proxy; the VPN keeps working.
        if case .vpn(let id, let server) = t, snapshot.serviceRunning, data.mode != .off, !configPending,
           let vpn = data.activeVPN, vpn.id == id, vpn.supportedServers.contains(where: { $0.id == server }) { return .server(server) }
        guard data.pause == nil, snapshot.singBoxAvailable else { return nil }
        let known = switch t {
        case .proxy(let id): data.proxies.contains { $0.id == id && $0.isEnabled }
        case .vpn(let id, let server): data.subscriptions.contains { $0.id == id && $0.supportedServers.contains { $0.id == server } }
        }
        return known ? .offline : nil
    }

    private func whyNot(_ t: ScoreTarget) -> String {
        if data.pause != nil { return L("Protection is paused, so this connection cannot be checked. Resume it and try again.") }
        if !snapshot.singBoxAvailable { return EngineError.singBoxMissing.localizedDescription }
        return L("This connection is turned off. Turn it on and try again.")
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
        guard let report = ipScores[t.key], report.isFresh, report.score != nil else { return true }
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

    /// `force`: the user asked, so the whole passport is redone. It always ends with
    /// a result or a reason in `scoreErrors`, never with nothing.
    func checkIPScore(_ target: ScoreTarget, force: Bool = true, after delay: Double = 0) async {
        let key = target.key
        if force {
            // Loaders in the passport from the click on.
            scoreForced.insert(key)
            if scoreAnswered[key] == nil { scoreAnswered[key] = [:] }
        }
        // The check already waiting or running takes the wish over.
        guard scoring.insert(key).inserted else { return }
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
        await takeScoreTurn(key)
        await runIPScore(target)
        // Pressed while the background check was already past the point of looking.
        while scoreForced.contains(key) { await runIPScore(target) }
        scoring.remove(key)
        scoreAnswered[key] = nil
        endScoreTurn()
    }

    private func takeScoreTurn(_ key: String) async {
        guard scoreTurnTaken else { scoreTurnTaken = true; return }
        await withCheckedContinuation { scoreWaiting.append((key, $0)) }
    }

    /// Hands the turn over: first to what the user asked for.
    private func endScoreTurn() {
        guard !scoreWaiting.isEmpty else { scoreTurnTaken = false; return }
        let next = scoreWaiting.firstIndex { scoreForced.contains($0.key) } ?? 0
        scoreWaiting.remove(at: next).go.resume()
    }

    private func runIPScore(_ target: ScoreTarget) async {
        let key = target.key
        // A switch in the middle spoils a check; one the user asked for is done again.
        for attempt in 0..<3 {
            // While the service is restarting it would answer for the old connection.
            for _ in 0..<60 where transitioning || (snapshot.serviceRunning && configPending) { try? await Task.sleep(for: .milliseconds(300)) }
            let asked = scoreForced.contains(key)
            // Not asked for by the user: only while the protection works.
            guard asked || mayUseNetwork else { return }
            guard let way = way(target) else {
                if asked { scoreErrors[key] = whyNot(target) }
                scoreForced.remove(key)
                return
            }
            scoreErrors[key] = nil
            if await measure(target, way: way) { return }
            guard scoreForced.contains(key) else { return }
            if attempt == 2 {
                scoreForced.remove(key)
                scoreErrors[key] = L("The connection changed during the check. Try again in a moment.")
            }
        }
    }

    /// False when the connection changed on the way and the result was dropped.
    private func measure(_ target: ScoreTarget, way: Way) async -> Bool {
        do {
            switch way {
            case .live: break
            case .server(let id): try await engine.beginServerProbe(id)
            case .offline:
                let config = switch target {
                case .proxy(let id): try await buildConfig(mode: .proxy, test: true, proxy: id)
                case .vpn(let id, let server): try await buildConfig(mode: .vpn, test: true, vpn: (id, server))
                }
                try await engine.beginOfflineProbe(config: config)
            }
        } catch {
            scoreFailed(target.key, error.localizedDescription)
            return true
        }
        let done = await measureIPScore(target, way: way)
        if way == .offline { await engine.endOfflineProbe() }
        return done
    }

    private func scoreFailed(_ key: String, _ message: String) {
        scoreErrors[key] = message
        scoreForced.remove(key)
        let count = (scoreRetry[key]?.count ?? 0) + 1
        let wait: TimeInterval = [20, 60, 300].dropFirst(count - 1).first ?? IPPassport.exitCheckEvery
        scoreRetry[key] = (count, Date().addingTimeInterval(wait))
    }

    private func proxyNow(_ target: ScoreTarget) -> ProxyConnection? {
        if case .proxy(let id) = target { return data.proxies.first { $0.id == id } }
        return nil
    }

    private func measureIPScore(_ target: ScoreTarget, way: Way) async -> Bool {
        let key = target.key, route = target.route, before = proxyNow(target), name = scoreName(target)
        // The connection was edited or switched under the check: drop the result.
        func outdated() -> Bool {
            // An update of the server list can give the id to another server.
            if case .vpn = target, scoreName(target) != name { return true }
            return switch way {
            case .live: proxyNow(target) != before || !isLive(target)
            case .server: transitioning || self.way(target) != way
            case .offline: proxyNow(target) != before
            }
        }
        let probe: @Sendable (URL) async throws -> Data = { [engine] url in
            if case .server = way { return try await engine.probeServer(url) }
            return try await engine.probe(url, via: route)
        }

        // 1. The exit address, through the connection.
        var ip: String?, problem: Error?
        for url in IPPassport.selfLookups where ip == nil {
            do { ip = IPPassport.exitIP(from: try await probe(url)) } catch { problem = problem ?? error }
            if outdated() { return false }
        }
        guard let ip else {
            scoreFailed(key, problem.map { L("No answer through this connection (\($0.localizedDescription)). Check that the proxy or VPN works.") }
                ?? L("The connection answered, but the exit address could not be read."))
            return true
        }
        scoreExitChecked[key] = Date()
        // What is known about this address, whichever connection it was found through.
        let hash = IPPassport.hash(ip), old = ipScores[key]
        let known = ipScores.filter { $0.value.ipHash == hash && $0.key.hasPrefix(key.prefix(4)) }.values.max { $0.date < $1.date }
        let force = scoreForced.remove(key) != nil
        var sources = IPPassport.Source.allCases
        if !force, let known, known.isFresh, known.score != nil {
            var same = known
            same.confirmed = Date()
            ipScores[key] = same
            shareIPScore(key)
            // Only what did not answer before is asked again, a few times.
            sources = known.missingKeySources
            let tries = scoreRetry[key]?.count ?? 0
            guard !sources.isEmpty, tries > 0, tries <= 3 else {
                planCompletion(key, tries: tries)
                saveIPScores()
                return true
            }
        }

        // 2. The other lookups, through the same connection, shown as they come in.
        let whole = sources.count == IPPassport.Source.allCases.count
        if whole { scoreAnswered[key] = [:] }
        async let sites = whole ? checkSites(probe) : []
        var answers: [IPPassport.Source: Data] = [:]
        var failures: [IPPassport.Source: String] = [:]
        await withTaskGroup(of: (IPPassport.Source, Result<Data, Error>).self) { group in
            for source in sources {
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
                let partial = IPPassport.evaluate(ip: ip, answers: answers, failures: failures, previous: known, expectHosting: route == .vpn)
                scoreAnswered[key]?[source] = partial.rows.first { $0.source == source }
            }
        }
        guard !outdated() else {
            if force { scoreForced.insert(key) }
            return false
        }
        var report = IPPassport.evaluate(ip: ip, answers: answers, failures: failures, previous: known, expectHosting: route == .vpn)
        // Filling the gaps does not make the other answers newer.
        if !whole, let known { report.date = known.date }
        // A warning the user hid stays hidden for the same address.
        if let known { report.warningDismissed = known.warningDismissed; report.sites = known.sites }
        ipScores[key] = report
        planCompletion(key, tries: scoreRetry[key]?.count ?? 0)
        shareIPScore(key)
        // The score is ready: the sites below do not hold it up.
        scoreAnswered[key] = nil
        saveIPScores()
        let inUse = target == proxyScoreTarget || target == vpnScoreTarget
        if inUse, report.level == .flagged, old?.level != .flagged || old?.ipHash != report.ipHash, !report.warningDismissed {
            notifier?.ipFlagged(name: scoreName(target), score: report.score)
        }
        if whole {
            let opened = await sites
            guard !outdated(), ipScores[key]?.ipHash == hash else { return true }
            ipScores[key]?.sites = opened
            shareIPScore(key)
            saveIPScores()
        }
        return true
    }

    /// One address has one score, whichever subscription or server leads to it. A proxy and a
    /// VPN server do not share: a data centre is normal for a VPN and costs a proxy points.
    private func shareIPScore(_ key: String) {
        guard let report = ipScores[key] else { return }
        for (other, theirs) in ipScores where other != key && other.prefix(4) == key.prefix(4)
            && theirs.ipHash == report.ipHash && theirs.date <= report.date { ipScores[other] = report }
    }

    /// Services that kept silent are asked again after 5 min, 30 min and 2 h.
    private func planCompletion(_ key: String, tries: Int) {
        guard let report = ipScores[key], !report.missingKeySources.isEmpty, tries < 3 || report.score == nil else {
            scoreRetry[key] = nil
            return
        }
        scoreRetry[key] = (min(tries + 1, 3), Date().addingTimeInterval([300, 1800, 7200][min(tries, 2)]))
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
