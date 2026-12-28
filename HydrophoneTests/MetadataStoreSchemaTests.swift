import Foundation
import SwiftData
import Testing
@testable import Hydrophone

@MainActor
struct MetadataStoreSchemaTests {
    @Test func unfetchedAndEmptyRelationshipsRemainDistinct() throws {
        let container = try MetadataStoreFixtures.container()
        let context = ModelContext(container)
        for loaded in [false, true] {
            let id = loaded ? "empty" : "unfetched"
            try MetadataRecords.upsert(Album(id: id, name: id, song: loaded ? [] : nil), in: context)
            try MetadataRecords.upsert(Artist(id: id, name: id, album: loaded ? [] : nil), in: context)
            try MetadataRecords.upsert(Playlist(id: id, name: id, entry: loaded ? [] : nil), in: context)
        }
        try context.save()
        let reader = ModelContext(container)
        for album in try reader.fetch(FetchDescriptor<CachedAlbum>()) {
            #expect(try album.value(songs: [:]).song == (album.id == "empty" ? [] : nil))
        }
        for artist in try reader.fetch(FetchDescriptor<CachedArtist>()) {
            #expect(try artist.value(albums: [:]).album == (artist.id == "empty" ? [] : nil))
        }
        for playlist in try reader.fetch(FetchDescriptor<CachedPlaylist>()) {
            #expect(try playlist.value(songs: [:]).entry == (playlist.id == "empty" ? [] : nil))
        }
    }
}
