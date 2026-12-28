import Foundation

/// The saved library before the server has answered (#203). Rows are on screen
/// and every live load is held back until `prepareMetadata` marks the session
/// ready, so nothing here may be written back to the server.
extension LibraryModel {
    /// Puts the saved library on screen without contacting the server. Returns
    /// whether the library now belongs to `credentials` and is still waiting to
    /// be verified, so the caller can keep it once the server accepts them.
    func showSavedLibrary(using credentials: ServerCredentials) async -> Bool {
        guard metadata != nil, metadataReadiness != .ready else { return false }
        if savedLibraryCredentials != credentials {
            if savedLibraryCredentials != nil { await reset() }
            savedLibraryCredentials = credentials
            let generation = librarySessionGeneration
            savedLibraryTask = Task {
                await openMetadata(using: credentials, readiness: .unverified, generation: generation)
            }
        }
        // A second connection attempt joins a read that is still running.
        await savedLibraryTask?.value
        return metadataReadiness == .unverified && savedLibraryCredentials == credentials
    }

    /// Nil when there is no saved copy, or once live data can be loaded.
    func savedPlaylist(id: String) -> Playlist? {
        guard metadataReadiness == .unverified else { return nil }
        return playlists.first { $0.id == id && $0.entry != nil }
    }

    func savedAlbum(id: String) -> Album? {
        guard metadataReadiness == .unverified else { return nil }
        return albums.first { $0.id == id && $0.song != nil }
    }

    func savedAlbums(forArtist id: String) -> [Album]? {
        guard metadataReadiness == .unverified else { return nil }
        return artists.first { $0.id == id }?.album
    }

    func savedSongs(forGenre genre: String) -> [Song]? {
        guard metadataReadiness == .unverified else { return nil }
        return songs.filter { song in
            song.genre == genre || song.genres?.contains { $0.name == genre } == true
        }
    }
}
