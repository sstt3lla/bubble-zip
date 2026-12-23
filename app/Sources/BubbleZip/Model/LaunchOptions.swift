import BubbleZipCore
import Foundation
import CoreGraphics

/// Command-line switches. `--sandbox` runs the app against a simulated Mac in
/// its own data folder; nothing on the real system is read or changed.
struct LaunchOptions {
    var sandbox = false
    var sandboxDirectory: URL?
    /// demo, proxy, vpn, error, paused, off, fresh, leak-reset, wall-down, dns-reset, other-vpn, update, not-installed
    var scenario: String?
    var tab: AppTab?
    var sheet: String?
    var ruleSet: String?
    var openSetup = false
    var setupStep: Int?
    var windowInfoFile: URL?
    var captureWindows = false
    var appearance: String?
    var windowHeight: CGFloat?
    var openMenu = false
    /// Sandbox: repeats one small act of the mascot (blink, double-blink, glance, breath, hop, doze).
    var mascotIdle: String?
    /// Sandbox: links are shown at once, to compare the screen with a screenshot.
    var reveal = false
    var revealCaptured = false
    /// Sandbox demo: switch to this mode (or "pause", "error", "heal") a few seconds after launch.
    var thenMode: [String] = []

    static func parse(_ args: [String] = CommandLine.arguments, env: [String: String] = ProcessInfo.processInfo.environment) -> LaunchOptions {
        var o = LaunchOptions()
        o.sandbox = env["BZ_SANDBOX"] == "1"
        var it = args.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--sandbox": o.sandbox = true
            case "--sandbox-dir": o.sandboxDirectory = it.next().map { URL(fileURLWithPath: $0) }; o.sandbox = true
            case "--scenario": o.scenario = it.next(); o.sandbox = true
            case "--tab": o.tab = it.next().flatMap(AppTab.init(rawValue:))
            case "--sheet": o.sheet = it.next()
            case "--rule-set": o.ruleSet = it.next()
            case "--setup": o.openSetup = true; o.setupStep = it.next().flatMap(Int.init)
            case "--window-info": o.windowInfoFile = it.next().map { URL(fileURLWithPath: $0) }
            case "--capture": o.captureWindows = true
            case "--appearance": o.appearance = it.next()
            case "--window-height": o.windowHeight = it.next().flatMap(Double.init).map { CGFloat($0) }
            case "--reveal": o.reveal = true
            case "--reveal-captured": o.reveal = true; o.revealCaptured = true
            case "--mascot-idle": o.mascotIdle = it.next()
            case "--open-menu": o.openMenu = true
            case "--then": if let v = it.next() { o.thenMode.append(v) }
            default: break
            }
        }
        return o
    }

    static let current = LaunchOptions.parse()
}

enum AppTab: String, CaseIterable, Identifiable {
    case home, connections, rules, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: L("Home")
        case .connections: L("Connections")
        case .rules: L("Rules")
        case .settings: L("Settings")
        }
    }

    var icon: String {
        switch self {
        case .home: "filled/home"
        case .connections: "filled/server"
        case .rules: "outline/arrows-split-2"
        case .settings: "filled/settings"
        }
    }
}
