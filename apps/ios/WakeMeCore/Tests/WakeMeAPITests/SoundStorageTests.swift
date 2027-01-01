import XCTest
@testable import WakeMeAPI

final class SoundStorageTests: XCTestCase {
    private let audio = Data("not really audio".utf8)
    private func signed(_ url: String = "https://files.example.com/a", mime: String = "audio/mp4", sha: String? = nil) -> SignedDownload {
        .init(url: url, expiresAt: "2026-10-20T00:00:00.000Z", sha256: sha ?? APIClient.sha256Hex(audio), mime: mime)
    }
    private func fails(_ expected: SoundError, _ what: String, _ work: () async throws -> Void) async {
        do { try await work(); XCTFail("accepted: \(what)") } catch { XCTAssertEqual(error as? SoundError, expected, what) }
    }

    func testDownloadsOnlyTheFileTheServerChecked() async throws {
        let body = String(decoding: audio, as: UTF8.self)
        let got = try await SoundStorage(transport: FakeTransport([(200, body, [:])])).download(signed())
        XCTAssertEqual(got, audio)
        await fails(.notVerified, "another file") { _ = try await SoundStorage(transport: FakeTransport([(200, body + "x", [:])])).download(self.signed()) }
        await fails(.notVerified, "an empty file") { _ = try await SoundStorage(transport: FakeTransport([(200, "", [:])])).download(self.signed()) }
        await fails(.notVerified, "too big, even with the right hash") {
            let big = String(repeating: "a", count: SoundLimits.bytes + 1)
            _ = try await SoundStorage(transport: FakeTransport([(200, big, [:])])).download(self.signed(sha: APIClient.sha256Hex(Data(big.utf8))))
        }
        await fails(.notVerified, "an unknown format") { _ = try await SoundStorage(transport: FakeTransport([(200, body, [:])])).download(self.signed(mime: "text/html")) }
        await fails(.transferFailed, "an expired address") { _ = try await SoundStorage(transport: FakeTransport([(403, "", [:])])).download(self.signed()) }
        await fails(.transferFailed, "a redirect") { _ = try await SoundStorage(transport: FakeTransport([(302, "", ["location": "https://elsewhere.example"])])).download(self.signed()) }
    }

    func testRefusesAddressesThatAreNotSecure() async {
        for url in ["http://files.example.com/a", "ftp://files.example.com/a", "memory://a", "file:///etc/passwd", "", "http://127.0.0.1.example.com/a"] {
            let t = FakeTransport([(200, "x", [:])])
            await fails(.insecureAddress, url) { _ = try await SoundStorage(transport: t).download(self.signed(url)) }
            XCTAssertTrue(t.requests.isEmpty, "nothing is sent to \(url)")
        }
    }

    func testUploadCarriesNoCredentials() async throws {
        let t = FakeTransport([(200, "", [:])])
        try await SoundStorage(transport: t).upload(audio, to: .init(url: "https://files.example.com/a?sig=1", method: "PUT", headers: ["content-type": "audio/mp4", "content-length": "16"], expiresAt: ""))
        let r = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(r.httpMethod, "PUT")
        XCTAssertEqual(r.httpBody, audio)
        XCTAssertEqual(r.allHTTPHeaderFields.map { Set($0.keys.map { $0.lowercased() }) }, ["content-type"])
        await fails(.transferFailed, "a header that would carry an account") {
            try await SoundStorage(transport: FakeTransport([])).upload(self.audio, to: .init(url: "https://files.example.com/a", method: "PUT", headers: ["Authorization": "x"], expiresAt: ""))
        }
        await fails(.transferFailed, "another method") {
            try await SoundStorage(transport: FakeTransport([])).upload(self.audio, to: .init(url: "https://files.example.com/a", method: "POST", headers: [:], expiresAt: ""))
        }
    }
}
