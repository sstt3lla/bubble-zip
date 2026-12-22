import AppKit
import SwiftUI
import BubbleZipCore

/// The menu bar extra: a plain macOS menu (PLAN.md §2). Built with AppKit so
/// the status row can carry a colored tag like the mockups; everything else
/// is standard NSMenu items with shortcuts and submenus.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private var item: NSStatusItem?
    private var observer: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
        super.init()
        syncVisibility()
        observer = Task { [weak self] in
            while !Task.isCancelled {
                self?.syncVisibility()
                self?.updateIcon()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Test hook (sandbox snapshots): pops the menu open.
    func openMenu() { item?.button?.performClick(nil) }

    private func syncVisibility() {
        let want = model.data.settings.showInMenuBar
        if want, item == nil {
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            i.menu = menu
            i.button?.setAccessibilityLabel("Bubble Zip")
            item = i
            updateIcon()
        } else if !want, let i = item {
            NSStatusBar.system.removeStatusItem(i)
            item = nil
        }
    }

    private func updateIcon() {
        guard let button = item?.button else { return }
        let style: MenuBarGlyph.Style = switch model.status {
        case .connected, .connecting: .filled
        case .paused: .paused
        case .noConnection: .alert
        case .off, .notInstalled: .outline
        }
        if button.image?.accessibilityDescription != style.rawValue {
            button.image = MenuBarGlyph.image(style)
        }
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = model.status
        menu.addItem(statusRow(status))

        switch status {
        case .paused(let p):
            let text: String = switch p {
            case .until(let d): L("Resumes automatically at \(AppModel.time(d))")
            case .untilRestart: L("Resumes after a restart")
            case .indefinite: L("Paused until you resume")
            }
            menu.addItem(disabled(text))
            menu.addItem(.separator())
            menu.addItem(action(L("Resume Protection"), key: "p") { Task { await self.model.resume() } })
        case .noConnection(let reason):
            menu.addItem(disabled(reason.replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: "."))))
            if let alt = model.alternative {
                menu.addItem(action(alt.title) { self.model.perform(alt.action) })
            }
            menu.addItem(.separator())
            menu.addItem(modeItem())
            if model.canPause { menu.addItem(pauseItem()) }
        case .off:
            menu.addItem(.separator())
            menu.addItem(action(L("Turn On Protection")) { Task { await self.model.turnOn() } })
        case .notInstalled:
            menu.addItem(.separator())
            menu.addItem(action(L("Set Up Bubble Zip…")) { self.model.openSetupWindow?() })
        case .connected, .connecting:
            menu.addItem(.separator())
            menu.addItem(modeItem())
            if model.canPause { menu.addItem(pauseItem()) }
        }

        menu.addItem(.separator())
        menu.addItem(action(L("Open Bubble Zip…"), key: ",") { self.model.openMainWindow?() })
        if case .connected = status {
            menu.addItem(action(L("Check for Updates…")) {
                self.model.openMainWindow?()
                Task { await self.model.checkForUpdates(userInitiated: true) }
            })
        }
        menu.addItem(.separator())
        menu.addItem(action(L("Quit Bubble Zip"), key: "q") { NSApp.terminate(nil) })
    }

    private func statusRow(_ status: ProtectionStatus) -> NSMenuItem {
        let item = NSMenuItem()
        let (title, color): (String, Color) = switch status {
        case .connected: (L("Connected"), Theme.green)
        case .connecting: (L("Connecting"), Theme.blue)
        case .paused: (L("Paused"), Theme.orange)
        case .noConnection: (L("Error"), Theme.red)
        case .off: (L("Not Connected"), Theme.gray)
        case .notInstalled: (L("Not Installed"), Theme.gray)
        }
        let host = NSHostingView(rootView:
            HStack {
                Text("Bubble Zip").font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer()
                StatusTag(title: title, color: color)
            }
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .frame(width: 248, height: 26)
        )
        host.frame = NSRect(x: 0, y: 0, width: 248, height: 26)
        item.view = host
        item.setAccessibilityLabel(L("Bubble Zip, \(title)"))
        return item
    }

    private func modeItem() -> NSMenuItem {
        let m = NSMenuItem(title: L("Mode: \(model.data.mode.title)"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for mode in RoutingMode.allCases where mode != .off {
            let i = action(mode.title) { self.model.requestMode(mode) }
            i.state = model.data.mode == mode && model.data.pause == nil ? .on : .off
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(action(L("Turn Protection Off…")) {
            self.model.openMainWindow?()
            self.model.confirmTurnOff()
        })
        m.submenu = sub
        return m
    }

    private func pauseItem() -> NSMenuItem {
        let m = NSMenuItem(title: L("Pause Protection"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        // The default length from Settings carries ⌘P.
        let preferred = model.data.settings.defaultPause
        func item(_ d: PauseDuration) -> NSMenuItem {
            action(d.menuTitle, key: d == preferred ? "p" : "") { Task { await self.model.pause(d) } }
        }
        for d in [PauseDuration.minutes15, .hour1, .untilRestart] { sub.addItem(item(d)) }
        sub.addItem(.separator())
        sub.addItem(item(.untilResume))
        m.submenu = sub
        return m
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    private func action(_ title: String, key: String = "", _ handler: @escaping () -> Void) -> NSMenuItem {
        let i = ClosureMenuItem(title: title, keyEquivalent: key, handler: handler)
        i.keyEquivalentModifierMask = key.isEmpty ? [] : .command
        return i
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}

/// The menu bar glyph (not Tabler; DESIGN.md §4.5): the bubble with its eye,
/// as a template image so macOS tints it for light and dark menu bars.
enum MenuBarGlyph {
    enum Style: String { case filled, outline, paused, alert }

    static func image(_ style: Style) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            let body = NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5))
            let eye = NSBezierPath(ovalIn: NSRect(x: 5, y: 9.2, width: 4.2, height: 4.2))
            NSColor.black.setFill()
            NSColor.black.setStroke()
            switch style {
            case .filled:
                body.append(eye.reversed)
                body.fill()
            case .outline:
                body.lineWidth = 1.5
                body.stroke()
                eye.fill()
            case .paused:
                body.append(eye.reversed)
                body.fill()
                // Two bars cut out at the bottom right.
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(rect: NSRect(x: 9.6, y: 3.8, width: 1.6, height: 4.6)).fill()
                NSBezierPath(rect: NSRect(x: 12.4, y: 3.8, width: 1.6, height: 4.6)).fill()
            case .alert:
                body.lineWidth = 1.5
                body.stroke()
                eye.fill()
                NSBezierPath(ovalIn: NSRect(x: 11, y: 3, width: 4, height: 4)).fill()
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = style.rawValue
        return img
    }
}
