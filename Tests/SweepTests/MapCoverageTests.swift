import XCTest
@testable import SweepApp
import SweepCore

final class MapCoverageTests: XCTestCase {
    @MainActor
    func testGapUsesUsedSpaceAndHomeTotal() {
        let summary = MapCoverage.summary(used: 421_260_000_000, mapped: 217_430_000_000)
        XCTAssertTrue(summary.contains(FS.format(203_830_000_000)))
        XCTAssertTrue(summary.contains("not shown"))
    }

    @MainActor
    func testNoMisleadingGapForUnavailableOrOverlappingSizes() {
        XCTAssertEqual(MapCoverage.summary(used: 0, mapped: 100), "Disk usage unavailable")
        XCTAssertFalse(MapCoverage.summary(used: 100, mapped: 100).contains("not shown"))
        XCTAssertTrue(MapCoverage.summary(used: 100, mapped: 120).contains("exceed"))
    }
}
