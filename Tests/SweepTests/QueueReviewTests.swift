import XCTest
@testable import SweepApp

final class QueueReviewTests: XCTestCase {
    func testNestedSaveAndPrivatePayload() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let game = root.appendingPathComponent("PrivateTitle")
        let sub = game.appendingPathComponent("PrivateProfile")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let save = sub.appendingPathComponent("PrivateSlot.SAV")
        try Data("PrivateContents".utf8).write(to: save)
        let clip = root.appendingPathComponent("Trip.mov")
        try Data().write(to: clip)
        let targets = [ReviewTarget(path: clip.path, bytes: 5000), ReviewTarget(path: game.path, bytes: 400)]
        let results = try await QueueFinding.scan(targets)
        XCTAssertEqual(results.map(\.risk), [.save, .media])
        XCTAssertEqual(results.first?.evidence?.resolvingSymlinksInPath().path, save.resolvingSymlinksInPath().path)
        XCTAssertEqual(results.first?.needsAttention, true)
        let privateFacts = QueueFinding.payload(results, names: false)
        XCTAssertFalse(privateFacts.contains("Private"))
        XCTAssertTrue(privateFacts.contains("Possible game progress"))
        let facts = QueueFinding.payload(results, names: true)
        XCTAssertTrue(facts.contains("PrivateTitle"))
        let request = try NvidiaReview.request(facts: facts, key: "fake", queue: true)
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("Trash queue"))
        for secret in ["PrivateContents", "PrivateSlot", "PrivateProfile", root.lastPathComponent] {
            XCTAssertFalse(body.contains(secret))
        }
        let limited = try QueueFinding.inspect(targets[1], limit: 0)
        XCTAssertTrue(limited.incomplete)
        XCTAssertTrue(limited.needsAttention)
    }

    func testGameAndBackupSignals() {
        for name in ["level.dat", "Saved Games", "SaveGames", "worlds", "player_data", "slot.sl2", "user.ess"] {
            XCTAssertEqual(QueueFinding.signal(name), .save)
        }
        XCTAssertEqual(QueueFinding.signal("com.zagrios.obelisk"), .game)
        XCTAssertEqual(QueueFinding.signal("MobileSync"), .backup)
        XCTAssertEqual(QueueFinding.signal("Caches"), .cache)
    }

    func testMissingAndSymlinkAreIncomplete() throws {
        let fm = FileManager.default
        let link = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let item = ReviewTarget(path: link.path, bytes: 1)
        XCTAssertTrue(try QueueFinding.inspect(item).incomplete)
        try fm.createSymbolicLink(at: link, withDestinationURL: fm.temporaryDirectory)
        defer { try? fm.removeItem(at: link) }
        XCTAssertTrue(try QueueFinding.inspect(item).incomplete)
    }
}
