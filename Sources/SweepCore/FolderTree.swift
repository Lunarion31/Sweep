import Foundation

/// What folders held when they were last read, for scans that needn't read them again.
///
/// A Mac can have a million folders, so they are bytes instead of objects: about 60 for each.
/// Changes only add to those. `compacted` leaves out what they replaced.
final class FolderTree: @unchecked Sendable {
    struct Node {
        var id: FolderID
        /// Where the folder's record starts, or zero if there is none.
        var record: UInt32 = 0
        /// Which of `disks` the folder is on.
        var disk: UInt8 = 0
        /// Whether it has to be read again. What is known of the folders in it may still be right.
        var isStale = false
        /// Whether it has or had a file with several hard links. macOS doesn't always report when the last of them is
        /// removed, so such a folder has to be read again if it has another date.
        var isDated = false
    }

    private static let none = Node(id: FolderID(stat(), home: 0))

    /// The disk that macOS runs from.
    let home: dev_t
    private let lock = NSLock()
    private var bytes: [UInt8] = [0]
    private var nodes = [none]
    /// Folders whose parent hasn't been read, by the path of the parent. Paths and names are folded.
    private var tops: [RawPath: [(name: RawPath, node: UInt32)]] = [:]
    private var disks: [dev_t]
    /// Changes are only known in these folders and on these disks.
    private var watched: (folders: [RawPath], disks: Set<dev_t>) = ([], [])
    /// How many times `mark` was called.
    private var marks = 0

    init(home: dev_t) { self.home = home; disks = [home] }

    var isEmpty: Bool { lock.withLock { bytes.count == 1 } }
    var size: Int { lock.withLock { bytes.count + nodes.count * MemoryLayout<Node>.stride } }

    // MARK: Reading

    /// The node for a folder that a scan starts with, or zero if it can't be kept.
    func node(for path: RawPath, _ id: FolderID) -> UInt32 {
        lock.lock(); defer { lock.unlock() }
        guard nodes.count < UInt32.max, watched.folders.contains(where: { path.starts(with: $0) && (path.count == $0.count || path[$0.count] == slash) }),
              let (parent, name) = Self.split(path.folded) else { return 0 }
        var found: [RawPath: [UInt32]] = [:]
        if let node = find(path.folded, &found).first(where: { nodes[Int($0)].id == id }) { return node }
        nodes.append(Node(id: id))
        tops[parent, default: []].append((name, UInt32(nodes.count - 1)))
        return UInt32(nodes.count - 1)
    }

    /// Walks a folder if what it holds is known. If it has to be read first, returns the `marks` that `store` needs.
    func walk(_ folder: FS.Folder, _ walk: inout FS.Walk) -> Int? {
        var st = stat()
        let isDated = lock.withLock { nodes[Int(folder.node)].isDated }
        let date = isDated && lstat(folder.path + [0], &st) == 0 ? FolderRecord.date(st) : nil
        lock.lock(); defer { lock.unlock() }
        let node = nodes[Int(folder.node)]
        guard !walk.again, node.record != 0, !node.isStale, !node.isDated || cursor(at: node.record).date == date else { return marks }
        go(folder, node, &walk)
        return nil
    }

    /// Keeps what a folder holds, then walks it. If something was marked after `marks`, that may be about this folder.
    func store(_ record: FolderRecord, of folder: FS.Folder, since marks: Int, _ walk: inout FS.Walk) {
        lock.lock(); defer { lock.unlock() }
        // Offsets have to fit. This is tens of times more than a full disk needs.
        guard bytes.count + record.bytes.count < UInt32.max, nodes.count + record.folders.count < UInt32.max,
              let disk = number(of: record.device) else {
            return record.bytes.withUnsafeBufferPointer { walk.go(folder, $0.baseAddress!, on: record.device, in: nil) }
        }
        var node = nodes[Int(folder.node)], known: [FolderID: Node] = [:]
        if node.id != record.id { node = Node(id: record.id) }
        if node.record != 0 { forEachFolder(in: node.record) { child, _ in known[nodes[child].id] = nodes[child] } }
        if !tops.isEmpty { for top in tops.removeValue(forKey: folder.path.folded) ?? [] { known[nodes[Int(top.node)].id] = nodes[Int(top.node)] } }
        node.record = append(record.bytes[...], firstNode: record.folders.isEmpty ? 0 : UInt32(nodes.count))
        node.disk = disk
        node.isStale = marks != self.marks || !record.errors.isEmpty
        node.isDated = node.isDated || record.hasLinks
        nodes[Int(folder.node)] = node
        nodes += record.folders.map { known[$0] ?? Node(id: $0) }
        go(folder, node, &walk)
    }

