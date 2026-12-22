import Foundation

public enum AppInfo {
    /// The version of the app this program is in; the build takes it from the file VERSION.
    /// 0.0.0 outside an app (swift run, tests).
    public static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
}
