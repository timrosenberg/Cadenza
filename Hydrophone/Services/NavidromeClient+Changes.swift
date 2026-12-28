import Foundation

/// Navidrome stamps an album whenever a scan adds, rewrites or loses one of
/// its files, even when the file itself carries an old date. A full rescan
/// stamps every album.
struct NativeAlbumImport: Sendable, Decodable {
    let id: String
    let importedAt: Date

    private enum CodingKeys: String, CodingKey { case id, importedAt }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        let text = try container.decode(String.self, forKey: .importedAt)
        guard let date = NativeSongRecord.date(text) else {
            throw DecodingError.dataCorruptedError(forKey: .importedAt, in: container,
                                                   debugDescription: "Bad date: \(text)")
        }
        importedAt = date
    }
}

/// What Navidrome can say about its library without listing all of it (#209).
extension NavidromeClient {
    /// The most recently stamped albums, newest first.
    func latestImports(_ count: Int,
                       using creds: ServerCredentials) async throws(NavidromeError) -> [NativeAlbumImport] {
        try await firstPage(path: "album", sort: "importedAt", order: "DESC", count: count, using: creds).items
    }

    /// The most recently played songs, newest first.
    func latestPlays(_ count: Int, using creds: ServerCredentials) async throws(NavidromeError) -> [NativeSongRecord] {
        try await firstPage(path: "song", sort: "playDate", order: "DESC",
                            extraQuery: [Self.present], count: count, using: creds).items
    }

    func songCount(using creds: ServerCredentials) async throws(NavidromeError) -> Int {
        let page: (items: [NativeSongRecord], total: Int) = try await firstPage(
            path: "song", sort: "id", order: "ASC", extraQuery: [Self.present], count: 1, using: creds)
        return page.total
    }

    func songs(inAlbums ids: [String], using creds: ServerCredentials) async throws(NavidromeError)
        -> [NativeSongRecord] {
        // With no album to filter by, the request would list the whole library.
        guard !ids.isEmpty else { return [] }
        let albums = ids.map { URLQueryItem(name: "album_id", value: $0) }
        return try await paginatedGet(path: "song", sort: "recently_added", extraQuery: [Self.present] + albums,
                                      pageSize: 4000, using: creds, as: NativeSongRecord.self)
    }

    private static let present = URLQueryItem(name: "missing", value: "false")
}
