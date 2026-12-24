import Foundation

extension FS {
    /// More threads read faster only up to a point: past this, they mostly wait for each other in the kernel.
    private static let readers = 8

    /// On-disk sizes of several files and folders, read by several threads at once.
    ///
    /// A file linked into two of them counts for the first, whichever thread sees it first.
    /// Folders in `skipping` count as empty. Stops early if the current task is cancelled.
    ///
    /// Meanwhile it calls these from any thread, one at a time: `onError(index, error)`, `progress(path, sizes)`
    /// about ten times a second, and `finished(index, sizes)` once a root has been read. `sizes` has what was found
    /// in each root so far. A finished one can still go down until those before it are finished too, since a file
    /// in it may turn out to be linked into one of them.
    public static func sizes(of roots: [URL], skipping: [String] = [], onError: ((Int, Error) -> Void)? = nil,
                      progress: ((String, [Int64]) -> Void)? = nil, finished: ((Int, [Int64]) -> Void)? = nil) -> [Int64] {
        read(roots, skipping: skipping, search: nil, onError: onError,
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
    static func files(in roots: [URL], skipping: [String] = [], _ search: Search, progress: ((Int) -> Void)? = nil) -> [FoundFile] {
        let queue = read(roots, skipping: skipping, search: search, onError: nil,
                         progress: progress.map { report in { _, queue in report(queue.items) } }, finished: nil)
        progress?(queue.items)
        var seen: [dev_t: Set<UInt64>] = [:]
        return queue.files.sorted { $0.order.lexicographicallyPrecedes($1.order) }
            .filter { seen[$0.stat.st_dev, default: []].insert($0.stat.st_ino).inserted }
            .map { FoundFile(path: $0.path, stat: $0.stat) }
    }

    /// Where storage is mounted that isn't on a disk of this Mac, such as a connected iPhone or a server.
    static func remoteMounts() -> [String] {
        var list: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&list, MNT_NOWAIT)
        defer { free(list) }
        func text<T>(_ field: T) -> String { withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        return (0..<Int(count)).compactMap { i in
            text(list![i].f_mntfromname).hasPrefix("/dev/") ? nil : text(list![i].f_mntonname)
        }
    }

    /// Reads every folder in `roots` once, with several threads.
    private static func read(_ roots: [URL], skipping: [String], search: Search?, onError: ((Int, Error) -> Void)?,
                             progress: ((String, FolderQueue) -> Void)?, finished: ((Int, [Int64]) -> Void)?) -> FolderQueue {
        let queue = FolderQueue(roots: roots.count, readers: readers)
        let calls = NSLock()
        func record(_ found: Found, in folder: Folder, _ reader: Int) {
            if let onError, !found.errors.isEmpty { calls.withLock { found.errors.forEach { onError(folder.root, error($0)) } } }
            if queue.record(found, in: folder, reader: reader), let finished { calls.withLock { finished(folder.root, queue.sizes) } }
        }
        for (i, root) in roots.enumerated() {
            var found = Found(position: search.map { _ in UInt32(i) })
            let parent = Folder(root: i, path: [], order: [])
            root.path.withCString { path in
                var st = stat()
                if lstat(path, &st) != 0 { found.errors.append(errno) } else if search == nil || st.st_mode & S_IFMT == S_IFDIR {
                    found.count(st, name: path, in: parent)
                }
            }
            record(found, in: parent, i % readers)
        }
        let skipping = skipping.map { Array($0.utf8CString.dropLast()) }
        withUnsafeCurrentTask { task in
            DispatchQueue.concurrentPerform(iterations: readers) { reader in
                let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 16, alignment: 16)
                defer { buffer.deallocate() }
                var last = ContinuousClock.now
                while let folder = queue.next(reader) {
                    if task?.isCancelled == true { queue.stop(); break }
                    let found = skipping.contains(folder.path) ? Found()
                        : bulkContents(of: folder, search, buffer: buffer) ?? contents(of: folder, search)
                    record(found, in: folder, reader)
                    if reader == 0, let progress, last.duration(to: .now) >= .milliseconds(100) {
                        calls.withLock { progress(String(cString: folder.path + [0]), queue) }
                        last = .now
                    }
                }
            }
        }
        return queue
    }

    /// A path as the file system spells it, without a terminating zero. Names needn't be valid UTF-8.
    private typealias RawPath = [CChar]

    private struct Folder {
        let root: Int
        let path: RawPath
        /// For a search: the positions, each in its parent, of the folders that lead here. They sort as a walk goes.
        let order: [UInt32]
    }

    /// Folders beside each other that wait to be read. There can be very many, so they share the path of their
    /// parent, and their names share one array.
    private struct Batch {
        let parent: Folder
        /// Each name ends in a zero.
        var names: RawPath = []
        /// Empty unless it's a search.
        var positions: [UInt32] = []

        /// Takes out the last folder.
        mutating func removeLast() -> Folder {
            names.removeLast()
            let start = names.lastIndex(of: 0).map { $0 + 1 } ?? 0
            defer { names.removeSubrange(start...) }
            let path = parent.path.isEmpty ? Array(names[start...]) : parent.path + [CChar(UInt8(ascii: "/"))] + names[start...]
            return Folder(root: parent.root, path: path, order: positions.popLast().map { parent.order + [$0] } ?? [])
        }
    }

    private typealias Match = (order: [UInt32], path: String, stat: stat)

    /// What one folder holds.
    private struct Found {
        /// For a search: where in its folder the current entry is.
        var position: UInt32?
        var allocated: Int64 = 0
        /// Files with more than one hard link, which may already count for another root.
        var links: [(dev: dev_t, ino: UInt64, blocks: Int64)] = []
        /// The folders in it, up to `batch` in each.
        var folders: [Batch] = []
        var folderCount = 0
        /// What a search looks at and finds.
        var items = 0
        var files: [Match] = []
        var errors: [Int32] = []
        private static let batch = 32

        /// Counts one entry of `folder`, or looks at it for a search. `known` is what is known of its `stat`.
        mutating func add(_ name: UnsafePointer<CChar>, _ known: stat?, in folder: Folder, _ fd: Int32, _ search: Search?) {
            position? += 1
            func complete() -> stat? {
                var st = stat()
                return fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 ? st : nil
            }
            guard let st = known ?? complete() else { errors.append(errno); return }
            if let search { match(st, name: name, in: folder, search, complete: complete) } else { count(st, name: name, in: folder) }
        }

        mutating func count(_ st: stat, name: UnsafePointer<CChar>, in folder: Folder) {
            let blocks = Int64(st.st_blocks) * 512
            switch st.st_mode & S_IFMT {
            case S_IFLNK: break
            case S_IFDIR: allocated += blocks; addFolder(name, in: folder)
            case _ where st.st_nlink > 1: links.append((st.st_dev, st.st_ino, st.st_blocks))
            default: allocated += blocks
            }
        }

        /// The same for a search. `complete` gives the whole `stat` of a file, which has its dates.
        mutating func match(_ st: stat, name: UnsafePointer<CChar>, in folder: Folder, _ search: Search, complete: () -> stat?) {
            if search.skipHidden && name.pointee == CChar(UInt8(ascii: ".")) { return }
            items += 1
            func wanted(_ st: stat) -> Bool {
                st.st_mode & S_IFMT == S_IFREG && (search.logical ? st.st_size : st.st_blocks * 512) >= search.minSize
            }
            switch st.st_mode & S_IFMT {
            case S_IFDIR: if strchr(name, Int32(UInt8(ascii: "."))) == nil || !isPackage(String(cString: name)) { addFolder(name, in: folder) }
            case S_IFREG where wanted(st):
                // It may have been replaced since.
                guard let position, let st = complete(), wanted(st) else { return }
                files.append((folder.order + [position], String(cString: folder.path + [0]) + "/" + String(cString: name), st))
            default: break
            }
        }

        private mutating func addFolder(_ name: UnsafePointer<CChar>, in folder: Folder) {
            if folderCount % Self.batch == 0 { folders.append(Batch(parent: folder)) }
            folders[folders.count - 1].names += UnsafeBufferPointer(start: name, count: strlen(name) + 1)
            if let position { folders[folders.count - 1].positions.append(position) }
            folderCount += 1
        }
    }

    /// Reads one folder, not the folders in it, through a buffer of fixed size. `fts` gets its sizes from
    /// the same call, but keeps a record of every entry in a folder: too much with several readers.
    /// Nil if the file system fails partway, since what it left out is unknown.
    private static func bulkContents(of folder: Folder, _ search: Search?, buffer: UnsafeMutableRawBufferPointer) -> Found? {
        var found = Found(position: search.map { _ in 0 })
        let fd = open(folder.path + [0], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { found.errors.append(errno); return found }
        defer { close(fd) }
        var wanted = attrlist()
        wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = ATTR_CMN_RETURNED_ATTRS | attrgroup_t(ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_FILEID)
        wanted.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS | ATTR_DIR_ALLOCSIZE)
        wanted.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH)
        while true {
            let count = getattrlistbulk(fd, &wanted, buffer.baseAddress!, buffer.count, 0)
            guard count > 0 else { return count == 0 ? found : nil }
            var entry = UnsafeRawPointer(buffer.baseAddress!)
            for _ in 0..<count {
                let (name, bulk) = parse(entry, wanted)
                entry += Int(entry.loadUnaligned(as: UInt32.self))
                guard let name else { continue }
                found.add(name, bulk, in: folder, fd, search)
            }
        }
    }

