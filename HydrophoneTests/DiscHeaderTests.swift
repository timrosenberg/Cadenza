import AppKit
import Testing
import Foundation
@testable import Hydrophone

/// Album group headers: row building keeps track indices stable while
/// interleaving unselectable disc or classical-work headers.
@MainActor
struct DiscHeaderTests {
    private func song(_ id: String, disc: Int?, track: Int, work: String? = nil) -> Song {
        var song = Song(id: id, title: id, duration: 100, track: track, discNumber: disc)
        song.work = work
        return song
    }

    @Test func multiDiscGetsHeadersWithStableTrackIndices() {
        let tracks = [song("a", disc: 1, track: 1), song("b", disc: 1, track: 2),
                      song("c", disc: 2, track: 1)]
        let rows = TrackTableRow.build(tracks: tracks, headers: [:])
        #expect(rows == [.header("Disc 1", work: nil), .track(0), .track(1),
                         .header("Disc 2", work: nil), .track(2)])
    }

    @Test func workHeadersIgnoreDiscNumbersThatDoNotVaryWithinTheWork() {
        let tracks = [
            song("a", disc: 1, track: 1, work: "Piano Sonata No. 14"),
            song("b", disc: 1, track: 2, work: "Piano Sonata No. 14"),
            song("c", disc: 2, track: 1, work: "Bagatelle No. 25")
        ]
        let rows = TrackTableRow.build(tracks: tracks, headers: [2: "The Late Works"])
        #expect(rows == [.header("Piano Sonata No. 14", work: "Piano Sonata No. 14"), .track(0), .track(1),
                         .header("Bagatelle No. 25", work: "Bagatelle No. 25"), .track(2)])
    }

    @Test func workSplitAcrossDiscsGetsADiscQualifiedHeaderForEachDisc() {
        let tracks = [
            song("a", disc: 1, track: 1, work: "The Ring"),
            song("b", disc: 2, track: 1, work: "The Ring")
        ]
        let rows = TrackTableRow.build(tracks: tracks, headers: [2: "Götterdämmerung"])
        #expect(rows == [.header("Disc 1 · The Ring", work: "The Ring"), .track(0),
                         .header("Disc 2 · The Ring", work: "The Ring"), .track(1)])
    }

    /// Issue #120: one distinct Work is enough to trigger grouping.
    @Test func singleWorkSingleDiscStillGetsAWorkHeader() {
        let tracks = [
            song("a", disc: 1, track: 1, work: "Winterreise"),
            song("b", disc: 1, track: 2, work: "Winterreise")
        ]
        let rows = TrackTableRow.build(tracks: tracks, headers: [:])
        #expect(rows == [.header("Winterreise", work: "Winterreise"), .track(0), .track(1)])

        // One tagged track among untagged ones also gets its header, plus the
        // spacer marking where its run ends.
        let stray = [song("a", disc: 1, track: 1),
                     song("b", disc: 1, track: 2, work: "Work A"),
                     song("c", disc: 1, track: 3)]
        #expect(TrackTableRow.build(tracks: stray, headers: [:]) == [
            .track(0), .header("Work A", work: "Work A"), .track(1), .spacer, .track(2)
        ])

        // The Title column's movement text has its own gate, which had the same bug.
        let coordinator = MusicTrackTable(
            tracks: tracks, columns: [.title], discHeaders: [:], selection: .constant([]),
            isFavorite: { _ in false }, onPlay: { _, _ in }, onPlayNext: { _ in },
            onToggleFavorite: { _ in }, makeMenu: { _, _ in nil }
        ).makeCoordinator()
        coordinator.rebuild()
        #expect(coordinator.workHeaderGroupingActive)

        // Any sort but ascending track order withdraws the headers.
        let table = NSTableView()
        table.sortDescriptors = [NSSortDescriptor(key: "number", ascending: false)]
        coordinator.table = table
        coordinator.tableView(table, sortDescriptorsDidChange: [])
        #expect(!coordinator.workHeaderGroupingActive)
    }

    @Test func spacerSeparatesEndOfWorkFromUngroupedTrack() {
        let tracks = [
            song("a", disc: 1, track: 1, work: "Work A"),
            song("b", disc: 1, track: 2, work: "Work A"),
            song("c", disc: 1, track: 3),
            song("d", disc: 1, track: 4, work: "Work B")
        ]
        let rows = TrackTableRow.build(tracks: tracks, headers: [:])
        #expect(rows == [.header("Work A", work: "Work A"), .track(0), .track(1),
                         .spacer, .track(2),
                         .header("Work B", work: "Work B"), .track(3)])
    }

    @Test func albumDecodesDiscTitles() throws {
        let json = Data("""
        {"id":"al1","name":"Big Album","discTitles":
            [{"disc":1,"title":"The Slow Side"},{"disc":2,"title":"The Fast Side"},{"disc":3}]}
        """.utf8)
        let album = try SubsonicClient.makeDecoder().decode(Album.self, from: json)
        #expect(album.discSubtitles == [1: "The Slow Side", 2: "The Fast Side"])
    }
}
