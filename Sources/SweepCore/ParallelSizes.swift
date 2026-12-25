import Foundation

extension FS {
    /// More threads read faster only up to a point: past this, they mostly wait for each other in the kernel.
    private static let readers = 8

    /// On-disk sizes of several files and folders, read by several threads at once.
    ///
    /// A file linked into two of them counts for the first, whichever thread sees it first.
    /// Folders in `skipping` count as empty. Stops early if the current task is cancelled.
    /// With an `index`, folders that haven't changed since they were last read are only read `again` if asked.
    ///
    /// Meanwhile it calls these from any thread, one at a time: `onError(index, error)`, `progress(path, sizes)`
    /// about ten times a second, and `finished(index, sizes)` once a root has been read. `sizes` has what was found
    /// in each root so far. A finished one can still go down until those before it are finished too, since a file
    /// in it may turn out to be linked into one of them.
    public static func sizes(of roots: [URL], skipping: [String] = [], index: FolderIndex? = nil, again: Bool = false, onError: ((Int, Error) -> Void)? = nil,
                             progress: ((String, [Int64]) -> Void)? = nil, finished: ((Int, [Int64]) -> Void)? = nil) -> [Int64] {
        read(roots, skipping: skipping, tree: index?.current(), again: again, search: nil, onError: onError,
             progress: progress.map { report in { path, queue in report(path, queue.sizes) } }, finished: finished).sizes
    }

    /// Which files `files(in:)` looks for: regular ones at least this large, on disk or in length.
    struct Search {
        let minSize: Int64
        let logical: Bool
        let skipHidden: Bool
    }

    /// Files in some folders, in the order a walk through one folder after the other meets them, each file once.
    /// Packages count as one item, so files in them are left out. `progress` gets the number of items so far.
    static func files(in roots: [URL], skipping: [String] = [], index: FolderIndex? = nil, again: Bool = false, _ search: Search, progress: ((Int) -> Void)? = nil) -> [FoundFile] {
        let queue = read(roots, skipping: skipping, tree: search.minSize >= FolderRecord.largeFile ? index?.current() : nil,
                         again: again, search: search, onError: nil, progress: progress.map { report in { _, queue in report(queue.items) } }, finished: nil)
        progress?(queue.items)
        var seen: [dev_t: Set<UInt64>] = [:]
        return queue.files.sorted { $0.order.lexicographicallyPrecedes($1.order) }.compactMap { file in
            // It may have changed since, and its dates are still missing.
            var st = stat()
            guard lstat(file.path + [0], &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  (search.logical ? st.st_size : st.st_blocks * 512) >= search.minSize,
                  seen[st.st_dev, default: []].insert(st.st_ino).inserted else { return nil }
            return FoundFile(path: String(cString: file.path + [0]), stat: st)
        }
    }

    /// Where storage is mounted, and whether it is on a disk of this Mac.
    static func mounts() -> [(path: String, isDisk: Bool)] {
        var list: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&list, MNT_NOWAIT)
        defer { free(list) }
        func text<T>(_ field: T) -> String { withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        return (0..<Int(count)).map { (text(list![$0].f_mntonname), text(list![$0].f_mntfromname).hasPrefix("/dev/")) }
    }

    /// Where storage is mounted that isn't on a disk of this Mac, such as a connected iPhone or a server.
    static func remoteMounts() -> [String] { mounts().filter { !$0.isDisk }.map(\.path) }

    /// Reads every folder in `roots` once, with several threads. Leaves out those that `tree` remembers, unless `again`, and adds the others to it.
    static func read(_ roots: [URL], skipping: [String], tree: FolderTree?, again: Bool, search: Search?, onError: ((Int, Error) -> Void)?,
                     progress: ((String, FolderQueue) -> Void)?, finished: ((Int, [Int64]) -> Void)?) -> FolderQueue {
        let queue = FolderQueue(roots: roots.count, readers: readers)
        let calls = NSLock()
        func record(_ found: Found, in folder: Folder, _ reader: Int) {
            if let onError, !found.errors.isEmpty { calls.withLock { found.errors.forEach { onError(folder.root, error($0)) } } }
            if queue.record(found, in: folder, reader: reader), let finished { calls.withLock { finished(folder.root, queue.sizes) } }
        }
        let skipping = skipping.map { RawPath($0) }
        for (i, root) in roots.enumerated() {
            var found = Found()
            let path = RawPath(root.path), parent = Folder(root: i, path: [], order: [], node: 0)
            var st = stat()
            if lstat(path + [0], &st) != 0 {
                found.errors.append(errno)
            } else if st.st_mode & S_IFMT == S_IFDIR {
                found.allocated = Int64(st.st_blocks) * 512
                if !skipping.contains(path) {
                    var folders = Batch(parent: parent)
                    folders.add(path + [0], position: UInt32(i), node: tree.map { node(for: path, st, in: $0) } ?? 0)
                    found.folders = [folders]
                }
            } else if st.st_mode & S_IFMT != S_IFLNK {
                if st.st_nlink > 1 { found.links = [(st.st_dev, st.st_ino, st.st_blocks)] } else { found.allocated = Int64(st.st_blocks) * 512 }
            }
            record(found, in: parent, i % readers)
        }
        withUnsafeCurrentTask { task in
            DispatchQueue.concurrentPerform(iterations: readers) { reader in
                let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 16, alignment: 16)
                defer { buffer.deallocate() }
                var last = ContinuousClock.now
                while let folder = queue.next(reader) {
                    if task?.isCancelled == true { queue.stop(); break }
                    var walk = Walk(search: search, skipping: skipping, again: again)
                    read(folder, tree, buffer, &walk)
                    record(walk.found, in: folder, reader)
                    if reader == 0, let progress, last.duration(to: .now) >= .milliseconds(100) {
                        calls.withLock { progress(String(cString: folder.path + [0]), queue) }
                        last = .now
                    }
                }
            }
        }
        return queue
    }

