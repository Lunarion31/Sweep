import XCTest
@testable import SweepCore

/// Scans that use the index against scans that read everything.
final class FolderIndexTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!, top: URL!, storage: URL!
    private var index: FolderIndex!
    /// Failures repeat with the same number.
    private var random = Random(state: UInt64(ProcessInfo.processInfo.environment["SEED"] ?? "") ?? 1)

    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }
    }

    override func setUpWithError() throws {
        // macOS reports changes by the real path.
        let real = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real)).appendingPathComponent("sweep-index-" + UUID().uuidString)
        top = root.appendingPathComponent("top"); storage = root.appendingPathComponent("storage")
        for folder in [top!, storage!] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        index = newIndex()
    }

    override func tearDownWithError() throws {
        // Locked folders can't be removed.
        for path in fm.enumerator(atPath: root.path)?.allObjects as? [String] ?? [] { chmod(root.path + "/" + path, 0o755) }
        for path in fm.enumerator(atPath: root.path)?.allObjects as? [String] ?? [] { chmod(root.path + "/" + path, 0o755) }
        try fm.removeItem(at: root)
    }

    private func newIndex() -> FolderIndex {
        let index = FolderIndex(folders: [top], storage: storage)
        index.start()
        return index
    }

    private func write(_ rel: String, _ bytes: Int) throws {
        let url = top.appendingPathComponent(rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
    }

    /// Whether the index would answer for this folder without reading it.
    private func isRemembered(_ rel: String, by index: FolderIndex? = nil) throws -> Bool {
        let tree = try XCTUnwrap((index ?? self.index).current())
        let path = RawPath(top.appendingPathComponent(rel).path)
        var st = stat(), walk = FS.Walk(search: nil, skipping: [], again: false)
        XCTAssertEqual(lstat(path + [0], &st), 0)
        return tree.walk(FS.Folder(root: 0, path: path, order: [], node: tree.node(for: path, FolderID(st, home: tree.home))), &walk) == nil
    }

    private func check(_ roots: [URL], skipping: [String] = [], _ message: String = "", line: UInt = #line) {
        func sizes(_ index: FolderIndex?) -> ([Int64], [Int: Int]) {
            var errors: [Int: Int] = [:]
            return (FS.sizes(of: roots, skipping: skipping, index: index, onError: { i, _ in errors[i, default: 0] += 1 }), errors)
        }
        let new = sizes(nil), old = sizes(index)
        XCTAssertEqual(old.0, new.0, message, line: line)
        XCTAssertEqual(old.1, new.1, message, line: line)
        for search in [FS.Search(minSize: 1_000_000, logical: true, skipHidden: true), FS.Search(minSize: 2_000_000, logical: false, skipHidden: false)] {
            XCTAssertEqual(FS.files(in: roots, skipping: skipping, index: index, search), FS.files(in: roots, skipping: skipping, search), message, line: line)
        }
    }

    func testReadsOnlyWhatChanged() throws {
        for i in 0..<30 { try write("a/b\(i % 5)/c\(i)/file", 5000 * i) }
        try write("a/big", 3_000_000)
        check([top])
        XCTAssertTrue(try isRemembered("a/b1/c1"))
        try write("a/b1/c1/more", 70_000)
        XCTAssertFalse(try isRemembered("a/b1/c1"))
        XCTAssertTrue(try isRemembered("a/b1/c6"))
        XCTAssertTrue(try isRemembered("a"))
        check([top])
        XCTAssertTrue(try isRemembered("a/b1/c1"))
        index.forget()
        XCTAssertFalse(try isRemembered("a/b2"))
    }

    /// What macOS didn't report is noticed when everything is read again.
    func testReadsAgainWhenAsked() throws {
        for i in 0..<20 { try write("a\(i % 3)/b\(i)/file", 10_000 * i) }
        index.fill()
        XCTAssertTrue(index.isFilled)
        XCTAssertTrue(try isRemembered("a1/b4"))
        let tree = try XCTUnwrap(index.current())
        func size(again: Bool) -> [Int64] {
            FS.read([top], skipping: [], tree: tree, again: again, search: nil, onError: nil, progress: nil, finished: nil).sizes
        }
        // The tree gets no news about this.
        try write("a1/b4/more", 3_000_000)
        try fm.moveItem(at: top.appendingPathComponent("a2"), to: top.appendingPathComponent("a1/a2"))
        XCTAssertNotEqual(size(again: false), FS.sizes(of: [top]))
        XCTAssertEqual(size(again: true), FS.sizes(of: [top]))
        XCTAssertEqual(size(again: false), FS.sizes(of: [top]))
    }

    /// As when Rescan is pressed while it reads.
    func testFillingCanBeCancelled() async throws {
        try write("a/file", 5000)
        let index = index!
        let filling = Task.detached { withUnsafeCurrentTask { $0?.cancel() }; index.fill() }
        await filling.value
        XCTAssertFalse(index.isFilled)
        index.fill()
        XCTAssertTrue(index.isFilled)
        check([top])
    }

    func testCountsFilesThatAreStillBeingWritten() throws {
        try write("open/file", 1000)
        let file = try FileHandle(forWritingTo: top.appendingPathComponent("open/file"))
        defer { try? file.close() }
        check([top])
        for _ in 0..<3 {
            try file.seekToEnd()
            try file.write(contentsOf: Data(repeating: 2, count: 1_500_000))
            check([top])
        }
    }

    /// macOS takes that space back later and doesn't report it.
    func testReadsFilesWithSpareSpaceAgain() throws {
        try write("a/file", 100_000)
        check([top])
        XCTAssertTrue(try isRemembered("a"))
        let file = try FileHandle(forWritingTo: top.appendingPathComponent("a/file"))
        var space = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: 3_000_000, fst_bytesalloc: 0)
        guard fcntl(file.fileDescriptor, F_PREALLOCATE, &space) == 0 else { throw XCTSkip("Can't reserve space") }
        try file.close()
        check([top])
        XCTAssertFalse(try isRemembered("a"))
        try write("a/file", 100_000)
        check([top])
        XCTAssertTrue(try isRemembered("a"))
    }

    /// macOS doesn't report the removal of a file's last link right after that of another.
    func testNoticesWhenTheLastLinkGoes() throws {
        for removals in [["a/one", "b/two"], ["b/two", "a/one"]] {
            try write("a/one", 500_000)
            try fm.createDirectory(at: top.appendingPathComponent("b"), withIntermediateDirectories: true)
            try fm.linkItem(at: top.appendingPathComponent("a/one"), to: top.appendingPathComponent("b/two"))
            check([top])
            for file in removals {
                try fm.removeItem(at: top.appendingPathComponent(file))
                check([top])
            }
        }
    }

    /// The name a file was opened by can be gone by the time it changes. Another one is still there.
    func testNoticesChangesThroughARemovedName() throws {
        for order in 0..<2 {
            let names = ["a\(order)/one", "b\(order)/two"].map { top.appendingPathComponent($0) }
            try write("a\(order)/one", 500_000)
            try fm.createDirectory(at: names[1].deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.linkItem(at: names[0], to: names[1])
            check([top])
            let file = try FileHandle(forWritingTo: names[order])
            try fm.removeItem(at: names[order])
            check([top])
            try file.seekToEnd()
            try file.write(contentsOf: Data(repeating: 2, count: 3_000_000))
            check([top])
            try file.close()
            check([top])
            index.save()
            index = newIndex()
            check([top])
        }
    }

    func testStartsAgainFromWhatWasSaved() throws {
        for i in 0..<20 { try write("a\(i % 3)/b\(i)/file", 100_000 * i) }
        check([top])
        try write("a0/b6/file", 1_000_000)
        index.save()
        XCTAssertFalse(try isRemembered("a0/b6", by: newIndex()), "It changed after the last scan")
        XCTAssertFalse(try isRemembered("a0/b6"))
        let file = storage.appendingPathComponent("folders.index")
        XCTAssertEqual(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        try write("a1/b1/file", 2_000_000)
        try fm.moveItem(at: top.appendingPathComponent("a2"), to: top.appendingPathComponent("a4"))
        XCTAssertTrue(try isRemembered("a0/b3", by: newIndex()))
        XCTAssertFalse(try isRemembered("a1/b1", by: newIndex()))
        index = newIndex()
        check([top])

        // Anything else than what was saved is as good as nothing.
        let saved = try Data(contentsOf: file)
        for damage in [saved.prefix(saved.count / 2), Data(), saved.prefix(40) + Data([saved[40] ^ 1]) + saved.dropFirst(41)] {
            try damage.write(to: file)
            index = newIndex()
            XCTAssertFalse(try isRemembered("a0/b3"))
            check([top])
        }
        try saved.write(to: file)
        let other = FolderIndex(folders: [root], storage: storage)
        other.start()
        XCTAssertFalse(try isRemembered("a0/b3", by: other))
    }

    /// The same folders reached through a link would get no news of changes.
    func testReadsFoldersBehindLinksEachTime() throws {
        try write("a/file", 5000)
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: top)
        for size in [6000, 60_000] {
            check([link.appendingPathComponent("a")])
            try write("a/file", size)
        }
        check([link.appendingPathComponent("a")])
    }

    /// Another disk is only remembered as long as it stays there.
    func testFollowsMountedDisks() throws {
        func hdiutil(_ arguments: String...) throws -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            process.arguments = arguments + ["-quiet"]
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        }
        let image = root.appendingPathComponent("disk.sparseimage").path, disk = top.appendingPathComponent("disk")
        try write("disk/below", 300_000)
        try write("a/b/file", 100_000)
        check([top])
        guard try hdiutil("create", "-size", "20m", "-fs", "APFS", "-type", "SPARSE", image) else { throw XCTSkip("Can't make a disk image") }
        for start in 1...2 {
            guard try hdiutil("attach", image, "-mountpoint", disk.path, "-nobrowse") else { throw XCTSkip("Can't mount a disk image") }
            defer { _ = try? hdiutil("detach", disk.path, "-force") }
            XCTAssertTrue(try isRemembered("a/b"), "The other folders didn't change")
            try write("disk/a/file", 100_000 * start)
            check([top])
            XCTAssertTrue(try isRemembered("disk/a"))
            try write("disk/a/more", 1_200_000 * start)
            XCTAssertFalse(try isRemembered("disk/a"))
            check([top])
            index.save()
            index = newIndex()
            XCTAssertFalse(try isRemembered("disk/a"))
            check([top])
            XCTAssertTrue(try hdiutil("detach", disk.path, "-force"))
            XCTAssertTrue(try isRemembered("a/b"))
            check([top])
        }
    }

    /// Scans that run at the same time, while files change.
    func testScansAtTheSameTime() throws {
        for i in 0..<400 { try write("a\(i % 4)/b\(i % 20)/c\(i)/file", 1000 * i) }
        let index = index!, top = top!
        DispatchQueue.concurrentPerform(iterations: 6) { i in
            for round in 0..<5 {
                if i == 0 {
                    try? Data(repeating: 1, count: 50_000 * (round + 1)).write(to: top.appendingPathComponent("a1/b\(round)/new"))
                    try? FileManager.default.moveItem(at: top.appendingPathComponent("a2/b\(round * 4 + 2)"), to: top.appendingPathComponent("a3/moved\(round)"))
                } else {
                    _ = FS.sizes(of: (0..<4).map { top.appendingPathComponent("a\(($0 + i) % 4)") } + [top], index: index)
                }
            }
        }
        check([top])
        check((0..<4).map { top.appendingPathComponent("a\($0)") })
    }

    func testStaysRightThroughRandomChanges() throws {
        let rounds = Int(ProcessInfo.processInfo.environment["ROUNDS"] ?? "") ?? 40
        let outside = root.appendingPathComponent("outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        for i in 0..<60 { try write("n\(i % 4)/n\(i % 7)/n\(i)", 40_000 * i) }
        for round in 0..<rounds {
            var log: [String] = []
            for _ in 0..<Int.random(in: 1...6, using: &random) { log.append(change(outside)) }
            if round % 10 == 9 { index.save(); index = newIndex(); log.append("start again") }
            let all = folders()
            var roots = (0..<Int.random(in: 1...4, using: &random)).map { _ in all.randomElement(using: &random)! }
            if round % 3 == 0 { roots.append(top) }
            // No folder inside another: a file counts for both, unless it has or had a second link.
            roots = Set(roots).filter { root in !roots.contains { root.path.hasPrefix($0.path + "/") } }.sorted { $0.path > $1.path }
            let skip = round % 4 == 0 ? [all.randomElement(using: &random)!.path] : []
            check(roots, skipping: skip, "round \(round) \(roots.map(\.path)) without \(skip) after \(log)")
            if testRun?.failureCount ?? 0 > 0 { return }
        }
    }

    private func folders() -> [URL] {
        [top] + ((fm.enumerator(at: top, includingPropertiesForKeys: [.isDirectoryKey])?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }).sorted { $0.path < $1.path }
    }

    /// Makes one change, unless something is in the way.
    private func change(_ outside: URL) -> String {
        let names = ["n0", "n1", "n2", "n3", ".hidden", "x.app", "é", "ß", "ﬁ"]
        let all = folders()
        let folder = all.randomElement(using: &random)!, other = all.randomElement(using: &random)!
        let name = names.randomElement(using: &random)!
        let item = folder.appendingPathComponent(Bool.random(using: &random) ? name : name.uppercased()), target = other.appendingPathComponent(names.randomElement(using: &random)!)
        let bytes = [0, 700, 90_000, 1_200_000, 2_500_000].randomElement(using: &random)!
        switch Int.random(in: 0..<12, using: &random) {
        case 0, 1:
            try? Data(repeating: 1, count: bytes).write(to: item)
            return "write \(item.path) \(bytes)"
        case 2, 3:
            try? fm.createDirectory(at: item, withIntermediateDirectories: false)
            return "create \(item.path)"
        case 4:
            try? fm.removeItem(at: item)
            return "remove \(item.path)"
        case 5, 6:
            try? fm.moveItem(at: item, to: target)
            return "move \(item.path) \(target.path)"
        case 7:
            _ = renamex_np(item.path, target.path, UInt32(RENAME_SWAP))
            return "swap \(item.path) \(target.path)"
        case 8:
            link(item.path, target.path)
            return "link \(item.path) \(target.path)"
        case 9:
            truncate(item.path, off_t(bytes))
            return "truncate \(item.path) \(bytes)"
        case 10:
            // Go on writing to a file that has another name by then, or none.
            let file = open(item.path, O_WRONLY), isRemoved = Bool.random(using: &random)
            guard file >= 0 else { return "" }
            _ = isRemoved ? unlink(item.path) : rename(item.path, target.path)
            ftruncate(file, off_t(bytes))
            close(file)
            return "write \(item.path) \(bytes) after " + (isRemoved ? "it was removed" : "a move to \(target.path)")
        default:
            // Change something where nobody looks, and put it back.
            let away = outside.appendingPathComponent(UUID().uuidString)
            guard folder != top, (try? fm.moveItem(at: folder, to: away)) != nil else { return "" }
            try? Data(repeating: 1, count: bytes).write(to: away.appendingPathComponent(name))
            try? fm.moveItem(at: away, to: folder)
            return "change away \(item.path) \(bytes)"
        }
    }

    func testLockedFoldersAreReadAgain() throws {
        try write("a/locked/file", 70_000)
        try write("a/file", 5000)
        let locked = top.appendingPathComponent("a/locked").path
        for mode in [0o755, 0, 0o755, 0, 0, 0o755] as [mode_t] {
            chmod(locked, mode)
            check([top])
        }
    }
}
