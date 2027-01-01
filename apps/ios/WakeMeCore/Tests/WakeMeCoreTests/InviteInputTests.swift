import Foundation
import XCTest
@testable import WakeMeCore

final class InviteInputTests: XCTestCase {
    private let token = "AbCdEfGh_-0123456789AbCdEfGh1234"

    func testCodesInAnyShape() {
        for raw in ["S9P-KR4-EZG", "s9p kr4 ezg", " S9PKR4EZG\n", "s9p—kr4—ezg"] { XCTAssertEqual(InviteInput(raw)?.code, "S9P-KR4-EZG", raw) }
        for raw in ["", "S9PKR4EZ", "S9PKR4EZGX"] { XCTAssertNil(InviteInput(raw), raw) }
    }

    func testPastedLinksAndSharedText() {
        for raw in ["https://wakeme.app/i/\(token)", "Let's wake each other up on Wake Me: https://wakeme.app/i/\(token) (code S9P-KR4-EZG)", "http://127.0.0.1:8787/i/\(token)?x=1"] {
            XCTAssertEqual(InviteInput(raw)?.token, token, raw)
        }
        XCTAssertNil(InviteInput("https://wakeme.app/i/"))
        XCTAssertNil(InviteInput("https://wakeme.app/i/short"))
    }

    func testOpenedLinksAreFollowedOnlyInTheExactShapes() throws {
        for ok in ["https://wakeme.app/i/\(token)", "https://WAKEME.app/i/\(token)?utm=1", "wakeme://i/\(token)"] {
            XCTAssertEqual(InviteInput(url: try XCTUnwrap(URL(string: ok)))?.token, token, ok)
        }
        for bad in ["http://wakeme.app/i/\(token)", "https://wakeme.app.evil.example/i/\(token)", "https://evil.example/i/\(token)", "https://wakeme.app@evil.example/i/\(token)",
                    "https://wakeme.app:8443/i/\(token)", "https://user@wakeme.app/i/\(token)", "https://wakeme.app/i/\(token)/more", "https://wakeme.app/x/\(token)", "https://wakeme.app/i/short",
                    "wakeme://i/\(token)/more", "wakeme://focus/\(token)", "wakeme://i/", "file:///i/\(token)", "wakeme://i/\(String(repeating: "a", count: 65))"] {
            XCTAssertNil(InviteInput(url: try XCTUnwrap(URL(string: bad), bad)), bad)
        }
    }
}
