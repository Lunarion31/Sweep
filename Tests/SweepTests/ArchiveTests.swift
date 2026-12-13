import XCTest
@testable import SweepCore

final class ArchiveTests: XCTestCase {
    func testMaxArchiveRoundTrip() async throws {
        guard let tool = SevenZip.executable else { throw XCTSkip("Local 7-Zip unavailable") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = root.appendingPathComponent("-project * 🗃")
        let file = project.appendingPathComponent(".work")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        let payload = Data(repeating: 42, count: 500_000)
        try payload.write(to: file)
        try fm.createSymbolicLink(atPath: project.appendingPathComponent("link").path, withDestinationPath: ".work")
        try payload.write(to: root.appendingPathComponent("-project other 🗃"))
        let archive = try await SevenZip.create(source: project, directory: root)
        XCTAssertLessThan(archive.archiveBytes, archive.originalBytes)
        XCTAssertEqual(try Data(contentsOf: file), payload)
        let restore = root.appendingPathComponent("restored")
        let process = Process()
        process.executableURL = tool
        process.arguments = ["x", "-spd", "-o" + restore.path, "--", archive.url.path]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: restore.path), [project.lastPathComponent])
        let copy = restore.appendingPathComponent(project.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: copy.appendingPathComponent(".work")), payload)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: copy.appendingPathComponent("link").path), ".work")
        for destination in [root, project] {
            do { _ = try await SevenZip.create(source: project, directory: destination); XCTFail("Unsafe output location") }
            catch is SweepError {}
        }
    }

    func testSingleFileAndCancellation() async throws {
        guard SevenZip.executable != nil else { throw XCTSkip("Local 7-Zip unavailable") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("@source.txt")
        let content = Data("Keep this file.".utf8)
        try content.write(to: source)
        let cancelled = Task {
            try await SevenZip.create(source: source, directory: root) { phase, _ in
                if phase == .compressing { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await cancelled.value; XCTFail("Cancelled archive published") }
        catch is CancellationError {}
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [source.lastPathComponent])
        let result = try await SevenZip.create(source: source, directory: root)
        XCTAssertEqual(result.url.lastPathComponent, "@source.txt.7z")
        XCTAssertTrue(fm.fileExists(atPath: result.url.path))
        XCTAssertEqual(try Data(contentsOf: source), content)
    }

    func testRelatedVolumesExcludeActiveDataAndOtherDisks() {
        let info = ["DeviceIdentifier": "disk2s5", "APFSContainerReference": "disk2"]
        let list: [String: Any] = ["Containers": [
            ["ContainerReference": "disk1", "Volumes": [["DeviceIdentifier": "disk1s1", "CapacityInUse": 999]]],
            ["ContainerReference": "disk2", "Volumes": [
                ["DeviceIdentifier": "disk2s5", "CapacityInUse": 555],
                ["DeviceIdentifier": "disk2s1", "Roles": ["System"], "CapacityInUse": 100],
                ["DeviceIdentifier": "disk2s3", "Roles": ["VM"], "CapacityInUse": 40]]]]]
        let volumes = SystemStorage.relatedVolumes(info: info, list: list)
        XCTAssertEqual(volumes?.map(\.bytes), [100,40])
        XCTAssertNil(SystemStorage.relatedVolumes(info: [:], list: list))
    }
}
