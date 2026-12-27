import Testing
import Foundation
import UniformTypeIdentifiers
@testable import Hydrophone

/// Up Next queue editing + gapless successor logic in PlayerModel
/// (engine-independent). See docs/03-playback-engine.md, docs/08-testing.md.
@MainActor
struct QueueEditingTests {
    private func songs(_ ids: [String]) -> [Song] {
        ids.map { Song(id: $0, title: "Title \($0)", duration: 100) }
    }

    @Test func removeCurrentAdvancesToNext() {
        let player = PlayerModel()
        player.play(tracks: songs(["1", "2", "3"]), startAt: 1)
        player.removeFromQueue(at: 1) // remove current ("2")
        #expect(player.currentTrack?.id == "3")
    }

    @Test func removeLastCurrentStops() {
        let player = PlayerModel()
        player.play(tracks: songs(["1"]), startAt: 0)
        player.removeFromQueue(at: 0)
        #expect(player.currentTrack == nil)
        #expect(player.state == .stopped)
    }

    @Test func insertInQueueClampsIndex() {
        let player = PlayerModel()
        player.play(tracks: songs(["1"]), startAt: 0)
        player.insertInQueue(songs(["9"]), at: 42)
        #expect(player.queue.map(\.id) == ["1", "9"])
    }

    /// Regression: with shuffle ON, "Play Next" appended to the canonical
    /// order — so turning shuffle OFF banished the just-queued track to the
    /// end of upcoming instead of keeping it next.
    @Test func playNextDuringShuffleSurvivesShuffleOff() {
        let player = PlayerModel()
        player.play(tracks: songs(["1", "2", "3", "4"]), startAt: 0)
        player.shuffle = true
        player.playNext(songs(["9"]))
        #expect(player.queue[1].id == "9")
        player.shuffle = false
        #expect(player.queue.map(\.id) == ["1", "9", "2", "3", "4"])
    }

    /// Regression: a drag-insert with shuffle OFF must keep the canonical
    /// order mirroring the queue, so a later shuffle on→off round-trip
    /// restores the inserted position (not an append-at-end position).
    @Test func insertPositionSurvivesShuffleRoundTrip() {
        let player = PlayerModel()
        player.play(tracks: songs(["1", "2", "3"]), startAt: 0)
        player.insertInQueue(songs(["9"]), at: 1)
        player.shuffle = true
        player.shuffle = false
        #expect(player.queue.map(\.id) == ["1", "9", "2", "3"])
    }

    @Test func clearUpNextTrimsAfterCurrent() {
        let player = PlayerModel()
        player.play(tracks: songs(["1", "2", "3", "4"]), startAt: 1)
        player.clearUpNext()
        #expect(player.queue.map(\.id) == ["1", "2"])
        #expect(player.upNext.isEmpty)
    }

    // MARK: - Duplicate songs in the queue
    // Index bookkeeping must be positional: an id lookup snaps to the first
    // copy of a duplicated song.

    @Test func removeBeforeCurrentDuplicateKeepsCurrentEntry() {
        let player = PlayerModel()
        player.play(tracks: songs(["A", "B", "A"]), startAt: 2) // playing the 2nd "A"
        player.removeFromQueue(at: 1) // remove "B"
        #expect(player.queue.map(\.id) == ["A", "A"])
        #expect(player.currentIndex == 1) // still the 2nd "A", not the 1st
    }

    @Test func moveQueueWithDuplicatesKeepsCurrentEntry() {
        let player = PlayerModel()
        player.play(tracks: songs(["A", "B", "A"]), startAt: 2) // playing the 2nd "A"
        player.moveQueue(from: IndexSet(integer: 1), to: 0) // move "B" to front
        #expect(player.queue.map(\.id) == ["B", "A", "A"])
        #expect(player.currentIndex == 2) // followed the entry, not the id

        player.moveQueue(from: IndexSet(integer: 2), to: 0) // move the current entry itself
        #expect(player.queue.map(\.id) == ["A", "B", "A"])
        #expect(player.currentIndex == 0)
    }

    @Test func insertBeforeCurrentDuplicateShiftsCurrent() {
        let player = PlayerModel()
        player.play(tracks: songs(["A", "A"]), startAt: 1) // playing the 2nd "A"
        player.insertInQueue(songs(["9", "8"]), at: 1)
        #expect(player.queue.map(\.id) == ["A", "9", "8", "A"])
        #expect(player.currentIndex == 3) // shifted by the number inserted
    }

    @Test func playFromQueueSelectsTheDuplicateEntry() {
        let player = PlayerModel()
        player.play(tracks: songs(["A", "B", "A"]), startAt: 0)
        player.playFromQueue(at: 2) // the 2nd "A"
        #expect(player.currentIndex == 2)
        #expect(player.isPlaying)
        #expect(player.upNext.isEmpty)
    }

    @Test func nextAdvancesIntoSameSong() {
        let player = PlayerModel()
        player.play(tracks: songs(["A", "A", "B"]), startAt: 0)
        player.next()
        #expect(player.currentIndex == 1) // same song, next entry
        #expect(player.currentTrack?.id == "A")
    }

