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
                if lstat(path, &st) == 0 { found.count(st, name: path) }
            }
            if queue.record(found, root: i, reader: i % readers) { finished?(i) }
        }
        DispatchQueue.concurrentPerform(iterations: readers) { reader in
            let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 16, alignment: 16)
            defer { buffer.deallocate() }
            while let folder = queue.next(reader) {
                let path = folder.path
                let found = bulkContents(of: path, buffer: buffer) ?? contents(of: path)
                if queue.finish(folder, path: path, found: found, reader: reader) { finished?(folder.root) }
            }
        }
        return queue.totals
    }

    /// A path as the file system spells it, without a terminating zero. Names needn't be valid UTF-8.
    private typealias RawPath = [CChar]

    /// A folder to read. Those beside each other share the path of their parent, as there can be very many.
    private struct Folder {
        let root: Int
        let parent: RawPath
        let name: RawPath
        var path: RawPath { parent.isEmpty ? name : parent + [CChar(UInt8(ascii: "/"))] + name }
    }

    /// What one folder holds.
    private struct Found {
        var allocated: Int64 = 0
        /// Files with more than one hard link, which may already count for another root.
        var links: [(dev: dev_t, ino: UInt64, blocks: Int64)] = []
        /// Names of the folders in it.
        var folders: [RawPath] = []

        mutating func count(_ st: stat, name: UnsafePointer<CChar>) {
            let blocks = Int64(st.st_blocks) * 512
            switch st.st_mode & S_IFMT {
            case S_IFLNK: break
            case S_IFDIR: allocated += blocks; folders.append(Array(UnsafeBufferPointer(start: name, count: strlen(name))))
            case _ where st.st_nlink > 1: links.append((st.st_dev, st.st_ino, st.st_blocks))
            default: allocated += blocks
            }
        }
    }

    /// Reads one folder, not the folders in it, through a buffer of fixed size. `fts` gets its sizes from
    /// the same call, but keeps a record of every entry in a folder: too much with several readers.
    /// Nil if the file system fails partway, since what it left out is unknown.
    private static func bulkContents(of folder: RawPath, buffer: UnsafeMutableRawBufferPointer) -> Found? {
        var found = Found()
        let fd = open(folder + [0], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return found }
        defer { close(fd) }
        var wanted = attrlist()
        wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = ATTR_CMN_RETURNED_ATTRS | attrgroup_t(ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_FILEID)
        wanted.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS | ATTR_DIR_ALLOCSIZE)
        wanted.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE)
        while true {
            let count = getattrlistbulk(fd, &wanted, buffer.baseAddress!, buffer.count, 0)
            guard count > 0 else { return count == 0 ? found : nil }
            var entry = UnsafeRawPointer(buffer.baseAddress!)
            for _ in 0..<count {
                let (name, bulk) = parse(entry, wanted)
                entry += Int(entry.loadUnaligned(as: UInt32.self))
                guard let name else { continue }
                var st = stat()
                if let bulk { st = bulk } else if fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) != 0 { continue }
                found.count(st, name: name)
            }
        }
    }

    /// The same, one entry at a time.
    private static func contents(of folder: RawPath) -> Found {
        var found = Found()
        let fd = open(folder + [0], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return found }
        guard let entries = fdopendir(fd) else { close(fd); return found }
        defer { closedir(entries) }
        while let entry = readdir(entries) {
            let name = UnsafeRawPointer(entry).advanced(by: MemoryLayout<dirent>.offset(of: \.d_name)!).assumingMemoryBound(to: CChar.self)
            var st = stat()
            if strcmp(name, ".") == 0 || strcmp(name, "..") == 0 || fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) != 0 { continue }
            found.count(st, name: name)
        }
        return found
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
        private var piles: [[Folder]]
        private var reading = 0
        /// Folders of each root that are waiting or being read.
        private var open: [Int]
        /// The root each hard-linked file counts for: the first one in the list that has turned up so far.
        /// There can be hundreds of thousands, so each takes little space.
        private var owners: [dev_t: [UInt64: Owner]] = [:]
        private(set) var totals: [Int64]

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
        func finish(_ folder: Folder, path: RawPath, found: Found, reader: Int) -> Bool {
            condition.lock(); defer { condition.unlock() }
            reading -= 1
            open[folder.root] -= 1
            return add(found, in: path, folder.root, reader)
        }

        /// Records a root itself. True if there is nothing to read in it.
        func record(_ found: Found, root: Int, reader: Int) -> Bool {
            condition.lock(); defer { condition.unlock() }
            return add(found, in: [], root, reader)
        }

        private func add(_ found: Found, in parent: RawPath, _ root: Int, _ reader: Int) -> Bool {
            totals[root] += found.allocated
            for link in found.links {
                if let owner = owners[link.dev]?[link.ino] {
                    if owner.root <= root { continue }
                    totals[owner.root] -= owner.bytes
                }
                owners[link.dev, default: [:]][link.ino] = Owner(root: root, blocks: link.blocks)
                totals[root] += link.blocks * 512
            }
            open[root] += found.folders.count
            for name in found.folders { piles[reader].append(Folder(root: root, parent: parent, name: name)) }
            if reading == 0 || !found.folders.isEmpty { condition.broadcast() }
            return open[root] == 0
        }
    }
}
