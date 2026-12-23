import AppKit
import BubbleZipCore

/// Light, dark or as the Mac is set. Kept next to the language, outside the user's data.
enum AppTheme: String, CaseIterable {
    case automatic, light, dark

    private static let key = "BZTheme"

    static var saved: AppTheme {
        get { UserDefaults.standard.string(forKey: key).flatMap(AppTheme.init(rawValue:)) ?? .automatic }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    var title: String {
        switch self {
        case .automatic: L("Automatic")
        case .light: L("Light")
        case .dark: L("Dark")
        }
    }

    /// nil follows the system.
    @MainActor func apply() {
        NSApp.appearance = switch self {
        case .automatic: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}
