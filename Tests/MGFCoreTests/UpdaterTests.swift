import CryptoKit
import Foundation
import Testing
@testable import MGFCore

private let latest = """
{"tag_name": "v0.10.0", "html_url": "https://github.com/o/r/releases/tag/v0.10.0",
 "body": "- **Blank window fix**, the fourth fix. See [the site](https://example.com/a).\\n- Adds `--flag`.\\n\\nInstall: see the README.",
 "assets": [{"name": "MacGamingFixes-0.10.0.dmg", "size": 1300000, "browser_download_url": "https://github.com/o/r/releases/download/v0.10.0/MacGamingFixes-0.10.0.dmg"},
            {"name": "MacGamingFixes-0.10.0.dmg.sig", "size": 88, "browser_download_url": "https://github.com/o/r/releases/download/v0.10.0/MacGamingFixes-0.10.0.dmg.sig"}]}
"""

@Test func releaseIsOfferedOnlyWhenItIsNewer() {
    let release = Updater.parse(Data(latest.utf8), newerThan: "0.9.1")     // 10 > 9 as numbers, not as text
    #expect(release?.version == "0.10.0")
    #expect(release?.notes == ["Blank window fix, the fourth fix. See the site.", "Adds --flag."])
    #expect(release?.signature?.lastPathComponent == "MacGamingFixes-0.10.0.dmg.sig")
    #expect(Updater.parse(Data(latest.utf8), newerThan: "0.10.0") == nil)
    #expect(Updater.parse(Data(latest.utf8), newerThan: "1.0") == nil)
    #expect(Updater.parse(Data("rate limited".utf8), newerThan: "0.1.0") == nil)
    // a release without a signature is still news, but it cannot be installed from the app
    let unsigned = latest.replacingOccurrences(of: ".dmg.sig", with: ".txt")
    #expect(Updater.parse(Data(unsigned.utf8), newerThan: "0.9.1")?.signature == nil)
}

@Test func onlyTheReleaseKeySignsAnUpdate() {
    let key = Curve25519.Signing.PrivateKey(), image = Data("disk image".utf8)
    let signature = Data((try! key.signature(for: image).base64EncodedString() + "\n").utf8)
    let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
    #expect(Updater.signed(image, by: signature, key: publicKey))
    #expect(!Updater.signed(image + Data([0]), by: signature, key: publicKey))
    #expect(!Updater.signed(image, by: signature, key: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()))
    #expect(!Updater.signed(image, by: Data("not a signature".utf8), key: publicKey))
    // the key the app ships is a real Ed25519 key
    #expect(Data(base64Encoded: Updater.releaseKey).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) } != nil)
}

/// A signed app bundle at `version`, with /usr/bin/true as its executable.
private func fakeApp(at url: URL, id: String, version: String) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
    try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: url.appendingPathComponent("Contents/MacOS/App"))
    let info: NSDictionary = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "App", "CFBundlePackageType": "APPL"]
    try info.write(to: url.appendingPathComponent("Contents/Info.plist"))
    try Fixes.run("/usr/bin/codesign", ["--force", "--sign", "-", url.path])
}

@Test func installReplacesTheAppAndRefusesAForeignImage() throws {
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("mgf-update-test-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let installed = root.appendingPathComponent("Applications/App.app")
    try fakeApp(at: installed, id: "test.app", version: "1.0")
    try fakeApp(at: root.appendingPathComponent("stage/App.app"), id: "test.app", version: "2.0")
    let image = root.appendingPathComponent("App-2.0.dmg")
    try Fixes.run("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", root.appendingPathComponent("stage").path, "-volname", "App", "-format", "UDZO", image.path])
    func version() -> String? { NSDictionary(contentsOf: installed.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }

    // another app's image, or another version than the release promised: the installed app stays
    #expect(throws: UpdateError.foreign) { try Updater.install(image: image, over: installed, bundleID: "other.app", version: "2.0") }
    #expect(throws: UpdateError.foreign) { try Updater.install(image: image, over: installed, bundleID: "test.app", version: "3.0") }
    #expect(version() == "1.0")

    try Updater.install(image: image, over: installed, bundleID: "test.app", version: "2.0")
    #expect(version() == "2.0")
    #expect(try fm.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path) == ["App.app"])   // no staging leftovers
    try Fixes.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", installed.path])
}
