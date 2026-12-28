import Foundation

extension LibraryModel {
    enum MetadataReadiness {
        /// Nothing to show yet; loads wait.
        case waiting
        /// The saved library is showing but the server hasn't accepted the
        /// login yet; loads do nothing (#203).
        case unverified
        case ready, disconnected
    }

    func metadataAllowsLoading() async -> Bool {
        switch metadataReadiness {
        case .ready: return true
        case .unverified, .disconnected: return false
        case .waiting: return await withCheckedContinuation { metadataWaiters.append($0) }
        }
    }

    func retireMetadataSession() {
        playlistDetailRevisions = [:]
        playlistReloadRevisions = [:]
        metadataRefreshTask?.cancel()
        metadataRefreshTask = nil
        isRefreshingMetadata = false
        metadataWriteTask?.cancel()
        metadataWriteTask = nil
        metadataSession = nil
        savedLibraryCredentials = nil
        savedLibraryTask = nil
        savedSnapshot = nil
        savedLibraryCheck?.cancel()
        savedLibraryCheck = nil
        songsHaveNativeDetails = false
        metadataReadiness = metadata == nil ? .ready : .disconnected
        seededSongs = false
        seededAlbums = false
        seededArtists = false
        seededGenres = false
        seededPlaylists = false
        resumeMetadataWaiters(false)
    }

    private func resumeMetadataWaiters(_ ready: Bool) {
        let waiters = metadataWaiters
        metadataWaiters = []
        for waiter in waiters { waiter.resume(returning: ready) }
    }

    /// Called once the server has accepted `credentials`.
    func prepareMetadata(using credentials: ServerCredentials) async {
        if metadataReadiness == .unverified, savedLibraryCredentials == credentials {
            // In place before anything can load, so loads wait for its answer.
            if let saved = savedSnapshot, saved.importedThrough != nil {
                savedLibraryCheck = Task { await updateSavedLibrary(saved, using: credentials) }
            }
            metadataReadiness = .ready
            return
        }
        await openMetadata(using: credentials, readiness: .ready, generation: librarySessionGeneration)
    }

    /// `generation` is captured by the caller: a read whose session was retired
    /// before it started must not open the store over its successor's.
    func openMetadata(using credentials: ServerCredentials, readiness: MetadataReadiness,
                      generation: Int) async {
        guard let metadata, generation == librarySessionGeneration else { return }
        metadataReadiness = .waiting
        let session = await metadata.open(for: credentials)
        guard generation == librarySessionGeneration else { return }
        metadataSession = session
        if let session, let snapshot = await metadata.read(for: session) {
            guard generation == librarySessionGeneration else { return }
            if readiness == .unverified { savedSnapshot = snapshot }
            songs = snapshot.songs
            songsHaveNativeDetails = snapshot.importedThrough != nil
            seededSongs = !songs.isEmpty
            if albumSortType == "alphabeticalByName", albumFilter == .none {
                albums = snapshot.albums.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                seededAlbums = !albums.isEmpty
            }
            artists = snapshot.artists.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            seededArtists = !artists.isEmpty
            genres = snapshot.genres
            seededGenres = !genres.isEmpty
            playlists = snapshot.playlists.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            seededPlaylists = !playlists.isEmpty
            if let favorites = snapshot.favorites {
                starredSongs = favorites.songs
                starredAlbums = favorites.albums
                starredSongIDs = Set(favorites.songs.map(\.id))
            }
        }
        guard generation == librarySessionGeneration else { return }
        metadataReadiness = readiness
        // Loads that waited through an unverified seed are dropped: connecting
        // starts them all again.
        resumeMetadataWaiters(readiness == .ready)
    }

