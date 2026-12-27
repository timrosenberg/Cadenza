import AppKit
import SwiftUI
import Testing
@testable import Hydrophone

/// Rendered coverage for #105: an album's saved sort belongs to that album
/// alone, while the column layout stays shared by every album.
@MainActor
@Suite(.serialized)
struct AlbumSortPersistenceTests {
    private static var retainedWindows: [NSWindow] = []

    private let first = Self.album("first-\(UUID().uuidString)")
    private let second = Self.album("second-\(UUID().uuidString)")

    @Test func sortingOneAlbumLeavesAnotherInTrackOrderWithItsWorkHeaders() async throws {
        defer { clearSorts() }
        let window = host(AlbumDetailFixture(state: AlbumFixtureState(first)))
        try sort(try await loadedTable(in: window, showing: first), by: "title", ascending: false)

        let other = try await loadedTable(in: host(AlbumDetailFixture(state: AlbumFixtureState(second))),
                                          showing: second)
        #expect(other.sortDescriptors.isEmpty)
        try expectTrackOrderWithHeaders(other, album: second)
    }

    @Test func switchingAlbumsInPlaceDoesNotCarryTheSortOver() async throws {
        defer { clearSorts() }
        let state = AlbumFixtureState(first)
        let window = host(AlbumDetailFixture(state: state))
        try sort(try await loadedTable(in: window, showing: first), by: "title", ascending: false)

        state.album = second
        let switched = try await loadedTable(in: window, showing: second)
        #expect(switched.sortDescriptors.isEmpty)
        try expectTrackOrderWithHeaders(switched, album: second)

        state.album = first
        let returned = try await loadedTable(in: window, showing: first)
        #expect(returned.sortDescriptors.first?.key == "title")
        #expect(returned.sortDescriptors.first?.ascending == false)
    }

    @Test func reopeningAnAlbumRestoresItsOwnSort() async throws {
        defer { clearSorts() }
        let window = host(AlbumDetailFixture(state: AlbumFixtureState(first)))
        try sort(try await loadedTable(in: window, showing: first), by: "title", ascending: false)

        let reopened = try await loadedTable(in: host(AlbumDetailFixture(state: AlbumFixtureState(first))),
                                             showing: first)
        let coordinator = try #require(reopened.dataSource as? MusicTrackTable.Coordinator)
        #expect(reopened.sortDescriptors.first?.key == "title")
        #expect(reopened.sortDescriptors.first?.ascending == false)
        #expect(coordinator.displayed.map(\.title) == ["D", "C", "B", "A"])
        #expect(!coordinator.workHeaderGroupingActive)
    }

    @Test func columnLayoutStaysSharedAcrossAlbums() async throws {
        let key = "trackColumns.album"
        let original = UserDefaults.standard.object(forKey: key)
        defer {
            UserDefaults.standard.set(original, forKey: key)
            clearSorts()
        }
        TrackColumnPreferences.persistColumns([.number, .title, .album], for: "album")

        for album in [first, second] {
            let table = try await loadedTable(in: host(AlbumDetailFixture(state: AlbumFixtureState(album))),
                                              showing: album)
            let columns = table.tableColumns.compactMap { TrackColumn(id: $0.identifier.rawValue) }
            #expect(columns == [.number, .title, .album])
        }
    }

    /// Two works whose title order is the reverse of their track order.
    private static func album(_ id: String) -> Album {
        let songs = ["D", "C", "B", "A"].enumerated().map { index, title in
            var song = Song(id: "\(id)-\(index)", title: title)
            song.track = index + 1
            song.work = index < 2 ? "Work One" : "Work Two"
            return song
        }
        var album = Album(id: id, name: id)
        album.song = songs
        return album
    }

    private func expectTrackOrderWithHeaders(_ table: NSTableView, album: Album) throws {
        let coordinator = try #require(table.dataSource as? MusicTrackTable.Coordinator)
        #expect(coordinator.displayed.map(\.id) == album.song?.map(\.id))
        #expect(coordinator.rows == [
            .header("Work One", work: "Work One"), .track(0), .track(1),
            .header("Work Two", work: "Work Two"), .track(2), .track(3)
        ])
    }

    /// The same path a header click takes: AppKit reports the new descriptor
    /// to the coordinator, which persists it.
    private func sort(_ table: NSTableView, by key: String, ascending: Bool) throws {
        table.sortDescriptors = [NSSortDescriptor(key: key, ascending: ascending)]
        let coordinator = try #require(table.dataSource as? MusicTrackTable.Coordinator)
        #expect(!coordinator.workHeaderGroupingActive)
    }

    private func clearSorts() {
        for album in [first, second] {
            UserDefaults.standard.removeObject(forKey: "trackSort.album.\(album.id)")
        }
    }

    private func host(_ content: AlbumDetailFixture) -> NSWindow {
        let store = InMemoryCredentialStore()
        let client = SubsonicClient(credentials: store)
        let navidrome = NavidromeClient(credentials: store)
        let library = LibraryModel(client: client, navidrome: navidrome, nativeFeaturesAvailable: { false })
        let connection = ConnectionModel(client: client, navidrome: navidrome, credentials: store)
        let player = PlayerModel()
        let app = AppModel(credentials: store, client: client, playback: PlaybackService(client: client),
                           connection: connection, library: library, player: player)
        let root = content
            .environment(app).environment(connection).environment(library).environment(player)
            .environment(Navigator()).frame(width: 900, height: 500)
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 900, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: root)
        window.orderFront(nil)
        Self.retainedWindows.append(window)
        return window
    }

    private func loadedTable(in window: NSWindow, showing album: Album) async throws -> NSTableView {
        let expected = Set((album.song ?? []).map(\.id))
        func current() -> NSTableView? {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let table = findTable(in: window.contentView),
                  let coordinator = table.dataSource as? MusicTrackTable.Coordinator,
                  Set(coordinator.displayed.map(\.id)) == expected else { return nil }
            return table
        }
        for _ in 0..<250 {
            if let table = current() { return table }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(current(), "Album table did not load")
    }

    private func findTable(in view: NSView?) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view?.subviews ?? [] {
            if let table = findTable(in: child) { return table }
        }
        return nil
    }
}

@MainActor
@Observable
private final class AlbumFixtureState {
    var album: Album
    init(_ album: Album) { self.album = album }
}

private struct AlbumDetailFixture: View {
    let state: AlbumFixtureState
    var body: some View { AlbumDetailView(album: state.album) }
}
