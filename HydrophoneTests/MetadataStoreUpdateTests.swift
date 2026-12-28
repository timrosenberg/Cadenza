import Foundation
import SwiftData
import Testing
@testable import Hydrophone

@MainActor
struct MetadataStoreUpdateTests {
    @Test func albumAndArtistOrderSurvivesRelationshipReordering() throws {
        let container = try MetadataStoreFixtures.container()
        let context = ModelContext(container)
        let songs = [Song(id: "z", title: "First"), Song(id: "a", title: "Second")]
        let albums = [Album(id: "z", name: "First", song: songs), Album(id: "a", name: "Second")]
        let input = Artist(id: "artist", name: "Artist", album: albums)
        let artist = try MetadataRecords.upsert(input, in: context)
        let album = try #require(artist.albums.first)
        artist.albums.reverse()
        album.songs.reverse()
        try context.save()
        let reader = ModelContext(container)
        let savedSongs = try reader.fetch(FetchDescriptor<CachedSong>()).map { try $0.value() }
        let songsByID = Dictionary(uniqueKeysWithValues: savedSongs.map { ($0.id, $0) })
        let savedAlbums = try reader.fetch(FetchDescriptor<CachedAlbum>()).map { try $0.value(songs: songsByID) }
        let albumsByID = Dictionary(uniqueKeysWithValues: savedAlbums.map { ($0.id, $0) })
        #expect(try reader.fetch(FetchDescriptor<CachedArtist>()).first?.value(albums: albumsByID) == input)
    }

    @Test func deletingAlbumKeepsPlaylistSongsUsable() throws {
        let container = try MetadataStoreFixtures.container()
        let context = ModelContext(container)
        let album = try MetadataRecords.upsert(MetadataStoreFixtures.album, in: context)
        try MetadataRecords.upsert(MetadataStoreFixtures.playlist, in: context)
        try context.save()
        context.delete(album)
        try context.save()
        let reader = ModelContext(container)
        let songs = try reader.fetch(FetchDescriptor<CachedSong>()).map { try $0.value() }
        let songsByID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
        #expect(try reader.fetch(FetchDescriptor<CachedPlaylist>()).first?.value(songs: songsByID)
            == MetadataStoreFixtures.playlist)
    }

    @Test func incompleteRelationshipRejectsSeedInsteadOfSilentlyLosingRows() throws {
        let container = try MetadataStoreFixtures.container()
        let context = ModelContext(container)
        let playlist = try MetadataRecords.upsert(MetadataStoreFixtures.playlist, in: context)
        #expect(throws: MetadataMapping.MappingError.self) { try playlist.value(songs: [:]) }
    }

    @Test func corruptNestedMetadataRejectsSeedInsteadOfErasingCredits() throws {
        let container = try MetadataStoreFixtures.container()
        let context = ModelContext(container)
        let song = try MetadataRecords.upsert(MetadataStoreFixtures.song, in: context)
        song.contributorsData = Data("invalid JSON".utf8)
        #expect(throws: DecodingError.self) { try song.value() }
    }
}
