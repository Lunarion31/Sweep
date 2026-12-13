import Foundation

/// A slice of the disk shown in the particle bar.
public struct UsageGroup: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let symbol: String
    public let blurb: String
    let paths: [String]
}

public enum Breakdown {
    public static let otherID = "other"

    public static let groups: [UsageGroup] = [
        UsageGroup(id: "apps", name: "Apps", symbol: "square.grid.2x2.fill", blurb: "This includes apps installed for you and for everyone on this Mac.",
                   paths: ["/Applications", "~/Applications"]),
        UsageGroup(id: "appData", name: "App data", symbol: "externaldrive", blurb: "Apps store settings, projects and game saves here. Device backups are listed separately.",
                   paths: ["~/Library/Application Support", "~/Library/Containers", "~/Library/Group Containers"]),
        UsageGroup(id: "developer", name: "Developer", symbol: "hammer.fill", blurb: "This includes Xcode files, simulators and downloaded developer tools.",
                   paths: ["~/Library/Developer", "~/.npm", "~/.cargo", "~/.gradle", "~/.ollama", "~/.cache", "~/.rustup", "~/go"]),
        UsageGroup(id: "documents", name: "Documents", symbol: "doc.fill", blurb: "This includes Desktop, Downloads and other files in your home folder that don’t fit another category.",
                   paths: ["~/Documents", "~/Desktop", "~/Downloads"]),
        UsageGroup(id: "photos", name: "Photos", symbol: "photo.fill", blurb: "This includes everything in Pictures, even files outside your Photos library.",
                   paths: ["~/Pictures"]),
        UsageGroup(id: "movies", name: "Movies", symbol: "film.fill", blurb: "This includes everything in your Movies folder.", paths: ["~/Movies"]),
        UsageGroup(id: "music", name: "Music", symbol: "music.note", blurb: "This includes everything in your Music folder.", paths: ["~/Music"]),
        UsageGroup(id: "caches", name: "Caches", symbol: "shippingbox.fill", blurb: "Apps may need to download these files again.",
                   paths: ["~/Library/Caches"]),
        UsageGroup(id: "ios", name: "iOS backups", symbol: "iphone", blurb: "These iPhone and iPad backups are stored on this Mac.",
                   paths: ["~/Library/Application Support/MobileSync"]),
        UsageGroup(id: "messages", name: "Mail & Messages", symbol: "envelope", blurb: "This includes messages and attachments stored on this Mac.",
                   paths: ["~/Library/Mail", "~/Library/Messages"]),
        UsageGroup(id: "trash", name: "Trash", symbol: "trash.fill", blurb: "These files still take up space until you empty the Trash.", paths: ["~/.Trash"]),
    ]

    public static let other = UsageGroup(id: otherID, name: "System & other", symbol: "gearshape.fill",
                                         blurb: "This includes macOS and any space the other categories don’t account for.", paths: [])

    public static func group(_ id: String) -> UsageGroup? { id == otherID ? other : groups.first { $0.id == id } }

    /// Which slice a Clean Up category's space comes out of.
    public static func groupID(forCleanCategory id: String) -> String {
        switch id {
        case "app-caches", "package-caches", "editor-caches", "logs": "caches"
        case "xcode-derived", "simulator-caches", "device-support", "xcode-archives", "ai-models": "developer"
        case _ where ProjectFolder.allCases.contains { $0.categoryID == id }: "developer"
        case "ios-backups": "ios"
        case "old-installers": "documents"
        default: otherID
        }
    }

    private static let support = Paths.h("Library/Application Support")
    private static let roots: [(id: String, path: String)] = groups.flatMap { group in
        group.paths.map { raw in
            (group.id, raw.hasPrefix("~/") ? Paths.h(String(raw.dropFirst(2))).path : raw)
        }
    }.sorted { $0.path.count > $1.path.count }

    /// Use the same ownership rules for the scan, moves to Trash and restores.
    public static func groupID(forPath path: String) -> String {
        if let owner = roots.first(where: { path == $0.path || path.hasPrefix($0.path + "/") }) {
            return owner.id
        }
        let prefix = Paths.home.path + "/"
        guard path.hasPrefix(prefix), let top = path.dropFirst(prefix.count).split(separator: "/").first,
              top != "Library", !top.hasPrefix(".") else { return otherID }
        return "documents"
    }

