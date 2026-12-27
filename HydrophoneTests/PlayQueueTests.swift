import Testing
import Foundation
@testable import Hydrophone

/// Play-queue persistence (savePlayQueue/getPlayQueue): endpoint building,
/// tolerant decoding, snapshotting, and paused restore. See issue #5.
@MainActor
struct PlayQueueTests {
    private func songs(_ ids: [String]) -> [Song] {
        ids.map { Song(id: $0, title: "Title \($0)", duration: 100) }
    }

    // MARK: Endpoint & decoding

    @Test func playQueueBodyDecodesStringAndNumericCurrent() throws {
        let decoder = SubsonicClient.makeDecoder()
        let stringCurrent = try decoder.decode(ObjectBody<PlayQueue>.self, from: Data(
            #"{"playQueue":{"entry":[{"id":"s1","title":"T"}],"current":"s1","position":9000}}"#.utf8))
        #expect(stringCurrent.value.current == "s1")
        #expect(stringCurrent.value.position == 9000)

        let numericCurrent = try decoder.decode(ObjectBody<PlayQueue>.self, from: Data(
            #"{"playQueue":{"entry":[{"id":"42","title":"T"}],"current":42}}"#.utf8))
        #expect(numericCurrent.value.current == "42")
    }

    // MARK: Snapshot

    @Test func snapshotCapturesQueueCurrentAndPosition() {
        let player = PlayerModel()
        player.play(tracks: songs(["a", "b", "c"]), startAt: 1)
        player.position = 12.5
        let snapshot = player.playQueueSnapshot
        #expect(snapshot?.songIds == ["a", "b", "c"])
        #expect(snapshot?.currentId == "b")
        #expect(snapshot?.positionMs == 12500)
    }

    @Test func snapshotIsNilWithEmptyQueue() {
        #expect(PlayerModel().playQueueSnapshot == nil)
    }

    // MARK: Restore

    @Test func restoreAdoptsQueuePausedAtPosition() {
        let player = PlayerModel()
        player.restoreQueue(songs(["a", "b", "c"]), currentIndex: 1, position: 42)
        #expect(player.state == .stopped)              // never auto-plays
        #expect(player.currentTrack?.id == "b")
        #expect(player.queue.count == 3)
        #expect(player.position == 42)
        #expect(player.upNext.map(\.id) == ["c"])

        let pastTheEnd = PlayerModel()
        pastTheEnd.restoreQueue(songs(["a"]), currentIndex: 0, position: 5000)
        #expect(pastTheEnd.position == 100)            // clamped to the track's duration
    }

    @Test func restoreNeverClobbersAnActiveQueue() {
        let player = PlayerModel()
        player.play(tracks: songs(["x"]))
        player.restoreQueue(songs(["a", "b"]), currentIndex: 0, position: 0)
        #expect(player.currentTrack?.id == "x")
        #expect(player.queue.map(\.id) == ["x"])
    }

    @Test func restoreRejectsOutOfRangeIndex() {
        let player = PlayerModel()
        player.restoreQueue(songs(["a"]), currentIndex: 5, position: 0)
        #expect(player.queue.isEmpty)
    }

    // MARK: Save triggers

    @Test func pauseForcesASaveAndPositionTicksAreThrottled() async {
        let saved = SavedSnapshots()
        let player = PlayerModel(queueStore: { await saved.append($0) })
        player.play(tracks: songs(["a", "b"]))         // track start forces a save
        player.togglePlayPause()                       // pause forces another
        player.handle(.position(time: 5, duration: 100))   // throttled — no save
        var count = 0
        for _ in 0..<200 where count < 2 {             // let the save Tasks land
            await Task.yield()
            count = await saved.count
        }
        #expect(count == 2)
    }

    /// Skipping quickly used to let a slow, older save land after a newer one
    /// and replace it on the server (445451a).
    @Test func slowOlderSaveNeverLandsAfterANewerOne() async {
        let saved = SavedSnapshots()
        let olderSave = MetadataIntegrationGate()
        let player = PlayerModel(queueStore: { snapshot in
            if snapshot.currentId == "a" { await olderSave.wait() }
            await saved.append(snapshot)
        })
        player.play(tracks: songs(["a", "b"]))
        let older = player.queueSaveTask
        await olderSave.waitUntilEntered()

        player.next()
        let newer = player.queueSaveTask
        // Room for the newer save to land early. Ends at once if it does.
        for _ in 0..<200 where await saved.count == 0 { await Task.yield() }

        await olderSave.release()
        await older?.value
        await newer?.value
        #expect(await saved.snapshots.map(\.currentId) == ["a", "b"])
    }
}

private actor SavedSnapshots {
    private(set) var snapshots: [PlayQueueSnapshot] = []
    var count: Int { snapshots.count }
    func append(_ snapshot: PlayQueueSnapshot) { snapshots.append(snapshot) }
}
