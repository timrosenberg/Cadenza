import Foundation

/// Brings a saved library up to date by fetching only what changed (#209).
enum LibraryUpdate: Sendable {
    /// Songs, albums, artists or genres changed: save and show this library.
    case reconcile(LibraryMetadataSnapshot)
    /// Only things that change without a scan did. Nil means no change.
    case apply(playedSongs: [Song], playlists: [Playlist]?, favorites: MetadataFavorites?)
}

extension LibraryMetadataSync {
    /// A full update still runs this often, in case something was missed.
    static let fullUpdateInterval: TimeInterval = 7 * 24 * 60 * 60
    /// Past this many albums or plays, a full update is about as quick.
    static let changeLimit = 100

    /// Nil means "can't be sure": the caller must do a full update. Skipping one
    /// that was needed would leave the library wrong with no sign of it.
    func update(_ saved: LibraryMetadataSnapshot, using credentials: ServerCredentials) async throws -> LibraryUpdate? {
        guard let importedThrough = saved.importedThrough, let lastFull = saved.lastFullSyncAt,
              saved.favorites != nil, !saved.songs.isEmpty,
              (0..<Self.fullUpdateInterval).contains(Date().timeIntervalSince(lastFull)),
              await nativeFeaturesAvailable() else { return nil }

        // Read before anything else, so a change that lands meanwhile carries a
        // later stamp and is picked up next time.
        let imports = try await navidrome.latestImports(Self.changeLimit + 1, using: credentials)
        guard let newest = imports.first?.importedAt, newest >= importedThrough else { return nil }
        let touched = imports.filter { $0.importedAt > importedThrough }.map(\.id)
        guard touched.count <= Self.changeLimit else { return nil }

        async let inventory = inventory(using: credentials)
        async let plays = navidrome.latestPlays(Self.changeLimit, using: credentials)
        async let count = navidrome.songCount(using: credentials)
        var songs = try await replacingSongs(inAlbums: touched, of: saved.songs, using: credentials)
        guard let played = try await Self.applyPlays(plays, to: &songs, since: saved.songs),
              try await count == songs.count else { return nil }

        var current = try await snapshot(songs: songs, inventory: inventory)
        let albumIDs = Set(current.albums.map(\.id))
        guard songs.allSatisfy({ $0.albumId.map(albumIDs.contains) ?? true }) else { return nil }
        try Task.checkCancellation()
        guard await client.currentCredentials == credentials else { throw CancellationError() }
        current.includesNativeMetadata = true
        current.importedThrough = newest
        current.lastFullSyncAt = lastFull

        guard touched.isEmpty, current.hasSameCatalog(as: saved) else { return .reconcile(current) }
        return .apply(playedSongs: played,
                      playlists: current.playlistKeys == saved.playlistKeys ? nil : current.playlists,
                      favorites: current.favorites?.keys == saved.favorites?.keys ? nil : current.favorites)
    }

    private func replacingSongs(inAlbums ids: [String], of saved: [Song],
                                using credentials: ServerCredentials) async throws -> [Song] {
        guard !ids.isEmpty else { return saved }
        async let details = navidrome.songs(inAlbums: ids, using: credentials)
        let limiter = AsyncLimiter(limit: 4)
        let albums = try await withThrowingTaskGroup(of: Album?.self) { group in
            for id in ids {
                group.addTask {
                    let result: Result<Album?, SubsonicError> = await limiter.run {
                        do {
                            return .success(try await client.object(.album(id: id), using: credentials, as: Album.self))
                        } catch {
                            // 70: the album is gone, and its songs with it.
                            if case .api(70, _) = error as? SubsonicError { return .success(nil) }
                            return .failure(error as? SubsonicError ?? .transport(error.localizedDescription))
                        }
                    }
                    return try result.get()
                }
            }
            return try await group.reduce(into: [Album]()) { if let album = $1 { $0.append(album) } }
        }
        let records = NativeSongIndexSnapshot(records: try await details)
        var fresh: [String: Song] = [:]
        for var song in albums.flatMap({ $0.song ?? [] }) {
            // Navidrome keeps listing a deleted file's song; only its own list
            // can leave those out.
            guard let record = records.record(id: song.id) else { continue }
            song.setNativeDetails(from: record)
            fresh[song.id] = song
        }
        let replaced = Set(ids)
        return saved.filter { fresh[$0.id] == nil && !replaced.contains($0.albumId ?? "") } + fresh.values
    }

    /// Returns the songs whose play count moved, or nil when there have been
    /// more plays than were asked for.
    private static func applyPlays(_ plays: [NativeSongRecord], to songs: inout [Song],
                                   since saved: [Song]) -> [Song]? {
        // The two APIs can round the same moment differently.
        let known = (saved.compactMap(\.played).max() ?? .distantPast).addingTimeInterval(0.01)
        let recent = plays.map { $0.asSong() }.filter { ($0.played ?? .distantPast) > known }
        guard recent.count < changeLimit else { return nil }
        let byID = Dictionary(recent.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed: [Song] = []
        for index in songs.indices {
            guard let play = byID[songs[index].id] else { continue }
            songs[index].playCount = play.playCount
            songs[index].played = play.played
            changed.append(songs[index])
        }
        return changed
    }
}

private extension LibraryMetadataSnapshot {
    /// Compares only what each server list reports. Track lists follow from the
    /// songs, disc titles come from album pages, and favorites and playlists are
    /// compared separately.
    func hasSameCatalog(as other: LibraryMetadataSnapshot) -> Bool {
        func albumKeys(_ values: [Album]) -> Set<Album> {
            Set(values.map { value in
                var album = value
                album.song = nil
                album.starred = nil
                album.discTitles = nil
                return album
            })
        }
        func artistKeys(_ values: [Artist]) -> Set<Artist> {
            Set(values.map { value in
                var artist = value
                artist.album = nil
                return artist
            })
        }
        return albumKeys(albums) == albumKeys(other.albums) && artistKeys(artists) == artistKeys(other.artists)
            && Set(genres) == Set(other.genres)
    }

    var playlistKeys: Set<Playlist> {
        Set(playlists.map { value in
            var playlist = value
            playlist.entry = value.entry?.map { Song(id: $0.id, title: "") }
            return playlist
        })
    }
}

private extension MetadataFavorites {
    var keys: [String: Date?] {
        Dictionary(songs.map { ("song " + $0.id, $0.starred) } + albums.map { ("album " + $0.id, $0.starred) },
                   uniquingKeysWith: { first, _ in first })
    }
}
