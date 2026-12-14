import XCTest
@testable import SweepApp

final class ItemOutlineTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    func testRelativeNamesAndTypesOnly() async throws {
        let root = try fixture()
        for path in ["package.json", "src/main.js", ".env", "node_modules/lib/private.txt", "src/a\nb.js"] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("SECRET CONTENT".utf8).write(to: url)
        }
        let outline = try await ItemOutline.scan(root)
        XCTAssertTrue(outline.facts.contains("Node package manifest"))
        XCTAssertTrue(outline.facts.contains("src/main.js"))
        XCTAssertTrue(outline.facts.contains("src/a\\nb.js"))
        for hidden in [root.deletingLastPathComponent().path, "SECRET CONTENT", ".env", "private.txt"] {
            XCTAssertFalse(outline.facts.contains(hidden))
        }
        let file = try await ItemOutline.scan(root.appendingPathComponent("package.json"))
        XCTAssertEqual(file.facts, "\"package.json\" — Node package manifest")
        XCTAssertEqual(file.paths.count, 1)
    }

    func testSkipsLinksIncludingSelectedRoot() async throws {
        let root = try fixture(), outside = try fixture()
        try Data().write(to: outside.appendingPathComponent("private.txt"))
        let link = root.appendingPathComponent("shortcut")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let outline = try await ItemOutline.scan(root)
        XCTAssertEqual(outline.paths, [root.path])
        XCTAssertFalse(outline.facts.contains("private.txt"))
        do {
            _ = try await ItemOutline.scan(link)
            XCTFail("Selected symlink must not be traversed")
        } catch ItemOutline.ScanError.link {}
    }

    func testLargeFolderKeepsManifestAndMarksSample() async throws {
        let root = try fixture()
        for i in 0..<90 { try Data().write(to: root.appendingPathComponent("a\(i).txt")) }
        try Data().write(to: root.appendingPathComponent("pyproject.toml"))
        let outline = try await ItemOutline.scan(root)
        XCTAssertEqual(outline.paths.count, 41)
        XCTAssertTrue(outline.facts.contains("Python project metadata"))
        XCTAssertTrue(outline.facts.contains("Partial tree"))
    }
}
