import XCTest
import Darwin
@testable import SweepCore

final class AppMemoryTests: XCTestCase {
    private let mb: UInt64 = 1 << 20
    private let chrome = AppMemory.App(pid: 10, name: "Google Chrome", bundlePath: "/Applications/Google Chrome.app")
    private let xcode = AppMemory.App(pid: 20, name: "Xcode", bundlePath: "/Applications/Xcode.app")
    private let simulator = AppMemory.App(pid: 30, name: "Simulator",
                                          bundlePath: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app")

    func testHelpersCountTowardTheirApp() {
        let usage = AppMemory.attribute([
            .init(pid: 10, path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", bytes: 300 * mb),
            .init(pid: 11, path: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)", bytes: 200 * mb),
            .init(pid: 12, path: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", bytes: 50 * mb),
        ], to: [chrome])
        XCTAssertEqual(usage, [AppMemoryUsage(pid: 10, name: "Google Chrome", bundlePath: chrome.bundlePath, bytes: 550 * mb)])
    }

    func testNestedAppIsCountedOnItsOwn() {
        let usage = AppMemory.attribute([
            .init(pid: 20, path: "/Applications/Xcode.app/Contents/MacOS/Xcode", bytes: 900 * mb),
            .init(pid: 30, path: simulator.bundlePath + "/Contents/MacOS/Simulator", bytes: 400 * mb),
            .init(pid: 31, path: simulator.bundlePath + "/Contents/XPCServices/Helper.xpc/Contents/MacOS/Helper", bytes: 10 * mb),
            .init(pid: 21, path: "/Applications/Xcode.app/Contents/SharedFrameworks/SourceKit.framework/sourcekitd", bytes: 100 * mb),
        ], to: [xcode, simulator])
        XCTAssertEqual(usage.map(\.name), ["Xcode", "Simulator"])
        XCTAssertEqual(usage.map(\.bytes), [1000 * mb, 410 * mb])
    }

    func testCopiesOfOneAppKeepTheirOwnHelpers() {
        let second = AppMemory.App(pid: 50, name: "Google Chrome", bundlePath: chrome.bundlePath)
        let helper = chrome.bundlePath + "/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"
        let usage = AppMemory.attribute([
            .init(pid: 10, parent: 1, path: chrome.bundlePath + "/Contents/MacOS/Google Chrome", bytes: 100 * mb),
            .init(pid: 50, parent: 1, path: chrome.bundlePath + "/Contents/MacOS/Google Chrome", bytes: 100 * mb),
            .init(pid: 11, parent: 10, path: helper, bytes: 10 * mb),
            .init(pid: 51, parent: 50, path: helper, bytes: 200 * mb),
            // A grandchild still finds its copy.
            .init(pid: 52, parent: 51, path: helper, bytes: 300 * mb),
            // launchd started this one, so it goes to the oldest copy.
            .init(pid: 60, parent: 1, path: chrome.bundlePath + "/Contents/XPCServices/S.xpc/Contents/MacOS/S", bytes: 1 * mb),
        ], to: [second, chrome])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: usage.map { ($0.pid, $0.bytes) }), [10: 111 * mb, 50: 600 * mb])
    }

    func testParentLoopsEndTheSearch() {
        let second = AppMemory.App(pid: 50, name: "Google Chrome", bundlePath: chrome.bundlePath)
        let helper = chrome.bundlePath + "/Contents/MacOS/Helper"
        let usage = AppMemory.attribute([
            .init(pid: 70, parent: 71, path: helper, bytes: mb),
            .init(pid: 71, parent: 70, path: helper, bytes: mb),
        ], to: [chrome, second])
        XCTAssertEqual(usage.map(\.pid), [10])
        XCTAssertEqual(usage.first?.bytes, 2 * mb)
    }

    func testHelpersOutsideTheBundleGoToTheResponsibleApp() {
        let safari = AppMemory.App(pid: 40, name: "Safari", bundlePath: "/Applications/Safari.app")
        let webContent = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"
        let usage = AppMemory.attribute([
            .init(pid: 40, path: "/Applications/Safari.app/Contents/MacOS/Safari", bytes: 200 * mb),
            .init(pid: 41, parent: 1, responsible: 40, path: webContent, bytes: 900 * mb),
            .init(pid: 42, parent: 1, responsible: 40, path: webContent, bytes: 300 * mb),
            // Responsible for by something that isn't a listed app, or by nothing: left out.
            .init(pid: 43, parent: 1, responsible: 999, path: webContent, bytes: 50 * mb),
            .init(pid: 44, parent: 1, path: "/usr/libexec/trustd", bytes: 40 * mb),
        ], to: [chrome, safari])
        XCTAssertEqual(usage.map(\.name), ["Safari"])
        XCTAssertEqual(usage.first?.bytes, 1400 * mb)
    }

    func testTheBundleWinsOverResponsibility() {
        // A helper inside Simulator.app counts as Simulator even if Xcode launched it.
        let usage = AppMemory.attribute([
            .init(pid: 20, path: "/Applications/Xcode.app/Contents/MacOS/Xcode", bytes: 100 * mb),
            .init(pid: 30, responsible: 20, path: simulator.bundlePath + "/Contents/MacOS/Simulator", bytes: 400 * mb),
        ], to: [xcode, simulator])
        XCTAssertEqual(usage.map(\.name), ["Simulator", "Xcode"])
    }

    func testResponsibilityPicksTheCopyOfAnApp() {
        let second = AppMemory.App(pid: 50, name: "Google Chrome", bundlePath: chrome.bundlePath)
        let usage = AppMemory.attribute([
            .init(pid: 10, path: chrome.bundlePath + "/Contents/MacOS/Google Chrome", bytes: mb),
            .init(pid: 50, path: chrome.bundlePath + "/Contents/MacOS/Google Chrome", bytes: mb),
            .init(pid: 60, parent: 1, responsible: 50, path: chrome.bundlePath + "/Contents/XPCServices/S.xpc/Contents/MacOS/S", bytes: 8 * mb),
        ], to: [chrome, second])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: usage.map { ($0.pid, $0.bytes) }), [10: mb, 50: 9 * mb])
    }

    func testOwnPIDCountsEvenWhenThePathDiffers() {
        // A translocated app runs from a random path, but NSRunningApplication still names its pid.
        let usage = AppMemory.attribute([
            .init(pid: 10, path: "/private/var/folders/xy/T/AppTranslocation/ABC/d/Google Chrome.app/Contents/MacOS/Google Chrome", bytes: 80 * mb),
        ], to: [chrome])
        XCTAssertEqual(usage.first?.bytes, 80 * mb)
    }

    func testHelpersFollowTheBundleTheAppRunsFrom() {
        let moved = "/private/var/folders/xy/T/AppTranslocation/ABC/d/Google Chrome.app"
        let usage = AppMemory.attribute([
            .init(pid: 10, path: moved + "/Contents/MacOS/Google Chrome", bytes: 80 * mb),
            .init(pid: 11, parent: 10, path: moved + "/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", bytes: 20 * mb),
            .init(pid: 12, path: "/private/var/folders/xy/T/AppTranslocation/ABC/d/Other.app/Contents/MacOS/Other", bytes: 5 * mb),
        ], to: [chrome])
        XCTAssertEqual(usage.map(\.bytes), [100 * mb])
    }

    func testBundleOfExecutable() {
        XCTAssertEqual(AppMemory.bundle(of: "/Applications/Foo.app/Contents/MacOS/Foo"), "/Applications/Foo.app")
        XCTAssertEqual(AppMemory.bundle(of: "/A.app/Contents/Frameworks/H.app/Contents/MacOS/H"), "/A.app/Contents/Frameworks/H.app")
        XCTAssertNil(AppMemory.bundle(of: "/usr/bin/zsh"))
        XCTAssertNil(AppMemory.bundle(of: "/opt/tool/Contents/MacOS/tool"))
    }

    func testProcessesOutsideAppsAndLookalikePathsAreIgnored() {
        let usage = AppMemory.attribute([
            .init(pid: 1, path: "/usr/libexec/trustd", bytes: 40 * mb),
            .init(pid: 2, path: "/Applications/Google Chrome.app.backup/Contents/MacOS/Google Chrome", bytes: 70 * mb),
            .init(pid: 3, path: "/Applications/Google Chrome.app", bytes: 5 * mb),
        ], to: [chrome])
        XCTAssertTrue(usage.isEmpty, "Only paths inside the bundle, or the app's own pid, count")
    }

    func testSortedByMemoryThenName() {
        let a = AppMemory.App(pid: 1, name: "beta", bundlePath: "/Applications/B.app")
        let b = AppMemory.App(pid: 2, name: "Alpha", bundlePath: "/Applications/A.app")
        let c = AppMemory.App(pid: 3, name: "Big", bundlePath: "/Applications/C.app")
        let usage = AppMemory.attribute([
            .init(pid: 1, path: "/Applications/B.app/Contents/MacOS/B", bytes: mb),
            .init(pid: 2, path: "/Applications/A.app/Contents/MacOS/A", bytes: mb),
            .init(pid: 3, path: "/Applications/C.app/Contents/MacOS/C", bytes: 9 * mb),
        ], to: [a, b, c])
        XCTAssertEqual(usage.map(\.name), ["Big", "Alpha", "beta"])
    }

    func testAppsWithoutReadableProcessesAreLeftOut() {
        XCTAssertTrue(AppMemory.attribute([], to: [chrome, xcode]).isEmpty)
    }

    func testLiveSampleIncludesThisProcessOnly() throws {
        let processes = AppMemory.processes()
        let me = try XCTUnwrap(processes.first { $0.pid == getpid() })
        XCTAssertGreaterThan(me.bytes, 0)
        XCTAssertFalse(me.path.isEmpty)
        // launchd (pid 1) belongs to root and must never be listed.
        XCTAssertFalse(processes.contains { $0.pid == 1 })
    }
}
