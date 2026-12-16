import Foundation

/// Checks GitHub releases (`/repos/<owner>/<repo>/releases/latest`). The repo
/// comes from Info.plist (`BZUpdateRepository`, for example `owner/bubble-zip`).
public enum UpdateChecker {
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Release notes: list items of the release body, at most five.
    public static func notes(fromBody body: String) -> [String] {
        body.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("- ") || $0.hasPrefix("* ") || $0.hasPrefix("• ") }
            .map { String($0.dropFirst(2)) }
            .prefix(5).map { $0 }
    }

    public static func latest(repository: String, currentVersion: String, session: URLSession = .shared) async throws -> ReleaseInfo? {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("BubbleZip-Updater", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode == 404 { return nil }
        let json = try JSONValue.parse(data)
        guard let tag = json["tag_name"]?.stringValue, isNewer(tag, than: currentVersion) else { return nil }
        // A .pkg (installs the helper too; needed without a Developer ID) wins over a .zip.
        let assets = json["assets"]?.arrayValue ?? []
        func named(_ ext: String) -> JSONValue? {
            assets.first { let n = $0["name"]?.stringValue?.lowercased() ?? ""; return n.hasSuffix(ext) && n.contains("bubble") }
        }
        let asset = named(".pkg") ?? named(".zip")
        let download = asset?["browser_download_url"]?.stringValue.flatMap(URL.init(string:))
        let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        return ReleaseInfo(version: version, notes: notes(fromBody: json["body"]?.stringValue ?? ""), downloadURL: download)
    }
}