    /// The place of a disk in `disks`, if its changes are known.
    private func number(of disk: dev_t) -> UInt8? {
        guard watched.disks.contains(disk) else { return nil }
        if let i = disks.firstIndex(of: disk) { return UInt8(i) }
        guard disks.count < UInt8.max else { return nil }
        disks.append(disk)
        return UInt8(disks.count - 1)
    }

    private func cursor(at record: UInt32) -> FolderRecord.Cursor {
        bytes.withUnsafeBufferPointer { FolderRecord.Cursor($0.baseAddress! + Int(record)) }
    }

    private func go(_ folder: FS.Folder, _ node: Node, _ walk: inout FS.Walk) {
        bytes.withUnsafeBufferPointer { bytes in
            nodes.withUnsafeBufferPointer { nodes in
                walk.go(folder, bytes.baseAddress! + Int(node.record), on: disks[Int(node.disk)], in: (bytes.baseAddress!, nodes.baseAddress!, disks))
            }
        }
    }

    private func append(_ record: ArraySlice<UInt8>, firstNode: UInt32) -> UInt32 {
        let start = bytes.count
        withUnsafeBytes(of: firstNode) { bytes += $0 }
        bytes += record.dropFirst(MemoryLayout<UInt32>.size)
        return UInt32(start)
    }

    // MARK: Changes

    /// From here on, changes in these folders and on these disks are known.
    func watch(_ folders: [URL], _ disks: Set<dev_t>) { lock.withLock { watched = (folders.map { RawPath($0.path) }, disks) } }

    /// Notes which folders have to be read again.
    func mark(_ changes: FileChanges) {
        lock.lock(); defer { lock.unlock() }
        marks += 1
        let replaced = Set(changes.replaced.map(\.folded))
        var found: [RawPath: [UInt32]] = [:]
        for path in replaced { for node in find(path, &found) { nodes[Int(node)].record = 0 } }
        for path in changes.folders { for node in find(path.folded, &found) { nodes[Int(node)].isStale = true } }
        // A folder may be known without those that lead to it.
        for (parent, folders) in tops where !replaced.isEmpty {
            let kept = folders.filter { !Self.isInside(parent + [slash] + $0.name, replaced) }
            tops[parent] = kept.isEmpty ? nil : kept
        }
    }

    private static func isInside(_ path: RawPath, _ folders: Set<RawPath>) -> Bool {
        folders.contains(path) || path.indices.contains { path[$0] == slash && folders.contains(Array(path[..<$0])) }
    }

    private static func split(_ path: RawPath) -> (parent: RawPath, name: RawPath)? {
        path.lastIndex(of: slash).map { (Array(path[..<$0]), Array(path[($0 + 1)...])) }
    }

    /// The nodes of a folder with a folded path: more than one if several names look the same or it was replaced.
    /// `found` keeps those looked up so far.
    private func find(_ path: RawPath, _ found: inout [RawPath: [UInt32]]) -> [UInt32] {
        if let known = found[path] { return known }
        guard let (parent, name) = Self.split(path) else { return [] }
        var all = (tops[parent] ?? []).filter { $0.name == name }.map(\.node)
        for above in find(parent, &found) where nodes[Int(above)].record != 0 {
            let text = name + [0]
            forEachFolder(in: nodes[Int(above)].record) { child, other in if isFold(text, of: other) { all.append(UInt32(child)) } }
        }
        found[path] = all
        return all
    }

    /// Calls `body` with the node and the name of each folder in a record. Returns where the record ends.
    @discardableResult
    private func forEachFolder(in record: UInt32, _ body: (Int, UnsafePointer<CChar>) -> Void) -> Int {
        bytes.withUnsafeBufferPointer { bytes in
            var cursor = FolderRecord.Cursor(bytes.baseAddress! + Int(record))
            cursor.skipToFolders()
            for i in 0..<cursor.header.folders { body(Int(cursor.firstNode) + i, cursor.folder().name) }
            return cursor.next - bytes.baseAddress!
        }
    }

