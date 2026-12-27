import SwiftUI

/// Songs browse view. With the column browser enabled (View menu / toolbar),
/// shows the Genre → Artist → Album browser; otherwise a flat songs table.
struct SongsView: View {
    @Environment(AppModel.self) private var app
    @Environment(LibraryModel.self) private var library
    @AppStorage("showColumnBrowser") private var showColumnBrowser = true

    var body: some View {
        Group {
            if showColumnBrowser {
                ColumnBrowserView()
            } else if library.songs.isEmpty, library.songsAreLoading {
                SongsLoadingProgress()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Spacer()
                        // Whole-library shuffle (fresh random batch, not this
                        // sample) — also in Controls → Shuffle Library.
                        Button {
                            app.shuffleLibrary()
                        } label: {
                            Label("Shuffle All", systemImage: "shuffle")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    Divider()
                    TrackTableView(tracks: library.songs,
                                   columns: [.title, .artist, .album, .composer, .genre, .quality, .time],
                                   presentation: library.songPresentation,
                                   sortAutosaveKey: "songs",
                                   defaultSortKey: "title",
                                   scrollAutosaveKey: "songs",
                                   contentIsLoading: library.songsAreLoading,
                                   columnsCustomizable: true)
                }
            }
        }
        .navigationTitle("Songs")
        .task(id: showColumnBrowser) {
            if !showColumnBrowser { await library.loadSongsIfNeeded() }
        }
    }
}

/// Centered placeholder shown before the flat Songs table's first page is
/// renderable. The app-wide sync status lives in the sidebar (#170).
struct SongsLoadingProgress: View {
    var body: some View {
        LibrarySyncStatusLabel(status: .loadingSongs(count: 0))
    }
}
