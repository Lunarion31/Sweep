import XCTest
import Observation
@testable import SweepCore
@testable import SweepApp

final class PerformanceRegressionTests: XCTestCase {
    func testPrefixHashReadsOnlyRequestedBytes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        let prefix = Data(repeating: 4, count: 65536)
        try (prefix + Data([0])).write(to: first)
        try (prefix + Data([1])).write(to: second)
        let sample = try XCTUnwrap(Duplicates.hash(first.path, limit: prefix.count))
        XCTAssertEqual(sample, Duplicates.hash(second.path, limit: prefix.count))
        XCTAssertNotEqual(Duplicates.hash(first.path), Duplicates.hash(second.path))
        XCTAssertNil(Duplicates.hash(root.path))
    }

    func testMapFinalSnapshotMatchesList() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<100 {
            try Data(repeating: 42, count: i * 1300).write(to: root.appendingPathComponent("file-\(i)"))
        }
        var last: [FolderEntry]?
        for await snapshot in Storage.snapshots(root) {
            XCTAssertEqual(snapshot.map(\.size), snapshot.map(\.size).sorted(by: >))
            last = snapshot
        }
        let results = try XCTUnwrap(last)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: results.map { ($0.name, $0.size) }),
                       Dictionary(uniqueKeysWithValues: (1..<100).map { ("file-\($0)", FS.size(of: root.appendingPathComponent("file-\($0)"))) }))
        XCTAssertTrue(results.allSatisfy { $0.size > 0 })
    }

    func testMapFinishesWithEmptySnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var last: [FolderEntry]?
        for await snapshot in Storage.snapshots(root) { last = snapshot }
        XCTAssertEqual(last, [])
    }

    @MainActor func testMonitorDoesNotInvalidateLargeFiles() {
        let state = AppState()
        withObservationTracking {
            _ = state.largeFiles
            _ = state.largeScanning
            _ = state.largeSelected
        } onChange: {
            XCTFail("Unrelated monitor updates invalidated the file grid")
        }
        state.cpu = 0.45
        state.disk.free -= 1
        state.memory.used += 1
        state.hovered = "photos"
    }
}
