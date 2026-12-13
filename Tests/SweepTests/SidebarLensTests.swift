import XCTest
@testable import SweepApp

final class SidebarLensTests: XCTestCase {
    func testDisplacementIsConfinedToRim() {
        for y: CGFloat in [-29, -19.5, -9.5, 0, 9.5, 19.5, 29] {
            XCTAssertEqual(LensDepth.displacement(y: y, height: 39, depth: 1), 0)
        }
    }

    func testEdgesSampleInwardAndRespectDepth() {
        let top = LensDepth.displacement(y: -14.5, height: 39, depth: 1)
        XCTAssertGreaterThan(top, 0)
        XCTAssertEqual(LensDepth.displacement(y: 14.5, height: 39, depth: 1), -top)
        XCTAssertEqual(LensDepth.displacement(y: -14.5, height: 39, depth: 0.5), top / 2)
        XCTAssertEqual(LensDepth.displacement(y: -14.5, height: 39, depth: 0), 0)
    }
}
