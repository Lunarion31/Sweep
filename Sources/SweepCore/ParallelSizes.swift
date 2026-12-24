import Foundation

extension FS {
    /// More threads read faster only up to a point: past this, they mostly wait for each other in the kernel.
    private static let readers = 8

    /// On-disk sizes of several files and folders, read by several threads at once.
    ///
    /// The result is what `size(of:links:)` gives for each one in order with one shared tracker:
    /// a file linked into two of them counts for the first, whichever thread sees it first.
    /// `finished(index)` is called from any thread once that root has been read.
    static func sizes(of roots: [URL], finished: ((Int) -> Void)? = nil) -> [Int64] {
        let queue = FolderQueue(roots: roots.count, readers: readers)
        for (i, root) in roots.enumerated() {
            var found = Found()
            root.path.withCString { path in
                var st = stat()
                if lstat(path, &st) == 0 { found.count(st) { Array(UnsafeBufferPointer(start: path, count: strlen(path))) } }
            }
            if queue.record(found, root: i, reader: i % readers) { finished?(i) }
        }
        DispatchQueue.concurrentPerform(iterations: readers) { reader in
            while let folder = queue.next(reader) {
                if queue.finish(folder, found: contents(of: folder.path), reader: reader) { finished?(folder.root) }
            }
        }
        var counted: Set<LinkTracker.ID> = []
        return queue.totals.map { total in
            total.links.reduce(total.allocated) { $0 + (counted.insert($1.key).inserted ? $1.value : 0) }
        }
    }

    /// A path as the file system spells it, without a terminating zero. Names needn't be valid UTF-8.
    private typealias RawPath = [CChar]

    /// What one folder, or everything read so far under one root, holds.
    private struct Found {
        var allocated: Int64 = 0
        /// Files with more than one hard link, kept apart until it's clear which root they count for.
        var links: [LinkTracker.ID: Int64] = [:]
        var folders: [RawPath] = []

        mutating func count(_ st: stat, path: () -> RawPath) {
            let blocks = Int64(st.st_blocks) * 512
            switch st.st_mode & S_IFMT {
            case S_IFLNK: break
            case S_IFDIR: allocated += blocks; folders.append(path())
            case _ where st.st_nlink > 1: links[LinkTracker.ID(st)] = blocks
            default: allocated += blocks
            }
        }
    }

    /// Reads one folder, not the folders in it. `fts` fills in every `stat` from bulk directory reads,
    /// exactly as it does for `walk`.
    private static func contents(of folder: RawPath) -> Found {
        var found = Found()
        var path = folder + [0]
        path.withUnsafeMutableBufferPointer { path in
            var argv = [path.baseAddress, nil]
            guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return }
            defer { fts_close(fts) }
            guard let top = fts_read(fts), Int32(top.pointee.fts_info) == FTS_D else { return }
            var next = fts_children(fts, 0)
            while let entry = next {
                next = entry.pointee.fts_link
                guard Int32(entry.pointee.fts_info) != FTS_NS, let st = entry.pointee.fts_statp?.pointee else { continue }
                found.count(st) {
                    let name = UnsafeRawPointer(entry) + MemoryLayout<FTSENT>.offset(of: \.fts_name)!
                    let bytes = UnsafeBufferPointer(start: name.assumingMemoryBound(to: CChar.self), count: Int(entry.pointee.fts_namelen))
                    return folder + [CChar(UInt8(ascii: "/"))] + bytes
                }
            }
        }
        return found
    }

    /// Folders waiting to be read, and what has been found under each root.
    ///
    /// Each reader has its own pile and works through one subtree at a time. Two readers in neighboring
    /// folders would wait for the same file system nodes, so one that runs out takes the older half of the
    /// largest pile, which is the part farthest from where its owner is.
    private final class FolderQueue: @unchecked Sendable {
        private let condition = NSCondition()
        private var piles: [[(root: Int, path: RawPath)]]
        private var reading = 0
        /// Folders of each root that are waiting or being read.
        private var open: [Int]
        private(set) var totals: [Found]

        init(roots: Int, readers: Int) {
            piles = Array(repeating: [], count: readers)
            open = Array(repeating: 0, count: roots)
            totals = Array(repeating: Found(), count: roots)
        }

        /// The next folder to read, or nil when every folder has been read.
        func next(_ reader: Int) -> (root: Int, path: RawPath)? {
            condition.lock(); defer { condition.unlock() }
            while piles[reader].isEmpty {
                let largest = piles.indices.max { piles[$0].count < piles[$1].count }!
                if !piles[largest].isEmpty {
                    let half = (piles[largest].count + 1) / 2
                    piles[reader] = Array(piles[largest].prefix(half))
                    piles[largest].removeFirst(half)
                } else if reading > 0 {
                    condition.wait()
                } else {
                    return nil
                }
            }
            reading += 1
            return piles[reader].removeLast()
        }

        /// Records what a folder from `next` holds. True if it was the last one of its root.
        func finish(_ folder: (root: Int, path: RawPath), found: Found, reader: Int) -> Bool {
            condition.lock(); defer { condition.unlock() }
            reading -= 1
            open[folder.root] -= 1
            return add(found, folder.root, reader)
        }

        /// Records a root itself. True if there is nothing to read in it.
        func record(_ found: Found, root: Int, reader: Int) -> Bool {
            condition.lock(); defer { condition.unlock() }
            return add(found, root, reader)
        }

        private func add(_ found: Found, _ root: Int, _ reader: Int) -> Bool {
            totals[root].allocated += found.allocated
            totals[root].links.merge(found.links) { first, _ in first }
            open[root] += found.folders.count
            piles[reader] += found.folders.map { (root, $0) }
            if reading == 0 || !found.folders.isEmpty { condition.broadcast() }
            return open[root] == 0
        }
    }
}
