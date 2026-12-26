import Foundation

/// What the sidebar's sync status line reports. `nil` anywhere in this file
/// means nothing is running and the line is not shown (#170).
enum LibrarySyncStatus: Equatable {
    case connecting
    case scanningServer
    /// A first sync with no saved data; the count climbs as pages arrive.
    case loadingSongs(count: Int)
    /// Refreshing a library that is already on screen. Deliberately carries no
    /// count: the saved total is complete from the start, so it would read as
    /// finished progress.
    case updating

    var text: String {
        switch self {
        case .connecting: "Connecting…"
        case .scanningServer: "Scanning server…"
        case .loadingSongs(0): "Loading songs…"
        case let .loadingSongs(count): "\(count.formatted()) songs loaded"
        case .updating: "Updating library…"
        }
    }

    /// Joins the connection's half of a sync (reaching the server, scanning)
    /// to the library's half (loading and reconciling). They overlap at the
    /// handoff, so the line never blinks out between them.
    @MainActor
    static func current(connection: ConnectionModel, library: LibraryModel) -> LibrarySyncStatus? {
        if connection.syncPhase == .scanning { return .scanningServer }
        if let status = library.syncStatus { return status }
        switch connection.syncPhase {
        case .connecting: return library.seededSongs ? .updating : .connecting
        case .reloadingAfterScan: return .updating
        case .scanning, nil: return nil
        }
    }
}

/// The connection's share of a library sync.
enum SyncPhase: Equatable {
    case connecting
    case scanning
    case reloadingAfterScan
}

/// Holds the current phase for whichever operation started last, so one that
/// has been replaced can't change or clear its successor's phase.
struct SyncPhaseTracker {
    private(set) var phase: SyncPhase?
    private var owner = 0

    mutating func begin(_ phase: SyncPhase) -> Int {
        owner += 1
        self.phase = phase
        return owner
    }

    mutating func update(_ phase: SyncPhase?, owner: Int) {
        guard owner == self.owner else { return }
        self.phase = phase
    }

    mutating func cancel() {
        owner += 1
        phase = nil
    }
}

extension LibraryModel {
    /// The library's own share of a sync: the song load plus the full
    /// reconcile that follows it, which outlasts `songsState`.
    var syncStatus: LibrarySyncStatus? {
        guard isRefreshingMetadata || songsAreLoading else { return nil }
        guard !seededSongs else { return .updating }
        switch songsState {
        case .idle, .loading: return .loadingSongs(count: songs.count)
        case .loaded, .failed: return .updating
        }
    }
}
