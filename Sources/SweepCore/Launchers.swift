import Foundation

/// Apps that install and track games or bottles themselves. Removing their folders by hand can
/// leave the app with a broken library entry, so Sweep points you to the app's own uninstall.
public enum Launcher: String, CaseIterable, Sendable {
    case steam, crossover, obelisk, prism, heroic, whisky

    public var name: String {
        switch self {
        case .steam: "Steam"
        case .crossover: "CrossOver"
        case .obelisk: "Obelisk"
        case .prism: "Prism Launcher"
        case .heroic: "Heroic"
        case .whisky: "Whisky"
        }
    }

    public var bundleID: String {
        switch self {
        case .steam: "com.valvesoftware.steam"
        case .crossover: "com.codeweavers.CrossOver"
        case .obelisk: "com.zagrios.obelisk"
        case .prism: "org.prismlauncher.PrismLauncher"
        case .heroic: "com.heroicgameslauncher.hgl"
        case .whisky: "com.isaacmarovitz.Whisky"
        }
    }
}

public struct ManagedInstall: Equatable, Sendable {
    public let launcher: Launcher
    /// The folder the launcher owns, which may be an ancestor of the path you asked about.
    public let root: String
    public let title: String
    /// For Steam: opens Steam's own uninstall dialog for this game.
    public let uninstallURL: URL?
    /// Where to do it in the app when there is no direct link.
    public let steps: String

    /// The install that owns `path`, if a launcher manages it.
    public static func identify(_ path: String, home: URL = Paths.home) -> ManagedInstall? {
        guard let found = find(path, home: home), !(found.root as NSString).lastPathComponent.hasPrefix(".") else { return nil }
        return found
    }

    private static func find(_ path: String, home: URL) -> ManagedInstall? {
        let support = home.appendingPathComponent("Library/Application Support").standardizedFileURL.path
        let parts = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        func root(_ count: Int) -> String { NSString.path(withComponents: Array(parts.prefix(count))) }
        func index(of prefix: String) -> Int? {
            let p = URL(fileURLWithPath: prefix).pathComponents
            return parts.count > p.count && Array(parts.prefix(p.count)) == p ? p.count : nil
        }

        // A Windows Steam inside a CrossOver bottle: Steam in the bottle owns the game.
        if let b = index(of: support + "/CrossOver/Bottles") {
            let bottle = parts[b]
            if let common = steamCommon(parts, from: b) {
                return ManagedInstall(launcher: .crossover, root: root(common + 1), title: parts[common],
                                      uninstallURL: nil,
                                      steps: "Open Steam in the “\(bottle)” bottle, right-click \(parts[common]) and choose Manage › Uninstall.")
            }
            return ManagedInstall(launcher: .crossover, root: root(b + 1), title: "\(bottle) bottle", uninstallURL: nil,
                                  steps: "Select the “\(bottle)” bottle and choose Bottle › Delete Bottle.")
        }
        if let s = index(of: support + "/Steam/steamapps") {
            guard parts[s] == "common", parts.count > s + 1 else { return nil }
            let dir = parts[s + 1]
            let manifest = appManifest(in: root(s), installdir: dir)
            return ManagedInstall(launcher: .steam, root: root(s + 2), title: manifest?.name ?? dir,
                                  uninstallURL: manifest.map { URL(string: "steam://uninstall/\($0.appid)")! },
                                  steps: manifest == nil
                                    ? "Steam doesn’t list \(dir) as installed. It may be left over from an uninstall."
                                    : "Right-click \(manifest!.name) in your Library and choose Manage › Uninstall.")
        }
        for folder in ["Games", "Prefixes"] {
            if let o = index(of: support + "/com.zagrios.obelisk/" + folder) {
                // Obelisk groups by store (Games/Steam/…); the install is the first folder that names a game.
                let i = parts[o] == "Steam" || parts[o] == "Epic" || parts[o] == "GOG" ? o + 1 : o
                guard parts.count > i else { return nil }
                return ManagedInstall(launcher: .obelisk, root: root(i + 1), title: obeliskTitle(parts[i]), uninstallURL: nil,
                                      steps: "Open the game’s page in Obelisk and uninstall it there.")
            }
        }
        if let p = index(of: support + "/PrismLauncher/instances") {
            return ManagedInstall(launcher: .prism, root: root(p + 1), title: parts[p], uninstallURL: nil,
                                  steps: "Right-click the \(parts[p]) instance and choose Delete. Copy any worlds you want to keep first.")
        }
        if let h = index(of: home.standardizedFileURL.path + "/Games/Heroic") {
            guard parts[h] != "Prefixes" else { return nil }
            return ManagedInstall(launcher: .heroic, root: root(h + 1), title: parts[h], uninstallURL: nil,
                                  steps: "Open \(parts[h]) in your Heroic library and choose Uninstall.")
        }
        if let w = index(of: home.standardizedFileURL.path + "/Library/Containers/com.isaacmarovitz.Whisky/Bottles") {
            return ManagedInstall(launcher: .whisky, root: root(w + 1), title: "Bottle", uninstallURL: nil,
                                  steps: "Right-click the bottle in Whisky and choose Delete.")
        }
        return nil
    }

    private static func steamCommon(_ parts: [String], from start: Int) -> Int? {
        guard parts.count > start + 1 else { return nil }
        for i in start..<(parts.count - 2) where parts[i].lowercased() == "steamapps" && parts[i + 1].lowercased() == "common" {
            return i + 2
        }
        return nil
    }

    private static func obeliskTitle(_ folder: String) -> String {
        // steam-548430-windows → Steam app 548430
        let bits = folder.split(separator: "-")
        if bits.count >= 2, Int(bits[1]) != nil { return "\(bits[0].capitalized) app \(bits[1])" }
        return folder
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var manifests: [String: (stamp: Date, games: [String: (appid: String, name: String)])] = [:]

    /// Reads appmanifest_*.acf files for the game installed in `installdir`, cached until the folder changes.
    static func appManifest(in steamapps: String, installdir: String) -> (appid: String, name: String)? {
        let stamp = (try? FileManager.default.attributesOfItem(atPath: steamapps)[.modificationDate] as? Date) ?? .distantPast
        lock.lock()
        if let hit = manifests[steamapps], hit.stamp == stamp { lock.unlock(); return hit.games[installdir] }
        lock.unlock()
        let games = readManifests(steamapps)
        lock.lock(); manifests[steamapps] = (stamp, games); lock.unlock()
        return games[installdir]
    }

    private static func readManifests(_ steamapps: String) -> [String: (appid: String, name: String)] {
        var games: [String: (appid: String, name: String)] = [:]
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: steamapps) else { return games }
        for file in files where file.hasPrefix("appmanifest_") && file.hasSuffix(".acf") {
            guard let text = try? String(contentsOfFile: steamapps + "/" + file, encoding: .utf8) else { continue }
            var values: [String: String] = [:]
            for line in text.split(separator: "\n") {
                let q = line.split(separator: "\"", omittingEmptySubsequences: true).map(String.init)
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if q.count == 2 { values[q[0].lowercased()] = values[q[0].lowercased()] ?? q[1] }
            }
            if let dir = values["installdir"], let id = values["appid"], Int(id) != nil {
                games[dir] = (id, values["name"] ?? dir)
            }
        }
        return games
    }
}