    /// Only for folders whose changes macOS reports, which it does by their real path.
    private static func node(for path: RawPath, _ st: stat, in tree: FolderTree) -> UInt32 {
        guard let real = realpath(path + [0], nil) else { return 0 }
        defer { free(real) }
        return RawPath(real) == path ? tree.node(for: path, FolderID(st, home: tree.home)) : 0
    }

    private static func read(_ folder: Folder, _ tree: FolderTree?, _ buffer: UnsafeMutableRawBufferPointer, _ walk: inout Walk) {
        let tree = folder.node == 0 ? nil : tree
        var marks = 0
        if let tree {
            guard let needed = tree.walk(folder, &walk) else { return }
            marks = needed
        }
        var error: Int32 = 0
        guard let record = FolderRecord(reading: folder.path, home: tree?.home ?? 0, largeFile: min(walk.search?.minSize ?? .max, FolderRecord.largeFile),
                                        buffer: buffer, error: &error) else { return walk.found.errors.append(error) }
        walk.found.errors = record.errors
        if let tree {
            tree.store(record, of: folder, since: marks, &walk)
        } else {
            record.bytes.withUnsafeBufferPointer { walk.go(folder, $0.baseAddress!, on: record.device, in: nil) }
        }
    }

    struct Folder {
        let root: Int
        let path: RawPath
        /// The positions, each in its parent, of the folders that lead here. They sort as a walk goes.
        let order: [UInt32]
        /// Where a tree keeps it, or zero.
        let node: UInt32
    }

    /// Folders beside each other that wait to be read. There can be very many, so they share the path of their
    /// parent, and their names share one array.
    struct Batch {
        let parent: Folder
        /// Each name ends in a zero.
        private var names: RawPath = []
        private var positions: [UInt32] = []
        private var nodes: [UInt32] = []
        var count: Int { nodes.count }

        init(parent: Folder) { self.parent = parent }

