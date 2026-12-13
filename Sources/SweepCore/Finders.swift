import Foundation
import CryptoKit

public struct FoundFile: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let size: Int64
    public let modified: Date?
    public let opened: Date?
    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String {
        let dir = (path as NSString).deletingLastPathComponent
        return dir.hasPrefix(Paths.home.path) ? "~" + dir.dropFirst(Paths.home.path.count) : dir
    }
}

private let walkKeys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey,
                                          .contentModificationDateKey, .contentAccessDateKey]

/// Walks folders and yields regular files at or above a minimum size.
private func walk(_ roots: [URL], skipTop: Set<String> = [], skipHidden: Bool, minSize: Int64,
                  logical: Bool, progress: ((Int) -> Void)?) -> [FoundFile] {
    var out: [FoundFile] = []
    var count = 0
    for root in roots {
        var opts: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if skipHidden { opts.insert(.skipsHiddenFiles) }
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: walkKeys, options: opts,
                                                     errorHandler: { _, _ in true }) else { continue }
        for case let u as URL in e {
            if e.level == 1 && skipTop.contains(u.lastPathComponent) { e.skipDescendants(); continue }
            count += 1
            if count % 5000 == 0 { progress?(count) }
            guard let v = try? u.resourceValues(forKeys: Set(walkKeys)), v.isRegularFile == true, v.isSymbolicLink != true else { continue }
            let size = Int64(logical ? (v.fileSize ?? 0) : (v.totalFileAllocatedSize ?? v.fileSize ?? 0))
            guard size >= minSize else { continue }
            out.append(FoundFile(path: u.path, size: size, modified: v.contentModificationDate, opened: v.contentAccessDate))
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
        let bySize = Dictionary(grouping: files, by: \.size).values.filter { $0.count > 1 }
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
            let data: Data? = autoreleasepool { try? h.read(upToCount: 1 << 20) }
            guard let d = data, !d.isEmpty else { break }
            hasher.update(data: d)
            read += d.count
            if let l = limit, read >= l { break }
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
    /// Children of a folder with their real sizes, biggest first.
    /// Children right away (size -1 = still measuring); `measured` is called as each size is known.
    public static func listProgressively(_ url: URL, measured: @escaping (FolderEntry) -> Void) -> [FolderEntry] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .contentModificationDateKey]
        let kids = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: [])) ?? []
        let entries = kids.map { u -> FolderEntry in
            let v = try? u.resourceValues(forKeys: keys)
            return FolderEntry(path: u.path, size: -1, isDirectory: v?.isDirectory == true && v?.isPackage != true,
                               modified: v?.contentModificationDate)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            DispatchQueue.concurrentPerform(iterations: entries.count) { i in
                let e = entries[i]
                measured(FolderEntry(path: e.path, size: FS.size(of: URL(fileURLWithPath: e.path)), isDirectory: e.isDirectory, modified: e.modified))
            }
        }
        return entries
    }

    public static func list(_ url: URL) -> [FolderEntry] {
        let kids = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .contentModificationDateKey], options: [])) ?? []
        var out = [FolderEntry?](repeating: nil, count: kids.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: kids.count) { i in
            let u = kids[i]
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .contentModificationDateKey])
            let entry = FolderEntry(path: u.path, size: FS.size(of: u),
                                    isDirectory: v?.isDirectory == true && v?.isPackage != true,
                                    modified: v?.contentModificationDate)
            lock.lock(); out[i] = entry; lock.unlock()
        }
        return out.compactMap { $0 }.filter { $0.size > 0 }.sorted { $0.size > $1.size }
    }
}
