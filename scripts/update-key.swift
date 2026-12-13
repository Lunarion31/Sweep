// Release signing for Sweep's updater.
//   swift scripts/update-key.swift new          creates the private key and prints the public key
//   swift scripts/update-key.swift sign <file>  prints a base64 Ed25519 signature of the file
// The private key lives in ~/.config/sweep/update-key, outside the repo. Back it up:
// without it, installed copies can't verify future updates.
import CryptoKit
import Foundation

let keyURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/sweep/update-key")
let args = CommandLine.arguments.dropFirst()

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func loadKey() -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOf: keyURL, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("No release key at \(keyURL.path). Run: swift scripts/update-key.swift new")
    }
    return key
}

switch args.first {
case "new":
    if FileManager.default.fileExists(atPath: keyURL.path) { fail("A key already exists at \(keyURL.path).") }
    let key = Curve25519.Signing.PrivateKey()
    try FileManager.default.createDirectory(at: keyURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    try key.rawRepresentation.base64EncodedString().write(to: keyURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public":
    print(loadKey().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard let path = args.dropFirst().first, let data = FileManager.default.contents(atPath: path) else { fail("Usage: sign <file>") }
    print(try loadKey().signature(for: data).base64EncodedString())
default:
    fail("Usage: swift scripts/update-key.swift new | public | sign <file>")
}
