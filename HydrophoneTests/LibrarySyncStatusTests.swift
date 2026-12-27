import Foundation
import Observation
import Testing
@testable import Hydrophone

/// The app-wide sync status behind the sidebar line (#170), driven through the
/// real connection and library models with the server held at each stage.
extension ConnectionModelNativeFeaturesTests {
    @Test(.timeLimit(.minutes(1))) func coldSyncReportsEveryStageThenClears() async {
        let ping = MetadataIntegrationGate()
        let laterPages = MetadataIntegrationGate()
        let reconcile = MetadataIntegrationGate()
        await ConnectionProbeMockProtocol.reset()
        await ConnectionProbeMockProtocol.setAsyncHandler { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("ping.view") { await ping.wait() }
            guard path.hasSuffix("search3.view") else { return Self.metadataResponse(request) }
            let offset = Self.songOffset(request)
            if offset > 0 { await laterPages.wait() }
            return Self.songPage(offset == 0 ? 0..<500 : 0..<0)
        }
        let (connection, library) = makeMetadataModels(GatedSyncStore(gate: reconcile))
        let log = SyncStatusLog(connection: connection, library: library)
        #expect(log.current == nil)

        let refresh = Task { await connection.refresh() }
        await ping.waitUntilEntered()
        #expect(log.current == .connecting)

        await ping.release()
        await laterPages.waitUntilEntered()
        while library.songs.isEmpty { await Task.yield() }
        #expect(log.current == .loadingSongs(count: 500))

        await laterPages.release()
        await reconcile.waitUntilEntered()
        #expect(!library.songsAreLoading)
        #expect(log.current == .updating)

        await reconcile.release()
        await refresh.value
        await library.metadataRefreshTask?.value
        #expect(log.current == nil)
        await log.settle()
        #expect(log.entries.contains(.loadingSongs(count: 0)))
        #expect(log.clearedOnlyAtTheEnd)
        await connection.disconnect()
    }

    @Test(.timeLimit(.minutes(1))) func warmSyncNeverPresentsTheSavedCountAsProgress() async {
        let search = MetadataIntegrationGate()
        let reconcile = MetadataIntegrationGate()
        let store = GatedSyncStore(gate: reconcile)
        await store.base.setSeed(LibraryMetadataSnapshot(songs: [Song(id: "seed", title: "Warm")]))
        await ConnectionProbeMockProtocol.reset()
        await ConnectionProbeMockProtocol.setAsyncHandler { request in
            if request.url?.path.hasSuffix("search3.view") == true { await search.wait() }
            return Self.metadataResponse(request)
        }
        let (connection, library) = makeMetadataModels(store)
        let log = SyncStatusLog(connection: connection, library: library)
        await connection.refresh()
        await search.waitUntilEntered()
        #expect(library.songsAreLoading)
        #expect(log.current == .updating)

        await search.release()
        await reconcile.waitUntilEntered()
        #expect(log.current == .updating)

        await reconcile.release()
        await library.metadataRefreshTask?.value
        await log.settle()
        #expect(log.current == nil)
        #expect(log.clearedOnlyAtTheEnd)
        #expect(!log.entries.contains { if case .loadingSongs = $0 { true } else { false } })
        await connection.disconnect()
    }

    @Test(.timeLimit(.minutes(1))) func serverScanIsReportedThroughTheReloadThatFollows() async {
        let scanning = MetadataIntegrationGate()
        let reconcile = MetadataIntegrationGate()
        let store = GatedSyncStore(gate: reconcile)
        await reconcile.release()
        await ConnectionProbeMockProtocol.reset()
        await ConnectionProbeMockProtocol.setHandler(Self.metadataResponse)
        let (connection, library) = makeMetadataModels(store)
        await connection.refresh()
        await library.metadataRefreshTask?.value
        await ConnectionProbeMockProtocol.setAsyncHandler { request in
            if request.url?.path.hasSuffix("startScan.view") == true { return Self.runningScan }
            if request.url?.path.hasSuffix("getScanStatus.view") == true { await scanning.wait() }
            return Self.metadataResponse(request)
        }
        let secondReconcile = MetadataIntegrationGate()
        await store.setGate(secondReconcile)
        let log = SyncStatusLog(connection: connection, library: library)
        #expect(log.current == nil)

        let scan = Task { await connection.startLibraryScan() }
        await scanning.waitUntilEntered()
        #expect(log.current == .scanningServer)
        #expect(!library.songsAreLoading)

        await scanning.release()
        await secondReconcile.waitUntilEntered()
        #expect(log.current == .updating)

        await secondReconcile.release()
        await scan.value
        await log.settle()
        #expect(log.current == nil)
        #expect(log.clearedOnlyAtTheEnd)
        await connection.disconnect()
    }

