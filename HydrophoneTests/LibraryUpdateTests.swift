import Foundation
import Testing
@testable import Hydrophone

/// Launching with a saved library must fetch only what changed, and must fall
/// back to a full update whenever that can't be trusted (#209). A wrong skip
/// leaves the library out of date with nothing on screen to show it.
extension ConnectionModelNativeFeaturesTests {
    @Test(.timeLimit(.minutes(1))) func unchangedLibraryIsNotDownloadedAgain() async throws {
        let root = LibraryMetadataStoreTests.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = FakeNavidrome()
        try await launch(root, server: server) { library, _ in
            #expect(library.songs.count == 4)
            #expect(await server.fullDownloads == 1)
        }
        // Playing a song doesn't touch its album.
        await server.play("b1", at: "2026-02-01T00:00:00Z")
        try await launch(root, server: server) { library, saved in
            #expect(await server.fullDownloads == 1)
            #expect(library.songs.first { $0.id == "b1" }?.playCount == 1)
            #expect(saved.songs.first { $0.id == "b1" }?.playCount == 1)
            // Opening an album or a composer must not start the download either.
            #expect(await library.album(id: "a")?.song?.first { $0.id == "a1" }?.work == "Work a1")
            await library.loadComposersIfNeeded()
            #expect(await library.songs(forComposer: "c").count == 4)
            #expect(await server.fullDownloads == 1)
            #expect(await server.fullDetailDownloads == 1)
        }
    }

    @Test(.timeLimit(.minutes(1))) func onlyTheChangedAlbumIsFetched() async throws {
        let root = LibraryMetadataStoreTests.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = FakeNavidrome()
        try await launch(root, server: server) { _, _ in }
        await server.replaceAlbum("a", songs: ["a1": "Retitled", "a3": "Added"], at: "2026-03-01T00:00:00Z")
        try await launch(root, server: server) { library, saved in
            #expect(await server.fullDownloads == 1)
            #expect(await server.albumsFetched == ["a"])
            for songs in [library.songs, saved.songs] {
                #expect(Set(songs.map(\.id)) == ["a1", "a3", "b1", "b2"])
                #expect(songs.first { $0.id == "a1" }?.title == "Retitled")
                #expect(songs.first { $0.id == "a1" }?.work == "Work a1")
                #expect(songs.first { $0.id == "a3" }?.work == "Work a3")
            }
        }
        // That update counts as saved: nothing is left to fetch next time.
        try await launch(root, server: server) { _, _ in
            #expect(await server.albumsFetched == ["a"])
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        "a song vanished unannounced", "a week has passed", "older saved library"])
    func anyDoubtRunsAFullUpdate(reason: String) async throws {
        let root = LibraryMetadataStoreTests.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = FakeNavidrome()
        try await launch(root, server: server) { _, _ in }
        await server.replaceAlbum("b", songs: ["b1": "Kept"], at: nil)
        if reason != "a song vanished unannounced" {
            await server.replaceAlbum("b", songs: ["b1": "Kept", "b9": "Swapped"], at: nil)
            let store = LibraryMetadataStore(rootDirectory: root)
            let session = try #require(await store.open(for: Self.updateCredentials))
            var saved = try #require(await store.read(for: session))
            if reason == "a week has passed" {
                saved.lastFullSyncAt = Date().addingTimeInterval(-8 * 24 * 60 * 60)
            } else {
                saved.importedThrough = nil
            }
            let token = try #require(await store.beginSync(for: session))
            #expect(await store.finishSync(saved, token: token))
            await store.close()
        }
        try await launch(root, server: server) { library, _ in
            #expect(await server.fullDownloads == 2)
            #expect(library.songs.first { $0.id == "b1" }?.title == "Kept")
            #expect(!library.songs.contains { $0.id == "b2" })
        }
    }

    private static let updateCredentials = ServerCredentials(
        baseURL: URL(string: "https://metadata.example")!, username: "listener", secret: "fixture",
        authMethod: .tokenSalt)

