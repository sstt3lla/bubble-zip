import BubbleZipCore
import Foundation

/// What is checked while the app runs: connections, notifications, scheduled updates.
extension AppModel {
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

    func evaluateNotifications() {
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
}
