import Testing
import Foundation
@testable import Hydrophone

/// Regression test for `ArtworkCache`. `clientBox` was declared `weak`, so the
/// inline `ClientBox(client)` AppModel assigned had no other owner and
/// deallocated immediately — leaving `clientBox` nil and artwork never loading.
@MainActor
@Suite(.serialized)
struct ArtworkCacheTests {
    @Test func clientBoxIsRetained() {
        let creds = ServerCredentials(baseURL: URL(string: "https://example.com")!,
                                      username: "u", secret: "s", authMethod: .tokenSalt)
        let client = SubsonicClient(credentials: InMemoryCredentialStore(creds))

        ArtworkCache.shared.clientBox = ClientBox(client)
        #expect(ArtworkCache.shared.clientBox != nil)
    }

    /// Songs of one album must share a cache identity (servers hand each song
    /// its own coverArt id for the same image), and that identity must match
    /// the album's — so the album page, hero and queue all reuse one download.
    @Test func artworkKeyCollapsesSongsOntoTheirAlbum() {
        var song = Song(id: "s1", title: "One")
        song.albumId = "al9"
        song.coverArt = "mf-s1_cafe"
        var sibling = Song(id: "s2", title: "Two")
        sibling.albumId = "al9"
        sibling.coverArt = "mf-s2_beef"
        let album = Album(id: "al9", name: "The Album")

        #expect(song.artworkKey == sibling.artworkKey)
        #expect(song.artworkKey == album.artworkKey)

        // No album to key by → fall back to the song's own coverArt id.
        var single = Song(id: "s3", title: "Loose")
        single.coverArt = "mf-s3_f00d"
        #expect(single.artworkKey == "mf-s3_f00d")
    }

    @Test func retryDelayParsesAndClampsRetryAfter() {
        func response(_ headers: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 429,
                            httpVersion: nil, headerFields: headers)!
        }
        #expect(ArtworkCache.retryDelay(from: response(["Retry-After": "5"])) == 5)
        #expect(ArtworkCache.retryDelay(from: response(["Retry-After": "900"])) == 30)  // clamp
        #expect(ArtworkCache.retryDelay(from: response([:])) == 2)                      // default
        #expect(ArtworkCache.retryDelay(from: response(["Retry-After": "soon"])) == 2)  // junk
    }

    @Test func alternateFetchIDsReuseOneAlbumCacheIdentity() async throws {
        try await withFixture { fixture in
            let first = await fixture.cache.image(coverArt: "song-one", cacheKey: "album:shared", size: 320)
            let second = await fixture.cache.image(coverArt: "song-two", cacheKey: "album:shared", size: 320)

            #expect(first != nil)
            #expect(second === first)
            #expect(ArtworkMockProtocol.state.ids == ["song-one"])
        }
    }

    @Test func visibleArtworkBypassesPendingPrefetches() async throws {
        try await withFixture { fixture in
            fixture.cache.prefetch((0..<24).map { request("held-\($0)") })
            try await waitUntil { ArtworkMockProtocol.state.ids.contains("held-0") }
            let visible = Task { await fixture.cache.image(coverArt: "visible", size: 480) }
            try await waitUntil { ArtworkMockProtocol.state.ids.contains("visible") }
            #expect(await visible.value != nil)
            #expect(ArtworkMockProtocol.state.ids == ["held-0", "visible"])
        }
    }

    @Test func replacingWindowDropsObsoletePendingArtwork() async throws {
        try await withFixture { fixture in
            fixture.cache.prefetch((0..<24).map { request("held-\($0)") })
            try await waitUntil { ArtworkMockProtocol.state.ids.contains("held-0") }
            fixture.cache.prefetch([request("replacement")])
            ArtworkMockProtocol.state.completeHeld()
            try await waitUntil { fixture.cache.cachedVariant(key: "replacement") != nil }
            #expect(ArtworkMockProtocol.state.ids == ["held-0", "replacement"])
        }
    }

    @Test func clearingWindowStopsPendingArtworkWithoutCancellingVisibleJoin() async throws {
        try await withFixture { fixture in
            fixture.cache.prefetch([request("held-0"), request("obsolete")])
            try await waitUntil { ArtworkMockProtocol.state.ids.contains("held-0") }
            let visible = Task { await fixture.cache.image(coverArt: "held-0", size: 480) }
            fixture.cache.prefetch([])
            ArtworkMockProtocol.state.completeHeld()
            #expect(await visible.value != nil)
            try await fixture.finishAllWork()
            #expect(ArtworkMockProtocol.state.ids == ["held-0"])
        }
    }

    @Test func serverChangeDiscardsPendingPrefetches() async throws {
        try await withFixture { fixture in
            fixture.cache.prefetch([request("held-0"), request("obsolete")])
            try await waitUntil { ArtworkMockProtocol.state.ids.contains("held-0") }
            fixture.cache.setServer(baseURL: URL(string: "https://other.example.com")!)
            ArtworkMockProtocol.state.completeHeld()
            try await fixture.finishAllWork()
            #expect(ArtworkMockProtocol.state.ids == ["held-0"])
        }
    }

    @Test func oversizedWindowFetchesOnlyTheBoundedPrefix() async throws {
        try await withFixture { fixture in
            let window = (0..<24).map { "album-\($0)" }
            fixture.cache.prefetch(window.map(request))
            try await waitUntil { fixture.cache.cachedVariant(key: "album-23") != nil }
            // Keep the worker busy, so it is sure to pick up the next window.
            fixture.cache.prefetch([request("held-0")])
            try await waitUntil { ArtworkMockProtocol.state.ids.contains("held-0") }
            // The oversized window reuses the 24 warmed entries rather than
            // downloading them again, and never reaches the 26 beyond the limit.
            fixture.cache.prefetch((0..<50).map { request("album-\($0)") })
            try await fixture.finishAllWork()
            #expect(ArtworkMockProtocol.state.ids == window + ["held-0"])
        }
    }

    private func withFixture(_ body: (ArtworkFixture) async throws -> Void) async throws {
        let fixture = ArtworkFixture()
        do {
            try await body(fixture)
        } catch {
            await fixture.finish()
            throw error
        }
        await fixture.finish()
    }

    @Test func albumPrefetchWindowWaitsForGeometryAndTracksVisibleIDs() {
        let albums = (0..<100).map { Album(id: "\($0)", name: "Album", coverArt: "art-\($0)") }
        #expect(AlbumsView.artworkToPrefetch(albums: albums, visibleIDs: ["0"], tileWidth: 0).isEmpty)
        #expect(AlbumsView.artworkToPrefetch(albums: albums, visibleIDs: [], tileWidth: 214).isEmpty)
        let initial = AlbumsView.artworkToPrefetch(albums: albums, visibleIDs: ["0", "8"], tileWidth: 214)
        #expect(initial.map(\.coverArt) == (9...32).map { "art-\($0)" })
        #expect(initial.allSatisfy { $0.size == 480 })
        let resized = AlbumsView.artworkToPrefetch(albums: albums, visibleIDs: ["97"], tileWidth: 260)
        #expect(resized.map(\.cacheKey) == ["album:98", "album:99"])
        #expect(resized.allSatisfy { $0.size == 640 })
        #expect(AlbumsView.artworkToPrefetch(albums: [], visibleIDs: ["97"], tileWidth: 260).isEmpty)
    }

    private func request(_ id: String) -> ArtworkCache.PrefetchRequest {
        .init(coverArt: id, size: 480)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        try #require(await artworkBecomes(condition), "Timed out waiting for artwork")
    }

    @Test func limiterCapsConcurrencyAndRunsEveryBody() async {
        let limiter = AsyncLimiter(limit: 3)
        let gauge = ConcurrencyGauge()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    await limiter.run {
                        await gauge.enter()
                        await Task.yield()
                        await gauge.exit()
                    }
                }
            }
        }
        let (peak, total) = await (gauge.peak, gauge.completed)
        #expect(peak <= 3)
        #expect(total == 20)
    }
}

