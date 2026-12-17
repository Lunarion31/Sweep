import XCTest
@testable import SweepApp

final class MenuLabelTests: XCTestCase {
    @MainActor func testIconIsAVisibleTemplateImage() throws {
        let icon = MenuLabel.icon
        XCTAssertTrue(icon.isTemplate)
        XCTAssertEqual(icon.accessibilityDescription, "Sweep")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(icon.tiffRepresentation)))
        let drawn = (0..<bitmap.pixelsWide).contains { x in
            (0..<bitmap.pixelsHigh).contains { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.9 }
        }
        XCTAssertTrue(drawn)
    }
}
