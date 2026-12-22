import BubbleZipCore
import Foundation

/// Which VPN server the running sing-box uses.
extension AppModel {
    /// Keeps the running sing-box on the chosen server. Switched live, so a new choice
    /// restarts nothing. The cleanest server is never written to the config: after a
    /// restart sing-box begins with the fastest one and this puts the choice back.
    /// `now`: the user chose this moment, with the server list sing-box already runs. Only then
    /// open connections are closed, so that everything moves to the new address.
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
            _ = await use(target, of: vpn, closingOld: now)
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
        // Connections to a server that stopped answering would only hang.
        let closing = now || cleanestServerID.map(isServerDown) == true
        if await use(best ?? KitExporter.vpnFastestTag, of: vpn, closingOld: closing) { cleanestServerID = best }
    }

    /// False when sing-box did not switch or the user has chosen something else in the meantime.
    private func use(_ target: String, of vpn: VPNSubscription, closingOld: Bool) async -> Bool {
        guard let current = await engine.currentServer(group: KitExporter.vpnTag) else { return false }
        guard let now = data.activeVPN, now.id == vpn.id, now.selection == vpn.selection,
              now.choosesCleanest == vpn.choosesCleanest, now.servers == vpn.servers else { return false }
        if current == target { return true }
        do { try await engine.selectServer(target, group: KitExporter.vpnTag, closingOld: closingOld) } catch { return false }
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
}
