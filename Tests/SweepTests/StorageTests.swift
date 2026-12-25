import XCTest
@testable import SweepCore

final class StorageTests: XCTestCase {
    func testUsedSpaceTracksPhysicalFreeBytes() throws {
        let volume = try URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
        let disk = DiskInfo.current()
        XCTAssertEqual(disk.total, Int64(try XCTUnwrap(volume.volumeTotalCapacity)))
        // Allow concurrent disk writes between samples.
        XCTAssertEqual(Double(disk.free), Double(try XCTUnwrap(volume.volumeAvailableCapacity)), accuracy: 128_000_000)
        XCTAssertEqual(disk.used + disk.free, disk.total)
    }

    func testDisjointRootsAndRestoreMapping() {
        let locations = Breakdown.scanRoots(children: { parent in
            let names = parent == Paths.home ? ["Library", "Projects", "Pictures", "Applications", "go", "Downloads", ".hidden"] : ["MobileSync", "Game"]
            return names.map { parent.appendingPathComponent($0) }
        })
        // A file linked into both counts for the first.
        XCTAssertEqual(locations.map(\.url.lastPathComponent).filter { ["Projects", "Game"].contains($0) }, ["Projects", "Game"])
        for item in locations {
            XCTAssertEqual(Breakdown.groupID(forPath: item.url.path + "/example"), item.id)
            XCTAssertFalse(locations.contains { item.url.path.hasPrefix($0.url.path + "/") })
        }
        for (path, group) in [("Library/Application Support/MobileSync/Backup", "ios"),
                              ("Library/Application Support/Game", "appData"), ("Projects", "documents"),
                              ("Downloads", "documents"), ("go", "developer"), ("Pictures", "photos")] {
            let full = Paths.h(path).path
            XCTAssertEqual(locations.filter { full == $0.url.path || full.hasPrefix($0.url.path + "/") }.map(\.id), [group])
        }
        XCTAssertEqual(Breakdown.groupID(forPath: Paths.h(".hidden").path), Breakdown.otherID)
    }

    func testInaccessibleParents() {
        var partial = Set<String>()
        _ = Breakdown.scanRoots(onPartial: { partial.insert($0) }, children: { _ in throw CocoaError(.fileReadNoPermission) })
        XCTAssertEqual(partial, ["documents", "appData"])
    }

    func testOtherExcludesAssignedFolders() {
        let roots = Breakdown.otherRoots { parent in
            let paths = parent == Paths.home ? ["Library", "Pictures", ".other", "Work"] : ["Application Support", "Mail", "Preferences"]
            return paths.map { parent.appendingPathComponent($0) }
        }
        XCTAssertEqual(roots.map(\.lastPathComponent), [".other", "Preferences"])
    }

    func testBrowserRanksAndDrillsDown() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Game")
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data((0..<131072).map { UInt8(truncatingIfNeeded: $0) }).write(to: folder.appendingPathComponent("assets.bin"))
        try Data(repeating: 1, count: 4096).write(to: root.appendingPathComponent("notes.txt"))
        let top = try await Breakdown.listing(groupID: "appData", folder: root)
        XCTAssertFalse(top.partial)
        XCTAssertEqual(top.entries.map(\.name), ["Game", "notes.txt"])
        XCTAssertEqual(top.entries.map(\.isDirectory), [true, false])
        let inner = try await Breakdown.listing(groupID: "appData", folder: folder)
        XCTAssertEqual(inner.entries.map(\.name), ["assets.bin"])
        XCTAssertEqual(inner.entries.first?.size, top.entries.first?.size)
        let missing = try await Breakdown.listing(groupID: "appData", folder: root.appendingPathComponent("missing"))
        XCTAssertTrue(missing.partial)
    }
}
