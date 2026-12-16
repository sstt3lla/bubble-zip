import Foundation
import BubbleZipCore

/// IP score of the active proxy and VPN server (the ip-passport skill).
///
/// When: the exit address is read every 30 minutes (one request through the
/// connection); the full passport runs when that address changes, when the
/// active connection or server changes, and otherwise at most once a day.
/// Only while protection runs, because the lookups go through the connection
/// itself. Only a hash and a masked form of the address are kept.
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

    /// The server the active VPN uses right now (pinned or the fastest).
    var activeVPNServerID: String? {
        guard let vpn = data.activeVPN else { return nil }
        if case .server(let s) = vpn.selection { return s }
        return currentVPNServer ?? vpn.supportedServers.first?.id
    }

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

    var canMeasureIPScore: Bool { snapshot.serviceRunning && data.pause == nil && data.mode != .off }

    /// The periodic pass (and the one after a connection change).
    func refreshIPScores(force: Bool = false) async {
        guard canMeasureIPScore else { return }
        for target in [proxyScoreTarget, vpnScoreTarget].compactMap({ $0 }) {
            await checkIPScore(target, force: force)
        }
    }

    func checkIPScore(_ target: ScoreTarget, force: Bool = true) async {
        guard canMeasureIPScore, !scoring.contains(target.key) else { return }
        scoring.insert(target.key)
        defer { scoring.remove(target.key) }
        let route = target.route
        // 1. The exit address, through the connection.
        guard let selfAnswer = try? await engine.probe(IPPassport.selfLookup, via: route),
              let ip = IPPassport.exitIP(from: selfAnswer) else { return }
        let old = ipScores[target.key]
        if !force, let old, old.ipHash == IPPassport.hash(ip), old.isFresh { return }

        // 2. The other lookups, through the same connection.
        var answers: [IPPassport.Source: Data] = [:]
        var failures: [IPPassport.Source: String] = [:]
        await withTaskGroup(of: (IPPassport.Source, Result<Data, Error>).self) { group in
            for source in IPPassport.Source.allCases {
                group.addTask { [engine] in
                    do { return (source, .success(try await engine.probe(source.url(ip), via: route))) }
                    catch { return (source, .failure(error)) }
                }
            }
            for await (source, result) in group {
                switch result {
                case .success(let d): answers[source] = d
                case .failure(let e): failures[source] = e.localizedDescription
                }
            }
        }
        var report = IPPassport.evaluate(ip: ip, answers: answers, failures: failures, expectHosting: route == .vpn)
        // A warning the user hid stays hidden for the same address.
        if let old, old.ipHash == report.ipHash { report.warningDismissed = old.warningDismissed }
        ipScores[target.key] = report
        saveIPScores()
        if report.level == .flagged, old?.level != .flagged || old?.ipHash != report.ipHash, !report.warningDismissed {
            notifier?.ipFlagged(name: scoreName(target), score: report.score)
        }
    }

    func scoreName(_ t: ScoreTarget) -> String {
        switch t {
        case .proxy(let id): return data.proxies.first { $0.id == id }?.name ?? "Proxy"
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
                             title: "\(scoreName(t)): the address looks flagged\(r.score.map { " (score \($0))" } ?? "")",
                             message: r.notes.first ?? r.summary,
                             actionTitle: "Details", action: .showConnections))
        }
        return out
    }
}
