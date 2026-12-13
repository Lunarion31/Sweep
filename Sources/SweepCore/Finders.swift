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
}

import UniformTypeIdentifiers

/// Bundles such as .app or .photoslibrary are walked as one item, as Finder shows them.
private let packageCache = NSCache<NSString, NSNumber>()
private func isPackage(_ path: String) -> Bool {
    let ext = (path as NSString).pathExtension.lowercased()
    guard !ext.isEmpty else { return false }
    if let hit = packageCache.object(forKey: ext as NSString) { return hit.boolValue }
    let yes = UTType(filenameExtension: ext)?.conforms(to: .package) == true
    packageCache.setObject(NSNumber(value: yes), forKey: ext as NSString)
    return yes
}

/// Walks folders and yields regular files whose size (`logical` or on-disk) meets a minimum.
/// Each hard-linked file is reported once.
private func walk(_ roots: [URL], skipTop: Set<String> = [], skipHidden: Bool, minSize: Int64,
                  logical: Bool, progress: ((Int) -> Void)?) -> [FoundFile] {
    var out: [FoundFile] = []
    var count = 0
    let links = FS.LinkTracker()
    for root in roots {
        FS.walk(root) { e in
            guard e.level > 0 else { return .next }
            if e.level == 1 && skipTop.contains(e.name) { return .skipDescendants }
            if skipHidden && e.name.hasPrefix(".") { return .skipDescendants }
            count += 1
            if count % 5000 == 0 { progress?(count) }
            if e.isDirectory { return isPackage(e.path) ? .skipDescendants : .next }
            guard e.isRegularFile, (logical ? e.logical : e.allocated) >= minSize else { return .next }
            if e.stat.st_nlink > 1 && !links.claim(e.stat) { return .next }
            out.append(FoundFile(path: e.path, size: e.allocated, logicalSize: e.logical, modified: e.modified, opened: e.accessed))
            return .next
        }
    }
    progress?(count)
    return out
}

public enum LargeFiles {
    /// Biggest files in your home folder (outside ~/Library and the Trash).
    public static func find(minSize: Int64 = 100 * 1_000_000, limit: Int = 500, progress: ((Int) -> Void)? = nil) -> [FoundFile] {
        let files = walk([Paths.home], skipTop: ["Library", ".Trash"], skipHidden: false, minSize: minSize, logical: false, progress: progress)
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
    public static func find(roots: [URL] = defaultRoots, minSize: Int64 = 1_000_000, progress: ((String) -> Void)? = nil) -> [DuplicateGroup] {
        let files = walk(roots, skipHidden: true, minSize: minSize, logical: true) { progress?("Looked at \($0) files") }
            .filter { Protection.allowed(URL(fileURLWithPath: $0.path)) }
        // Identical content has identical length; hard links were already reduced to one path.
        let bySize = Dictionary(grouping: files, by: \.logicalSize).values.filter { $0.count > 1 }
        progress?("Comparing \(bySize.reduce(0) { $0 + $1.count }) candidates")

        var groups: [DuplicateGroup] = []
        for sameSize in bySize {
            let byPartial = Dictionary(grouping: sameSize) { hash($0.path, limit: 64 * 1024) ?? UUID().uuidString }.values.filter { $0.count > 1 }
            for candidates in byPartial {
                let byFull = Dictionary(grouping: candidates) { hash($0.path) ?? UUID().uuidString }
                for (h, same) in byFull where same.count > 1 {
                    let sorted = same.sorted { ($0.modified ?? .distantFuture) < ($1.modified ?? .distantFuture) }
                    groups.append(DuplicateGroup(id: h, size: same[0].size, files: sorted))
                }
            }
        }
        return groups.sorted { $0.wasted > $1.wasted }
    }

    static func hash(_ path: String, limit: Int? = nil) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        var read = 0
        while true {
            let count = min(1 << 20, (limit ?? Int.max) - read)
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
    public let size: Int64
    public let isDirectory: Bool
    public let modified: Date?
    public var name: String { (path as NSString).lastPathComponent }
    public var untouchedForAYear: Bool { (modified ?? Date()) < Date().addingTimeInterval(-365 * 86400) }
}

public enum Storage {
    /// Enumerate and sort off the main actor. A slow consumer only needs the newest snapshot.
    public static func snapshots(_ url: URL) -> AsyncStream<[FolderEntry]> {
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
                let links = FS.LinkTracker()
                var last = ContinuousClock.now
                func publish() {
                    stream.yield(rows.filter { $0.size != 0 }.sorted { $0.size > $1.size })
                    last = .now
                }
                if !rows.isEmpty { stream.yield(rows) }
                // Keep the original indices stable, even if a measured item drops out of the map.
                await withTaskGroup(of: (Int, Int64).self) { group in
                    var next = 0
                    func schedule(_ index: Int) {
                        let child = children[index]
                        group.addTask {
                            let size = FS.size(of: child, links: links, cancelled: { Task.isCancelled })
                            return (index, size)
                        }
                    }
                    while next < min(6, rows.count) {
                        schedule(next)
                        next += 1
                    }
                    for await (i, size) in group {
                        guard !Task.isCancelled else { return }
                        let row = rows[i]
                        rows[i] = FolderEntry(path: row.path, size: size, isDirectory: row.isDirectory,
                                              modified: row.modified)
                        if next < rows.count {
                            schedule(next)
                            next += 1
                        }
                        // Let each map resize settle before sorting and publishing again.
                        // The final result is always delivered immediately below.
                        if last.duration(to: .now) >= .milliseconds(400) { publish() }
                    }
                }
                if !Task.isCancelled { publish() }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    public static func list(_ url: URL) -> [FolderEntry] {
        let kids = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .contentModificationDateKey], options: [])) ?? []
        var out = [FolderEntry?](repeating: nil, count: kids.count)
        let lock = NSLock()
        let links = FS.LinkTracker()
        DispatchQueue.concurrentPerform(iterations: kids.count) { i in
            let u = kids[i]
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .contentModificationDateKey])
            let entry = FolderEntry(path: u.path, size: FS.size(of: u, links: links),
                                    isDirectory: v?.isDirectory == true && v?.isPackage != true,
                                    modified: v?.contentModificationDate)
            lock.lock(); out[i] = entry; lock.unlock()
        }
        return out.compactMap { $0 }.filter { $0.size > 0 }.sorted { $0.size > $1.size }
    }
}
