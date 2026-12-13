import XCTest
@testable import SweepCore

/// Sizes must match on-disk allocation (`du`), not logical length, and count hard links once.
final class AccountingTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("sweep-acct-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    private func write(_ rel: String, bytes: Int) throws -> URL {
        let url = root.appendingPathComponent(rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, bytes) }  // incompressible
        try data.write(to: url)
        return url
    }

    /// A 1 GB file with 64 KB written at its start: almost all of it is a hole.
    private func sparse(_ rel: String) throws -> URL {
        let url = try write(rel, bytes: 64 * 1024)
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 1 << 30)
        try h.close()
        return url
    }

    private func du(_ url: URL) throws -> Int64 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        p.arguments = ["-sk", url.path]
        let out = Pipe(); p.standardOutput = out
        try p.run(); p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Int64(text.split(separator: "\t")[0])! * 1024
    }

    func testSparseFileCountsAllocatedBlocks() throws {
        let file = try sparse("sparse/big")
        let u = FS.usage(of: file)
        XCTAssertEqual(u.logical, 1 << 30)
        XCTAssertLessThan(u.allocated, 1 << 20)
        XCTAssertEqual(u.allocated, try du(file))
    }

    func testHardLinksCountOnce() throws {
        let a = try write("links/a", bytes: 2 << 20)
        for i in 1...4 { try fm.linkItem(at: a, to: root.appendingPathComponent("links/l\(i)")) }
        let dir = root.appendingPathComponent("links")
        XCTAssertEqual(FS.size(of: dir), try du(dir))
        XCTAssertLessThan(FS.size(of: dir), 3 << 20)
        XCTAssertEqual(FS.usage(of: dir).logical, 2 << 20)
    }

    func testSharedTrackerAcrossSiblings() throws {
        let a = try write("one/a", bytes: 1 << 20)
        try fm.createDirectory(at: root.appendingPathComponent("two"), withIntermediateDirectories: true)
        try fm.linkItem(at: a, to: root.appendingPathComponent("two/a"))
        let links = FS.LinkTracker()
        let total = FS.size(of: root.appendingPathComponent("one"), links: links)
                  + FS.size(of: root.appendingPathComponent("two"), links: links)
        XCTAssertEqual(total, try du(root))
        // Measured alone, each folder still shows the file.
        XCTAssertGreaterThanOrEqual(FS.size(of: root.appendingPathComponent("two")), 1 << 20)
    }

    func testMixedTreeMatchesDu() throws {
        _ = try sparse("mix/sparse")
        let f = try write("mix/deep/x/y/file", bytes: 300_000)
        try fm.linkItem(at: f, to: root.appendingPathComponent("mix/hard"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("mix/link"), withDestinationURL: f)
        let dir = root.appendingPathComponent("mix")
        XCTAssertEqual(FS.size(of: dir), try du(dir))
    }

    func testMissingAndSymlinkRoots() throws {
        var errors: [Error] = []
        XCTAssertEqual(FS.size(of: root.appendingPathComponent("nope"), onError: { errors.append($0) }), 0)
        XCTAssertEqual((errors.first as? CocoaError)?.code, .fileReadNoSuchFile)
        let target = try write("t", bytes: 1 << 20)
        let link = root.appendingPathComponent("l")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertEqual(FS.size(of: link), 0)
    }
}
