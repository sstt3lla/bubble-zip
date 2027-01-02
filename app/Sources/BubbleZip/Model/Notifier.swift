import AppKit
import BubbleZipCore
import Foundation
import UserNotifications

/// macOS notifications with actions (Flow · Notifications in Figma).
/// macOS draws them; the app sets title, body and buttons.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    weak var model: AppModel?
    private let center: UNUserNotificationCenter?

    enum Category {
        static let leak = "LEAK_RESET"
        static let update = "UPDATE"
        static let updated = "UPDATED"
        static let servers = "NEW_SERVERS"
        static func connection(_ alt: String?) -> String { alt == nil ? "CONNECTION" : "CONNECTION_ALT" }
    }

    /// In the sandbox notifications are only written to the sandbox log, so a
    /// test run never asks for permission or shows anything on the real Mac.
    private let sandboxLog: ((String) -> Void)?

    init(model: AppModel, sandboxLog: ((String) -> Void)? = nil) {
        self.model = model
        self.sandboxLog = sandboxLog
        // UNUserNotificationCenter needs a real app bundle.
        self.center = (sandboxLog == nil && Bundle.main.bundleIdentifier != nil) ? UNUserNotificationCenter.current() : nil
        super.init()
        center?.delegate = self
        registerCategories(alternative: nil)
        center?.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func registerCategories(alternative: String?) {
        let open = UNNotificationAction(identifier: "OPEN", title: L("Open"), options: [.foreground])
        let later = UNNotificationAction(identifier: "LATER", title: L("Later"), options: [])
        let repair = UNNotificationAction(identifier: "REPAIR", title: L("Repair"), options: [])
        let install = UNNotificationAction(identifier: "INSTALL", title: L("Install"), options: [.foreground])
        var cats: Set<UNNotificationCategory> = [
            UNNotificationCategory(identifier: Category.leak, actions: [repair, later], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.update, actions: [install, later], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.servers, actions: [open], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.connection(nil), actions: [open], intentIdentifiers: []),
        ]
        if let alternative {
            let use = UNNotificationAction(identifier: "SWITCH", title: alternative, options: [])
            cats.insert(UNNotificationCategory(identifier: Category.connection(alternative), actions: [use, open], intentIdentifiers: []))
        }
        center?.setNotificationCategories(cats)
    }

    private func post(id: String, title: String, body: String, category: String) {
        if let sandboxLog { sandboxLog("notification [\(category)] \(title): \(body)"); return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.categoryIdentifier = category
        c.sound = .default
        center?.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    /// `byUpdate`: the line in pf.conf is gone, which only a macOS update does.
    func leakReset(byUpdate: Bool) {
        post(id: "leak", title: L("Leak Protection Was Reset"),
             body: byUpdate ? L("A macOS update replaced the firewall settings. If the proxy drops, traffic could leak.")
                : L("The wall is not up: traffic can go around the proxy and VPN."), category: Category.leak)
    }

    func connectionLost(reason: String, alternative: String?) {
        registerCategories(alternative: alternative)
        post(id: "connection", title: L("No Connection"),
             body: L("\(reason) Traffic is blocked so nothing leaks."),
             category: Category.connection(alternative))
    }

    func updateAvailable(version: String) {
        post(id: "update", title: L("Bubble Zip \(version) Is Available"),
             body: L("Your connections, rules and settings are kept."), category: Category.update)
    }

    func updated(version: String, notes: [String]) {
        post(id: "updated", title: L("Bubble Zip Was Updated to \(version)"),
             body: notes.isEmpty ? L("Your connections, rules and settings are kept.") : notes.prefix(3).map { "• \($0)" }.joined(separator: "\n"),
             category: Category.updated)
    }

    func newServers(subscription: String, count: Int) {
        post(id: "servers-\(subscription)", title: L("New VPN Servers"),
             body: L("New servers in \(subscription): \(count). Open Connections to use them."), category: Category.servers)
    }

    func ipFlagged(name: String, score: Int?) {
        post(id: "ipscore-\(name)", title: L("\(name): bad address"),
             body: L("Sites distrust this address. Open Connections to see why."),
             category: Category.servers)
    }

    /// Only "Open": an agent's request is approved in the window, never from a banner.
    func agentAsks(_ title: String, reason: String) {
        post(id: "agent-request", title: L("An AI Agent Asks: \(title)"), body: reason, category: Category.servers)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        let category = response.notification.request.content.categoryIdentifier
        await MainActor.run {
            guard let model else { return }
            switch action {
            case "REPAIR": model.perform(.repairLeak)
            case "SWITCH": if let alt = model.alternative { model.perform(alt.action) }
            case "INSTALL": Task { await model.installUpdate() }
            case "LATER": break
            default:
                if category == Category.update { model.showUpdateSheet = true }
                let agent = response.notification.request.identifier == "agent-request"
                model.selectedTab = category == Category.servers && !agent ? .connections : .home
                model.openMainWindow?()
            }
        }
    }
}