    func persistMetadata(_ change: MetadataWrite, generation: Int) {
        guard generation == librarySessionGeneration, let metadata, let session = metadataSession else { return }
        metadataWriteRevision += 1
        let previous = metadataWriteTask
        metadataWriteTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await metadata.write(change, for: session)
        }
    }

    func startConnectedLoads() async {
        guard metadata != nil else {
            await loadSongsIfNeeded()
            return
        }
        let generation = librarySessionGeneration
        guard let credentials = await client.currentCredentials, generation == librarySessionGeneration,
              metadataRefreshTask == nil else { return }
        isRefreshingMetadata = true
        metadataRefreshTask = Task { [weak self] in
            await self?.runMetadataRefresh(using: credentials)
            // A retired session already cleared the flag, and a newer one owns it.
            guard let self, generation == self.librarySessionGeneration else { return }
            self.isRefreshingMetadata = false
        }
    }

    private func runMetadataRefresh(using credentials: ServerCredentials) async {
        let generation = librarySessionGeneration
        let albumGeneration = albumLoadGeneration
        let session = metadataSession
        // Read before any song is, so nothing imported meanwhile is missed.
        let importedThrough = await nativeFeaturesAvailable()
            ? (try? await navidrome.latestImports(1, using: credentials))?.first?.importedAt : nil
        if await savedLibraryCheck?.value == true { return }
        guard generation == librarySessionGeneration, !Task.isCancelled else { return }
        async let songs: Void = loadSongsIfNeeded()
        async let albums: Void = loadAlbumsIfNeeded()
        async let artists: Void = loadArtistsIfNeeded()
        async let genres: Void = loadGenresIfNeeded()
        async let playlists: Void = loadPlaylistsIfNeeded()
        async let favorites: Void = loadStarredIfNeeded()
        _ = await (songs, albums, artists, genres, playlists, favorites)
        // Initial loads precede the authoritative walk. Their older responses
        // must not be replayed over the later snapshot as concurrent edits.
        await metadataWriteTask?.value
        guard generation == librarySessionGeneration, !Task.isCancelled,
              let metadata, let session, let token = await metadata.beginSync(for: session) else { return }
        do {
            try Task.checkCancellation()
            guard generation == librarySessionGeneration else { throw CancellationError() }
            let snapshot = try await metadataSync.fetch(using: credentials, importedThrough: importedThrough)
            await metadataWriteTask?.value
            try Task.checkCancellation()
            guard generation == librarySessionGeneration else { throw CancellationError() }
            guard await metadata.finishSync(snapshot, token: token) else { return }
            let revision = metadataWriteRevision
            guard let reconciled = await metadata.read(for: session),
                  generation == librarySessionGeneration, revision == metadataWriteRevision else { return }
            publishReconciledMetadata(reconciled, albumGeneration: albumGeneration)
        } catch {
            await metadata.cancelSync(token)
        }
    }

    func publishReconciledMetadata(_ snapshot: LibraryMetadataSnapshot, albumGeneration: Int) {
        // A completed full reconciliation replaces the bulk collections below
        // with a fresh server walk, so any per-item detail cached from before
        // it (#114) must drop too rather than keep serving pre-reconciliation
        // data alongside the now-current bulk lists. The helper also retires
        // any request that began before this reconciliation completed.
        invalidateDetailCaches()
        savedSnapshot = nil
        songs = snapshot.songs
        songsHaveNativeDetails = snapshot.importedThrough != nil
        seededSongs = false
        songsState = .loaded(())
        if albumGeneration == albumLoadGeneration, albumSortType == "alphabeticalByName", albumFilter == .none {
            albumLoadGeneration += 1
            albums = snapshot.albums.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            albumOffset = albums.count
            albumsExhausted = true
            albumsState = .loaded(())
            seededAlbums = false
            liveAlbumPages = []
        }
        artists = snapshot.artists.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        artistsState = .loaded(())
        seededArtists = false
        genres = snapshot.genres
        seededGenres = false
        playlists = snapshot.playlists.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        seededPlaylists = false
        if let favorites = snapshot.favorites {
            starredSongs = favorites.songs
            starredAlbums = favorites.albums
            starredSongIDs = Set(favorites.songs.map(\.id))
            starredLoaded = true
        }
    }

    func refreshMetadataAfterScan(using credentials: ServerCredentials) async {
        await prepareMetadata(using: credentials)
        await startConnectedLoads()
        await metadataRefreshTask?.value
    }
}
