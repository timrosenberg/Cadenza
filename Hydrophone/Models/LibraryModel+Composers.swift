import Foundation

/// Maps cached native Navidrome composer records into the `Song` values
/// consumed by track tables and playback, without per-track requests. Split from
/// LibraryModel for the type-body-length lint.
extension LibraryModel {
    func songs(forComposer id: String) async -> [Song] {
        if let known = knownSongs(forComposer: id) { return known }
        guard let records = try? await songIndex.songs(byComposerId: id),
              !records.isEmpty else { return [] }
        let starredDates = Dictionary(starredSongs.compactMap { song in
            song.starred.map { (song.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        var songs = records.map { record in
            var song = record.asSong()
            // Native annotations are a snapshot. Honor loaded favorites and
            // optimistic overrides, including Get Info's direct row flag.
            song.starred = isStarred(song) ? starredDates[song.id] ?? song.starred ?? .distantPast : nil
            return song
        }
        await joinWorkInfo(into: &songs)
        return songs
    }

    /// From the library already here, in the order songs were added. Songs list
    /// composers by name only, so this counts as an answer only when it finds as
    /// many as the server reports.
    private func knownSongs(forComposer id: String) -> [Song]? {
        guard songsHaveNativeDetails, let composer = composers.first(where: { $0.id == id }) else { return nil }
        let matches = songs.filter { $0.composers?.contains(composer.name) == true }
        guard !matches.isEmpty, matches.count == composer.songCount else { return nil }
        return matches.sorted {
            ($0.created ?? .distantPast, $0.id) < ($1.created ?? .distantPast, $1.id)
        }
    }
}
