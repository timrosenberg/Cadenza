import Foundation

/// Typed errors surfaced by `SubsonicClient`. See docs/02-opensubsonic-api.md.
enum SubsonicError: Error, Sendable, Equatable {
    case notConfigured
    case invalidURL
    case transport(String)
    case http(status: Int)
    case decoding(String)
    /// A Subsonic API-level failure carrying the server's error code + message.
    case api(code: Int, message: String)

    /// Map a URLSession failure to `.transport`. The ATS cleartext block gets
    /// an actionable message: local plain HTTP is allowed via the
    /// NSAllowsLocalNetworking exception (Info.plist), but a non-local
    /// `http://` host is refused by macOS and the raw error is cryptic.
    static func transport(from error: any Error) -> SubsonicError {
        if (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection {
            return .transport("""
            macOS blocks plain-HTTP connections to non-local servers. \
            Use an https:// address, or a local one \
            (an IP like 192.168.1.10 or a name like nas.local) for a home server.
            """)
        }
        return .transport(error.localizedDescription)
    }

    /// The server answered and refused the login, as opposed to being
    /// unreachable or broken. 40-44 and 50 are the API's authentication codes.
    var isLoginRejection: Bool {
        switch self {
        case let .http(status): status == 401 || status == 403
        case let .api(code, _): (40...44).contains(code) || code == 50
        case .notConfigured, .invalidURL, .transport, .decoding: false
        }
    }

    var userMessage: String {
        switch self {
        case .notConfigured: return "No server is configured. Open Settings to connect."
        case .invalidURL: return "The server address is not a valid URL."
        case let .transport(message): return "Could not reach the server: \(message)"
        case let .http(status): return "The server returned HTTP \(status)."
        case let .decoding(message): return "Unexpected response from the server: \(message)"
        case let .api(code, message): return "Server error \(code): \(message)"
        }
    }
}
