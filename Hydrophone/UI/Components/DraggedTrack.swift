import Foundation
import CoreTransferable
import UniformTypeIdentifiers

/// Drag payload for a track row. Carries the song id (so it can be *added* to a
/// playlist when dropped on the sidebar) plus its source row index (so it can be
/// *reordered* when dropped within its own playlist — unambiguous even when the
/// same song appears twice), and the full song record (so a drop into the Up
/// Next queue can insert it without a fetch). Encoded as JSON, a
/// system-registered type, so the in-app drag-and-drop matches reliably.
struct DraggedTrack: Codable, Transferable, Sendable {
    let songId: String
    let index: Int
    var song: Song?

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

private extension [DraggedTrack] {
    /// Multi-item drops arrive in no guaranteed order. The source row index
    /// restores the on-screen order. Every drop below goes through this.
    var inScreenOrder: [DraggedTrack] { sorted { $0.index < $1.index } }
}

extension PlayerModel {
    /// Drop onto an empty Up Next. Returns whether anything was added.
    func enqueueDropped(_ dropped: [DraggedTrack]) -> Bool {
        let songs = dropped.inScreenOrder.compactMap(\.song)
        guard !songs.isEmpty else { return false }
        enqueue(songs)
        return true
    }

    /// Drop between Up Next rows: decode the `DraggedTrack` payloads and insert
    /// their songs at the given queue index.
    func insertDropped(_ providers: [NSItemProvider], at index: Int) async {
        var dropped: [DraggedTrack] = []
        for provider in providers {
            let data: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.json.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data,
               let dragged = try? JSONDecoder().decode(DraggedTrack.self, from: data) {
                dropped.append(dragged)
            }
        }
        insertInQueue(dropped.inScreenOrder.compactMap(\.song), at: index)
    }
}

extension LibraryModel {
    /// Drop onto a sidebar playlist. Returns whether there was anything to add;
    /// the request itself runs in the background.
    func addDropped(_ dropped: [DraggedTrack], toPlaylist id: String) -> Bool {
        let ids = dropped.inScreenOrder.map(\.songId)
        guard !ids.isEmpty else { return false }
        Task { await addToPlaylist(id: id, songIds: ids) }
        return true
    }
}
