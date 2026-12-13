import XCTest
@testable import SweepApp
@testable import SweepCore

final class ArchiveLibraryTests: XCTestCase {
    func testNestedSelectionAndHistory() async throws {
        guard let tool = SevenZip.executable else { throw XCTSkip("Local 7-Zip unavailable") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("foo/bar/zip")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let content = Data("Selected project".utf8)
        try content.write(to: source.appendingPathComponent("file.txt"))
        try Data("Excluded".utf8).write(to: root.appendingPathComponent("foo/bar/sibling.txt"))
        let choices = SevenZip.paths(for: source)
        XCTAssertEqual(Array(choices.prefix(3)), ["zip", "bar/zip", "foo/bar/zip"])
        let file = root.appendingPathComponent("archives.json")
        var library = ArchiveLibrary(file: file)
        XCTAssertNil(library.warning)
        XCTAssertTrue(library.records.isEmpty)
        let result = try await SevenZip.create(source: source, directory: root, includingParents: 1)
        library.record(source: source, result: result)
        let restored = root.appendingPathComponent("extracted")
        let unzip = Process()
        unzip.executableURL = tool
        unzip.arguments = ["x", "-o" + restored.path, "--", result.url.path]
        unzip.standardOutput = FileHandle.nullDevice
        try unzip.run()
        unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: restored.path), ["bar"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: restored.appendingPathComponent("bar").path), ["zip"])
        XCTAssertEqual(try Data(contentsOf: restored.appendingPathComponent("bar/zip/file.txt")), content)
        let loaded = ArchiveLibrary(file: file)
        XCTAssertEqual(loaded.records.count, 1)
        let entry = try XCTUnwrap(loaded.records.first)
        XCTAssertEqual(entry.internalPath, "bar/zip")
        XCTAssertEqual(entry.archive, result.url)
        XCTAssertEqual(entry.source, source)
        XCTAssertEqual(entry.archiveBytes, result.archiveBytes)
        XCTAssertEqual(entry.originalBytes, result.originalBytes)
        XCTAssertEqual(entry.id, library.records.first?.id)
    }

    func testMalformedHistoryPreserved() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let data = Data("corrupt".utf8)
        try data.write(to: file)
        var library = ArchiveLibrary(file: file)
        XCTAssertNotNil(library.warning)
        library.record(source: file, result: .init(url: file, internalPath: "zip", originalBytes: 10, archiveBytes: 5))
        XCTAssertEqual(library.records.count, 1)
        XCTAssertEqual(try Data(contentsOf: file), data)
    }
}