    @Test(.timeLimit(.minutes(1))) func failuresClearTheSyncStatus() async {
        await ConnectionProbeMockProtocol.reset()
        await ConnectionProbeMockProtocol.setHandler { _ in Self.response(status: 401) }
        let (connection, library) = makeMetadataModels(MetadataIntegrationStore())
        let log = SyncStatusLog(connection: connection, library: library)
        await connection.refresh()
        #expect(!connection.isConnected)
        #expect(log.current == nil)

        // Connected, but every song request fails.
        await ConnectionProbeMockProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("search3.view") || path.hasSuffix("getRandomSongs.view") {
                return Self.response(status: 500)
            }
            return Self.metadataResponse(request)
        }
        await connection.refresh()
        await library.metadataRefreshTask?.value
        #expect(connection.isConnected)
        #expect(log.current == nil)

        await ConnectionProbeMockProtocol.setHandler { request in
            if request.url?.path.hasSuffix("startScan.view") == true { return Self.response(status: 500) }
            return Self.metadataResponse(request)
        }
        await connection.startLibraryScan()
        #expect(log.current == nil)
        await connection.disconnect()
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["ping.view", "search3.view", "getScanStatus.view"])
    func disconnectClearsTheSyncStatusAtOnce(heldPath: String) async {
        let held = MetadataIntegrationGate()
        await ConnectionProbeMockProtocol.reset()
        await ConnectionProbeMockProtocol.setAsyncHandler { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix(heldPath) { await held.wait() }
            return path.hasSuffix("startScan.view") ? Self.runningScan : Self.metadataResponse(request)
        }
        let (connection, library) = makeMetadataModels(MetadataIntegrationStore())
        let scans = heldPath == "getScanStatus.view"
        if scans {
            await connection.refresh()
            await library.metadataRefreshTask?.value
        }
        let log = SyncStatusLog(connection: connection, library: library)
        let work = Task {
            if scans { await connection.startLibraryScan() } else { await connection.refresh() }
        }
        await held.waitUntilEntered()
        let refresh = library.metadataRefreshTask
        #expect(log.current != nil)

        await connection.disconnect()
        #expect(log.current == nil)

        // The abandoned request finishing late must not bring it back.
        await held.release()
        await work.value
        await refresh?.value
        await log.settle()
        #expect(log.current == nil)
        #expect(log.clearedOnlyAtTheEnd)
    }

    @Test(.timeLimit(.minutes(1))) func replacedConnectionDoesNotClearItsSuccessorsStatus() async {
        let first = MetadataIntegrationGate()
        let second = MetadataIntegrationGate()
        let pings = MetadataResponseCounter()
        await ConnectionProbeMockProtocol.reset()
        await ConnectionProbeMockProtocol.setAsyncHandler { request in
            if request.url?.path.hasSuffix("ping.view") == true {
                if await pings.next() == 1 { await first.wait() } else { await second.wait() }
            }
            return Self.metadataResponse(request)
        }
        let (connection, library) = makeMetadataModels(MetadataIntegrationStore())
        let log = SyncStatusLog(connection: connection, library: library)
        let replaced = Task { await connection.refresh() }
        await first.waitUntilEntered()
        let current = Task { await connection.refresh() }
        await second.waitUntilEntered()
        await first.release()
        await replaced.value
        #expect(log.current == .connecting)
        await second.release()
        await current.value
        await library.metadataRefreshTask?.value
        #expect(log.current == nil)
        await connection.disconnect()
    }

    @Test(.timeLimit(.minutes(1))) func settingsFormTestIsNotReportedAsASync() async {
        let ping = MetadataIntegrationGate()
        await ConnectionProbeMockProtocol.reset()
        await ConnectionProbeMockProtocol.setAsyncHandler { request in
            if request.url?.path.hasSuffix("ping.view") == true { await ping.wait() }
            return Self.metadataResponse(request)
        }
        let (connection, library) = makeMetadataModels(MetadataIntegrationStore())
        let log = SyncStatusLog(connection: connection, library: library)
        let test = Task { await connection.testConnection() }
        await ping.waitUntilEntered()
        #expect(connection.state == .connecting)
        #expect(log.current == nil)
        await ping.release()
        await test.value
        #expect(log.current == nil)
        await connection.disconnect()
    }

    @Test func syncStatusWording() {
        #expect(LibrarySyncStatus.connecting.text == "Connecting…")
        #expect(LibrarySyncStatus.scanningServer.text == "Scanning server…")
        #expect(LibrarySyncStatus.loadingSongs(count: 0).text == "Loading songs…")
        #expect(LibrarySyncStatus.loadingSongs(count: 500).text == "500 songs loaded")
        #expect(LibrarySyncStatus.updating.text == "Updating library…")
    }

    nonisolated private static var runningScan: ConnectionProbeMockProtocol.Response {
        response(status: 200, body: Data(
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","scanStatus":{"scanning":true}}}"#.utf8
        ))
    }

    nonisolated private static func songOffset(_ request: URLRequest) -> Int {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
        return items?.first { $0.name == "songOffset" }?.value.flatMap(Int.init) ?? 0
    }

    nonisolated private static func songPage(_ range: Range<Int>) -> ConnectionProbeMockProtocol.Response {
        let songs = range.map { #"{"id":"s\#($0)","title":"Song \#($0)"}"# }.joined(separator: ",")
        return response(status: 200, body: Data(
            #"{"subsonic-response":{"status":"ok","version":"1.16.1","searchResult3":{"song":[\#(songs)]}}}"#.utf8
        ))
    }
}

