// Signs a release package for the in-app updater (runs in CI).
//   BZ_UPDATE_KEY=<base64 private key> swift scripts/app/sign-update.swift <package.pkg> <version>
// Writes <package.pkg>.sig. Fails when the key does not match the public key in the app.
import CryptoKit
import Foundation

func die(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }
let args = CommandLine.arguments
guard args.count == 3 else { die("usage: sign-update.swift <package.pkg> <version>") }
let env = ProcessInfo.processInfo.environment["BZ_UPDATE_KEY"] ?? ""
guard let raw = Data(base64Encoded: env.trimmingCharacters(in: .whitespacesAndNewlines)), raw.count == 32,
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { die("BZ_UPDATE_KEY is missing or malformed") }
let source = (try? String(contentsOfFile: "app/Sources/BubbleZipCore/UpdateSignature.swift", encoding: .utf8)) ?? ""
guard source.contains("publicKey = \"\(key.publicKey.rawRepresentation.base64EncodedString())\"") else {
    die("BZ_UPDATE_KEY does not match the public key in UpdateSignature.swift")
}
guard let pkg = FileManager.default.contents(atPath: args[1]) else { die("cannot read \(args[1])") }
let sha = SHA256.hash(data: pkg).map { String(format: "%02x", $0) }.joined()
// Same text as UpdateSignature.message.
let sig = try key.signature(for: Data("bubblezip-update\n\(args[2])\n\(sha)\n".utf8))
try Data((sig.base64EncodedString() + "\n").utf8).write(to: URL(fileURLWithPath: args[1] + ".sig"))
print("signed \(args[1]) as \(args[2])")
