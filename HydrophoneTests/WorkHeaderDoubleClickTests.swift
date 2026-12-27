import AppKit
import Testing
@testable import Hydrophone

/// Double-click-a-work-header playback from issue #55: the `Coordinator` lookups
/// `doubleClicked()` uses to tell a work header apart from a disc header
/// or a track row. `table.clickedRow` isn't settable outside real AppKit
/// mouse tracking, so the actual `doubleAction` firing is live-verified
/// instead (see `docs/PROGRESS.md`).
@MainActor
struct WorkHeaderDoubleClickTests {
    private func song(_ id: String, disc: Int? = nil, track: Int, work: String? = nil, movement: Int? = nil) -> Song {
        var song = Song(id: id, title: id, duration: 100, track: track, discNumber: disc, movementNumber: movement)
        song.work = work
        return song
    }

    private func coordinator(tracks: [Song]) -> MusicTrackTable.Coordinator {
        let coordinator = MusicTrackTable(
            tracks: tracks,
            columns: [.title],
            discHeaders: [:],
            selection: .constant([]),
            isFavorite: { _ in false },
            onPlay: { _, _ in },
            onPlayNext: { _ in },
            onToggleFavorite: { _ in },
            makeMenu: { _, _ in nil }
        ).makeCoordinator()
        coordinator.rebuild()
        return coordinator
    }

    @Test func workHeaderRowResolvesItsWorkIdentity() {
        let tracks = [
            song("a", track: 1, work: "Winterreise", movement: 1),
            song("b", track: 2, work: "Winterreise", movement: 2),
            song("c", track: 3, work: "Schwanengesang")
        ]
        let coordinator = coordinator(tracks: tracks)
        #expect(coordinator.work(atRow: 0) == "Winterreise")
        #expect(coordinator.trackIndex(atRow: 0) == nil)
        #expect(coordinator.work(atRow: 1) == nil)
        #expect(coordinator.trackIndex(atRow: 1) == 0)
        #expect(coordinator.work(atRow: 3) == "Schwanengesang")

        // A disc header is not a work: double-clicking it must play nothing.
        let discs = self.coordinator(tracks: [song("a", disc: 1, track: 1), song("b", disc: 2, track: 1)])
        #expect(discs.work(atRow: 0) == nil)
        #expect(discs.trackIndex(atRow: 0) == nil)
    }
}
