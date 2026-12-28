import Foundation
import os
import SwiftData

/// Reads the whole saved library as values. Every song and album is converted
/// once and reused wherever an album, artist or playlist lists it (#204).
///
/// Synchronous on purpose: the store actor blocks on it, so no write can land
/// between two slices. Each slice uses its own context, and only values leave.
enum LibraryMetadataReader {
    /// More slices than this stopped helping when measured at 16,000 songs.
    private static let slices = 4

    static func snapshot(from container: ModelContainer) throws -> LibraryMetadataSnapshot {
        let songs = try songs(from: container)
        let songsByID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })

        let context = ModelContext(container)
        let albums = try context.fetch(FetchDescriptor<CachedAlbum>())
            .map { try $0.value(songs: songsByID) }.sorted { $0.id < $1.id }
        let albumsByID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
        let states = try context.fetch(FetchDescriptor<LibrarySyncState>())
        return LibraryMetadataSnapshot(
            artists: try context.fetch(FetchDescriptor<CachedArtist>())
                .map { try $0.value(albums: albumsByID) }.sorted { $0.id < $1.id },
            albums: albums, songs: songs,
            genres: try context.fetch(FetchDescriptor<CachedGenre>())
                .map { $0.value() }.sorted { $0.value < $1.value },
            playlists: try context.fetch(FetchDescriptor<CachedPlaylist>())
                .map { try $0.value(songs: songsByID) }.sorted { $0.id < $1.id },
            favorites: states.contains { $0.collection == "favorites" }
                ? MetadataFavorites(songs: songs.filter { $0.starred != nil },
                                    albums: albums.filter { $0.starred != nil }) : nil,
            lastSyncedAt: states.first { $0.collection == "library" }?.lastSyncedAt,
            importedThrough: states.first { $0.collection == "imports" }?.lastSyncedAt,
            lastFullSyncAt: states.first { $0.collection == "fullSync" }?.lastSyncedAt)
    }

    private static func songs(from container: ModelContainer) throws -> [Song] {
        let count = try ModelContext(container).fetchCount(FetchDescriptor<CachedSong>())
        guard count > 0 else { return [] }
        let size = (count + slices - 1) / slices
        let results = OSAllocatedUnfairLock(initialState: [Result<[Song], any Error>]())
        DispatchQueue.concurrentPerform(iterations: slices) { slice in
            let result = Result {
                // Lexical, because the default order treats some different IDs
                // as equal, and slices must never overlap or leave a gap.
                var descriptor = FetchDescriptor<CachedSong>(
                    sortBy: [SortDescriptor(\.id, comparator: .lexical)])
                descriptor.fetchOffset = slice * size
                descriptor.fetchLimit = size
                return try ModelContext(container).fetch(descriptor).map { try $0.value() }
            }
            results.withLock { $0.append(result) }
        }
        let songs = try results.withLock { $0 }.flatMap { try $0.get() }.sorted { $0.id < $1.id }
        // A partial library must be rejected, like any other unreadable one.
        guard songs.count == count, Set(songs.map(\.id)).count == count else {
            throw MetadataMapping.MappingError.missingRelatedRecord
        }
        return songs
    }
}