    /// One run of the app against the saved library in `root`.
    private func launch(_ root: URL, server: FakeNavidrome,
                        _ check: (LibraryModel, LibraryMetadataSnapshot) async throws -> Void) async throws {
        await ConnectionProbeMockProtocol.reset()
        await ConnectionProbeMockProtocol.setAsyncHandler { await server.respond(to: $0) }
        let persistence = ControlledMetadataStore(root: root)
        let (connection, library) = makeMetadataModels(persistence)
        await connection.refresh()
        await library.metadataRefreshTask?.value
        await library.metadataWriteTask?.value
        try await check(library, #require(await persistence.snapshot()))
        await connection.disconnect()
    }
}

/// A two-album Navidrome that counts full song downloads.
private actor FakeNavidrome {
    private var titles = ["a": ["a1": "A1", "a2": "A2"], "b": ["b1": "B1", "b2": "B2"]]
    private var imported = ["a": "2026-01-01T00:00:00Z", "b": "2026-01-02T00:00:00Z"]
    private var plays: [String: String] = [:]
    private(set) var fullDownloads = 0
    /// Navidrome's own song list, which is the slow one.
    private(set) var fullDetailDownloads = 0
    private(set) var albumsFetched: [String] = []

    func play(_ song: String, at date: String) { plays[song] = date }

    /// A nil date changes the album without Navidrome recording it.
    func replaceAlbum(_ album: String, songs: [String: String], at date: String?) {
        titles[album] = songs
        if let date { imported[album] = date }
    }

    func respond(to request: URLRequest) -> ConnectionProbeMockProtocol.Response {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
        func values(_ name: String) -> [String] { items.filter { $0.name == name }.compactMap(\.value) }
        let all = titles.keys.sorted()
        switch request.url?.lastPathComponent {
        case "login": return json(["token": "e30.\(Data(#"{"exp":4102444800}"#.utf8).base64EncodedString()).s"])
        case "album":
            let newestFirst = all.sorted { imported[$0]! > imported[$1]! }
            let rows = newestFirst.map { ["id": $0, "importedAt": imported[$0]!] }
            return json(rows, total: rows.count)
        case "artist":
            return json([["id": "c", "name": "Composer", "stats": ["composer": ["songCount": 4]]]], total: 1)
        case "song":
            let wanted = values("album_id").isEmpty ? all : values("album_id")
            if values("album_id").isEmpty, values("_sort") == ["recently_added"] { fullDetailDownloads += 1 }
            let rows = wanted.flatMap { album in titles[album, default: [:]].keys.sorted().map { native($0) } }
            return json(rows, total: rows.count)
        default: return respondToRest(request.url?.lastPathComponent, albumID: values("id").first ?? "")
        }
    }

    private func respondToRest(_ method: String?, albumID id: String) -> ConnectionProbeMockProtocol.Response {
        let all = titles.keys.sorted()
        switch method {
        case "search3.view":
            fullDownloads += 1
            return rest("searchResult3", ["song": all.flatMap(songs(in:))])
        case "getAlbum.view":
            albumsFetched.append(id)
            return rest("album", album(id).merging(["song": songs(in: id)]) { $1 })
        case "getAlbumList2.view": return rest("albumList2", ["album": all.map(album)])
        case "getArtists.view": return rest("artists", ["index": [Any]()])
        case "getGenres.view": return rest("genres", ["genre": [Any]()])
        case "getPlaylists.view": return rest("playlists", ["playlist": [Any]()])
        case "getStarred2.view": return rest("starred2", [String: Any]())
        default: return rest("type", "navidrome")
        }
    }

    private func album(_ id: String) -> [String: Any] {
        ["id": id, "name": "Album \(id)", "songCount": titles[id]?.count ?? 0]
    }

    private func songs(in album: String) -> [[String: Any]] {
        titles[album, default: [:]].sorted { $0.key < $1.key }.map { id, title in
            var song: [String: Any] = ["id": id, "title": title, "albumId": album]
            if let date = plays[id] { song["playCount"] = 1; song["played"] = date }
            return song
        }
    }

    private func native(_ id: String) -> [String: Any] {
        var row: [String: Any] = ["id": id, "tags": ["work": ["Work \(id)"]],
                                  "participants": ["composer": [["id": "c", "name": "Composer"]]]]
        if let date = plays[id] { row["playCount"] = 1; row["playDate"] = date }
        return row
    }

    private func rest(_ key: String, _ value: Any) -> ConnectionProbeMockProtocol.Response {
        json(["subsonic-response": ["status": "ok", "version": "1.16.1", key: value]])
    }

    private func json(_ value: Any, total: Int? = nil) -> ConnectionProbeMockProtocol.Response {
        var headers = ["Content-Type": "application/json"]
        if let total { headers["X-Total-Count"] = String(total) }
        let body = (try? JSONSerialization.data(withJSONObject: value)) ?? Data()
        return .init(status: 200, headers: headers, body: body)
    }
}