        /// `name` ends in a zero.
        mutating func add(_ name: some Collection<CChar>, position: UInt32, node: UInt32) {
            names += name
            positions.append(position)
            nodes.append(node)
        }

        /// Takes out the last folder.
        mutating func removeLast() -> Folder {
            names.removeLast()
            let start = names.lastIndex(of: 0).map { $0 + 1 } ?? 0
            defer { names.removeSubrange(start...) }
            let path = parent.path.isEmpty ? Array(names[start...]) : parent.path + [slash] + names[start...]
            return Folder(root: parent.root, path: path, order: parent.order + [positions.removeLast()], node: nodes.removeLast())
        }
    }

    typealias Match = (order: [UInt32], path: RawPath)

    /// What a folder and the remembered folders in it hold.
    struct Found {
        var allocated: Int64 = 0
        /// Files with more than one hard link, which may already count for another root.
        var links: [(device: dev_t, inode: UInt64, blocks: Int64)] = []
        /// Folders that still have to be read.
        var folders: [Batch] = []
        /// What a search looks at and finds.
        var items = 0
        var files: [Match] = []
        var errors: [Int32] = []
    }

    /// Goes through records, from one folder down to those that still have to be read.
    struct Walk {
        let search: Search?
        let skipping: [RawPath]
        /// Whether to read what is remembered too.
        let again: Bool
        var found = Found()
        private static let batch = 32

        /// A folder on the way down, and how far it has been looked at.
        private struct Level {
            var cursor: FolderRecord.Cursor
            /// How much of the path is its own.
            let path: Int
            var next = 0, position = 0
            /// Which of `found.folders` is for folders in this one.
            var batch: Int?
        }

        init(search: Search?, skipping: [RawPath], again: Bool) { self.search = search; self.skipping = skipping; self.again = again }

        /// `tree` has the records of all folders, the nodes that say where they are, and the disks they are on.
        mutating func go(_ folder: Folder, _ record: UnsafePointer<UInt8>, on device: dev_t,
                         in tree: (bytes: UnsafePointer<UInt8>, nodes: UnsafePointer<FolderTree.Node>, disks: [dev_t])?) {
            var path = folder.path, order = folder.order
            var levels = [Level(cursor: count(record, on: device, path, order), path: path.count)]
            while let level = levels.indices.last {
                let i = levels[level].next
                guard i < levels[level].cursor.header.folders else { levels.removeLast(); continue }
                let (step, name) = levels[level].cursor.folder()
                levels[level].next += 1
                levels[level].position += step
                if let search, name.pointee == dot && search.skipHidden || strchr(name, Int32(dot)) != nil && isPackage(String(cString: name)) { continue }
                let position = UInt32(levels[level].position), text = UnsafeBufferPointer(start: name, count: strlen(name) + 1)
                path.removeLast(path.count - levels[level].path)
                path.append(slash)
                path += text.dropLast()
                if skipping.contains(path) { continue }
                order.removeLast(order.count - folder.order.count - level)
                var node = levels[level].cursor.firstNode
                if node != 0, let tree {
                    node += UInt32(i)
                    let known = tree.nodes[Int(node)]
                    if !again && known.record != 0 && !known.isStale && !known.isDated {
                        order.append(position)
                        levels.append(Level(cursor: count(tree.bytes + Int(known.record), on: tree.disks[Int(known.disk)], path, order), path: path.count))
                        continue
                    }
                }
                if levels[level].batch.map({ found.folders[$0].count == Self.batch }) ?? true {
                    levels[level].batch = found.folders.count
                    found.folders.append(Batch(parent: Folder(root: folder.root, path: Array(path[..<levels[level].path]), order: order, node: 0)))
                }
                found.folders[levels[level].batch!].add(text, position: position, node: node)
            }
        }

