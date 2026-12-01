// Signs a release disk image with the Ed25519 release key: `swift scripts/sign-update.swift <image>` writes
// <image>.sig (the signature in base64), which is uploaded to the release next to the image. The app installs
// an update only when this signature matches Updater.releaseKey.
//
// The private key lives in the login keychain under the service name below. The first run creates it and
// prints the public key, which goes into Sources/MGFCore/Updater.swift. Back the keychain item up: without
// it no release can be signed, and installed apps will refuse every update until they are replaced by hand.
import CryptoKit
import Foundation
import Security

let service = "earth.been.mgf.release-key"
let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "mgf"]

var item: CFTypeRef?
let key: Curve25519.Signing.PrivateKey
if SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &item) == errSecSuccess, let raw = item as? Data {
    key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
} else {
    key = Curve25519.Signing.PrivateKey()
    let status = SecItemAdd(query.merging([kSecValueData: key.rawRepresentation, kSecAttrLabel: "MacGamingFixes release key"]) { $1 } as CFDictionary, nil)
    guard status == errSecSuccess else { fatalError("could not store the release key in the keychain: \(status)") }
    print("created the release key in the login keychain (\(service))")
}
print("public key: \(key.publicKey.rawRepresentation.base64EncodedString())")

if CommandLine.arguments.count > 1 {
    let image = URL(fileURLWithPath: CommandLine.arguments[1])
    let signature = try key.signature(for: Data(contentsOf: image)).base64EncodedString()
    try signature.write(to: image.appendingPathExtension("sig"), atomically: true, encoding: .utf8)
    print("signed \(image.lastPathComponent)")
}