    /// The same, one entry at a time.
    private static func contents(of folder: Folder, _ search: Search?) -> Found {
        var found = Found(position: search.map { _ in 0 })
        let fd = open(folder.path + [0], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { found.errors.append(errno); return found }
        guard let entries = fdopendir(fd) else { found.errors.append(errno); close(fd); return found }
        defer { closedir(entries) }
        while true {
            errno = 0
            guard let entry = readdir(entries) else { break }
            let name = name(of: entry)
            if strcmp(name, ".") != 0 && strcmp(name, "..") != 0 { found.add(name, nil, in: folder, fd, search) }
        }
        if errno != 0 { found.errors.append(errno) }
        return found
    }

    private static func name(of entry: UnsafeMutablePointer<dirent>) -> UnsafePointer<CChar> {
        UnsafeRawPointer(entry).advanced(by: MemoryLayout<dirent>.offset(of: \.d_name)!).assumingMemoryBound(to: CChar.self)
    }

    /// The name of one `getattrlistbulk` entry, and the parts of its `stat` that sizes need.
    /// No `stat` if the file system left something out or another volume is mounted there.
    private static func parse(_ entry: UnsafeRawPointer, _ wanted: attrlist) -> (name: UnsafePointer<CChar>?, stat: stat?) {
        // Attributes follow in the order of their bits, each only if it was returned.
        let returned = entry.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
        var next = entry + 4 + MemoryLayout<attribute_set_t>.size
        func take<T>(_ type: T.Type) -> T {
            defer { next += MemoryLayout<T>.size }
            return next.loadUnaligned(as: type)
        }
        guard returned.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 else { return (nil, nil) }
        let field = next
        let name = (field + Int(take(attrreference_t.self).attr_dataoffset)).assumingMemoryBound(to: CChar.self)
        guard returned.commonattr | ATTR_CMN_RETURNED_ATTRS == wanted.commonattr else { return (name, nil) }
        var st = stat()
        st.st_dev = take(dev_t.self)
        let type = take(fsobj_type_t.self)
        st.st_ino = take(UInt64.self)
        switch type {
        case VLNK.rawValue:
            st.st_mode = S_IFLNK
        case VDIR.rawValue where returned.dirattr == wanted.dirattr:
            st.st_mode = S_IFDIR
            guard take(UInt32.self) & UInt32(DIR_MNTSTATUS_MNTPOINT) == 0 else { return (name, nil) }
            st.st_blocks = (take(off_t.self) + 511) / 512
        case VREG.rawValue where returned.fileattr == wanted.fileattr:
            st.st_mode = S_IFREG
            st.st_nlink = nlink_t(clamping: take(UInt32.self))
            st.st_blocks = (take(off_t.self) + 511) / 512
            st.st_size = take(off_t.self)
        default:
            return (name, nil)
        }
        return (name, st)
    }

    /// Folders waiting to be read, and what has been found under each root.
    ///
    /// Each reader has its own pile and works through one subtree at a time. Two readers in neighboring
    /// folders would wait for the same file system nodes, so one that runs out takes the older half of the
    /// largest pile, which is the part farthest from where its owner is.
    private final class FolderQueue: @unchecked Sendable {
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
            if piles[reader][last].names.isEmpty { piles[reader].removeLast() }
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
                if let owner = owners[link.dev]?[link.ino] {
                    if owner.root <= root { continue }
                    totals[owner.root] -= owner.bytes
                }
                owners[link.dev, default: [:]][link.ino] = Owner(root: root, blocks: link.blocks)
                totals[root] += link.blocks * 512
            }
            open[root] += found.folderCount
            piles[reader] += found.folders
            if reading == 0 || !found.folders.isEmpty { condition.broadcast() }
            return open[root] == 0
        }
    }
}
