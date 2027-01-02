import Foundation

/// Checks GitHub releases (`/repos/<owner>/<repo>/releases/latest`). The repo
/// comes from Info.plist (`BZUpdateRepository`, for example `owner/bubble-zip`).
public enum UpdateChecker {
    public enum CheckError: LocalizedError, Equatable {
        case notVisible, status(Int)
        public var errorDescription: String? {
            switch self {
            case .notVisible:
                L("GitHub did not show the releases. The repository is private: install GitHub’s command line tool and run “gh auth login” with an account that can read it.")
            case .status(let code):
                L("GitHub answered with error \("\(code)"). Try again later.")
            }
        }
    }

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

    /// Release notes: list items of the release body, at most five. The part under "Что нового" or
    /// "What's new", by language; a body without such a part is read whole.
    public static func notes(fromBody body: String, language: AppLanguage = Localizer.language) -> [String] {
        let lines = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var part = lines[...]
        if let start = lines.firstIndex(where: { isHeading($0, language) }) {
            part = lines[(start + 1)...].prefix { !$0.hasPrefix("#") }
        }
        return part.filter { $0.hasPrefix("- ") || $0.hasPrefix("* ") || $0.hasPrefix("• ") }
            .map { String($0.dropFirst(2)) }
            .prefix(5).map { $0 }
    }

    private static func isHeading(_ line: String, _ language: AppLanguage) -> Bool {
        guard line.hasPrefix("#") else { return false }
        let title = line.drop { $0 == "#" || $0 == " " }.lowercased().replacingOccurrences(of: "’", with: "'")
        return title.hasPrefix(language == .ru ? "что нового" : "what's new")
    }

    /// The notes the app carries, or nothing when they are about another version.
    public static func notes(ofInstalled version: String, from text: String, language: AppLanguage = Localizer.language) -> [String] {
        let about = text.split(whereSeparator: \.isNewline).contains { isHeading(String($0), language) && $0.hasSuffix(" \(version)") }
        return about ? notes(fromBody: text, language: language) : []
    }

    /// Whether this start is the first one after an update. Versions before 2.7.8 did not write down
    /// which one ran, so without it a finished setup tells an old user from a new one.
    public static func wasUpdated(from last: String?, to current: String, setupCompleted: Bool) -> Bool {
        guard let last else { return setupCompleted }
        return isNewer(current, than: last)
    }

    public static func latest(repository: String, currentVersion: String) async throws -> ReleaseInfo? {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("BubbleZip-Updater", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await TunnelSession.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200 { return release(from: try JSONValue.parse(data), currentVersion: currentVersion) }
        // "Not visible" is not "up to date": say so instead of staying silent.
        guard status == 404 else { throw CheckError.status(status) }
        // A private repository answers 404. The user's own GitHub CLI, if there is one,
        // may still see it; the app never reads its token.
        return try await Task.detached { () -> ReleaseInfo? in
            guard let gh = GitHubCLI.path else { throw CheckError.notVisible }
            let r = Shell.run(gh, ["api", "repos/\(repository)/releases/latest"])
            guard r.status == 0, let json = try? JSONValue.parse(Data(r.output.utf8)) else { throw CheckError.notVisible }
            var info = release(from: json, currentVersion: currentVersion)
            info?.throughGitHubCLI = true
            return info
        }.value
    }

    /// The release GitHub describes, or nil when it is not newer.
    public static func release(from json: JSONValue, currentVersion: String) -> ReleaseInfo? {
        guard let tag = json["tag_name"]?.stringValue, isNewer(tag, than: currentVersion) else { return nil }
        // A .pkg (installs the helper too; needed without a Developer ID) wins over a .zip.
        let assets = json["assets"]?.arrayValue ?? []
        func named(_ ext: String) -> URL? {
            assets.first { let n = $0["name"]?.stringValue?.lowercased() ?? ""; return n.hasSuffix(ext) && n.contains("bubble") }?["browser_download_url"]?
                .stringValue.flatMap(URL.init(string:))
        }
        return ReleaseInfo(version: tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV")),
                           notes: notes(fromBody: json["body"]?.stringValue ?? ""),
                           downloadURL: named(".pkg") ?? named(".zip"), signatureURL: named(".pkg.sig"))
    }
}

/// GitHub's command line tool, used only when the repository is private.
public enum GitHubCLI {
    static var path: String? {
        [NSHomeDirectory() + "/.local/bin/gh", "/opt/homebrew/bin/gh", "/usr/local/bin/gh"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Repository, tag and file name of a release file's address.
    public static func parts(of url: URL) -> (repository: String, tag: String, file: String)? {
        let p = url.pathComponents   // "/", owner, repo, "releases", "download", tag, file
        guard url.host == "github.com", p.count == 7, p[3] == "releases", p[4] == "download",
              !p.dropFirst().contains(where: { $0.hasPrefix("-") }) else { return nil }
        return ("\(p[1])/\(p[2])", p[5], p[6])
    }

    public static func download(_ url: URL, to directory: URL) async throws -> URL {
        try await Task.detached {
            guard let gh = path, let p = parts(of: url) else { throw EngineError.failed(L("The update could not be downloaded.")) }
            let r = Shell.run(gh, ["release", "download", p.tag, "--repo", p.repository, "--pattern", p.file, "--dir", directory.path, "--clobber"])
            let file = directory.appendingPathComponent(p.file)
            guard r.status == 0, FileManager.default.fileExists(atPath: file.path) else {
                throw EngineError.failed(L("The update could not be downloaded."))
            }
            return file
        }.value
    }
}
