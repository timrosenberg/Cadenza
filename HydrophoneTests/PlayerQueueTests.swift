import Testing
import Foundation
@testable import Hydrophone

/// Queue / transport logic in PlayerModel (engine-independent for now).
/// See docs/03-playback-engine.md, docs/08-testing.md.
@MainActor
struct PlayerQueueTests {
    private func songs(_ ids: [String]) -> [Song] {
        ids.map { Song(id: $0, title: "Title \($0)", duration: 100) }
    }

    @Test func nextAdvancesAndStopsAtEnd() {
        let player = PlayerModel()
        player.play(tracks: songs(["1", "2"]), startAt: 0)
        player.next()
        #expect(player.currentTrack?.id == "2")
        player.next()
        #expect(player.state == .stopped)
    }

    @Test func nextWrapsWhenRepeatAll() {
        let player = PlayerModel()
        player.play(tracks: songs(["1", "2"]), startAt: 1)
        player.repeatMode = .all
        player.next()
        #expect(player.currentTrack?.id == "1")
    }

    @Test func previousRestartsTrackWhenPastThreshold() {
        let player = PlayerModel()
        player.play(tracks: songs(["1", "2"]), startAt: 1)
        player.position = 10
        player.previous()
        #expect(player.currentTrack?.id == "2") // restarts, doesn't go back
        #expect(player.position == 0)
    }

    /// The manual-start and gapless-advance paths share one `becomeCurrent`
    /// transition — arriving at the same track either way must leave
    /// identical current-track state.
    @Test func manualStartAndGaplessAdvanceAgreeOnCurrentState() {
        let direct = PlayerModel()
        direct.play(tracks: songs(["1", "2"]), startAt: 1)
        #expect(direct.currentTrack?.id == "2")
        #expect(direct.isPlaying)
        #expect(direct.duration == 100)

        let gapless = PlayerModel()
        gapless.play(tracks: songs(["1", "2"]), startAt: 0)
        gapless.handle(.wantNext(afterIndex: 0))   // engine pre-buffers "2"
        gapless.handle(.trackChanged(index: 1))    // …and crosses into it

        #expect(gapless.currentTrack == direct.currentTrack)
        #expect(gapless.currentIndex == direct.currentIndex)
        #expect(gapless.duration == direct.duration)
        #expect(gapless.position == direct.position)
    }

    @Test func seekClampsToDuration() {
        let player = PlayerModel()
        player.play(tracks: songs(["1"]), startAt: 0)
        player.seek(to: 999)
        #expect(player.position == 100)
        player.seek(to: -5)
        #expect(player.position == 0)
    }

    /// A play counts at half the track or 4 minutes, whichever is first, once
    /// per play, and never for a track under 30 seconds.
    @Test(.timeLimit(.minutes(1)), arguments: [
        (duration: 100, positions: [49.9], plays: 0),
        (duration: 100, positions: [50], plays: 1),
        (duration: 600, positions: [239.9], plays: 0),
        (duration: 600, positions: [240], plays: 1),
        (duration: 100, positions: [50, 51, 99], plays: 1),
        (duration: 29, positions: [29], plays: 0),
        (duration: 30, positions: [15], plays: 1)
    ])
    func playIsCountedOnceAtTheThreshold(duration: Int, positions: [TimeInterval], plays: Int) async {
        let (submissions, continuation) = AsyncStream.makeStream(of: String.self)
        withPlayReportingOn {
            let reports = PlayReports(continuation: continuation)
            let player = PlayerModel(scrobbler: { id, submission in
                if submission { reports.continuation.yield(id) }
            })
            player.play(tracks: [Song(id: "1", title: "Title", duration: duration)])
            for position in positions {
                player.handle(.position(time: position, duration: TimeInterval(duration)))
            }
        }
        // Ends only when no report is still on its way (see `PlayReports`).
        var counted: [String] = []
        for await id in submissions { counted.append(id) }
        #expect(counted == Array(repeating: "1", count: plays))
    }

    /// Turns play reporting on in memory only: the argument domain outranks the
    /// saved setting and is never written to disk. `body` is synchronous, so no
    /// other main-actor test can run while the override is in place.
    private func withPlayReportingOn(_ body: () -> Void) {
        let defaults = UserDefaults.standard
        let saved = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(saved.merging(["scrobbleEnabled": true]) { $1 },
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(saved, forName: UserDefaults.argumentDomain) }
        body()
    }
}

/// Owned by the test's scrobbler closure. The player and every report still
/// being sent hold that closure, so this is released, and the stream ends, only
/// once no further report can arrive.
private final class PlayReports: Sendable {
    let continuation: AsyncStream<String>.Continuation

    init(continuation: AsyncStream<String>.Continuation) { self.continuation = continuation }

    deinit { continuation.finish() }
}
