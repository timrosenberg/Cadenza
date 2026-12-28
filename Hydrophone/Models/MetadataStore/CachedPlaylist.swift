import Foundation
import SwiftData

extension MetadataSchemaV1 {
    @Model
    final class CachedPlaylist {
        @Attribute(.unique) var id: String
        var name: String
        var owner: String?
        var `public`: Bool?
        var songCount: Int?
        var duration: Int?
        var comment: String?
        var changed: Date?
        var coverArt: String?

        var entryIDs: [String]?
        @Relationship(deleteRule: .nullify) var entries: [CachedSong] = []

        init(id: String, name: String) {
            self.id = id
            self.name = name
        }

        func update(_ value: Playlist, entries: [CachedSong]) throws {
            name = value.name
            owner = value.owner
            `public` = value.public
            songCount = value.songCount
            duration = value.duration
            comment = value.comment
            changed = value.changed
            coverArt = value.coverArt
            entryIDs = value.entry?.map(\.id)
            self.entries = entries
        }

        /// Entries resolve from `entryIDs` against every saved song. `entries` has
        /// no inverse, so each song row can link to only one playlist and a song
        /// in two playlists is missing from one of them (#202).
        func value(songs: [String: Song]) throws -> Playlist {
            var result = Playlist(id: id, name: name)
            result.owner = owner
            result.public = `public`
            result.songCount = songCount
            result.duration = duration
            result.comment = comment
            result.changed = changed
            result.coverArt = coverArt
            result.entry = try entryIDs?.map { id in
                guard let song = songs[id] else { throw MetadataMapping.MappingError.missingRelatedRecord }
                return song
            }
            return result
        }
    }
}
