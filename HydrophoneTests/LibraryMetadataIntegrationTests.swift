import Foundation
import Testing
@testable import Hydrophone

extension ConnectionModelNativeFeaturesTests {
    @Test(.timeLimit(.minutes(1))) func savedLibraryShowsWithoutTheServerThenGoesLiveWhenItReturns() async throws {
        let firstPing = MetadataIntegrationGate()
        let retry = MetadataIntegrationGate()
        let search = MetadataIntegrationGate()
        let pings = MetadataResponseCounter()
        let persistence = MetadataIntegrationStore()
        await persistence.setSeed(LibraryMetadataSnapshot(songs: [Song(id: "seed", title: "Warm")]))
        await ConnectionProbeMockProtocol.reset()
        await ConnectionProbeMockProtocol.setAsyncHandler { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("ping.view") {
                switch await pings.next() {
                case 1: await firstPing.wait(); return Self.response(status: 503)
                case 2: await retry.wait()
                default: break
                }
            }
            if path.hasSuffix("search3.view") { await search.wait() }
            return Self.metadataResponse(request)
        }
        let (connection, library) = makeMetadataModels(persistence)
        connection.reconnectDelay = .milliseconds(1)
        let launch = Task { await connection.refresh() }
        while library.songs.isEmpty { await Task.yield() }
        #expect(library.songs.map(\.id) == ["seed"])
        #expect(connection.state == .connecting)

        // The server fails: the rows stay, and nothing loads or syncs.
        await firstPing.release()
        await launch.value
        await library.loadSongsIfNeeded()
        #expect(connection.serverProblem == .unavailable)
        #expect(library.songs.map(\.id) == ["seed"])
        #expect(await ConnectionProbeMockProtocol.count(pathSuffix: "search3.view") == 0)

        // It comes back without being asked, and the rows are never cleared.
        await retry.release()
        await search.waitUntilEntered()
        #expect(connection.isConnected)
        #expect(connection.serverProblem == nil)
        #expect(library.songs.map(\.id) == ["seed"])
        #expect(await persistence.opens == 1)
        await search.release()
        await library.metadataRefreshTask?.value
        #expect(library.songs.map(\.id) == ["live"])
        #expect(await persistence.finishedSyncs == 1)
    }

    @Test(.timeLimit(.minutes(1))) func refusedLoginHidesTheSavedLibrary() async {
        let ping = MetadataIntegrationGate()
        let persistence = MetadataIntegrationStore()
        await persistence.setSeed(LibraryMetadataSnapshot(songs: [Song(id: "private", title: "Private")]))
        await ConnectionProbeMockProtocol.reset()
        await ConnectionProbeMockProtocol.setAsyncHandler { _ in
            await ping.wait()
            return Self.response(status: 401)
        }
        let (connection, library) = makeMetadataModels(persistence)
        connection.reconnectDelay = .milliseconds(1)
        let launch = Task { await connection.refresh() }
        while library.songs.isEmpty { await Task.yield() }
        await ping.release()
        await launch.value
        #expect(!connection.isConnected)
        #expect(connection.serverProblem == .loginRejected)
        #expect(library.songs.isEmpty)
        #expect(await library.metadataAllowsLoading() == false)
    }

    @Test func missingStoreStillLoadsTheLiveLibrary() async {
        let persistence = MetadataIntegrationStore()
        await persistence.disableOpening()
        await ConnectionProbeMockProtocol.reset()
        await ConnectionProbeMockProtocol.setHandler(Self.metadataResponse)
        let (connection, library) = makeMetadataModels(persistence)
        await connection.refresh()
        await library.metadataRefreshTask?.value
        #expect(connection.isConnected)
        #expect(library.songs.map(\.id) == ["live"])
    }

    @Test func disconnectRetiresHeldLiveRefresh() async {
        let gate = MetadataIntegrationGate()
        let persistence = MetadataIntegrationStore()
        await persistence.setSeed(LibraryMetadataSnapshot(songs: [Song(id: "seed", title: "Warm")]))
        await ConnectionProbeMockProtocol.reset()
        await ConnectionProbeMockProtocol.setAsyncHandler { request in
            if request.url?.path.hasSuffix("search3.view") == true { await gate.wait() }
            return Self.metadataResponse(request)
        }
        let (connection, library) = makeMetadataModels(persistence)
        await connection.refresh()
        await gate.waitUntilEntered()
        let refresh = library.metadataRefreshTask
        await connection.disconnect()
        await gate.release()
        await refresh?.value
        #expect(library.songs.isEmpty)
        #expect(await persistence.finishedSyncs == 0)
    }

