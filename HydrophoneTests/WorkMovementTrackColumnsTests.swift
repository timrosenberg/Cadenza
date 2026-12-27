import AppKit
import SwiftUI
import Testing
@testable import Hydrophone

/// Sorting and native-feature gating for issue #46's columns.
@MainActor
struct WorkMovementTrackColumnsTests {
    private func coordinator(tracks: [Song] = []) -> MusicTrackTable.Coordinator {
        MusicTrackTable(
            tracks: tracks,
            columns: [.title],
            selection: .constant([]),
            isFavorite: { _ in false },
            onPlay: { _, _ in },
            onPlayNext: { _ in },
            onToggleFavorite: { _ in },
            makeMenu: { _, _ in nil }
        ).makeCoordinator()
    }

    private func sortedIDs(_ songs: [Song], by key: String, ascending: Bool) -> [String] {
        let table = NSTableView()
        table.sortDescriptors = [NSSortDescriptor(key: key, ascending: ascending)]
        let coordinator = coordinator(tracks: songs)
        coordinator.table = table
        coordinator.tableView(table, sortDescriptorsDidChange: [])
        return coordinator.displayed.map(\.id)
    }

    @Test func capabilityTransitionsHideAndRestorePersistedNativeColumns() {
        let persisted: [TrackColumn] = [.title, .work, .movementName, .movement, .artist]

        #expect(TrackColumn.columnsAvailableForCurrentServer(
            persisted,
            nativeFeaturesAvailable: false
        ) == [.title, .artist])
        #expect(TrackColumn.columnsAvailableForCurrentServer(
            persisted,
            nativeFeaturesAvailable: true
        ) == persisted)
    }

    @Test func unavailableEditsPreserveHiddenNativeColumnsForRestoration() {
        let persisted: [TrackColumn] = [.title, .work, .movementName, .movement, .artist]
        let editedVisible: [TrackColumn] = [.artist, .title, .album]

        let merged = TrackColumn.mergingVisibleColumns(
            editedVisible,
            into: persisted,
            nativeFeaturesAvailable: false
        )

        #expect(merged == [.artist, .work, .movementName, .movement, .title, .album])
        #expect(TrackColumn.columnsAvailableForCurrentServer(
            merged,
            nativeFeaturesAvailable: true
        ) == merged)
    }

    @Test func columnsSortBothDirectionsWithMissingMovementNumbersLast() {
        let works = [
            Song(id: "zulu", title: "A", work: "Zulu"),
            Song(id: "alpha", title: "Z", work: "Alpha")
        ]
        #expect(sortedIDs(works, by: "work", ascending: true) == ["alpha", "zulu"])
        #expect(sortedIDs(works, by: "work", ascending: false) == ["zulu", "alpha"])

        let names = [
            Song(id: "finale", title: "A", movementName: "Finale"),
            Song(id: "allegro", title: "Z", movementName: "Allegro")
        ]
        #expect(sortedIDs(names, by: "movementName", ascending: true) == ["allegro", "finale"])
        #expect(sortedIDs(names, by: "movementName", ascending: false) == ["finale", "allegro"])

        let movements = [
            Song(id: "missing", title: "A"),
            Song(id: "partial", title: "P", movementNumber: 2),
            Song(id: "four", title: "M", movementNumber: 4, movementTotal: 14),
            Song(id: "one", title: "Z", movementNumber: 1, movementTotal: 14)
        ]
        // "partial" has a number but no total — it displays "—" just like
        // "missing", so it must sort last alongside it, not by its number.
        #expect(sortedIDs(movements, by: "movement", ascending: true) == ["one", "four", "missing", "partial"])
        #expect(sortedIDs(movements, by: "movement", ascending: false) == ["four", "one", "missing", "partial"])
    }
}