        /// Counts what is directly in a folder, up to the folders in it.
        private mutating func count(_ record: UnsafePointer<UInt8>, on device: dev_t, _ path: RawPath, _ order: [UInt32]) -> FolderRecord.Cursor {
            var cursor = FolderRecord.Cursor(record)
            let header = cursor.header
            guard let search else {
                found.allocated += header.blocks * 512
                for _ in 0..<header.links {
                    let link = cursor.link()
                    found.links.append((device, link.inode, link.blocks))
                }
                for _ in 0..<header.files { _ = cursor.file() }
                return cursor
            }
            found.items += header.visible + (search.skipHidden ? 0 : header.hidden)
            for _ in 0..<header.links { _ = cursor.link() }
            var position = 0
            for _ in 0..<header.files {
                let file = cursor.file()
                position += file.position
                guard (search.logical ? file.length : file.onDisk) >= search.minSize, !(search.skipHidden && file.name.pointee == dot) else { continue }
                found.files.append((order + [UInt32(position)], path + [slash] + RawPath(file.name)))
            }
            return cursor
        }
    }

    /// Folders waiting to be read, and what has been found under each root.
    ///
    /// Each reader has its own pile and works through one subtree at a time. Two readers in neighboring
    /// folders would wait for the same file system nodes, so one that runs out takes the older half of the
    /// largest pile, which is the part farthest from where its owner is.
    final class FolderQueue: @unchecked Sendable {
        private let condition = NSCondition()
        private var piles: [[Batch]]
        private var reading = 0
        /// Folders of each root that are waiting or being read.
        private var open: [Int]
        /// The root each hard-linked file counts for: the first one in the list that has turned up so far.
        /// There can be hundreds of thousands, so each takes little space.
        private var owners: [dev_t: [UInt64: Owner]] = [:]
        private var totals: [Int64]
        private var looked = 0
        private var matches: [Match] = []
        private var stopped = false
        var sizes: [Int64] { condition.withLock { totals } }
        var items: Int { condition.withLock { looked } }
        var files: [Match] { condition.withLock { matches } }

        private struct Owner {
            /// The root in the upper 24 bits, the file's blocks in the lower 40: enough for 562 TB.
            private let bits: UInt64
            init(root: Int, blocks: Int64) { bits = UInt64(root) << 40 | UInt64(blocks) & (1 << 40 - 1) }
            var root: Int { Int(bits >> 40) }
            var bytes: Int64 { Int64(bits & (1 << 40 - 1)) * 512 }
        }

        init(roots: Int, readers: Int) {
            piles = Array(repeating: [], count: readers)
            open = Array(repeating: 0, count: roots)
            totals = Array(repeating: 0, count: roots)
        }

        /// The next folder to read, or nil when every folder has been read.
        func next(_ reader: Int) -> Folder? {
            condition.lock(); defer { condition.unlock() }
            while !stopped && piles[reader].isEmpty {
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
            if stopped { return nil }
            reading += 1
            let last = piles[reader].count - 1
            let folder = piles[reader][last].removeLast()
            if piles[reader][last].count == 0 { piles[reader].removeLast() }
            return folder
        }

        /// Makes `next` return nil from now on.
        func stop() { condition.withLock { stopped = true; condition.broadcast() } }

        /// Records what a folder from `next` holds, or a root itself if the folder has no path.
        /// Returns whether everything in the root has been read.
        func record(_ found: Found, in folder: Folder, reader: Int) -> Bool {
            condition.lock(); defer { condition.unlock() }
            let root = folder.root
            if !folder.path.isEmpty { reading -= 1; open[root] -= 1 }
            looked += found.items
            matches += found.files
            totals[root] += found.allocated
            for link in found.links {
                if let owner = owners[link.device]?[link.inode] {
                    if owner.root <= root { continue }
                    totals[owner.root] -= owner.bytes
                }
                owners[link.device, default: [:]][link.inode] = Owner(root: root, blocks: link.blocks)
                totals[root] += link.blocks * 512
            }
            for folders in found.folders { open[root] += folders.count }
            piles[reader] += found.folders
            if reading == 0 || !found.folders.isEmpty { condition.broadcast() }
            return open[root] == 0
        }
    }
}