    // MARK: Saving

    /// The same without what isn't in use any more.
    func compacted() -> FolderTree {
        lock.lock(); defer { lock.unlock() }
        let new = FolderTree(home: home)
        new.disks = disks
        new.watched = watched
        var open: [Int] = []
        func copy(_ node: Node) {
            if node.record != 0 { open.append(new.nodes.count) }
            new.nodes.append(node)
        }
        for (parent, names) in tops {
            for (name, node) in names {
                new.tops[parent, default: []].append((name, UInt32(new.nodes.count)))
                copy(nodes[Int(node)])
            }
        }
        while let node = open.popLast() {
            let record = new.nodes[node].record
            let first = new.nodes.count
            let end = forEachFolder(in: record) { child, _ in copy(nodes[child]) }
            new.nodes[node].record = new.append(bytes[Int(record)..<end], firstNode: new.nodes.count == first ? 0 : UInt32(first))
        }
        return new
    }

    struct Saved: Codable {
        struct Top: Codable {
            var parent, name: Data
            var node: UInt32
        }
        var tops: [Top]
        /// How many bytes these take after this.
        var nodes, bytes: Int
    }

    /// Calls `body` with what is needed to start again. It is too much for a copy.
    func save(_ body: (Saved, _ nodes: UnsafeRawBufferPointer, _ bytes: UnsafeRawBufferPointer) -> Void) {
        func data(_ path: RawPath) -> Data { path.withUnsafeBytes { Data($0) } }
        lock.lock(); defer { lock.unlock() }
        let tops = tops.flatMap { parent, names in names.map { Saved.Top(parent: data(parent), name: data($0.name), node: $0.node) } }
        nodes.withUnsafeBytes { nodes in
            bytes.withUnsafeBytes { bytes in body(Saved(tops: tops, nodes: nodes.count, bytes: bytes.count), nodes, bytes) }
        }
    }

    /// `rest` has the nodes and the bytes.
    init?(home: dev_t, saved: Saved, rest: Data) {
        guard saved.nodes >= 0, saved.bytes >= 0, saved.nodes % MemoryLayout<Node>.stride == 0, rest.count == saved.nodes + saved.bytes else { return nil }
        func path(_ data: Data) -> RawPath { data.map { CChar(bitPattern: $0) } }
        self.home = home
        disks = [home]
        bytes = [UInt8](rest.suffix(saved.bytes))
        nodes = Array(unsafeUninitializedCapacity: saved.nodes / MemoryLayout<Node>.stride) { nodes, count in
            count = nodes.count
            rest.copyBytes(to: UnsafeMutableRawBufferPointer(nodes), count: saved.nodes)
        }
        // Changes on other disks aren't known from before.
        for node in nodes.indices where nodes[node].disk != 0 { nodes[node].record = 0 }
        for top in saved.tops { tops[path(top.parent), default: []].append((path(top.name), top.node)) }
    }
}

/// `fold` ends in a zero. Even one in plain letters can be that of another name: "ß" becomes "ss".
private func isFold(_ fold: RawPath, of name: UnsafePointer<CChar>) -> Bool {
    if strcasecmp(fold, name) == 0 { return true }
    let name = UnsafeBufferPointer(start: name, count: strlen(name))
    return name.contains { $0 < 0 } && RawPath(name).folded[...] == fold.dropLast()
}

extension RawPath {
    /// The same for all spellings of a path. A disk takes "É" and "é" for one name, and macOS reports
    /// a renamed item the way the app that did it spells it.
    var folded: RawPath {
        if allSatisfy({ $0 >= 0 }) { return map { 65...90 ~= $0 ? $0 + 32 : $0 } }
        let text = String(decoding: map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return text.folding(options: .caseInsensitive, locale: nil).decomposedStringWithCanonicalMapping.utf8.map { CChar(bitPattern: $0) }
    }

    init(_ name: UnsafePointer<CChar>) { self.init(UnsafeBufferPointer(start: name, count: strlen(name))) }
}
