import XCTest
@testable import SweepCore
@testable import SweepApp

final class ReviewTests: XCTestCase {
    func context(_ path: String, duplicate: Bool = false) -> FileContext {
        let file = FoundFile(path: Paths.h(path).path, size: 512000000, modified: nil, opened: nil)
        return FileContext(file: file, duplicate: duplicate)
    }

    func testLocalRecognition() {
        XCTAssertEqual(context("Movies/Festival.mov").kind, "Video")
        XCTAssertEqual(context("Games/Example/Saves/slot1.dat").kind, "Possible game save")
        XCTAssertEqual(context("steamapps/common/Example/intro.mov").kind, "Possible game data")
        XCTAssertEqual(context("Downloads/example.dmg").kind, "Possible installer")
        XCTAssertEqual(context("Downloads/archive.zip").kind, "Archive")
        XCTAssertEqual(context("Mystery").kind, "Needs a closer look")
    }

    func testPrivateRequest() throws {
        let facts = context("Downloads/PrivateFolder/PrivateName.mov", duplicate: true).facts
        XCTAssertTrue(facts.contains("Matching copies found"))
        XCTAssertTrue(facts.contains("Downloads"))
        XCTAssertTrue(facts.contains("unknown"))
        let request = try AIReview.request(facts: facts, key: "synthetic-key")
        XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-key")
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        for secret in ["PrivateFolder", "PrivateName", "synthetic-key", "/Users/"] {
            XCTAssertFalse(body.contains(secret))
        }
    }

    func testOptionalProviderRoutesOnlyToAIML() throws {
        for queue in [false, true] {
            let request = try AIReview.request(facts: "sample", key: "test-only", queue: queue, provider: .aiml)
            XCTAssertEqual(request.url?.absoluteString, "https://api.aimlapi.com/v1/chat/completions")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Title"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-only")
            XCTAssertFalse(String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self).contains("test-only"))
        }
        XCTAssertEqual(ReviewProvider.aiml.keysPage.host, "aimlapi.com")
    }

    func testResponseHandling() throws {
        let good = Data(#"{"choices":[{"message":{"content":"  Preview it first.  "}}]}"#.utf8)
        XCTAssertEqual(try AIReview.decode(good, status: 200), "Preview it first.")
        for status in [302, 401, 403, 429, 500] {
            XCTAssertThrowsError(try AIReview.decode(good, status: status))
        }
        for bad in ["{}", "invalid", #"{"choices":[{"message":{"content":" "}}]}"#] {
            XCTAssertThrowsError(try AIReview.decode(Data(bad.utf8), status: 200))
        }
    }
}
