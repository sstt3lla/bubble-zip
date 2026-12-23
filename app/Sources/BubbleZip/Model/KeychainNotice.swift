import CoreFoundation
import Foundation
import BubbleZipCore

/// Builds without a Developer ID are new to the Keychain after every update, so
/// macOS asks again, with no explanation of its own. This one is shown first,
/// once per build. A new user is not asked at all: the item
/// belongs to the build that made it.
enum KeychainNotice {
    static let seenKey = "keychainNoticeBuild"

    static func showIfNeeded(_ secrets: KeychainSecretStore) {
        let executable = Bundle.main.executableURL
        let built = executable.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = "\(version) \(Int(built?.timeIntervalSince1970 ?? 0))"
        guard UserDefaults.standard.string(forKey: seenKey) != build else { return }
        UserDefaults.standard.set(build, forKey: seenKey)
        let count = secrets.expectedPrompts()
        guard count > 0 else { return }
        let message = count == 1
            ? L("Bubble Zip was updated, so macOS asks once whether it may read its saved passwords.\n\nEnter your Mac password and choose Always Allow, not Allow.")
            : L("Your saved passwords are being moved into a single Keychain item. This one time macOS asks \("\(count)") times, once for each of them.\n\nEnter your Mac password and choose Always Allow every time. After that it is one question per update.")
        // A system alert: the app's own windows do not exist yet.
        var answer: CFOptionFlags = 0
        CFUserNotificationDisplayAlert(0, kCFUserNotificationNoteAlertLevel, nil, nil, nil,
                                       L("macOS will ask for your password") as CFString, message as CFString,
                                       L("Continue") as CFString, nil, nil, &answer)
    }
}