    // MARK: - Gapless events vs. queue edits
    // The engine echoes the queue position a track had at hand-off; edits made
    // after hand-off shift positions, so events must be translated.

    @Test func gaplessBoundaryFollowsPrebufferedEntryAfterInsert() {
        let player = PlayerModel()
        player.play(tracks: songs(["A", "B", "C"]), startAt: 0)
        player.handle(.wantNext(afterIndex: 0))       // engine pre-buffers "B" (pos 1)
        player.insertInQueue(songs(["X"]), at: 1)     // queue: A X B C — "B" now pos 2
        player.handle(.trackChanged(index: 1))        // engine echoes frozen pos 1
        #expect(player.currentTrack?.id == "B")       // advanced into "B", not "X"
        #expect(player.currentIndex == 2)
    }

    @Test func gaplessBoundaryFollowsPrebufferedEntryAfterRemove() {
        let player = PlayerModel()
        player.play(tracks: songs(["A", "B", "C", "D"]), startAt: 1)
        player.handle(.wantNext(afterIndex: 1))       // pre-buffers "C" (pos 2)
        player.removeFromQueue(at: 0)                 // queue: B C D — "C" now pos 1
        player.handle(.trackChanged(index: 2))        // frozen echo
        #expect(player.currentTrack?.id == "C")
        #expect(player.currentIndex == 1)
    }

    @Test func provideNextAnchorsOnMovedEntry() {
        let player = PlayerModel()
        player.play(tracks: songs(["A", "B", "C"]), startAt: 0)
        player.moveQueue(from: IndexSet(integer: 0), to: 3) // queue: B C A, playing "A" (pos 2)
        player.handle(.wantNext(afterIndex: 0))       // engine echoes "A"'s frozen pos 0
        // Successor must be computed from "A"'s current position (2) → none
        // (end of queue), not from stale position 0 (which would yield "C").
        player.handle(.trackChanged(index: 1))        // no advance should occur into "C"
        #expect(player.currentTrack?.id == "A")
    }

    // MARK: - Multi-song drops
    // Several dragged songs can arrive in any order. They must land in the order
    // they had on screen.

    /// Songs a, b, c, d from rows 0 to 3, delivered as c, a, d, b.
    private var scrambledDrop: [DraggedTrack] {
        [("c", 2), ("a", 0), ("d", 3), ("b", 1)].map { id, row in
            DraggedTrack(songId: id, index: row, song: songs([id])[0])
        }
    }

    @Test func dropOnEmptyUpNextKeepsScreenOrder() {
        let player = PlayerModel()
        player.play(tracks: songs(["1"]), startAt: 0)
        #expect(player.enqueueDropped(scrambledDrop))
        #expect(player.queue.map(\.id) == ["1", "a", "b", "c", "d"])
    }

    @Test func dropInsideUpNextKeepsScreenOrder() async throws {
        let player = PlayerModel()
        player.play(tracks: songs(["1", "2", "3"]), startAt: 0)
        let providers = try scrambledDrop.map {
            NSItemProvider(item: try JSONEncoder().encode($0) as NSData,
                           typeIdentifier: UTType.json.identifier)
        }
        await player.insertDropped(providers, at: 2)
        #expect(player.queue.map(\.id) == ["1", "2", "a", "b", "c", "d", "3"])
    }

    @Test(.timeLimit(.minutes(1)))
    func dropOnPlaylistSendsScreenOrder() async throws {
        let store = InMemoryCredentialStore(ServerCredentials(
            baseURL: URL(string: "https://music.example.com")!,
            username: "test", secret: "test", authMethod: .tokenSalt))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlaylistDropMockProtocol.self]
        let session = URLSession(configuration: configuration)
        let library = LibraryModel(client: SubsonicClient(credentials: store, session: session),
                                   navidrome: NavidromeClient(credentials: store, session: session),
                                   nativeFeaturesAvailable: { false })

        #expect(library.addDropped(scrambledDrop, toPlaylist: "playlist-1"))
        var sent: URL?
        for await url in PlaylistDropMockProtocol.requests
        where url.path.hasSuffix("/rest/updatePlaylist.view") {
            sent = url
            break
        }
        let items = URLComponents(url: try #require(sent), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.filter { $0.name == "playlistId" }.map(\.value) == ["playlist-1"])
        #expect(items.filter { $0.name == "songIdToAdd" }.map(\.value) == ["a", "b", "c", "d"])
    }
}

/// Reports each request's URL and refuses it, so nothing reaches a network.
private final class PlaylistDropMockProtocol: URLProtocol, @unchecked Sendable {
    static let (requests, continuation) = AsyncStream.makeStream(of: URL.self)

    // Overriding URLProtocol's required class funcs, not new declarations.
    // swiftlint:disable:next static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }
    // swiftlint:disable:next static_over_final_class
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let url = request.url { Self.continuation.yield(url) }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}
