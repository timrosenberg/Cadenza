import Testing
import Foundation
@testable import Hydrophone

/// Hermetic coverage for `NavidromeClient`'s request construction and the
/// composer roster's tolerant decoding.
/// No network — live behavior (login round-trip, real pagination, 401 retry)
/// is covered by `NavidromeLiveTests.swift`. See docs/08-testing.md, #22.
struct NavidromeClientTests {
    // MARK: - Composer decoding

    /// A representative `/api/artist?role=composer` page: a regular composer
    /// row, a synthetic joint-credit row (own id, comma-joined name), and a
    /// row missing `stats` entirely (tolerant decode must not throw).
    @Test func decodesComposerRoster() throws {
        let json = """
        [
          {"id":"ar1","name":"Johannes Brahms","stats":{
            "artist":{"songCount":40,"albumCount":6,"size":123456},
            "composer":{"songCount":38,"albumCount":6,"size":120000}}},
          {"id":"ar2","name":"Brahms, Clara Schumann, and Robert Schumann","stats":{
            "composer":{"songCount":3,"albumCount":1,"size":9000}}},
          {"id":"ar3","name":"No Stats Composer"}
        ]
        """
        let decoded = try JSONDecoder().decode([Composer].self, from: Data(json.utf8))
        #expect(decoded.count == 3)
        #expect(decoded[0].id == "ar1")
        #expect(decoded[0].name == "Johannes Brahms")
        #expect(decoded[0].songCount == 38)
        #expect(decoded[0].albumCount == 6)
        #expect(decoded[1].name == "Brahms, Clara Schumann, and Robert Schumann")
        #expect(decoded[1].songCount == 3)
        #expect(decoded[2].name == "No Stats Composer")
        #expect(decoded[2].songCount == nil)
        #expect(decoded[2].albumCount == nil)
    }

    // MARK: - Request construction

    private func client() -> NavidromeClient {
        let creds = ServerCredentials(baseURL: URL(string: "https://music.example.com")!,
                                      username: "tim", secret: "sesame", authMethod: .tokenSalt)
        return NavidromeClient(credentials: InMemoryCredentialStore(creds))
    }

    @Test func loginRequestTargetsAuthLoginNotAPI() async throws {
        let creds = ServerCredentials(baseURL: URL(string: "https://music.example.com")!,
                                      username: "tim", secret: "sesame", authMethod: .tokenSalt)
        let request = try await client().loginRequest(using: creds)
        #expect(request.url?.path == "/auth/login")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(request.httpBody)
        let decoded = try JSONDecoder().decode(NavidromeLoginRequest.self, from: body)
        #expect(decoded.username == "tim")
        #expect(decoded.password == "sesame")
        #expect(!String(data: body, encoding: .utf8)!.isEmpty)
    }

    @Test func apiRequestAttachesBearerTokenAndQueryItems() async throws {
        let creds = ServerCredentials(baseURL: URL(string: "https://music.example.com")!,
                                      username: "tim", secret: "sesame", authMethod: .tokenSalt)
        let token = NavidromeToken(raw: "abc123", expiresAt: nil)
        let query = [URLQueryItem(name: "_start", value: "0"), URLQueryItem(name: "role", value: "composer")]
        let request = try await client().apiRequest(path: "artist", query: query, token: token, using: creds)
        #expect(request.url?.path == "/api/artist")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "X-Nd-Authorization") == "Bearer abc123")
        let items = Dictionary(uniqueKeysWithValues:
            (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? [])
                .map { ($0.name, $0.value) })
        #expect(items["_start"] == "0")
        #expect(items["role"] == "composer")
        #expect(!request.url!.absoluteString.contains("sesame")) // secret never leaks into an authed request
    }
}
