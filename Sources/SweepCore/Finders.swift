import Foundation
import CryptoKit

public struct FoundFile: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    /// Space on disk (allocated blocks).
    public let size: Int64
    /// File length in bytes; matches between identical copies.
    public let logicalSize: Int64
    public let modified: Date?
    public let opened: Date?
    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String {
        let dir = (path as NSString).deletingLastPathComponent
        return dir.hasPrefix(Paths.home.path) ? "~" + dir.dropFirst(Paths.home.path.count) : dir
    }
    public init(path: String, size: Int64, logicalSize: Int64? = nil, modified: Date?, opened: Date?) {
        self.path = path; self.size = size; self.logicalSize = logicalSize ?? size
        self.modified = modified; self.opened = opened
    }
    init(path: String, stat: stat) {
        func date(_ time: timespec) -> Date { Date(timeIntervalSince1970: TimeInterval(time.tv_sec)) }
        self.init(path: path, size: Int64(stat.st_blocks) * 512, logicalSize: Int64(stat.st_size),
                  modified: date(stat.st_mtimespec), opened: date(stat.st_atimespec))
    }
}

import UniformTypeIdentifiers

/// Bundles such as .app or .photoslibrary are walked as one item, as Finder shows them.
private let packageCache = NSCache<NSString, NSNumber>()
func isPackage(_ path: String) -> Bool {
    let ext = (path as NSString).pathExtension.lowercased()
    guard !ext.isEmpty else { return false }
    if let hit = packageCache.object(forKey: ext as NSString) { return hit.boolValue }
    let yes = UTType(filenameExtension: ext, conformingTo: .directory)?.conforms(to: .package) == true
    packageCache.setObject(NSNumber(value: yes), forKey: ext as NSString)
    return yes
}

public enum LargeFiles {
    /// Biggest files in your home folder (outside ~/Library and the Trash).
    public static func find(minSize: Int64 = 100 * 1_000_000, limit: Int = 500, again: Bool = false, progress: ((Int) -> Void)? = nil) -> [FoundFile] {
        let files = FS.files(in: [Paths.home], skipping: ["Library", ".Trash"].map { Paths.h($0).path }, index: .shared, again: again,
                             FS.Search(minSize: minSize, logical: false, skipHidden: false), progress: progress)
        return Array(files.filter { Protection.allowed(URL(fileURLWithPath: $0.path)) }.sorted { $0.size > $1.size }.prefix(limit))
    }
}

public struct DuplicateGroup: Identifiable, Sendable {
    public let id: String  // hash
    public let size: Int64
    public let files: [FoundFile]  // oldest first; the first one is the one kept by default
    public var wasted: Int64 { size * Int64(files.count - 1) }
    public init(id: String, size: Int64, files: [FoundFile]) { self.id = id; self.size = size; self.files = files }
}

public enum Duplicates {
    public static let defaultRoots = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"].map(Paths.h)

    /// Byte-for-byte identical files: grouped by size, then by a partial hash, then by a full SHA-256.
    public static func find(roots: [URL] = defaultRoots, minSize: Int64 = 1_000_000, again: Bool = false, progress: ((String) -> Void)? = nil) -> [DuplicateGroup] {
        let files = FS.files(in: roots, index: .shared, again: again, FS.Search(minSize: minSize, logical: true, skipHidden: true)) { progress?("Looked at \($0) files") }
            .filter { Protection.allowed(URL(fileURLWithPath: $0.path)) }
        return groups(of: files, progress: progress)
    }

    static func groups(of files: [FoundFile], progress: ((String) -> Void)? = nil) -> [DuplicateGroup] {
        // Identical content has identical length; hard links were already reduced to one path.
        let bySize = Dictionary(grouping: files, by: \.logicalSize).values.filter { $0.count > 1 }
        progress?("Comparing \(bySize.reduce(0) { $0 + $1.count }) candidates")
        return split(split(bySize, limit: 64 * 1024).map(\.files)).map { hash, same in
            DuplicateGroup(id: hash, size: same[0].size,
                           files: same.sorted { ($0.modified ?? .distantFuture) < ($1.modified ?? .distantFuture) })
        }.sorted { $0.wasted > $1.wasted }
    }

    /// Splits each group by a hash of its files, and leaves out files without an equal. Reads several files at once.
    private static func split(_ groups: [[FoundFile]], limit: Int? = nil) -> [(hash: String, files: [FoundFile])] {
        let files = groups.flatMap { $0 }
        var hashes = [String?](repeating: nil, count: files.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            let hash = hash(files[i].path, limit: limit)
            lock.withLock { hashes[i] = hash }
        }
        var next = 0
        return groups.flatMap { group in
            defer { next += group.count }
            return Dictionary(grouping: group.indices) { hashes[next + $0] }.compactMap { hash, same in
                hash.flatMap { same.count > 1 ? ($0, same.map { group[$0] }) : nil }
            }
        }
    }

    static func hash(_ path: String, limit: Int? = nil) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        var read = 0
        while true {
            let count = min(1 << 18, (limit ?? Int.max) - read)
            guard count > 0 else { break }
            do {
                guard let data = try autoreleasepool(invoking: { try h.read(upToCount: count) }),
                      !data.isEmpty else { break }
                hasher.update(data: data)
                read += data.count
            } catch { return nil }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public struct FolderEntry: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public internal(set) var size: Int64
    public let isDirectory: Bool
    public let modified: Date?
    public var name: String { (path as NSString).lastPathComponent }
    public var untouchedForAYear: Bool { (modified ?? Date()) < Date().addingTimeInterval(-365 * 86400) }
}

public enum Storage {
    /// Enumerate and sort off the main actor. A slow consumer only needs the newest snapshot.
    public static func snapshots(_ url: URL, again: Bool = false) -> AsyncStream<[FolderEntry]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { stream in
            let task = Task.detached(priority: .userInitiated) {
                defer { stream.finish() }
                let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .contentModificationDateKey]
                let children = (try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: Array(keys), options: [])) ?? []
                var rows = [FolderEntry]()
                rows.reserveCapacity(children.count)
                for child in children {
                    guard !Task.isCancelled else { return }
                    let v = try? child.resourceValues(forKeys: keys)
                    rows.append(FolderEntry(path: child.path, size: -1,
                        isDirectory: v?.isDirectory == true && v?.isPackage != true,
                        modified: v?.contentModificationDate))
                }
                if !rows.isEmpty { stream.yield(rows) }
                var last = ContinuousClock.now
                func publish() {
                    stream.yield(rows.filter { $0.size != 0 }.sorted { $0.size > $1.size })
                    last = .now
                }
                let sizes = FS.sizes(of: children, index: .shared, again: again, finished: { i, sizes in
                    rows[i].size = sizes[i]
                    // Let each map resize settle before sorting and publishing again.
                    if last.duration(to: .now) >= .milliseconds(400) { publish() }
                })
                for (i, size) in sizes.enumerated() { rows[i].size = size }
                if !Task.isCancelled { publish() }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }
}