    static func scanRoots(onPartial: (String) -> Void = { _ in }, children: (URL) throws -> [URL] = {
        try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
    }) -> [(id: String, url: URL)] {
        // Split these parents into direct children so nested categories are counted only once.
        var result = roots.filter { root in
            root.path != support.path && root.id != "documents"
        }.map { ($0.id, URL(fileURLWithPath: $0.path)) }
        for parent in [Paths.home, support] {
            guard let entries = try? children(parent) else {
                onPartial(parent == support ? "appData" : "documents")
                continue
            }
            for child in entries {
                let id = groupID(forPath: child.path)
                if (parent == support && id == "appData") || id == "documents" { result.append((id, child)) }
            }
        }
        return result
    }

    /// Measures every group in parallel. `update(id, bytesSoFar, currentPath, finished)` streams progress.
    public static func measure(onEntries: @escaping (String, [FolderEntry]) -> Void = { _, _ in },
                               onPartial: @escaping (String) -> Void = { _ in }, update: @escaping (String, Int64, String, Bool) -> Void) {
        let locations = scanRoots(onPartial: onPartial)
        let links = FS.LinkTracker()  // one disk bar: a hard-linked file counts in one group only
        DispatchQueue.concurrentPerform(iterations: groups.count) { i in
            let g = groups[i]
            var total: Int64 = 0
            var partial = false
            var entries: [FolderEntry] = []
            var lastProgress = ContinuousClock.now
            for location in locations where location.id == g.id {
                let base = total
                total += FS.size(of: location.url, links: links, onError: { error in
                    // Missing optional folders are normal. Access failures leave an incomplete estimate.
                    if (error as? CocoaError)?.code != .fileReadNoSuchFile { partial = true }
                }, tick: { p, running in
                    guard lastProgress.duration(to: .now) >= .milliseconds(100) else { return }
                    lastProgress = .now
                    update(g.id, base + running, p, false)
                })
                if total > base { entries.append(entry(location.url, size: total - base)) }
            }
            onEntries(g.id, entries.sorted { $0.size > $1.size })
            if partial { onPartial(g.id) }
            update(g.id, total, "", true)
        }
    }

    private static func entry(_ url: URL, size: Int64) -> FolderEntry {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .contentModificationDateKey])
        return FolderEntry(path: url.path, size: size,
                           isDirectory: values?.isDirectory == true && values?.isPackage != true,
                           modified: values?.contentModificationDate)
    }

    /// Unclassified home and Library items are disjoint from the other named categories.
    static func otherRoots(children: (URL) throws -> [URL]) rethrows -> [URL] {
        let library = Paths.h("Library")
        return try [Paths.home, library].flatMap { parent in
            try children(parent).filter { $0.path != library.path && groupID(forPath: $0.path) == otherID }
        }
    }

    // Data volume roots outside the home folder. Avoid /System/Volumes aliases and other users’ homes.
    static let sharedRoots = ["/Library", "/private/var", "/private/tmp", "/private/etc", "/opt", "/usr/local", "/Users/Shared"]
        .map { URL(fileURLWithPath: $0) }

    public struct Listing: Sendable {
        public let entries: [FolderEntry]
        public let partial: Bool
    }

    public static func listing(groupID id: String, folder: URL? = nil, progress: (@Sendable (Listing) -> Void)? = nil) async throws -> Listing {
        var partial = false
        func children(_ parent: URL) -> [URL] {
            do { return try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) }
            catch { partial = true; return [] }
        }
        let urls: [URL]
        if let folder {
            urls = children(folder)
        } else if id == otherID {
            urls = sharedRoots + otherRoots(children: children)
        } else {
            urls = scanRoots(onPartial: { if $0 == id { partial = true } }).filter { $0.id == id }.map(\.url)
        }
        var rows: [FolderEntry] = []
        let links = FS.LinkTracker()
        var last = Date.distantPast
        for url in urls {
            try Task.checkCancellation()
            let size = FS.size(of: url, links: links, onError: { error in
                if (error as? CocoaError)?.code != .fileReadNoSuchFile { partial = true }
            }, cancelled: { Task.isCancelled })
            if size > 0 { rows.append(entry(url, size: size)) }
            if let progress, Date().timeIntervalSince(last) > 0.35 {
                progress(Listing(entries: rows.sorted { $0.size > $1.size }, partial: partial))
                last = Date()
            }
        }
        try Task.checkCancellation()
        return Listing(entries: rows.sorted { $0.size > $1.size }, partial: partial)
    }
}
