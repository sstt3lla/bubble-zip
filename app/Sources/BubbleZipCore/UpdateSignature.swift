import CryptoKit
import Foundation

/// Proves that a downloaded package was built by this project's release workflow.
/// The workflow signs the version and the package's SHA-256 with an Ed25519 key kept
/// in the GitHub environment “release”; the public half is below. The app checks it before
/// anything else, and the root helper checks it again on its own copy.
public enum UpdateSignature {
    /// Base64 of the raw 32-byte public key. A fork that publishes its own builds makes
    /// its own pair: `swift scripts/app/new-update-key.swift <owner/repo>`.
    public static let publicKey = "CisbTa2LkhO0m4Q5a3CMnfTuWnq5X09CcZzcs8OXz/A="

    public enum Failure: LocalizedError, CustomStringConvertible, Equatable {
        case noKey, invalid, badVersion, notNewer(String)
        public var errorDescription: String? { description }
        public var description: String {
            switch self {
            case .noKey: L("This build has no update key, so it cannot check updates.")
            case .invalid: L("The downloaded update is not signed by Bubble Zip. Nothing was installed.")
            case .badVersion: L("The update has an unusual version number.")
            case .notNewer(let v): L("Version \(v) is already installed.")
            }
        }
    }

    /// The version is a part of what is signed, so an old package cannot pass for a new one.
    public static func message(version: String, sha256: String) -> Data {
        Data("bubblezip-update\n\(version)\n\(sha256.lowercased())\n".utf8)
    }

    public static func sha256(ofFile path: String) throws -> String {
        let h = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? h.close() }
        var hash = SHA256()
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Throws unless `signature` (base64) covers this file and version, and the version is newer than `installed`.
    public static func verify(package path: String, version: String, signature: String, installed: String,
                              publicKey: String = UpdateSignature.publicKey) throws {
        guard version.range(of: "^[0-9]{1,5}(\\.[0-9]{1,5}){1,3}$", options: .regularExpression) != nil else { throw Failure.badVersion }
        guard let raw = Data(base64Encoded: publicKey), raw.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { throw Failure.noKey }
        guard let sig = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)),
              key.isValidSignature(sig, for: message(version: version, sha256: try sha256(ofFile: path))) else { throw Failure.invalid }
        guard UpdateChecker.isNewer(version, than: installed) else { throw Failure.notNewer(installed) }
    }
}
