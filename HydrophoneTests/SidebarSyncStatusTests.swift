import AppKit
import SwiftUI
import Testing
@testable import Hydrophone

/// Rendered coverage for the sync status line pinned under the sidebar's list
/// (#170): it appears and disappears with the sync, stays inside the sidebar at
/// its minimum width, and never makes the last playlist unreachable.
@MainActor
@Suite(.serialized)
struct SidebarSyncStatusTests {
    private static var retainedWindows: [NSWindow] = []
    private static let size = NSSize(width: 200, height: 400)

    @Test func statusLineIsPinnedBelowAScrollingPlaylistList() async throws {
        let store = InMemoryCredentialStore(nil)
        let client = SubsonicClient(credentials: store)
        let navidrome = NavidromeClient(credentials: store)
        let connection = ConnectionModel(client: client, navidrome: navidrome, credentials: store)
        let library = LibraryModel(client: client, navidrome: navidrome, nativeFeaturesAvailable: { false })
        let app = AppModel(credentials: store, client: client, playback: PlaybackService(client: client),
                           connection: connection, library: library, player: PlayerModel())
        library.playlists = (0..<40).map { Playlist(id: "p\($0)", name: "Playlist \($0)") }

        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: Self.size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        Self.retainedWindows.append(window)
        window.contentView = NSHostingView(rootView: SidebarView(selection: .constant(.home))
            .environment(app).environment(library).environment(connection)
            .frame(width: Self.size.width, height: Self.size.height))
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        let table = try await waitFor("the playlist rows") {
            Self.find(NSTableView.self, in: window).first { $0.numberOfRows >= 40 }
        }
        let scroll = try #require(table.enclosingScrollView)
        #expect(Self.find(NSProgressIndicator.self, in: window).isEmpty)
        let idleInset = scroll.contentInsets.bottom

        library.isRefreshingMetadata = true
        let spinner = try await waitFor("the status line") {
            Self.find(NSProgressIndicator.self, in: window).first
        }
        try await waitUntil("the list to make room") { scroll.contentInsets.bottom > idleInset }
        let bounds = NSRect(origin: .zero, size: Self.size)
        let spinnerFrame = spinner.convert(spinner.bounds, to: nil)
        #expect(bounds.contains(spinnerFrame))
        #expect(spinnerFrame.maxY < 60, "the line sits at the bottom of the sidebar")

        // Scrolled to the end, the last playlist clears the status line.
        table.scrollRowToVisible(table.numberOfRows - 1)
        window.contentView?.layoutSubtreeIfNeeded()
        let lastRow = table.convert(table.rect(ofRow: table.numberOfRows - 1), to: nil)
        #expect(lastRow.minY >= spinnerFrame.maxY)
        #expect(Self.find(NSProgressIndicator.self, in: window).first === spinner)

        library.isRefreshingMetadata = false
        try await waitUntil("the line to disappear") {
            Self.find(NSProgressIndicator.self, in: window).isEmpty && scroll.contentInsets.bottom == idleInset
        }
    }

    @Test func everyStatusFitsTheNarrowestSidebar() {
        let statuses: [LibrarySyncStatus] = [
            .connecting, .scanningServer, .loadingSongs(count: 0), .loadingSongs(count: 1_000_000), .updating
        ]
        for status in statuses {
            let width = NSHostingView(rootView: LibrarySyncStatusLabel(status: status)).fittingSize.width
            #expect(width <= Self.size.width - 32, "\(status.text) needs \(width) pt")
        }
    }

    private static func find<V: NSView>(_ type: V.Type, in window: NSWindow) -> [V] {
        func collect(_ view: NSView) -> [V] {
            (view as? V).map { [$0] } ?? view.subviews.flatMap(collect)
        }
        return window.contentView.map(collect) ?? []
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        _ = try await waitFor(what) { condition() ? true : nil }
    }

    private func waitFor<T>(_ what: String, _ value: () -> T?) async throws -> T {
        for _ in 0..<250 {
            if let found = value() { return found }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(value(), "Timed out waiting for \(what)")
    }
}
