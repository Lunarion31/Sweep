import Foundation

public struct SweepError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum Paths {
    public static let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    public static func h(_ rel: String) -> URL { home.appendingPathComponent(rel) }

    public static var support: URL {
        let url = h("Library/Application Support/Sweep")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

// MARK: - Sizes

public enum FS {
    static let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey]

    /// On-disk size of a file or folder (allocated bytes, symlinks not followed).
    /// `tick(currentPath, runningTotal)` is called every ~1500 files for live progress.
    public static func size(of url: URL, onError: ((Error) -> Void)? = nil, cancelled: (() -> Bool)? = nil, tick: ((String, Int64) -> Void)? = nil) -> Int64 {
        let v: URLResourceValues
        do { v = try url.resourceValues(forKeys: keys) }
        catch { onError?(error); return 0 }
        if v.isSymbolicLink == true { return 0 }
        if v.isDirectory != true { return Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0) }
        var total: Int64 = 0
        var n = 0
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, error in onError?(error); return true }) else { return 0 }
        for case let u as URL in e {
            n += 1
            if n % 128 == 0, cancelled?() == true { break }
            if let tick, n % 1500 == 0 { tick(u.path, total) }
            let rv: URLResourceValues
            do { rv = try u.resourceValues(forKeys: keys) }
            catch { onError?(error); continue }
            guard rv.isDirectory != true else { continue }
            total += Int64(rv.totalFileAllocatedSize ?? rv.fileAllocatedSize ?? 0)
        }
        return total
    }

    public static func format(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: max(0, bytes))
    }
}

// MARK: - Protection

public enum Protection {
    static let homePath = Paths.home.path
    static let protectedPaths: Set<String> = {
        let rels = ["Desktop", "Documents", "Downloads", "Library", "Pictures", "Movies", "Music", "Applications", "Public",
                    "Library/Caches", "Library/Logs", "Library/Application Support", "Library/Developer", "Library/Developer/Xcode",
                    "Library/Containers", "Library/Group Containers", "Library/Preferences", "Library/Mobile Documents",
                    "Library/Mail", "Library/Messages", "Library/Keychains", ".ssh", ".Trash"]
        return Set(rels.map { homePath + "/" + $0 })
    }()

    /// Only things inside your home folder, never the home folder or its key folders themselves.
    public static func allowed(_ url: URL) -> Bool {
        let p = url.standardizedFileURL.path
        guard p.hasPrefix(homePath + "/") else { return false }
        if protectedPaths.contains(p) { return false }
        if p.contains("/Library/Keychains/") || p.hasPrefix(homePath + "/.ssh/") { return false }
        return !NeverTouch.shared.isExcluded(p)
    }
}

// MARK: - Never Touch list

public final class NeverTouch {
    public static let shared = NeverTouch()
    private let url = Paths.support.appendingPathComponent("never-touch.json")
    private let lock = NSLock()
    private var cache: [String]?

    public var paths: [String] {
        lock.lock(); defer { lock.unlock() }
        if let c = cache { return c }
        let list = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: url))) ?? []
        cache = list
        return list
    }

    public func isExcluded(_ path: String) -> Bool {
        paths.contains { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }
    }

    public func add(_ path: String) { save(Array(Set(paths + [path])).sorted()) }
    public func remove(_ path: String) { save(paths.filter { $0 != path }) }

    private func save(_ list: [String]) {
        lock.lock(); cache = list; lock.unlock()
        try? JSONEncoder().encode(list).write(to: url, options: .atomic)
    }
}

// MARK: - History + Trash

public struct HistoryEntry: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let date: Date
    public let originalPath: String
    public let trashPath: String?
    public let size: Int64
    public let source: String
    public var name: String { (originalPath as NSString).lastPathComponent }
}

public enum History {
    static let url = Paths.support.appendingPathComponent("history.json")
    static let lock = NSLock()

    public static func load() -> [HistoryEntry] {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([HistoryEntry].self, from: Data(contentsOf: url))) ?? []
    }

    static func save(_ list: [HistoryEntry]) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try? enc.encode(Array(list.prefix(2000))).write(to: url, options: .atomic)
    }

    static func add(_ entries: [HistoryEntry]) {
        guard !entries.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        save(entries.reversed() + load())
    }

    static func remove(_ ids: Set<UUID>) {
        lock.lock(); defer { lock.unlock() }
        save(load().filter { !ids.contains($0.id) })
    }
}

public enum Remover {
    public struct Result: Sendable {
        public var removed: [HistoryEntry] = []
        public var failed: [(path: String, reason: String)] = []
        public var freed: Int64 { removed.reduce(0) { $0 + $1.size } }
    }

    /// Moves items to the Trash and records them so they can be put back.
    public static func trash(_ items: [(path: String, size: Int64)], source: String, dryRun: Bool = false) -> Result {
        var r = Result()
        for item in items {
            let url = URL(fileURLWithPath: item.path)
            guard Protection.allowed(url) else { r.failed.append((item.path, "protected")); continue }
            guard FileManager.default.fileExists(atPath: item.path) else { r.failed.append((item.path, "already gone")); continue }
            if dryRun {
                r.removed.append(HistoryEntry(id: UUID(), date: Date(), originalPath: item.path, trashPath: nil, size: item.size, source: source))
                continue
            }
            do {
                var out: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &out)
                r.removed.append(HistoryEntry(id: UUID(), date: Date(), originalPath: item.path,
                                              trashPath: (out as URL?)?.path, size: item.size, source: source))
            } catch {
                r.failed.append((item.path, error.localizedDescription))
            }
        }
        if !dryRun { History.add(r.removed) }
        return r
    }

    /// Permanently deletes items Sweep put in the Trash. Cannot be undone.
    public static func purge(_ entries: [HistoryEntry]) -> (freed: Int64, failed: Int) {
        var freed: Int64 = 0, failed = 0
        var done: Set<UUID> = []
        for e in entries {
            guard let t = e.trashPath, t.contains("/.Trash/") else { failed += 1; continue }
            if !FileManager.default.fileExists(atPath: t) { done.insert(e.id); continue }
            do { try FileManager.default.removeItem(atPath: t); freed += e.size; done.insert(e.id) } catch { failed += 1 }
        }
        History.remove(done)
        return (freed, failed)
    }

    public static func putBack(_ e: HistoryEntry) throws {
        let fm = FileManager.default
        guard let t = e.trashPath else { throw SweepError("No Trash location was recorded for this item.") }
        guard fm.fileExists(atPath: t) else {
            History.remove([e.id])
            throw SweepError("\(e.name) is no longer in the Trash (the Trash may have been emptied).")
        }
        if fm.fileExists(atPath: e.originalPath) { throw SweepError("Something already exists at \(e.originalPath).") }
        let parent = URL(fileURLWithPath: e.originalPath).deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try fm.moveItem(atPath: t, toPath: e.originalPath)
        History.remove([e.id])
    }
}
