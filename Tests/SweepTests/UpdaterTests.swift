import XCTest
import CryptoKit
@testable import SweepCore

final class UpdaterTests: XCTestCase {
    func testVersionOrdering() {
        XCTAssertTrue(Updater.isNewer("1.10.0", than: "1.9.2"))
        XCTAssertTrue(Updater.isNewer("v1.0.1", than: "1.0"))
        XCTAssertFalse(Updater.isNewer("1.0.0", than: "1.0"))
        XCTAssertFalse(Updater.isNewer("0.9", than: "1.0.0"))
    }

    func testParseRequiresSignedDMG() throws {
        func payload(_ assets: [String], draft: Bool = false) -> Data {
            let list = assets.map { #"{"name":"\#($0)","browser_download_url":"https://example.com/\#($0)"}"# }.joined(separator: ",")
            return Data(#"{"tag_name":"v1.2.0","body":"Notes","html_url":"https://github.com/x","draft":\#(draft),"prerelease":false,"assets":[\#(list)]}"#.utf8)
        }
        let r = try Updater.parse(payload(["Sweep-1.2.0.dmg", "Sweep-1.2.0.dmg.sig"]))
        XCTAssertEqual(r.version, "1.2.0")
        XCTAssertEqual(r.signature.lastPathComponent, "Sweep-1.2.0.dmg.sig")
        XCTAssertThrowsError(try Updater.parse(payload(["Sweep-1.2.0.dmg"])))
        XCTAssertThrowsError(try Updater.parse(payload(["Sweep-1.2.0.dmg", "Sweep-1.2.0.dmg.sig"], draft: true)))
    }

    func testSignatureVerification() throws {
        let key = Curve25519.Signing.PrivateKey()
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        let file = Data("dmg bytes".utf8)
        let sig = Data(try key.signature(for: file).base64EncodedString().utf8)
        XCTAssertTrue(Updater.verify(file, signature: sig, key: pub))
        XCTAssertFalse(Updater.verify(Data("tampered".utf8), signature: sig, key: pub))
        XCTAssertFalse(Updater.verify(file, signature: sig))  // the real release key didn't sign this
        XCTAssertFalse(Updater.verify(file, signature: Data("junk".utf8), key: pub))
    }
}
