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
        #expect(try reader.fetch(FetchDescriptor<CachedArtist>()).first?.value() == input)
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
        #expect(try reader.fetch(FetchDescriptor<CachedPlaylist>()).first?.value() == MetadataStoreFixtures.playlist)
    }

    @Test func incompleteRelationshipRejectsSeedInsteadOfSilentlyLosingRows() throws {
        let container = try MetadataStoreFixtures.container()
        let context = ModelContext(container)
        let playlist = try MetadataRecords.upsert(MetadataStoreFixtures.playlist, in: context)
        playlist.entries = []
        #expect(throws: MetadataMapping.MappingError.self) { try playlist.value() }
    }

    @Test func corruptNestedMetadataRejectsSeedInsteadOfErasingCredits() throws {
        let container = try MetadataStoreFixtures.container()
        let context = ModelContext(container)
        let song = try MetadataRecords.upsert(MetadataStoreFixtures.song, in: context)
        song.contributorsData = Data("invalid JSON".utf8)
        #expect(throws: DecodingError.self) { try song.value() }
    }
}
