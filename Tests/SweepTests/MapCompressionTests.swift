import XCTest
@testable import SweepApp
@testable import SweepCore

final class MapCompressionTests: XCTestCase {
    @MainActor
    func testDirectCompressionUsesTileAndDoesNotOverwrite() async throws {
        guard SevenZip.executable != nil else { throw XCTSkip("Local 7-Zip unavailable") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("Project")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("notes.txt")
        let payload = Data("Keep the original".utf8)
        try payload.write(to: file)
        let state = AppState()
        state.archives = ArchiveLibrary(file: root.appendingPathComponent("history.json"))
        let job = state.archive
        job.select(file)
        job.includingParents = 1
        job.directory = root
        job.compressInPlace(folder, state: state)
        XCTAssertTrue(job.showMapStatus)
        XCTAssertTrue(state.busy)
        job.compressInPlace(file, state: state)
        await job.task?.value
        XCTAssertFalse(state.busy)
        XCTAssertNil(job.issue)
        XCTAssertEqual(job.result?.internalPath, "Project")
        XCTAssertEqual(state.archives.records.count, 1)
        let output = root.appendingPathComponent("Project.7z")
        let verified = try Data(contentsOf: output)
        job.compressInPlace(folder, state: state)
        await job.task?.value
        XCTAssertNotNil(job.issue)
        XCTAssertEqual(try Data(contentsOf: output), verified)
        XCTAssertEqual(state.archives.records.count, 1)
        job.compressInPlace(file, state: state)
        await job.task?.value
        XCTAssertTrue(fm.fileExists(atPath: file.path + ".7z"))
        XCTAssertEqual(try Data(contentsOf: file), payload)
        XCTAssertEqual(state.archives.records.count, 2)
    }
}
