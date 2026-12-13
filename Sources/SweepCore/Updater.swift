import Foundation
import CryptoKit

/// Checks GitHub for a newer release and installs it in place.
/// Each DMG must carry an Ed25519 signature made with the release key, so a compromised
/// download or GitHub account can't push code to installed copies.
public enum Updater {
    public static let repo = "Lunarion31/Sweep"
    public static let bundleID = "local.sweep"
    /// Public half of the release key. The private half never leaves the release machine.
    public static let publicKey = "VLPsArc9FmOCK+IhLYG5/ORsvu5g3LGrGJX4u/MO6S8="

    public struct Release: Equatable, Sendable, Identifiable {
        public var id: String { version }
        public let version: String
        public let notes: String
        public let page: URL
        public let dmg: URL
        public let signature: URL
    }

    public static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// True when `a` is a newer semantic version than `b` (1.10.0 > 1.9.2).
    public static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: "-")[0]
                .split(separator: ".").map { Int($0) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// The latest published release, or nil if it's not newer than this copy.
    public static func check(current: String = currentVersion, session: URLSession = .shared) async throws -> Release? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SweepError("Couldn’t reach GitHub. Try again later.") }
        let release = try parse(data)
        return isNewer(release.version, than: current) ? release : nil
    }

    static func parse(_ data: Data) throws -> Release {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        struct Payload: Decodable { let tag_name: String; let body: String?; let html_url: URL; let assets: [Asset]; let draft: Bool; let prerelease: Bool }
        let p = try JSONDecoder().decode(Payload.self, from: data)
        let version = String(p.tag_name.drop { $0 == "v" })
        guard !p.draft, !p.prerelease,
              let dmg = p.assets.first(where: { $0.name == "Sweep-\(version).dmg" }),
              let sig = p.assets.first(where: { $0.name == "Sweep-\(version).dmg.sig" }) else {
            throw SweepError("The latest release has no signed download yet.")
        }
        return Release(version: version, notes: p.body ?? "", page: p.html_url, dmg: dmg.browser_download_url, signature: sig.browser_download_url)
    }

    public static func verify(_ file: Data, signature: Data, key: String = publicKey) -> Bool {
        guard let raw = Data(base64Encoded: key),
              let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let sig = Data(base64Encoded: String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        else { return false }
        return pub.isValidSignature(sig, for: file)
    }

    public enum Phase: Sendable { case downloading, verifying, installing }

    /// Downloads, verifies and stages the new app. Returns a staged Sweep.app ready to swap in.
    public static func prepare(_ release: Release, session: URLSession = .shared,
                               update: @Sendable (Phase) -> Void = { _ in }) async throws -> URL {
        update(.downloading)
        let (dmgFile, r1) = try await session.download(from: release.dmg)
        let (sig, r2) = try await session.data(from: release.signature)
        guard (r1 as? HTTPURLResponse)?.statusCode == 200, (r2 as? HTTPURLResponse)?.statusCode == 200 else {
            throw SweepError("The download didn’t finish. Try again.")
        }
        update(.verifying)
        guard verify(try Data(contentsOf: dmgFile, options: .mappedIfSafe), signature: sig) else {
            throw SweepError("The download’s signature didn’t match, so it wasn’t installed.")
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-update-" + UUID().uuidString)
        let mount = work.appendingPathComponent("mount")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", "attach", "-nobrowse", "-readonly", "-noverify", "-mountpoint", mount.path, dmgFile.path)
        defer { try? run("/usr/bin/hdiutil", "detach", "-force", mount.path) }
        update(.installing)
        let staged = work.appendingPathComponent("Sweep.app")
        try run("/usr/bin/ditto", mount.appendingPathComponent("Sweep.app").path, staged.path)
        let info = NSDictionary(contentsOf: staged.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == bundleID,
              info?["CFBundleShortVersionString"] as? String == release.version else {
            throw SweepError("The download isn’t the expected Sweep version, so it wasn’t installed.")
        }
        try run("/usr/bin/codesign", "--verify", "--deep", staged.path)
        return staged
    }

    /// Replaces `target` with `staged` after this process exits, then opens the new copy.
    public static func swapAndRelaunch(staged: URL, target: URL, relaunch: Bool = true) throws {
        let parent = target.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parent) else {
            throw SweepError("Sweep can’t write to \(parent). Move Sweep to Applications and try again.")
        }
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        old="$3.old-$$"
        mv "$3" "$old" || exit 1
        if mv "$2" "$3"; then rm -rf "$old"; else mv "$old" "$3"; fi
        xattr -dr com.apple.quarantine "$3" 2>/dev/null
        [ "$4" = 1 ] && open "$3"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sweep-update", String(getpid()), staged.path, target.path, relaunch ? "1" : "0"]
        try p.run()
    }

    @discardableResult
    static func run(_ tool: String, _ args: String...) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw SweepError("Update step failed: \((tool as NSString).lastPathComponent) \(String(decoding: data, as: UTF8.self).prefix(200))")
        }
        return String(decoding: data, as: UTF8.self)
    }
}