    func makeMetadataModels(_ persistence: any MetadataPersistence) -> (ConnectionModel, LibraryModel) {
        let credentials = ServerCredentials(baseURL: URL(string: "https://metadata.example")!,
                                            username: "listener", secret: "fixture", authMethod: .tokenSalt)
        let store = InMemoryCredentialStore(credentials)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ConnectionProbeMockProtocol.self]
        let session = URLSession(configuration: config)
        let client = SubsonicClient(credentials: store, session: session)
        let native = NavidromeClient(credentials: store, session: session)
        let connection = ConnectionModel(client: client, navidrome: native, credentials: store)
        let library = LibraryModel(client: client, navidrome: native, nativeFeaturesAvailable: {
            await connection.nativeFeaturesAvailable()
        }, metadata: persistence)
        _ = AppModel(credentials: store, client: client, playback: PlaybackService(client: client),
                     connection: connection, library: library, player: PlayerModel())
        return (connection, library)
    }

    nonisolated static func metadataResponse(_ request: URLRequest) -> ConnectionProbeMockProtocol.Response {
        let path = request.url?.path ?? ""
        if path.hasSuffix("/auth/login") { return response(status: 401) }
        let payload: String
        if path.hasSuffix("search3.view") {
            payload = #""searchResult3":{"song":[{"id":"live","title":"Live"}]}"#
        } else if path.hasSuffix("getArtists.view") {
            payload = #""artists":{"index":[]}"#
        } else if path.hasSuffix("getAlbumList2.view") {
            payload = #""albumList2":{"album":[]}"#
        } else if path.hasSuffix("getGenres.view") {
            payload = #""genres":{"genre":[]}"#
        } else if path.hasSuffix("getPlaylists.view") {
            payload = #""playlists":{"playlist":[]}"#
        } else if path.hasSuffix("getStarred2.view") {
            payload = #""starred2":{"song":[],"album":[]}"#
        } else if path.hasSuffix("startScan.view") || path.hasSuffix("getScanStatus.view") {
            payload = #""scanStatus":{"scanning":false,"count":1}"#
        } else { payload = #""type":"navidrome""# }
        return response(status: 200,
                        body: Data(
                            "{\"subsonic-response\":{\"status\":\"ok\",\"version\":\"1.16.1\",\(payload)}}".utf8
                        ))
    }

    nonisolated static func response(status: Int, body: Data = Data()) -> ConnectionProbeMockProtocol.Response {
        .init(status: status, headers: ["Content-Type": "application/json"], body: body)
    }
}

actor MetadataIntegrationGate {
    private var isOpen = false
    private var entered = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        entered = true
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func waitUntilEntered() async {
        while !entered { await Task.yield() }
    }
    func release() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

actor MetadataIntegrationStore: MetadataPersistence {
    private var snapshot: LibraryMetadataSnapshot?
    private var available = true
    private var session: MetadataSession?
    private(set) var opens = 0
    private(set) var finishedSyncs = 0
    func setSeed(_ snapshot: LibraryMetadataSnapshot) { self.snapshot = snapshot }
    func disableOpening() { available = false }
    func open(for credentials: ServerCredentials) -> MetadataSession? {
        opens += 1
        guard available else { return nil }
        let session = MetadataSession(scope: "test", generation: UUID())
        self.session = session
        return session
    }
    func close() { session = nil }
    func read(for session: MetadataSession) -> LibraryMetadataSnapshot? { snapshot }
    func write(_ change: MetadataWrite, for session: MetadataSession) {}
    func beginSync(for session: MetadataSession) -> MetadataSyncToken? {
        MetadataSyncToken(session: session, generation: UUID())
    }
    func finishSync(_ snapshot: LibraryMetadataSnapshot, token: MetadataSyncToken) -> Bool {
        guard token.session == session else { return false }
        self.snapshot = snapshot
        finishedSyncs += 1
        return true
    }
    func cancelSync(_ token: MetadataSyncToken) {}
}
