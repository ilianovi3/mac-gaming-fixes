import CryptoKit
import Foundation

/// A release newer than the running app, as GitHub lists it.
public struct Release: Equatable, Sendable {
    public let version: String      // "0.4.0", the tag without its "v"
    public let notes: [String]      // the release text, one entry per bullet, markdown marks removed
    public let page: URL
    public let image: URL           // the disk image
    public let signature: URL?      // its detached signature; a release without one cannot be installed from the app
    public let size: Int
}

public enum UpdateError: LocalizedError, Equatable {
    case unsigned               // no signature, or not one the release key made
    case foreign                // the disk image does not hold this app at that version
    case readOnly(String)       // the folder the app sits in cannot be written

    public var errorDescription: String? {
        switch self {
        case .unsigned: return "the download is not signed with the mgf release key"
        case .foreign: return "the download does not hold this app at that version"
        case .readOnly(let path): return "cannot write to \(path)"
        }
    }
}

/// Looks for a newer release on GitHub and installs it over the running app.
/// Nothing here runs by itself: the app asks for the check and the user for the install.
public struct Updater: Sendable {
    /// The Ed25519 public key releases are signed with (scripts/sign-update.swift holds the other half in the
    /// maintainer's keychain). GitHub's TLS says the file came from GitHub; this says who made it.
    public static let releaseKey = "1oE44wAWzTG4hEKjOKE4U9LNR4w1LmzSkxrM84A1SNM="
    public let repo: String         // "owner/name"

    public init(repo: String) { self.repo = repo }

    /// The latest release, when it is newer than `current`. One request, no identifiers.
    public func latest(newerThan current: String) async throws -> Release? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        // a rate limit answers 403 with JSON of its own: that is "could not check", not "up to date"
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return Self.parse(data, newerThan: current)
    }

    public static func parse(_ json: Data, newerThan current: String) -> Release? {
        struct Asset: Decodable { let name: String; let size: Int; let browser_download_url: URL }
        struct Body: Decodable { let tag_name: String; let html_url: URL; let body: String?; let assets: [Asset] }
        guard let release = try? JSONDecoder().decode(Body.self, from: json) else { return nil }
        let version = release.tag_name.hasPrefix("v") ? String(release.tag_name.dropFirst()) : release.tag_name
        guard isNewer(version, than: current), let image = release.assets.first(where: { $0.name.hasSuffix(".dmg") }) else { return nil }
        return Release(version: version, notes: notes(release.body ?? ""), page: release.html_url, image: image.browser_download_url,
                       signature: release.assets.first { $0.name == image.name + ".sig" }?.browser_download_url, size: image.size)
    }

    /// 0.10.0 is newer than 0.9.1: the parts compare as numbers.
    static func isNewer(_ version: String, than other: String) -> Bool {
        let a = version.split(separator: ".").map { Int($0) ?? 0 }, b = other.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The bullets of a release text as plain lines: links keep their words, bold and code marks go.
    static func notes(_ markdown: String) -> [String] {
        markdown.split(separator: "\n").filter { $0.hasPrefix("- ") }.map { line in
            String(line.dropFirst(2))
                .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        }
    }

    /// Downloads the disk image into a temporary folder. Returns it only when the release key signed it.
    public func download(_ release: Release, key: String = Updater.releaseKey) async throws -> URL {
        guard let signatureURL = release.signature else { throw UpdateError.unsigned }
        let (image, _) = try await URLSession.shared.data(from: release.image)
        let (signature, _) = try await URLSession.shared.data(from: signatureURL)
        guard Self.signed(image, by: signature, key: key) else { throw UpdateError.unsigned }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mgf-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(release.image.lastPathComponent)
        try image.write(to: file)
        return file
    }

    /// `signature` is the .sig file as the signing script writes it: the Ed25519 signature in base64.
    static func signed(_ data: Data, by signature: Data, key: String) -> Bool {
        guard let raw = Data(base64Encoded: key), let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let bytes = Data(base64Encoded: String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return publicKey.isValidSignature(bytes, for: data)
    }

    /// Replaces `app` with the app inside the disk image. The new bundle is copied next to the old one and
    /// renamed into place, so a failure on the way leaves the old app where it was.
    public static func install(image: URL, over app: URL, bundleID: String, version: String) throws {
        let fm = FileManager.default, parent = app.deletingLastPathComponent()
        // a folder the user cannot write, or an app macOS runs from a read-only copy (straight out of Downloads)
        guard fm.isWritableFile(atPath: parent.path) else { throw UpdateError.readOnly(parent.path) }
        let mount = fm.temporaryDirectory.appendingPathComponent("mgf-mount-\(UUID().uuidString)")
        try Fixes.run("/usr/bin/hdiutil", ["attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        defer { try? Fixes.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
        guard let fresh = try fm.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
              let info = NSDictionary(contentsOf: fresh.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == bundleID, info["CFBundleShortVersionString"] as? String == version else { throw UpdateError.foreign }
        try Fixes.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", fresh.path])   // nothing in the bundle changed after it was sealed
        let name = app.deletingPathExtension().lastPathComponent
        let staged = parent.appendingPathComponent(".\(name)-update.app"), old = parent.appendingPathComponent(".\(name)-old.app")
        try? fm.removeItem(at: staged)
        try? fm.removeItem(at: old)
        try Fixes.run("/usr/bin/ditto", [fresh.path, staged.path])
        try? Fixes.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged.path])
        try fm.moveItem(at: app, to: old)
        do { try fm.moveItem(at: staged, to: app) } catch {
            try? fm.moveItem(at: old, to: app)
            throw error
        }
        try? fm.removeItem(at: old)
    }

    /// Opens `app` once this process has exited.
    public static func relaunch(_ app: URL) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", app.path]
        try? task.run()
    }
}
