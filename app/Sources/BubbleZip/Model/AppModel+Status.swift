import BubbleZipCore
import Foundation

/// What the windows and the menu say about the protection.
extension AppModel {
    /// The wall stands and was not taken down for a pause: an update leaves it so.
    var protectionIsOn: Bool { snapshot.wallLoaded && data.mode != .off && data.pause == nil }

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
        case .connected(let m): m == .proxy ? .proxy : (m == .vpn ? .vpn : .split)
        case .connecting: data.mode == .proxy ? .proxy : (data.mode == .vpn ? .vpn : .split)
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
            case .dismissError: lastError = nil
            case .turnOff: confirmTurnOff()
            case .reviewCompatibility: showCompatibility = true
            case .showConnections: selectedTab = .connections
            case .none: break
            }
            await refresh()
        }
    }
}
