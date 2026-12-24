import Foundation

/// An app bundle installed for the user.
public struct InstalledApp: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let bundleID: String
    public let version: String?

    public init(path: String, name: String, bundleID: String, version: String?) {
        self.path = path; self.name = name; self.bundleID = bundleID; self.version = version
    }

    public init?(url: URL) {
        guard url.pathExtension == "app",
              let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        self.init(path: url.path, name: name.isEmpty ? url.deletingPathExtension().lastPathComponent : name,
                  bundleID: id, version: info["CFBundleShortVersionString"] as? String)
    }
}

/// A file or folder an app left in the user's Library.
public struct Leftover: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let kind: String
    public var size: Int64
    /// The app it belongs to, when known.
    public var owner: String?
    public init(path: String, kind: String, size: Int64, owner: String? = nil) {
        self.path = path; self.kind = kind; self.size = size; self.owner = owner
    }
}

/// Finds apps and the support files they leave behind, the way AppCleaner does.
public enum AppLeftovers {
    /// Library folders apps write to, and what to call what's inside.
    static let places: [(folder: String, kind: String)] = [
        ("Application Support", "App data"), ("Caches", "Cache"), ("Preferences", "Settings"),
        ("Preferences/ByHost", "Settings"), ("Containers", "Sandbox container"),
        ("Group Containers", "Shared container"), ("Logs", "Logs"),
        ("Saved Application State", "Window state"), ("HTTPStorages", "Web data"), ("WebKit", "Web data"),
        ("Cookies", "Cookies"), ("LaunchAgents", "Login item"), ("Application Scripts", "Scripts"),
        ("Logs/DiagnosticReports", "Crash reports"),
    ]

    public static let appFolders: [URL] = [
        URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/Applications/Utilities"),
        Paths.h("Applications"),
    ]

    /// Apps the user installed, without Apple's own.
    public static func installed(in folders: [URL] = appFolders) -> [InstalledApp] {
        var seen = Set<String>()
        var apps: [InstalledApp] = []
        for folder in folders {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for url in items where url.pathExtension == "app" {
                guard let app = InstalledApp(url: url), !app.bundleID.hasPrefix("com.apple."),
                      seen.insert(app.path).inserted else { continue }
                apps.append(app)
            }
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func lastUsed(_ app: InstalledApp) -> Date? {
        MDItemCreate(nil, app.path as CFString).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
    }

    /// Whether a Library entry's name points at an app with this bundle ID or name.
    static func matches(_ entry: String, id: String, name: String) -> Bool {
        let e = entry.lowercased(), id = id.lowercased()
        let stem = e.hasSuffix(".plist") ? String(e.dropLast(6)) : e.hasSuffix(".savedstate") ? String(e.dropLast(11)) : e
        if stem == id || stem.hasPrefix(id + ".") { return true }
        // Group containers are named "<TEAMID>.<bundle id>" or "group.<bundle id>".
        if stem.hasSuffix("." + id) || stem.contains("." + id + ".") { return true }
        // Folders named after the app itself, as many apps use in Application Support and Caches.
        let n = name.lowercased()
        return n.count >= 4 && !generic.contains(n) && e == n
    }

    /// Names too common to identify an app by.
    static let generic: Set<String> = ["data", "cache", "caches", "logs", "settings", "backup", "backups",
                                       "temp", "update", "updates", "helper", "app", "files", "sync"]

    /// Everything in the user's Library that belongs to `app`.
    public static func leftovers(for app: InstalledApp, library: URL = Paths.h("Library")) -> [Leftover] {
        var out: [Leftover] = []
        var seen = Set<String>()
        for place in places {
            let dir = library.appendingPathComponent(place.folder)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                let byName = place.folder == "LaunchAgents" || place.folder.hasPrefix("Logs/DiagnosticReports")
                    ? name.lowercased().contains(app.bundleID.lowercased()) || name.hasPrefix(app.name + "_")
                    : matches(name, id: app.bundleID, name: app.name)
                let path = dir.appendingPathComponent(name).path
                guard byName, seen.insert(path).inserted else { continue }
                out.append(Leftover(path: path, kind: place.kind, size: 0, owner: app.name))
            }
        }
        return measured(out)
    }

    private static func measured(_ found: [Leftover]) -> [Leftover] {
        zip(found, FS.sizes(of: found.map { URL(fileURLWithPath: $0.path) })).map { item, size in
            var item = item
            item.size = size
            return item
        }.sorted { $0.size > $1.size }
    }

    /// Reverse-DNS names (com.vendor.product) that look like a bundle ID.
    static func looksLikeBundleID(_ s: String) -> Bool {
        let stem = s.hasSuffix(".plist") ? String(s.dropLast(6)) : s
        let parts = stem.split(separator: ".")
        return parts.count >= 3 && ["com", "org", "net", "io", "app", "dev", "co", "me", "de", "uk", "us", "tv"]
            .contains(parts[0].lowercased()) && parts.allSatisfy { !$0.isEmpty && !$0.contains(" ") }
    }

    /// Support files for apps that are no longer installed.
    /// `isInstalled` answers whether any app with a bundle ID is on the Mac (Launch Services knows apps outside /Applications).
    public static func orphans(installed apps: [InstalledApp], isInstalled: (String) -> Bool,
                               library: URL = Paths.h("Library"), minSize: Int64 = 1 << 20) -> [Leftover] {
        let ids = apps.map { $0.bundleID.lowercased() }
        let checked = ["Application Support", "Caches", "Containers", "HTTPStorages", "WebKit", "Logs",
                       "Saved Application State", "Preferences"]
        var out: [Leftover] = []
        var verdicts: [String: Bool] = [:]
        for folder in checked {
            let dir = library.appendingPathComponent(folder)
            let kind = places.first { $0.folder == folder }?.kind ?? "App data"
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where looksLikeBundleID(name) {
                var stem = name.lowercased()
                for suffix in [".plist", ".savedstate"] where stem.hasSuffix(suffix) { stem.removeLast(suffix.count) }
                if stem.hasPrefix("com.apple.") || stem.hasPrefix("group.com.apple.") || stem == "local.sweep" { continue }
                // Helpers and extensions are named after their app: com.vendor.app.helper.
                if ids.contains(where: { stem == $0 || stem.hasPrefix($0 + ".") || $0.hasPrefix(stem + ".") }) { continue }
                let parts = stem.split(separator: ".")
                let base = parts.prefix(3).joined(separator: ".")
                let installed = verdicts[stem] ?? (isInstalled(stem) || (base != stem && isInstalled(base)))
                verdicts[stem] = installed
                if installed { continue }
                let path = dir.appendingPathComponent(name).path
                out.append(Leftover(path: path, kind: kind, size: 0, owner: vendorGuess(stem)))
            }
        }
        return measured(out).filter { $0.size >= minSize }
    }

    /// "com.spotify.client" → "spotify client", a readable hint for removed apps.
    static func vendorGuess(_ id: String) -> String? {
        let parts = id.split(separator: ".").dropFirst()
        guard !parts.isEmpty else { return nil }
        return parts.prefix(2).joined(separator: " ")
    }
}
