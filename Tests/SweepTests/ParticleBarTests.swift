import XCTest
@testable import SweepApp

final class ParticleBarTests: XCTestCase {
    @MainActor func testPointerFollowsRoundedBoundaries() {
        let bar = ParticleBar(segments: [.init(id: "apps", bytes: 24), .init(id: "music", bytes: 1),
                                        .init(id: "other", bytes: 25)], capacity: 100)
        XCTAssertEqual(bar.bands(columns: 10), ["apps": 0..<2, "music": 2..<3, "other": 3..<5])
        XCTAssertEqual(bar.category(at: 11, width: 60), "apps")
        XCTAssertEqual(bar.category(at: 12, width: 60), "music")
        XCTAssertEqual(bar.category(at: 18, width: 60), "other")
        XCTAssertNil(bar.category(at: 30, width: 60))
        XCTAssertNil(bar.category(at: 0, width: 0))
    }

    @MainActor func testCapacityBoundsDuringScan() {
        let items = [BarSegment(id: "apps", bytes: 90), BarSegment(id: "documents", bytes: 40)]
        XCTAssertTrue(ParticleBar(segments: items, capacity: 0).bands(columns: 10).isEmpty)
        XCTAssertEqual(ParticleBar(segments: items, capacity: 100).bands(columns: 10),
                       ["apps": 0..<9, "documents": 9..<10])
    }
}
