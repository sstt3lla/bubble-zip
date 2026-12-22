import AppKit
import Foundation
import BubbleZipCore

/// Installs a release from GitHub. A .pkg is checked against the project's update key
/// and installed by the root helper. For a .zip it checks that the new app
/// is signed by the same team as the running one, swaps the bundle and
/// relaunches. User data lives outside the bundle, so it is kept.
enum Updater {
    enum UpdateError: LocalizedError {
        case noAsset, noApp, noSignature, stalled, signature(String), replace(String)
        var errorDescription: String? {
            switch self {
            case .noAsset: L("The release has no app archive.")
            case .noSignature: L("The release has no signature, so it was not installed.")
            case .stalled: L("The installer did not finish. Its log is \(KitPaths.updateLog).")
            case .noApp: L("The archive has no Bubble Zip.app.")
            case .signature(let s): L("The new version is not signed by the same developer: \(s)")
            case .replace(let s): L("The app could not be replaced: \(s)")
            }
        }
    }

    static func teamID(_ appPath: String) -> String? {
        let out = Shell.run("/usr/bin/codesign", ["-dv", "--verbose=2", appPath])
        // codesign prints to stderr; Shell captures stdout only, so ask again via a shell redirect.
        let text = out.output.isEmpty
            ? Shell.run("/bin/sh", ["-c", "/usr/bin/codesign -dv --verbose=2 \"$0\" 2>&1", appPath]).output
            : out.output
        return text.split(whereSeparator: \.isNewline)
            .first { $0.hasPrefix("TeamIdentifier=") }
            .map { String($0.dropFirst("TeamIdentifier=".count)) }
            .flatMap { $0 == "not set" ? nil : $0 }
    }

    /// Downloads one release file; a private repository goes through the user's own `gh`.
    private static func fetch(_ url: URL, of release: ReleaseInfo, to dir: URL) async throws -> URL {
        if release.throughGitHubCLI { return try await GitHubCLI.download(url, to: dir) }
        let (tmp, resp) = try await TunnelSession.download(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.noAsset }
        let dst = dir.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: tmp, to: dst)
        return dst
    }

    /// The package replaces the app and the helper. The root helper installs it without a
    /// password; `quiet` updates never fall back to opening the installer window.
    private static func installPackage(_ release: ReleaseInfo, url: URL, engine: SystemEngine?, current: String, quiet: Bool,
                                       progress: @escaping @Sendable (String) -> Void) async throws {
        guard let sigURL = release.signatureURL else { throw UpdateError.noSignature }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bz-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: dir) } }
        let signature = try String(contentsOf: try await fetch(sigURL, of: release, to: dir), encoding: .utf8)
        let pkg = try await fetch(url, of: release, to: dir)
        progress(L("Checking…"))
        try UpdateSignature.verify(package: pkg.path, version: release.version, signature: signature, installed: current)
        if let engine, SystemEngine.helperInstalledByPackage {
            progress(L("Installing…"))
            do {
                try await engine.installUpdate(package: pkg, version: release.version, signature: signature)
            } catch {
                if quiet { throw error }
                keep = true
                progress(L("Opening the installer…"))
                await MainActor.run { _ = NSWorkspace.shared.open(pkg) }
                return
            }
            // The installer quits this app and opens the new one.
            try await Task.sleep(for: .seconds(180))
            throw UpdateError.stalled
        }
        if quiet { throw EngineError.helperUnavailable }
        keep = true
        progress(L("Opening the installer…"))
        await MainActor.run { _ = NSWorkspace.shared.open(pkg) }
    }

    static func install(_ release: ReleaseInfo, engine: SystemEngine?, current version: String, quiet: Bool = false, progress: @escaping @Sendable (String) -> Void) async throws {
        guard let url = release.downloadURL else { throw UpdateError.noAsset }
        if url.pathExtension.lowercased() == "pkg" {
            try await installPackage(release, url: url, engine: engine, current: version, quiet: quiet, progress: progress)
            return
        }
        let (tmpZip, _) = try await TunnelSession.download(from: url)
        progress(L("Checking…"))
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("bz-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        guard Shell.run("/usr/bin/ditto", ["-x", "-k", tmpZip.path, work.path]).status == 0 else { throw UpdateError.noApp }
        guard let newApp = try FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }) else { throw UpdateError.noApp }

        let verify = Shell.run("/bin/sh", ["-c", "/usr/bin/codesign --verify --deep --strict \"$0\" 2>&1", newApp.path])
        guard verify.status == 0 else { throw UpdateError.signature(verify.output) }
        let current = Bundle.main.bundlePath
        let ourTeam = teamID(current)
        guard let ourTeam, teamID(newApp.path) == ourTeam else {
            throw UpdateError.signature(ourTeam == nil ? L("this build is not signed with a Developer ID") : L("different team"))
        }

        progress(L("Installing…"))
        let backup = current + ".previous"
        try? FileManager.default.removeItem(atPath: backup)
        do {
            try FileManager.default.moveItem(atPath: current, toPath: backup)
            try FileManager.default.moveItem(atPath: newApp.path, toPath: current)
        } catch {
            if !FileManager.default.fileExists(atPath: current) { try? FileManager.default.moveItem(atPath: backup, toPath: current) }
            throw UpdateError.replace(error.localizedDescription)
        }
        try? FileManager.default.trashItem(at: URL(fileURLWithPath: backup), resultingItemURL: nil)
        // Relaunch after this process exits.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", current]
        try p.run()
        await MainActor.run { NSApp.terminate(nil) }
    }
}
