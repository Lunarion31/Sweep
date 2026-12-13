import Foundation
import SweepCore

struct ReviewTarget: Hashable, Sendable {
    let path: String
    let bytes: Int64
    var url: URL { URL(fileURLWithPath: path) }
}

struct QueueFinding: Identifiable, Sendable {
    enum Risk: Int, Sendable {
        case save, game, backup, app, media, unknown, cache

        var title: String {
            switch self {
            case .save: "Possible game progress"
            case .backup: "Possible backup or archive"
            case .game: "Game or launcher data"
            case .app: "App data or settings"
            case .media: "Personal files or media"
            case .unknown: "Unrecognized item"
            case .cache: "Cache"
            }
        }

        var guidance: String {
            switch self {
            case .save: "Make sure you can restore your saves. Cloud sync alone may not bring back your progress."
            case .backup: "Check that you can open another copy before removing this one."
            case .game: "Your profiles, mods or saves may be here. Back them up before uninstalling the game."
            case .app: "Removing this could reset the app or erase projects stored on this Mac."
            case .media: "Preview this first. If you want to keep it, check that you have another copy."
            case .unknown: "Open this in Finder to see what it’s for."
            case .cache: "The app may have to download these files again."
            }
        }
    }

    let target: ReviewTarget
    let risk: Risk
    let evidence: URL?
    let incomplete: Bool
    let directory: Bool
    var id: String { target.path }
    var needsAttention: Bool { risk == .save || risk == .backup || risk == .game || incomplete }

    static func signal(_ name: String) -> Risk {
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension
        let stem = lower.filter { $0 != " " && $0 != "_" && $0 != "-" }
        if ["sav","save","srm","sl2","ess","fos","mcworld","world","rpgsave","rvdata2","gci","dsv"].contains(ext)
            || ["saves","save","savedgames","savedata","savegames","savegame","worlds","level.dat","remotecache.vdf","playersaves","playerdata","steamcloud","savefiles","gamesaves"].contains(stem)
            || stem.hasPrefix("autosave") || stem.hasPrefix("quicksave") || stem.hasPrefix("savegame") { return .save }
        if ["backup","backups","mobilesync"].contains(lower) || ["bak","backup","zip","7z","rar"].contains(ext) { return .backup }
        if ["steamapps","steam","games","saved","minecraft",".minecraft","prismlauncher","epic games","gog games","com.zagrios.obelisk","crossover","prefixes"].contains(lower)
            || ["pak","vpk","unity3d"].contains(ext) { return .game }
        if ["application support","containers","group containers","preferences"].contains(lower) { return .app }
        if ["photoslibrary","mov","mp4","jpg","png","heic","mkv","wav","psd","pages","docx","pdf"].contains(ext) { return .media }
        if ["caches","cache",".cache"].contains(lower) { return .cache }
        return .unknown
    }

    static func inspect(_ target: ReviewTarget, limit: Int = 50_000) throws -> Self {
        let root = target.url
        let parts = root.pathComponents.map(signal)
        var risk = parts.filter { $0 != .unknown }.min(by: { $0.rawValue < $1.rawValue }) ?? .unknown
        if root.path.lowercased().contains("/steam/userdata/") { risk = .save }
        var evidence: URL?
        var incomplete = false
        let values = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let directory = values?.isDirectory == true
        if values == nil || values?.isSymbolicLink == true || NeverTouch.shared.isExcluded(target.path) {
            incomplete = true
        } else if directory && risk != .save {
            if let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [],
                options: [], errorHandler: { _, _ in incomplete = true; return true }) {
                var checked = 0
                while let child = entries.nextObject() as? URL {
                    try Task.checkCancellation()
                    if checked >= limit { incomplete = true; break }
                    checked += 1
                    let name = child.lastPathComponent
                    let steamData = name.lowercased() == "userdata" && child.deletingLastPathComponent().lastPathComponent.lowercased() == "steam"
                    let candidate: Risk = steamData ? .save : signal(name)
                    // A cache subfolder does not make the entire parent a cache.
                    if candidate != .unknown && candidate != .cache && candidate.rawValue < risk.rawValue {
                        risk = candidate
                        evidence = child
                        if risk == .save { break }
                    }
                }
            } else { incomplete = true }
        }
        return Self(target: target, risk: risk, evidence: evidence, incomplete: incomplete, directory: directory)
    }

    static func scan(_ targets: [ReviewTarget]) async throws -> [Self] {
        var results: [Self] = []
        for target in targets {
            try Task.checkCancellation()
            results.append(try inspect(target))
        }
        return results.sorted {
            if $0.needsAttention != $1.needsAttention { return $0.needsAttention }
            if $0.risk != $1.risk { return $0.risk.rawValue < $1.risk.rawValue }
            return $0.target.bytes > $1.target.bytes
        }
    }

    static func payload(_ findings: [Self], names: Bool) -> String {
        findings.enumerated().map { index, f in
            let group = Breakdown.group(Breakdown.groupID(forPath: f.id))?.name ?? "Other"
            let detail = names ? " · " + f.target.url.lastPathComponent.debugDescription : ""
            let scope = f.incomplete ? " · incomplete check" : ""
            return "#\(index + 1) · \(group) · \(f.directory ? "folder" : "file") · \(FS.format(f.target.bytes)) · \(f.risk.title)\(scope)\(detail)"
        }.joined(separator: "\n")
    }
}
