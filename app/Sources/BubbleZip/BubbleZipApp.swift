import AppKit
import SwiftUI
import BubbleZipCore

@main
struct BubbleZipApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    // Reading the language makes the scene follow the switch.
    private var menuTitle: String { _ = delegate.model.language; return L("Check for Updates…") }
    private var setupTitle: String { _ = delegate.model.language; return L("Setup Assistant") }

    var body: some Scene {
        Window("Bubble Zip", id: "main") {
            RootView()
                .id(delegate.model.language)
                .environment(\.locale, delegate.model.language.locale)
                .environment(delegate.model)
                .modifier(WindowOpenerAttach())
                .onAppear { delegate.mainWindowAppeared() }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultSize(width: Theme.Size.windowWidth, height: Theme.Size.windowHeight)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button(menuTitle) { Task { await delegate.model.checkForUpdates(userInitiated: true) } }
            }
        }

        Window(setupTitle, id: "setup") {
            SetupAssistantView()
                .id(delegate.model.language)
                .environment(\.locale, delegate.model.language.locale)
                .environment(delegate.model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var statusMenu: StatusMenuController?
    private var notifier: Notifier?
    private var launchedAtLogin = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let a = model.options.appearance {
            NSApp.appearance = NSAppearance(named: a == "dark" ? .darkAqua : .aqua)
        } else {
            model.theme.apply()
        }
        let sandbox = model.engine as? SandboxEngine
        notifier = Notifier(model: model, sandboxLog: sandbox.map { e in { line in e.mutate { $0.actions.append("[sandbox] \(line)") } } })
        model.notifier = notifier
        model.openMainWindow = { [weak self] in self?.showWindow("main") }
        model.openSetupWindow = { [weak self] in self?.showWindow("setup") }
        statusMenu = StatusMenuController(model: model)
        model.start()

        launchedAtLogin = NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: keyAEPropData)?
            .enumCodeValue == keyAELaunchedAsLogInItem
        if model.options.openSetup || (!model.data.setupCompleted && !model.isSandbox) {
            showWindow("setup")
        }
        if model.options.sheet == "update" {
            Task { await model.checkForUpdates(userInitiated: true) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.agentServer?.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWindow("main") }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // A menu bar app keeps running; without the menu bar icon it quits with its window.
        !model.data.settings.showInMenuBar
    }

    /// SwiftUI's openWindow is only available inside views; a tiny hidden
    /// helper window is not needed: NSApp windows are matched by identifier.
    func showWindow(_ id: String) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue == id || $0.identifier?.rawValue.hasPrefix(id + "-") == true }) {
            w.makeKeyAndOrderFront(nil)
            return
        }
        WindowOpener.shared.open(id)
    }

    func mainWindowAppeared() {
        if model.isSandbox && model.options.scenario != nil {
            NSApp.activate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.makeKeyAndOrderFront(nil)
            }
        }
        if launchedAtLogin {
            // At login only the menu bar icon appears.
            launchedAtLogin = false
            NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.orderOut(nil)
            NSApp.setActivationPolicy(.accessory)
            return
        }
        if !model.options.thenMode.isEmpty, let sandbox = model.engine as? SandboxEngine {
            let steps = model.options.thenMode
            Task { @MainActor [model] in
                for step in steps {
                    try? await Task.sleep(for: .seconds(2.5))
                    switch step {
                    case "pause": await model.pause(.minutes15)
                    case "toggle-pause": await model.togglePause()
                    case "burst":
                        // Rapid taps: proxy, vpn, mixed, vpn within 0.3 s; only the last should apply.
                        for m in [RoutingMode.proxy, .vpn, .mixed, .vpn] {
                            model.requestMode(m)
                            try? await Task.sleep(for: .milliseconds(70))
                        }
                    case "install": await model.installService()
                    case "fail-install":
                        sandbox.mutate { $0.failInstall = true }
                        await model.installService()
                    case "resume": await model.resume()
                    case "error":
                        sandbox.mutate { $0.latency["185.143.0.12"] = -1 }
                        await model.measureHealth()
                    case "heal":
                        sandbox.mutate { $0.latency["185.143.0.12"] = 46 }
                        await model.measureHealth()
                    default:
                        if let m = RoutingMode(rawValue: step) { model.requestMode(m) }
                    }
                }
            }
        }
        if model.options.openMenu {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.statusMenu?.openMenu() }
        }
        guard let file = model.options.windowInfoFile else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let nums = NSApp.windows.filter { $0.isVisible }.map { "\($0.identifier?.rawValue ?? "?") \($0.windowNumber)" }
            try? nums.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        // Pictures of the sandbox's own windows, drawn by the app itself: no
        // screen recording permission, and nothing else on the screen gets in.
        guard model.options.sandbox, model.options.captureWindows else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            for (i, w) in NSApp.windows.filter({ $0.isVisible && $0.frame.width > 300 }).enumerated() {
                guard let view = w.contentView?.superview ?? w.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file.path + "-\(i).png"))
            }
        }
    }
}

/// Bridges `openWindow` to AppKit code (menu bar, notifications).
@MainActor
final class WindowOpener {
    static let shared = WindowOpener()
    var openWindow: OpenWindowAction?
    private var pending: [String] = []

    func open(_ id: String) {
        if let openWindow { openWindow(id: id) } else { pending.append(id) }
    }

    func attach(_ action: OpenWindowAction) {
        openWindow = action
        for id in pending { action(id: id) }
        pending.removeAll()
    }
}

struct WindowOpenerAttach: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onAppear { WindowOpener.shared.attach(openWindow) }
    }
}
