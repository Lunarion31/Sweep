import XCTest
@testable import SweepCore

final class SmartCleanupTests: XCTestCase {
    private func item(_ name: String, folder: String = "Downloads", days: Double = 10, isFolder: Bool = false) -> TriageItem {
        let date = Date().addingTimeInterval(-days * 86400)
        return TriageItem(path: Paths.h(folder).appendingPathComponent(name).path, size: 1 << 20,
                          isFolder: isFolder, modified: date, opened: date)
    }

    func testRules() {
        let apps = ["zoom": "Zoom"]
        XCTAssertEqual(Triage.guess(item("movie.mp4.crdownload")).verdict, .trash)
        let installer = Triage.guess(item("Zoom-6.2.pkg"), apps: apps)
        XCTAssertEqual(installer.verdict, .trash)
        XCTAssertEqual(installer.app, "Zoom")
        XCTAssertEqual(Triage.guess(item("Firefox 140.dmg")).verdict, .probably)
        XCTAssertEqual(Triage.guess(item("IMG_2041.HEIC")).verdict, .yours)
        XCTAssertEqual(Triage.guess(item("Screenshot 2026-01-02 at 10.00.png")).verdict, .probably)
        XCTAssertEqual(Triage.guess(item("id_ed25519.pem")).verdict, .keep)
        XCTAssertEqual(Triage.guess(item("Thesis.docx", folder: "Documents", days: 3)).verdict, .keep)
        XCTAssertEqual(Triage.guess(item("Thesis.key", folder: "Documents", days: 3)).verdict, .keep)
        XCTAssertEqual(Triage.guess(item("mystery.bin", days: 800)).verdict, .probably)
    }

    func testApplyingAnAIReply() throws {
        let batch = [item("a.dmg"), item("id.pem"), item("b.jpg")].map { Triage.guess($0) }
        XCTAssertEqual(batch[1].verdict, .keep)
        let reply = """
        ```json
        {"items": [{"item": 1, "verdict": "trash", "app": "Firefox", "note": "**Firefox** installer."},
                   {"item": 2, "verdict": "trash", "app": null, "note": "Key."},
                   {"item": 9, "verdict": "trash", "note": "Out of range."}]}
        ```
        """
        let out = try XCTUnwrap(Triage.apply(reply, to: batch))
        XCTAssertEqual(out[0].verdict, .trash)
        XCTAssertEqual(out[0].app, "Firefox")
        XCTAssertEqual(out[0].note, "Firefox installer.")
        XCTAssertTrue(out[0].reviewed)
        // A rule-based "keep" never goes straight to trash.
        XCTAssertEqual(out[1].verdict, .yours)
        XCTAssertNil(out[1].app)
        // Left out by the reply: unchanged.
        XCTAssertEqual(out[2], batch[2])
        XCTAssertNil(Triage.apply("Sorry, I can't help.", to: batch))
    }

    func testPayloadHidesNames() {
        let text = Triage.payload([item("Secret Plans.pdf")], names: false)
        XCTAssertFalse(text.contains("Secret"))
        XCTAssertTrue(text.contains(".pdf"))
        XCTAssertTrue(Triage.payload([item("Secret Plans.pdf")], names: true).contains("Secret Plans.pdf"))
    }

    func testLeftoverMatching() {
        XCTAssertTrue(AppLeftovers.matches("com.tinyspeck.slackmacgap", id: "com.tinyspeck.slackmacgap", name: "Slack"))
        XCTAssertTrue(AppLeftovers.matches("com.tinyspeck.slackmacgap.plist", id: "com.tinyspeck.slackmacgap", name: "Slack"))
        XCTAssertTrue(AppLeftovers.matches("com.tinyspeck.slackmacgap.ShipIt", id: "com.tinyspeck.slackmacgap", name: "Slack"))
        XCTAssertTrue(AppLeftovers.matches("BQR82RBBHL.com.tinyspeck.slackmacgap", id: "com.tinyspeck.slackmacgap", name: "Slack"))
        XCTAssertTrue(AppLeftovers.matches("Slack", id: "com.tinyspeck.slackmacgap", name: "Slack"))
        XCTAssertFalse(AppLeftovers.matches("com.tinyspeck.slackmacgapx", id: "com.tinyspeck.slackmacgap", name: "Slack"))
        XCTAssertFalse(AppLeftovers.matches("Data", id: "com.x.data", name: "Data"))
        XCTAssertTrue(AppLeftovers.looksLikeBundleID("com.spotify.client.plist"))
        XCTAssertFalse(AppLeftovers.looksLikeBundleID("Google"))
    }

    func testLeftoversAndOrphans() throws {
        let lib = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: lib) }
        func make(_ rel: String, bytes: Int = 2 << 20) throws {
            let url = lib.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: bytes).write(to: url)
        }
        try make("Application Support/Slack/data.bin")
        try make("Caches/com.tinyspeck.slackmacgap/c.bin")
        try make("Preferences/com.tinyspeck.slackmacgap.plist", bytes: 100)
        try make("Caches/com.old.gone/c.bin")
        try make("Caches/com.apple.Safari/c.bin")
        try make("Caches/com.tinyspeck.slackmacgap.helper/c.bin")
        let slack = InstalledApp(path: "/Applications/Slack.app", name: "Slack", bundleID: "com.tinyspeck.slackmacgap", version: "4")

        let found = AppLeftovers.leftovers(for: slack, library: lib)
        XCTAssertEqual(Set(found.map { ($0.path as NSString).lastPathComponent }),
                       ["Slack", "com.tinyspeck.slackmacgap", "com.tinyspeck.slackmacgap.plist", "com.tinyspeck.slackmacgap.helper"])

        let orphans = AppLeftovers.orphans(installed: [slack], isInstalled: { _ in false }, library: lib)
        XCTAssertEqual(orphans.map { ($0.path as NSString).lastPathComponent }, ["com.old.gone"])
        XCTAssertTrue(AppLeftovers.orphans(installed: [slack], isInstalled: { $0 == "com.old.gone" }, library: lib).isEmpty)
    }
}
