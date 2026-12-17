import XCTest
@testable import SweepCore
@testable import SweepApp

final class LocalSnapshotsTests: XCTestCase {
    private let listing = """
    Snapshots for disk /:
    com.apple.TimeMachine.2026-12-16-180717.local
    com.apple.os.update-ABC
    com.apple.TimeMachine.2026-12-17-182640.local

    """

    func testOnlyTimeMachineSnapshotsAreListed() throws {
        let found = LocalSnapshots.parse(listing)
        XCTAssertEqual(found.map(\.name), ["com.apple.TimeMachine.2026-12-16-180717.local", "com.apple.TimeMachine.2026-12-17-182640.local"])
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: try XCTUnwrap(found[0].date))
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second], [2026, 12, 16, 18, 7, 17])
        XCTAssertTrue(LocalSnapshots.parse("Snapshots for disk /:\n").isEmpty)
    }

    private let listCall = ["listlocalsnapshots", "/"]
    private let thinCall = ["thinlocalsnapshots", "/", "1073741824", "3"]
    private let newest = "com.apple.TimeMachine.2026-12-17-182640.local"

    func testThinningAsksForOneGigabyteAtUrgencyThree() throws {
        var calls: [[String]] = []
        let result = try LocalSnapshots.thin(confirmed: LocalSnapshots.parse(listing)) { arguments in
            calls.append(arguments)
            return .init(status: 0, text: calls.contains(self.thinCall) ? self.newest : self.listing, error: "")
        }
        XCTAssertEqual(calls, [listCall, thinCall, listCall])
        XCTAssertEqual(result, .thinned(removed: 1, remaining: LocalSnapshots.parse(newest)))
    }

    func testThinningDoesNothingWithoutSnapshots() throws {
        var calls: [[String]] = []
        let result = try LocalSnapshots.thin(confirmed: LocalSnapshots.parse(listing)) {
            calls.append($0)
            return .init(status: 0, text: "Snapshots for disk /:", error: "")
        }
        XCTAssertEqual(calls, [listCall])
        XCTAssertEqual(result, .thinned(removed: 0, remaining: []))
    }

    func testUnseenSnapshotsNeedAnotherConfirmation() throws {
        var calls: [[String]] = []
        let current = LocalSnapshots.parse(listing)
        let result = try LocalSnapshots.thin(confirmed: [current[0]]) {
            calls.append($0)
            return .init(status: 0, text: self.listing, error: "")
        }
        XCTAssertEqual(calls, [listCall])
        XCTAssertEqual(result, .changed(current))
    }

    func testExpiredSnapshotsDoNotBlockThinning() throws {
        let result = try LocalSnapshots.thin(confirmed: LocalSnapshots.parse(listing)) { _ in
            .init(status: 0, text: self.newest, error: "")
        }
        XCTAssertEqual(result, .thinned(removed: 0, remaining: LocalSnapshots.parse(newest)))
    }

    func testThinningFailureKeepsTheReason() {
        XCTAssertThrowsError(try LocalSnapshots.thin(confirmed: LocalSnapshots.parse(listing)) { arguments in
            arguments == self.listCall ? .init(status: 0, text: self.listing, error: "") : .init(status: 1, text: "", error: "Not permitted\n")
        }) { XCTAssertTrue($0.localizedDescription.hasSuffix("Not permitted"), $0.localizedDescription) }
    }

    func testFailedListingAfterThinningIsNotReportedAsAFailedThin() throws {
        var lists = 0
        let result = try LocalSnapshots.thin(confirmed: LocalSnapshots.parse(listing)) { arguments in
            if arguments == self.listCall { lists += 1 }
            return .init(status: lists > 1 ? 22 : 0, text: self.listing, error: "")
        }
        XCTAssertEqual(result, .unverified)
    }

    @MainActor func testMessages() {
        XCTAssertEqual(AppState.message(.thinned(removed: 1, remaining: [])), "Removed 1 Time Machine snapshot")
        XCTAssertEqual(AppState.message(.thinned(removed: 2, remaining: [])), "Removed 2 Time Machine snapshots")
        XCTAssertEqual(AppState.message(.thinned(removed: 0, remaining: [])), "There are no Time Machine snapshots left to thin")
        XCTAssertEqual(AppState.message(.thinned(removed: 0, remaining: LocalSnapshots.parse(listing))), "macOS kept every Time Machine snapshot")
    }
}
