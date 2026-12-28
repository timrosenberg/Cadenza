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

// MARK: - Bringing it up to date (#209)

extension LibraryModel {
    var metadataSync: LibraryMetadataSync {
        LibraryMetadataSync(client: client, navidrome: navidrome, songIndex: songIndex,
                            nativeFeaturesAvailable: nativeFeaturesAvailable)
    }

    /// For loads that a successful update of the saved library makes pointless.
    func needsLiveLoad() async -> Bool {
        guard await metadataAllowsLoading() else { return false }
        guard let check = savedLibraryCheck else { return true }
        _ = await check.value
        return metadataReadiness == .ready
    }

    /// Fetches only what changed since the library was saved. False means that
    /// wasn't possible, and the usual full update must run.
    func updateSavedLibrary(_ saved: LibraryMetadataSnapshot, using credentials: ServerCredentials) async -> Bool {
        defer { savedSnapshot = nil }
        let generation = librarySessionGeneration
        let albumGeneration = albumLoadGeneration
        let revision = metadataWriteRevision
        let playlistListing = (playlistRevision, playlistListingGeneration)
        guard let metadata, let session = metadataSession,
              let token = await metadata.beginSync(for: session) else { return false }
        do {
            guard let update = try await metadataSync.update(saved, using: credentials) else {
                await metadata.cancelSync(token)
                return false
            }
            await metadataWriteTask?.value
            guard generation == librarySessionGeneration, !Task.isCancelled else { throw CancellationError() }
            switch update {
            case .reconcile(let snapshot):
                guard await metadata.finishSync(snapshot, token: token),
                      let reconciled = await metadata.read(for: session),
                      generation == librarySessionGeneration, revision == metadataWriteRevision else { return false }
                publishReconciledMetadata(reconciled, albumGeneration: albumGeneration)
            case .apply(let played, let playlists, let favorites):
                await metadata.cancelSync(token)
                guard generation == librarySessionGeneration else { return false }
                // An edit made meanwhile has already loaded something newer.
                let listingIsCurrent = playlistListing == (playlistRevision, playlistListingGeneration)
                apply(played: played, playlists: listingIsCurrent ? playlists : nil,
                      favorites: starredLoaded ? nil : favorites, generation: generation)
                markSavedLibraryCurrent(albumGeneration: albumGeneration)
            }
            return true
        } catch {
            await metadata.cancelSync(token)
            return false
        }
    }

    private func apply(played: [Song], playlists updated: [Playlist]?, favorites: MetadataFavorites?, generation: Int) {
        if !played.isEmpty {
            let byID = Dictionary(uniqueKeysWithValues: played.map { ($0.id, $0) })
            songs = songs.map { byID[$0.id] ?? $0 }
            persistMetadata(.songs(played), generation: generation)
        }
        if let updated {
            playlists = updated.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            persistMetadata(.playlists(updated), generation: generation)
        }
        if let favorites {
            starredSongs = favorites.songs
            starredAlbums = favorites.albums
            starredSongIDs = Set(favorites.songs.map(\.id))
            persistMetadata(.favorites(favorites), generation: generation)
        }
    }

    private func markSavedLibraryCurrent(albumGeneration: Int) {
        seededSongs = false
        songsState = .loaded(())
        seededArtists = false
        artistsState = .loaded(())
        seededGenres = false
        seededPlaylists = false
        starredLoaded = true
        guard seededAlbums, albumGeneration == albumLoadGeneration else { return }
        seededAlbums = false
        albumOffset = albums.count
        albumsExhausted = true
        albumsState = .loaded(())
    }
}
