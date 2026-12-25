import Foundation

/// A path as the file system spells it, without a terminating zero. Names needn't be valid UTF-8.
typealias RawPath = [CChar]

/// Tells folders apart whatever they are called. Stays the same after a restart for those on the disk that macOS runs from,
/// which is `home`. Other disks may get another number then.
struct FolderID: Hashable {
    private let bits: UInt64

    init(_ st: stat, home: dev_t) {
        bits = st.st_dev == home ? st.st_ino : 1 << 63 | (st.st_ino &* 0x9e3779b97f4a7c15) ^ UInt64(UInt32(bitPattern: st.st_dev))
    }
}

/// What one folder holds, as far as a scan can need it, in a few dozen bytes: total size, folders, files with
/// several hard links and large files. A `FolderTree` keeps the same bytes.
struct FolderRecord {
    /// Files this large, on disk or in length, are kept with their names.
    static let largeFile: Int64 = 1_000_000

    struct Header {
        var blocks: Int64 = 0
        var visible = 0, hidden = 0
        var folders = 0, links = 0, files = 0
    }

    /// The first bytes say which node of a tree is the first folder in it. The others follow that one. Zero if they have none.
    /// The next ones are the date.
    static let fixedSize = 8
    private(set) var bytes: [UInt8] = []
    /// What the folder is, and each folder in it.
    let id: FolderID
    private(set) var folders: [FolderID] = []
    /// Where the files in it are stored.
    let device: dev_t
    private(set) var hasLinks = false
    private(set) var errors: [Int32] = []

    /// When something was last added, removed or renamed in a folder, in a few bytes. Other dates give others, nearly always.
    static func date(_ st: stat) -> UInt32 { UInt32(truncatingIfNeeded: st.st_mtimespec.tv_sec &* 1_000_000_007 &+ st.st_mtimespec.tv_nsec) }

