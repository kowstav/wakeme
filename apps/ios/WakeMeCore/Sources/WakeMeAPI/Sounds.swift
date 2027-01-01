import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A short recording someone made (`GET /v1/media`). Usable in alarms and permissions as
/// `media:<id>` once the server has checked it ("clean").
public struct SoundDTO: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var soundId: String
    public var ownerId: String
    public var mime: String
    public var bytes: Int
    public var durationMs: Int?
    public var state: String
    public var rejectionReason: String?
    public var createdAt: String
}
/// A recording a friend offered. It plays here only after the person approved it.
public struct OfferedSoundDTO: Codable, Equatable, Sendable, Identifiable {
    public var media: SoundDTO
    public var offeredBy: PublicUser
    public var state: String
    public var id: String { media.id }
}

public enum SoundLimits {
    public static let bytes = 1_048_576
    public static let milliseconds = 30_000
}

public enum SoundError: Error, Equatable {
    /// The address for a file wasn't HTTPS.
    case insecureAddress
    case transferFailed
    /// What arrived isn't what the server recorded: too big, another file, or an unknown format.
    case notVerified
    case invalidRecording
}

/// Moves recordings to and from private storage through short-lived signed addresses. Requests carry
/// no account token or device signature and don't follow redirects: the address alone authorizes them.
public struct SoundStorage: Sendable {
    let transport: HTTPTransport

    public init(transport: HTTPTransport = SoundStorage.session) { self.transport = transport }

    public static let session: HTTPTransport = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 30
        return URLSessionTransport(session: URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil))
    }()

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func address(_ raw: String) throws -> URL {
        guard let url = URL(string: raw), let host = url.host() else { throw SoundError.insecureAddress }
        if url.scheme == "https" { return url }
        #if DEBUG
        if url.scheme == "http", ["127.0.0.1", "localhost"].contains(host) { return url } // the dev backend
        #endif
        throw SoundError.insecureAddress
    }

    func upload(_ data: Data, to target: UploadTarget) async throws {
        guard target.method == "PUT" else { throw SoundError.transferFailed }
        var r = URLRequest(url: try Self.address(target.url))
        r.httpMethod = "PUT"
        r.httpBody = data
        for (name, value) in target.headers {
            let name = name.lowercased()
            guard name != "authorization", name != "cookie" else { throw SoundError.transferFailed }
            if name != "content-length" { r.setValue(value, forHTTPHeaderField: name) } // URLSession sets it from the body
        }
        let (_, response) = try await transport.send(r)
        guard (200..<300).contains(response.statusCode) else { throw SoundError.transferFailed }
    }

    func download(_ signed: SignedDownload) async throws -> Data {
        guard ["audio/mp4", "audio/wav"].contains(signed.mime) else { throw SoundError.notVerified }
        let (data, response) = try await transport.send(URLRequest(url: try Self.address(signed.url)))
        guard (200..<300).contains(response.statusCode) else { throw SoundError.transferFailed }
        guard (1...SoundLimits.bytes).contains(data.count), APIClient.sha256Hex(data) == signed.sha256 else { throw SoundError.notVerified }
        return data
    }
}

struct UploadTarget: Codable, Sendable { let url: String; let method: String; let headers: [String: String]; let expiresAt: String }
struct SignedDownload: Codable, Sendable { let url: String; let expiresAt: String; let sha256: String; let mime: String }

extension WakeMeAPI {
    struct SoundsList: Codable { let media: [SoundDTO] }
    struct OfferedSoundsList: Codable { let sounds: [OfferedSoundDTO] }
    struct NewSound: Encodable { let kind = "voice"; let mime = "audio/mp4"; let bytes: Int; let sha256: String; let durationMs: Int; let rightsAttestation = true }
    struct SoundUpload: Codable { let media: SoundDTO; let upload: UploadTarget }
    struct SoundOffer: Encodable { let toUserId: String }
    struct SoundDecision: Encodable { let approve: Bool }

    public func sounds() async throws -> [SoundDTO] { try await client.get("/v1/media", as: SoundsList.self).media }
    public func offeredSounds() async throws -> [OfferedSoundDTO] { try await client.get("/v1/sound-library", as: OfferedSoundsList.self).sounds }
    public func offerSound(_ id: String, to userId: String) async throws { let _: OkDTO = try await client.post("/v1/media/\(id)/offer", body: SoundOffer(toUserId: userId)) }
    public func decideSound(_ id: String, approve: Bool) async throws { let _: OkDTO = try await client.post("/v1/sound-library/\(id)/decision", body: SoundDecision(approve: approve)) }
    public func deleteSound(_ id: String) async throws { let _: OkDTO = try await client.delete("/v1/media/\(id)") }

    /// Uploads an M4A recording the person says they may use; the server checks it before anyone can use it.
    public func uploadSound(_ data: Data, durationMs: Int, storage: SoundStorage = .init()) async throws -> SoundDTO {
        guard (1...SoundLimits.bytes).contains(data.count), (1...SoundLimits.milliseconds).contains(durationMs) else { throw SoundError.invalidRecording }
        let start: SoundUpload = try await client.post("/v1/media/uploads", body: NewSound(bytes: data.count, sha256: APIClient.sha256Hex(data), durationMs: durationMs))
        try await storage.upload(data, to: start.upload)
        return try await client.post("/v1/media/\(start.media.id)/finalize", body: Optional<Empty>.none, idempotent: true)
    }

    /// The recording itself, only if it is exactly the file the server checked.
    public func downloadSound(_ id: String, storage: SoundStorage = .init()) async throws -> Data {
        try await storage.download(try await client.get("/v1/media/\(id)/download"))
    }
}
