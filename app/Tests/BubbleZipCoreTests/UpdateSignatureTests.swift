import CryptoKit
import Foundation
import Testing
@testable import BubbleZipCore

@Suite struct UpdateSignatureTests {
    let key = Curve25519.Signing.PrivateKey()
    var pub: String { key.publicKey.rawRepresentation.base64EncodedString() }

    func package(_ text: String) throws -> String {
        let path = NSTemporaryDirectory() + "bz-sig-\(UUID().uuidString).pkg"
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        return path
    }
    func sign(_ path: String, _ version: String) throws -> String {
        try key.signature(for: UpdateSignature.message(version: version, sha256: try UpdateSignature.sha256(ofFile: path))).base64EncodedString()
    }

    @Test func acceptsASignedNewerPackage() throws {
        let p = try package("new"); defer { unlink(p) }
        try UpdateSignature.verify(package: p, version: "2.5.0", signature: try sign(p, "2.5.0") + "\n", installed: "2.4.0", publicKey: pub)
    }

    @Test func refusesEverythingElse() throws {
        let p = try package("new"), other = try package("changed"); defer { unlink(p); unlink(other) }
        let sig = try sign(p, "2.5.0")
        func check(_ path: String, _ v: String, _ s: String, _ k: String, installed: String = "2.4.0") throws {
            try UpdateSignature.verify(package: path, version: v, signature: s, installed: installed, publicKey: k)
        }
        #expect(throws: UpdateSignature.Failure.invalid) { try check(other, "2.5.0", sig, pub) }
        #expect(throws: UpdateSignature.Failure.invalid) { try check(p, "2.6.0", sig, pub) }
        #expect(throws: UpdateSignature.Failure.invalid) { try check(p, "2.5.0", "", pub) }
        #expect(throws: UpdateSignature.Failure.notNewer("2.5.0")) { try check(p, "2.5.0", sig, pub, installed: "2.5.0") }
        #expect(throws: UpdateSignature.Failure.notNewer("3.0.0")) { try check(p, "2.5.0", sig, pub, installed: "3.0.0") }
        #expect(throws: UpdateSignature.Failure.badVersion) { try check(p, "2.5.0; rm", sig, pub) }
        #expect(throws: UpdateSignature.Failure.noKey) { try check(p, "2.5.0", sig, "") }
        let stranger = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        #expect(throws: UpdateSignature.Failure.invalid) { try check(p, "2.5.0", sig, stranger) }
    }

    @Test func releaseCarriesThePackageAndItsSignature() throws {
        let base = "https://github.com/o/r/releases/download/v2.5.0/"
        let names = ["Bubble-Zip-2.5.0.pkg.sha256", "Bubble-Zip-2.5.0.pkg.sig", "Bubble-Zip-2.5.0.pkg"]
        let assets = names.map { "{\"name\":\"\($0)\",\"browser_download_url\":\"\(base)\($0)\"}" }.joined(separator: ",")
        let json = try JSONValue.parse(Data("{\"tag_name\":\"v2.5.0\",\"body\":\"- One\",\"assets\":[\(assets)]}".utf8))
        let r = try #require(UpdateChecker.release(from: json, currentVersion: "2.4.0"))
        #expect(r.downloadURL?.absoluteString == base + names[2])
        #expect(r.signatureURL?.absoluteString == base + names[1])
        #expect(UpdateChecker.release(from: json, currentVersion: "2.5.0") == nil)
        let p = try #require(GitHubCLI.parts(of: r.downloadURL!))
        #expect(p.repository == "o/r" && p.tag == "v2.5.0" && p.file == names[2])
        #expect(GitHubCLI.parts(of: URL(string: "https://evil.example/o/r/releases/download/v1/x.pkg")!) == nil)
    }
}
