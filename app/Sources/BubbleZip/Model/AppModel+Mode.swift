import BubbleZipCore
import Foundation

/// Off, Mixed, Proxy, VPN and the pause.
extension AppModel {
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
}
