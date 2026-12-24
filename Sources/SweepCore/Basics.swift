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

/// Shared disk accounting. Every size in Sweep comes from here.
///
/// Sizes are allocated blocks on disk (`st_blocks`, what `du` reports), so sparse files and APFS
/// compression count at their real footprint. A file with several hard links is counted once.
/// Clones and snapshots share blocks with other files, so moving something to the Trash can
/// free less than its size: treat these numbers as space used, not space guaranteed back.
public enum FS {
    public struct Usage: Equatable, Sendable {
        /// Blocks allocated on disk.
        public var allocated: Int64 = 0
        /// Sum of regular file lengths (what Finder calls "size"), for reference.
        public var logical: Int64 = 0
        public init(allocated: Int64 = 0, logical: Int64 = 0) { self.allocated = allocated; self.logical = logical }
    }

    /// Remembers hard-linked files already counted. Share one across measurements whose totals
    /// are added together, so a file linked into two folders isn't counted twice.
    public final class LinkTracker: @unchecked Sendable {
        struct ID: Hashable {
            let dev: Int32, ino: UInt64
            init(_ st: stat) { dev = st.st_dev; ino = st.st_ino }
        }
        private var seen: Set<ID> = []
        private let lock = NSLock()
        public init() {}
        /// True the first time this inode is seen.
        func claim(_ st: stat) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return seen.insert(ID(st)).inserted
        }
    }

    public struct Entry {
        public let path: String
        /// 0 for the root passed to `walk`.
        public let level: Int
        public let stat: stat
        public var isDirectory: Bool { stat.st_mode & S_IFMT == S_IFDIR }
        public var isRegularFile: Bool { stat.st_mode & S_IFMT == S_IFREG }
        public var isSymbolicLink: Bool { stat.st_mode & S_IFMT == S_IFLNK }
        public var allocated: Int64 { Int64(stat.st_blocks) * 512 }
        public var logical: Int64 { Int64(stat.st_size) }
        public var modified: Date { Date(timeIntervalSince1970: TimeInterval(stat.st_mtimespec.tv_sec)) }
        public var accessed: Date { Date(timeIntervalSince1970: TimeInterval(stat.st_atimespec.tv_sec)) }
        public var name: String { (path as NSString).lastPathComponent }
    }

    public enum Step { case next, skipDescendants, stop }

    /// One `lstat` per item, symlinks not followed. Directories are visited before their contents.
    public static func walk(_ root: URL, onError: ((Error) -> Void)? = nil, visit: (Entry) -> Step) {
        guard let path = strdup(root.path) else { return }
        defer { free(path) }
        var argv: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else {
            onError?(error(errno)); return
        }
        defer { fts_close(fts) }
        while let ent = fts_read(fts) {
            let info = Int32(ent.pointee.fts_info)
            if info == FTS_DP || info == FTS_DC { continue }
            if info == FTS_DNR || info == FTS_ERR || info == FTS_NS {
                onError?(error(ent.pointee.fts_errno))
                if info != FTS_DNR { continue }
            }
            guard let st = ent.pointee.fts_statp?.pointee else { continue }
            let entry = Entry(path: String(cString: ent.pointee.fts_path), level: Int(ent.pointee.fts_level), stat: st)
            switch visit(entry) {
            case .next: break
            case .skipDescendants: fts_set(fts, ent, FTS_SKIP)
            case .stop: return
            }
        }
    }

    private static func error(_ code: Int32) -> Error {
        switch code {
        case ENOENT, ENOTDIR: CocoaError(.fileReadNoSuchFile)
        case EACCES, EPERM: CocoaError(.fileReadNoPermission)
        default: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// On-disk and logical size of a file or folder. Pass `links` to share hard-link tracking
    /// across measurements that will be added together.
    /// `tick(currentPath, allocatedSoFar)` is called every ~1500 items for live progress.
    public static func usage(of url: URL, links: LinkTracker = LinkTracker(), onError: ((Error) -> Void)? = nil,
                             cancelled: (() -> Bool)? = nil, tick: ((String, Int64) -> Void)? = nil) -> Usage {
        var u = Usage()
        var n = 0
        walk(url, onError: onError) { e in
            n += 1
            if n % 128 == 0, cancelled?() == true { return .stop }
            if let tick, n % 1500 == 0 { tick(e.path, u.allocated) }
            if e.isSymbolicLink { return .next }
            if !e.isDirectory && e.stat.st_nlink > 1 && !links.claim(e.stat) { return .next }
            u.allocated += e.allocated
            if e.isRegularFile { u.logical += e.logical }
            return .next
        }
        return u
    }

    /// On-disk (allocated) size of a file or folder.
    public static func size(of url: URL, links: LinkTracker = LinkTracker(), onError: ((Error) -> Void)? = nil,
                            cancelled: (() -> Bool)? = nil, tick: ((String, Int64) -> Void)? = nil) -> Int64 {
        usage(of: url, links: links, onError: onError, cancelled: cancelled, tick: tick).allocated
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
    public init(id: UUID, date: Date, originalPath: String, trashPath: String?, size: Int64, source: String) {
        self.id = id; self.date = date; self.originalPath = originalPath
        self.trashPath = trashPath; self.size = size; self.source = source
    }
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

    public static func add(_ entries: [HistoryEntry]) {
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
        public init() {}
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