/// Records each distinct status as the models change, so a test can tell a
/// status that stayed up from one that blinked out between stages.
@MainActor
private final class SyncStatusLog {
    let connection: ConnectionModel
    let library: LibraryModel
    private(set) var entries: [LibrarySyncStatus?] = []

    init(connection: ConnectionModel, library: LibraryModel) {
        self.connection = connection
        self.library = library
        observe()
    }

    var current: LibrarySyncStatus? { .current(connection: connection, library: library) }

    /// Starts idle, then shows something until a single final clear.
    var clearedOnlyAtTheEnd: Bool {
        guard entries.count > 2, entries.first == .some(nil), entries.last == .some(nil) else { return false }
        return entries.dropFirst().dropLast().allSatisfy { $0 != nil }
    }

    /// Lets change notifications already queued on the main actor run.
    func settle() async { for _ in 0..<20 { await Task.yield() } }

    private func observe() {
        let status = withObservationTracking { current } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        if entries.last != .some(status) { entries.append(status) }
    }
}

/// `MetadataIntegrationStore` with the start of the full reconcile held open.
private actor GatedSyncStore: MetadataPersistence {
    let base = MetadataIntegrationStore()
    private var gate: MetadataIntegrationGate

    init(gate: MetadataIntegrationGate) { self.gate = gate }
    func setGate(_ gate: MetadataIntegrationGate) { self.gate = gate }
    func open(for credentials: ServerCredentials) async -> MetadataSession? { await base.open(for: credentials) }
    func close() async { await base.close() }
    func read(for session: MetadataSession) async -> LibraryMetadataSnapshot? { await base.read(for: session) }
    func write(_ change: MetadataWrite, for session: MetadataSession) async {}
    func beginSync(for session: MetadataSession) async -> MetadataSyncToken? {
        await gate.wait()
        return await base.beginSync(for: session)
    }
    func finishSync(_ snapshot: LibraryMetadataSnapshot, token: MetadataSyncToken) async -> Bool {
        await base.finishSync(snapshot, token: token)
    }
    func cancelSync(_ token: MetadataSyncToken) async { await base.cancelSync(token) }
}
