import XCTest
@testable import SweepCore
@testable import SweepApp

final class QueueTests: XCTestCase {
    private func item(_ name: String, _ size: Int64 = 10) -> FolderEntry {
        FolderEntry(path: Paths.h("QueueFixture/" + name).path, size: size, isDirectory: true, modified: nil)
    }

    func testQueueHandlesParentChildAndSiblingPrefixes() {
        var queue = RemovalQueue()
        let parent = item("App", 100), child = item("App/Game"), sibling = item("App2")
        queue.add(child)
        queue.add(sibling)
        queue.add(parent)
        queue.add(child)
        queue.add(parent)
        XCTAssertEqual(queue.items, [sibling, parent])
        XCTAssertEqual(queue.covering(child.path), parent)
        XCTAssertEqual(queue.total, 110)
        queue.remove(parent.path)
        XCTAssertNil(queue.covering(child.path))
        queue.forget([sibling.path])
        XCTAssertTrue(queue.items.isEmpty)
    }

    func testProtectedPathsAndTrash() {
        for path in [Paths.home, Paths.h("Library"), Paths.h(".ssh/key"), Paths.h(".Trash/file"),
                     Paths.h("Documents"), URL(fileURLWithPath: "/Applications/App.app")] {
            XCTAssertFalse(RemovalQueue.eligible(path))
        }
    }

    func testQueueOverridesOverlappingScanSelections() async {
        let parent = item("App", 100), child = item("App/Game"), sibling = item("App2")
        await MainActor.run {
            let state = AppState()
            state.categories = [CleanCategory(id: "test", name: "Test", why: "", safety: .safe,
                items: [parent, sibling].map { CleanItem(path: $0.path, size: $0.size) }, noAccess: false)]
            state.selected = [parent.path, sibling.path]
            state.enqueue(child)
            XCTAssertEqual(state.selected, [sibling.path])
            XCTAssertEqual(state.selectedTotal, 20)
            XCTAssertEqual(state.cleanupSelection.map { $0.0 }, [sibling.path, child.path])
            state.queue.remove(child.path)
            XCTAssertEqual(state.selectedTotal, 10)
        }
    }
}
