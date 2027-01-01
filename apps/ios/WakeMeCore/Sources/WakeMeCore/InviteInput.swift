import Foundation

/// What someone typed, pasted or opened to join, read generously (Postel's law): a 9-character code
/// in any case, with or without spaces and dashes, or an invite link (its token is used).
public struct InviteInput: Equatable, Sendable {
    public let token: String?
    public let code: String?

    public init?(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = text.range(of: "/i/") {
            let token = text[range.upperBound...].prefix { !"?#/ ".contains($0) }
            guard Self.isToken(String(token)) else { return nil }
            self.token = String(token)
            self.code = nil
            return
        }
        let chars = text.uppercased().filter { $0.isLetter || $0.isNumber }
        guard chars.count == 9 else { return nil }
        let a = Array(chars)
        self.token = nil
        self.code = "\(String(a[0..<3]))-\(String(a[3..<6]))-\(String(a[6..<9]))"
    }

    /// A link the system handed to the app. Any app or page can open one, so only the exact shapes
    /// are followed: `https://<invite host>/i/<token>` and `wakeme://i/<token>`. Opening a link never
    /// accepts anything; the app shows who invited you first.
    public init?(url: URL, inviteHost: String = "wakeme.app") {
        let parts = url.pathComponents.filter { $0 != "/" }
        let token: String
        switch url.scheme?.lowercased() {
        case "https" where url.host()?.lowercased() == inviteHost.lowercased() && url.port == nil && url.user() == nil && parts.count == 2 && parts[0] == "i":
            token = parts[1]
        case "wakeme" where url.host()?.lowercased() == "i" && parts.count == 1:
            token = parts[0]
        default:
            return nil
        }
        guard Self.isToken(token) else { return nil }
        self.token = token
        self.code = nil
    }

    /// Same shape the server accepts (`redeemInvite`).
    static func isToken(_ s: String) -> Bool {
        (20...64).contains(s.count) && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }
}
