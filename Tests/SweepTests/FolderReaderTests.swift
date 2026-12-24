import XCTest
@testable import SweepCore

/// The parallel reader against plain walks of the same folders, one entry at a time.
final class FolderReaderTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("sweep-reader-" + UUID().uuidString).standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("locked").path)
        try fm.removeItem(at: root)
    }

    @discardableResult
    private func write(_ rel: String, _ bytes: Int, _ fill: UInt8 = 1) throws -> URL {
        let url = root.appendingPathComponent(rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: fill, count: bytes).write(to: url)
        return url
    }

    private func lock(_ rel: String) throws {
        try write(rel + "/inside", 9000)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: root.appendingPathComponent(rel).path)
    }

    /// Calls `visit` for everything in `folder`, a folder before what is in it. It returns whether to look inside.
    private func walk(_ folder: URL, visit: (_ path: String, _ name: String, stat) -> Bool) {
        var argv = [strdup(folder.path), nil]
        defer { free(argv[0]) }
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return }
        defer { fts_close(fts) }
        while let next = fts_read(fts) {
            let entry = next.pointee
            guard entry.fts_level > 0, [FTS_D, FTS_F, FTS_SL].contains(Int32(entry.fts_info)) else { continue }
            let path = String(cString: entry.fts_path)
            if !visit(path, (path as NSString).lastPathComponent, entry.fts_statp.pointee) { fts_set(fts, next, FTS_SKIP) }
        }
    }

    private func walked(_ url: URL) -> Int64 {
        var st = stat()
        XCTAssertEqual(lstat(url.path, &st), 0)
        var total = Int64(st.st_blocks) * 512
        walk(url) { total += Int64($2.st_blocks) * 512; return true }
        return total
    }

    func testReportsErrorsProgressAndSizesPerFolder() throws {
        for i in 0..<300 { try write("many/d\(i % 40)/e\(i % 7)/f\(i)", i * 100) }
        try write("few/a", 5000)
        try lock("locked")
        let urls = ["many", "few", "locked", "missing", "few/a"].map(root.appendingPathComponent)
        var errors: [Int: CocoaError.Code] = [:], finished: [Int: Int64] = [:]
        let sizes = FS.sizes(of: urls, onError: { errors[$0] = ($1 as? CocoaError)?.code }, finished: { finished[$0] = $1[$0] })
        XCTAssertEqual(sizes, [walked(urls[0]), walked(urls[1]), 0, 0, walked(urls[4])])
        XCTAssertEqual(errors, [2: .fileReadNoPermission, 3: .fileReadNoSuchFile])
        XCTAssertEqual(finished, Dictionary(uniqueKeysWithValues: sizes.enumerated().map { ($0, $1) }))
    }

    func testSkipsFoldersAndStopsWhenCancelled() async throws {
        for i in 0..<50 { try write("a/d\(i)/f", 5000) }
        try write("a/skip/f", 90_000)
        let a = root.appendingPathComponent("a"), skip = a.appendingPathComponent("skip")
        XCTAssertEqual(FS.sizes(of: [a], skipping: [skip.path]), [walked(a) - walked(skip)])
        XCTAssertEqual(FS.sizes(of: [skip], skipping: [skip.path]), [0])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return FS.sizes(of: [a], finished: { _, _ in XCTFail("finished a folder it hasn't read") })
        }
        let partial = await task.value
        XCTAssertLessThan(partial[0], walked(a))
    }

    /// Order matters: the first of several identical files with the same date is the one Sweep keeps.
    func testFindsTheFilesOneWalkFindsInTheSameOrder() throws {
        for i in 0..<400 { try write("top\(i % 3)/d\((i * 7) % 23)/e\(i % 5)/file\(i)", i * 200) }
        try write("top0/.hidden/f", 50_000)
        try write("top1/Some.sparsebundle/Contents/f", 50_000)
        try write("top1/v1.2/f", 50_000)
        try write("top2/no/f", 50_000)
        let linked = try write("top2/z/linked", 60_000)
        for i in 0..<5 { try fm.linkItem(at: linked, to: root.appendingPathComponent("top\(i % 3)/d\(i)/link\(i)")) }
        let roots = ["top1", "top0", "missing", "top2"].map(root.appendingPathComponent)
        for hidden in [true, false] {
            var expected: [String] = [], seen: Set<UInt64> = [], count = 0
            for top in roots {
                walk(top) { path, name, st in
                    if path == root.path + "/top2/no" || hidden && name.hasPrefix(".") { return false }
                    count += 1
                    if st.st_mode & S_IFMT == S_IFDIR { return !name.hasSuffix(".sparsebundle") }
                    if st.st_size >= 30_000, st.st_nlink == 1 || seen.insert(st.st_ino).inserted { expected.append(path) }
                    return true
                }
            }
            var counts: [Int] = []
            let found = FS.files(in: roots, skipping: [root.path + "/top2/no"],
                                 FS.Search(minSize: 30_000, logical: true, skipHidden: hidden)) { counts.append($0) }
            XCTAssertEqual(found.map(\.path), expected)
            XCTAssertGreaterThan(expected.count, 200)
            XCTAssertEqual(counts.last, count + 1, "the skipped folder itself counts")
        }
    }

    func testFindsAFileOnceThroughOverlappingFolders() throws {
        // In Swift, no path "has the prefix" that a combining accent changes the last character of.
        let paths = try ["a", "sub/b", "sub/\u{301}accent", "sub/deep/c", "z"].map { try write("top/" + $0, 9000).path }
        let top = root.appendingPathComponent("top"), sub = top.appendingPathComponent("sub")
        for roots in [[top, sub], [sub, top], [top, top]] {
            let found = FS.files(in: roots, FS.Search(minSize: 1, logical: true, skipHidden: true)).map(\.path)
            XCTAssertEqual(found.sorted(), paths.sorted())
            XCTAssertEqual(found.first?.utf8.starts(with: (roots[0].path + "/").utf8), true)
        }
    }

    func testLeavesOutFilesInAppsAndLibraries() throws {
        for name in ["Tool.app", "Tool.APP", "Trip.photoslibrary", "Disk.sparsebundle", "Code.xcodeproj"] { try write("top/\(name)/Contents/f", 9000) }
        let kept = try ["plain", "v1.2", "repo.git", "site.com"].map { try write("top/\($0)/f", 9000).path }
        let found = FS.files(in: [root.appendingPathComponent("top")], FS.Search(minSize: 1, logical: true, skipHidden: true))
        XCTAssertEqual(found.map(\.path).sorted(), kept.sorted())
    }

    func testReadsVeryDeepFolders() throws {
        let deep = "deep" + String(repeating: "/d", count: 450)
        try write(deep + "/file", 9000)
        let top = root.appendingPathComponent("deep")
        XCTAssertEqual(FS.size(of: top), walked(top))
        XCTAssertEqual(FS.files(in: [top], FS.Search(minSize: 1, logical: true, skipHidden: true)).map(\.path), [root.path + "/" + deep + "/file"])
    }

    func testDuplicatesGroupsAndTheirOrder() throws {
        for i in 0..<30 { try write("d/s\(i % 4)/copy\(i)", 1_200_000, UInt8(i % 10)) }
        // The same first 64 KB, but not the same file.
        try (Data(repeating: 0, count: 1_100_000) + Data(repeating: 1, count: 100_000)).write(to: root.appendingPathComponent("d/almost"))
        var paths: [String] = []
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        walk(root.appendingPathComponent("d")) { if $2.st_mode & S_IFMT == S_IFREG { paths.append($0) }; return true }
        for path in paths { try fm.setAttributes([.modificationDate: date], ofItemAtPath: path) }
        let old = root.appendingPathComponent("d/s1/copy1").path
        try fm.setAttributes([.modificationDate: date.addingTimeInterval(-90)], ofItemAtPath: old)
        let groups = Duplicates.groups(of: FS.files(in: [root.appendingPathComponent("d")],
                                                 FS.Search(minSize: 1_000_000, logical: true, skipHidden: true)))
        XCTAssertEqual(groups.count, 10)
        for group in groups {
            let digit = try XCTUnwrap(Int(group.files[0].name.dropFirst(4))) % 10
            let same = paths.filter { path in Int((path as NSString).lastPathComponent.dropFirst(4)).map { $0 % 10 == digit } == true }
            let expected = digit == 1 ? [old] + same.filter { $0 != old } : same
            XCTAssertEqual(group.files.map(\.path), expected)
            XCTAssertEqual(group.id, Duplicates.hash(expected[0]))
        }
    }

    func testChartGroupsTotalsEntriesAndPartialFlags() throws {
        for i in 0..<200 { try write("docs\(i % 2)/d\(i % 9)/f\(i)", i * 300) }
        let shared = try write("photos/z/shared", 70_000)
        try fm.linkItem(at: shared, to: root.appendingPathComponent("docs1/shared"))
        try lock("locked")
        let locations = [("documents", "docs0"), ("photos", "photos"), ("documents", "docs1"), ("music", "missing"), ("caches", "locked")]
            .map { (id: $0.0, url: root.appendingPathComponent($0.1)) }
        var totals: [String: Int64] = [:], entries: [String: [FolderEntry]] = [:], partial: [String] = []
        Breakdown.measure(locations, onEntries: { entries[$0] = $1 }, onPartial: { partial.append($0) }) { id, bytes, path, done in
            XCTAssertEqual(path.isEmpty, done)
            if done { XCTAssertNil(totals.updateValue(bytes, forKey: id), "\(id) finished twice") }
        }
        let photos = walked(locations[1].url), docs = [locations[0].url, locations[2].url].map(walked)
        let link = walked(shared)
        XCTAssertEqual(Set(totals.keys), Set(Breakdown.groups.map(\.id)))
        XCTAssertEqual(totals.filter { $0.value > 0 }, ["photos": photos, "documents": docs[0] + docs[1] - link])
        XCTAssertEqual(entries["documents"]?.map(\.name), ["docs1", "docs0"])
        XCTAssertEqual(entries["documents"]?.map(\.size), [docs[1] - link, docs[0]])
        XCTAssertEqual(entries["photos"]?.map(\.size), [photos])
        XCTAssertEqual(entries["music"], [])
        XCTAssertEqual(partial, ["caches"])
    }

    /// A single file is read before any folder, so it is first counted where it doesn't belong.
    func testChartGroupFinishesOnceWithItsFinalSize() throws {
        for i in 0..<100 { try write("docs/d\(i)/f", 5000) }
        let shared = try write("docs/z/shared", 70_000), other = root.appendingPathComponent("other")
        try fm.linkItem(at: shared, to: other)
        let locations = [(id: "documents", url: root.appendingPathComponent("docs")), (id: "photos", url: other)]
        var totals: [String: [Int64]] = [:]
        Breakdown.measure(locations, onEntries: { _, _ in }, onPartial: { _ in }) { id, bytes, _, done in
            if done { totals[id, default: []].append(bytes) }
        }
        XCTAssertEqual(totals["documents"], [walked(locations[0].url)])
        XCTAssertEqual(totals["photos"], [0])
    }

    func testCancelledChartReportsNoGroupItHasNotRead() async throws {
        for i in 0..<100 { try write("docs/d\(i)/f", 5000) }
        let locations = [(id: "documents", url: root.appendingPathComponent("docs"))]
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            Breakdown.measure(locations, onEntries: { id, _ in XCTAssertNotEqual(id, "documents") }, onPartial: { _ in }) { id, _, _, done in
                XCTAssertFalse(done && id == "documents")
            }
        }
        await task.value
    }
}