    /// Reads one folder, not the folders in it, through a buffer of fixed size. `fts` gets its sizes from
    /// the same call, but keeps a record of every entry in a folder: too much with several readers.
    /// `home` is the disk that macOS runs from. Nil if the folder can't be opened.
    init?(reading path: RawPath, home: dev_t = 0, largeFile: Int64 = Self.largeFile, buffer: UnsafeMutableRawBufferPointer, error: inout Int32) {
        let fd = open(path + [0], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { error = errno; return nil }
        defer { close(fd) }
        // Before it is read: a later change gives it another date.
        var st = stat()
        fstat(fd, &st)
        id = FolderID(st, home: home)
        device = st.st_dev
        var builder = Builder(fd: fd, home: home, largeFile: largeFile)
        if !builder.readAtOnce(buffer) {
            builder = Builder(fd: fd, home: home, largeFile: largeFile)
            builder.readOneByOne(path)
        }
        bytes = builder.encoded(Self.date(st))
        hasLinks = builder.header.links > 0
        folders = builder.ids
        errors = builder.errors
    }

    /// Gathers what a folder holds.
    private struct Builder {
        let fd: Int32
        let home: dev_t
        let largeFile: Int64
        var header = Header()
        var position = 0
        var folders = Section(), links = Section(), files = Section()
        var ids: [FolderID] = []
        var errors: [Int32] = []

        struct Section {
            var bytes: [UInt8] = []
            var last = 0
            mutating func add(position: Int) { bytes.appendNumber(UInt64(position - last)); last = position }
        }

        init(fd: Int32, home: dev_t, largeFile: Int64) { self.fd = fd; self.home = home; self.largeFile = largeFile }

        /// `known` is what is known of the entry's `stat`.
        mutating func add(_ name: UnsafePointer<CChar>, _ known: stat?) {
            position += 1
            var st = known ?? stat()
            if known == nil, fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) != 0 { errors.append(errno); return }
            if name.pointee == CChar(UInt8(ascii: ".")) { header.hidden += 1 } else { header.visible += 1 }
            let type = st.st_mode & S_IFMT
            if type == S_IFLNK { return }
            if type == S_IFDIR {
                header.blocks += st.st_blocks
                header.folders += 1
                folders.add(position: position)
                folders.bytes.appendName(name)
                ids.append(FolderID(st, home: home))
                return
            }
            if st.st_nlink > 1 {
                header.links += 1
                links.bytes.appendNumber(st.st_ino)
                links.bytes.appendNumber(UInt64(st.st_blocks))
            } else {
                header.blocks += st.st_blocks
            }
            if type == S_IFREG, max(st.st_size, st.st_blocks * 512) >= largeFile {
                header.files += 1
                files.add(position: position)
                files.bytes.appendName(name)
                files.bytes.appendNumber(UInt64(st.st_blocks))
                files.bytes.appendNumber(UInt64(st.st_size))
            }
        }

        func encoded(_ date: UInt32) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: MemoryLayout<UInt32>.size)
            withUnsafeBytes(of: date) { bytes += $0 }
            bytes.reserveCapacity(32 + folders.bytes.count + links.bytes.count + files.bytes.count)
            for number in [Int(header.blocks), header.visible, header.hidden, header.folders, header.links, header.files] {
                bytes.appendNumber(UInt64(number))
            }
            return bytes + links.bytes + files.bytes + folders.bytes
        }

        /// False if the file system fails partway, since what it left out is unknown.
        mutating func readAtOnce(_ buffer: UnsafeMutableRawBufferPointer) -> Bool {
            var wanted = attrlist()
            wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            wanted.commonattr = ATTR_CMN_RETURNED_ATTRS | attrgroup_t(ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_FILEID)
            wanted.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS | ATTR_DIR_ALLOCSIZE)
            wanted.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH)
            while true {
                let count = getattrlistbulk(fd, &wanted, buffer.baseAddress!, buffer.count, 0)
                guard count > 0 else { return count == 0 }
                var entry = UnsafeRawPointer(buffer.baseAddress!)
                for _ in 0..<count {
                    let (name, bulk) = Self.parse(entry, wanted)
                    entry += Int(entry.loadUnaligned(as: UInt32.self))
                    if let name { add(name, bulk) }
                }
            }
        }

        mutating func readOneByOne(_ path: RawPath) {
            // Not a copy of `fd`: that would go on where the first attempt stopped.
            let own = open(path + [0], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard own >= 0 else { errors.append(errno); return }
            guard let entries = fdopendir(own) else { errors.append(errno); close(own); return }
            defer { closedir(entries) }
            while true {
                errno = 0
                guard let entry = readdir(entries) else { break }
                let name = UnsafeRawPointer(entry).advanced(by: MemoryLayout<dirent>.offset(of: \.d_name)!).assumingMemoryBound(to: CChar.self)
                if strcmp(name, ".") != 0 && strcmp(name, "..") != 0 { add(name, nil) }
            }
            if errno != 0 { errors.append(errno) }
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
    }

    /// Reads the bytes of a record from front to back: the header, then links, files and folders.
    struct Cursor {
        private(set) var next: UnsafePointer<UInt8>
        let firstNode, date: UInt32
        let header: Header

        init(_ start: UnsafePointer<UInt8>) {
            firstNode = UnsafeRawPointer(start).loadUnaligned(as: UInt32.self)
            date = UnsafeRawPointer(start).loadUnaligned(fromByteOffset: 4, as: UInt32.self)
            next = start + FolderRecord.fixedSize
            var header = Header()
            header.blocks = Int64(Self.number(&next))
            header.visible = Int(Self.number(&next)); header.hidden = Int(Self.number(&next))
            header.folders = Int(Self.number(&next)); header.links = Int(Self.number(&next)); header.files = Int(Self.number(&next))
            self.header = header
        }

        private static func number(_ next: inout UnsafePointer<UInt8>) -> UInt64 {
            var value: UInt64 = 0, shift: UInt64 = 0
            while true {
                let byte = next.pointee
                next += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte < 0x80 { return value }
                shift += 7
            }
        }

        mutating func number() -> Int { Int(Self.number(&next)) }

        mutating func link() -> (inode: UInt64, blocks: Int64) { (Self.number(&next), Int64(Self.number(&next))) }

        /// `position` counts from the file before.
        mutating func file() -> (position: Int, name: UnsafePointer<CChar>, onDisk: Int64, length: Int64) {
            (number(), name(), Int64(number()) * 512, Int64(number()))
        }

        /// `position` counts from the folder before.
        mutating func folder() -> (position: Int, name: UnsafePointer<CChar>) { (number(), name()) }

        mutating func skipToFolders() {
            for _ in 0..<header.links { _ = link() }
            for _ in 0..<header.files { _ = file() }
        }

        mutating func name() -> UnsafePointer<CChar> {
            let name = UnsafeRawPointer(next).assumingMemoryBound(to: CChar.self)
            next += strlen(name) + 1
            return name
        }
    }
}

extension [UInt8] {
    /// Seven bits at a time, lowest first.
    mutating func appendNumber(_ number: UInt64) {
        var rest = number
        while rest >= 0x80 { append(UInt8(truncatingIfNeeded: rest) | 0x80); rest >>= 7 }
        append(UInt8(rest))
    }

    /// With its terminating zero.
    mutating func appendName(_ name: UnsafePointer<CChar>) {
        append(contentsOf: UnsafeRawBufferPointer(start: name, count: strlen(name) + 1))
    }
}
