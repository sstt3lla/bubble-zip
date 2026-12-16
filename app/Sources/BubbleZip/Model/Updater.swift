import AppKit
import Foundation
import BubbleZipCore

/// Installs a release from GitHub: downloads the zip, checks that the new app
/// is signed by the same team as the running one, swaps the bundle and
/// relaunches. User data lives outside the bundle, so it is kept.
enum Updater {
    enum UpdateError: LocalizedError {
        case noAsset, noApp, signature(String), replace(String)
        var errorDescription: String? {
            switch self {
            case .noAsset: "The release has no app archive."
            case .noApp: "The archive has no Bubble Zip.app."
            case .signature(let s): "The new version is not signed by the same developer: \(s)"
            case .replace(let s): "The app could not be replaced: \(s)"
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

    static func install(_ release: ReleaseInfo, progress: @escaping @Sendable (String) -> Void) async throws {
        guard let url = release.downloadURL else { throw UpdateError.noAsset }
        if url.pathExtension.lowercased() == "pkg" {
            // Builds without a Developer ID update through the installer package:
            // it replaces the app and the helper and asks for the password once.
            let (tmp, _) = try await URLSession.shared.download(from: url)
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.moveItem(at: tmp, to: dst)
            progress("Opening the installer…")
            await MainActor.run { _ = NSWorkspace.shared.open(dst) }
            return
        }
        let (tmpZip, _) = try await URLSession.shared.download(from: url)
        progress("Checking…")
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
            throw UpdateError.signature(ourTeam == nil ? "this build is not signed with a Developer ID" : "different team")
        }

        progress("Installing…")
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
