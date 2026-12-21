// Makes the key pair for in-app updates: the private key goes straight into the
// repository secret BZ_UPDATE_KEY and is not printed or saved anywhere else.
//   swift scripts/app/new-update-key.swift <owner/repo> <path to gh>
// Prints the public key: put it into UpdateSignature.swift.
import CryptoKit
import Foundation

let args = CommandLine.arguments
guard args.count == 3 else { print("usage: new-update-key.swift <owner/repo> <path to gh>"); exit(1) }
let key = Curve25519.Signing.PrivateKey()
let p = Process(), pipe = Pipe()
p.executableURL = URL(fileURLWithPath: args[2])
p.arguments = ["secret", "set", "BZ_UPDATE_KEY", "--repo", args[1]]
p.standardInput = pipe
try p.run()
pipe.fileHandleForWriting.write(Data(key.rawRepresentation.base64EncodedString().utf8))
try pipe.fileHandleForWriting.close()
p.waitUntilExit()
guard p.terminationStatus == 0 else { print("gh could not save the secret"); exit(1) }
print("public key: \(key.publicKey.rawRepresentation.base64EncodedString())")
