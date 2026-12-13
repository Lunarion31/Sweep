import XCTest
@testable import SweepCore
@testable import SweepApp

final class ProjectFolderTests: XCTestCase {
    func testRecognitionAndScanScope() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func folder(_ path: String, manifest: String? = nil) throws -> URL {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            if let manifest {
                try Data().write(to: url.deletingLastPathComponent().appendingPathComponent(manifest))
            }
            return url
        }
        let rust = try folder("server/target", manifest: "Cargo.toml")
        let dependencies = try folder("client/node_modules", manifest: "package.json")
        let nested = try folder("client/node_modules/lib/node_modules", manifest: "package.json")
        let hidden = try folder(".hidden/target", manifest: "Cargo.toml")
        let recent = try folder("active/target", manifest: "Cargo.toml")
        let link = recent.deletingLastPathComponent().appendingPathComponent("node_modules")
        try Data().write(to: link.deletingLastPathComponent().appendingPathComponent("package.json"))
        try fm.createSymbolicLink(at: link, withDestinationURL: dependencies)
        XCTAssertNil(ProjectFolder.identify(link))
        XCTAssertNil(ProjectFolder.identify(try folder("unrelated/target")))
        XCTAssertNil(ProjectFolder.identify(try folder("unrelated/node_modules")))
        XCTAssertNil(ProjectFolder.identify(nested))
        XCTAssertEqual(ProjectFolder.identify(recent), .cargo)
        for url in [rust, dependencies, nested, hidden] {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -40 * 86400)], ofItemAtPath: url.path)
        }
        let found = ProjectFolder.discover(in: root, before: Date(timeIntervalSinceNow: -30 * 86400))
        XCTAssertEqual(found[.cargo]?.map { $0.resolvingSymlinksInPath().path }, [rust.resolvingSymlinksInPath().path])
        XCTAssertEqual(found[.node]?.map { $0.resolvingSymlinksInPath().path }, [dependencies.resolvingSymlinksInPath().path])
    }

    func testProjectRulesRequireReview() {
        for kind in ProjectFolder.allCases {
            XCTAssertEqual(Rules.all.first { $0.id == kind.categoryID }?.safety, .review)
        }
    }

    func testSuggestionSuppression() async {
        await MainActor.run {
            let state = AppState()
            let item = FolderEntry(path: Paths.h("ProjectFixture/server/target").path, size: 123, isDirectory: true, modified: nil)
            XCTAssertTrue(state.canSuggest(item))
            state.dismissedProjects.insert(item.path)
            XCTAssertFalse(state.canSuggest(item))
            state.dismissedProjects.removeAll()
            state.selected.insert(item.path)
            XCTAssertFalse(state.canSuggest(item))
            state.selected.removeAll()
            state.enqueue(item)
            XCTAssertEqual(state.queue.items, [item])
            XCTAssertFalse(state.canSuggest(item))
        }
    }
}