/// Waits until `condition` holds, and returns as soon as it does. The limit is
/// generous because a busy Mac can start this work seconds late (#174).
@MainActor
func artworkBecomes(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(30)
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

private actor ConcurrencyGauge {
    private(set) var active = 0
    private(set) var peak = 0
    private(set) var completed = 0
    func enter() { active += 1; peak = max(peak, active) }
    func exit() { active -= 1; completed += 1 }
}

@MainActor
private final class ArtworkFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let session: URLSession
    private var ownedCache: ArtworkCache?
    private weak var releasedCache: ArtworkCache?
    var cache: ArtworkCache { ownedCache! }

    init() {
        ArtworkMockProtocol.state.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ArtworkMockProtocol.self]
        session = URLSession(configuration: config)
        ownedCache = ArtworkCache(session: session, directory: directory)
        let creds = ServerCredentials(baseURL: URL(string: "https://artwork.example.com")!,
                                      username: "u", secret: "s", authMethod: .tokenSalt)
        cache.clientBox = ClientBox(SubsonicClient(credentials: InMemoryCredentialStore(creds)))
    }

    /// Lets everything already queued run to its end, after which no further
    /// request can start. The cache's worker and image calls keep the cache alive
    /// while they have work, so its release is the signal. The cache can't be
    /// used afterwards.
    func finishAllWork() async throws {
        try #require(await releaseCache(), "Timed out waiting for artwork work to finish")
    }

    func finish() async {
        ownedCache?.prefetch([])
        let released = await releaseCache()
        #expect(released, "Artwork work must drain before its session is invalidated")
        guard released else { return }
        session.invalidateAndCancel()
        try? FileManager.default.removeItem(at: directory)
    }

    private func releaseCache() async -> Bool {
        // A queued request can reach the protocol after this begins. Complete
        // those too.
        ArtworkMockProtocol.state.completeHeld(stopHolding: true)
        if let ownedCache { releasedCache = ownedCache }
        ownedCache = nil
        return await artworkBecomes { releasedCache == nil }
    }
}

private final class ArtworkMockProtocol: URLProtocol, @unchecked Sendable {
    static let state = State()

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var started: [String] = []
        private var held: [ArtworkMockProtocol] = []
        private var isFinishing = false

        var ids: [String] { lock.withLock { started } }
        func reset() { lock.withLock { started = []; held = []; isFinishing = false } }
        func record(_ request: ArtworkMockProtocol, id: String) -> Bool {
            lock.withLock {
                started.append(id)
                guard id.hasPrefix("held-"), !isFinishing else { return false }
                held.append(request)
                return true
            }
        }
        func completeHeld(stopHolding: Bool = false) {
            let requests = lock.withLock {
                if stopHolding { isFinishing = true }
                let requests = held
                held = []
                return requests
            }
            requests.forEach { $0.complete() }
        }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let id = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "id" }?.value ?? "missing"
        if !Self.state.record(self, id: id) { complete() }
    }
    override func stopLoading() {}
    func complete() {
        let data = Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        client?.urlProtocol(self, didReceive: URLResponse(url: request.url!, mimeType: "image/png",
                                                         expectedContentLength: data.count,
                                                         textEncodingName: nil), cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
