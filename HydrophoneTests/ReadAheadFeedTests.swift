import Foundation
import Testing
@testable import Hydrophone

/// Regression (43719f0): one very large chunk was decoded in a single step,
/// minutes ahead of playback. The download then stayed paused so long that the
/// server hung up and the track ended early.
@MainActor
struct ReadAheadFeedTests {
    /// Stands in for the decoder, the download, and playback of a 256 kbps track.
    @MainActor
    private final class FakePlayback {
        static let bytesPerSecond = 32_000.0
        var parsed = Data()
        var played = 0.0
        var isPaused = false
        var parsedWhilePaused = false
        var furthestAhead = 0.0
        var aheadAtPause: [Double] = []
        var aheadAtResume: [Double] = []

        var secondsAhead: Double { Double(parsed.count) / Self.bytesPerSecond - played }
    }

    @Test(.timeLimit(.minutes(1)))
    func hugeChunkNeverRunsFarAheadOfPlayback() async {
        let fake = FakePlayback()
        let feed = ReadAheadFeed(
            isCurrent: { true },
            secondsAhead: { fake.secondsAhead },
            pauseDownload: { fake.isPaused = true; fake.aheadAtPause.append($0) },
            resumeDownload: { fake.isPaused = false; fake.aheadAtResume.append(fake.secondsAhead) },
            wakeOnProgress: { waiting in
                fake.played += 1  // One second of audio finishes playing.
                waiting.resume()
            },
            parse: { data in
                fake.parsedWhilePaused = fake.parsedWhilePaused || fake.isPaused
                fake.parsed.append(data)
                fake.furthestAhead = max(fake.furthestAhead, fake.secondsAhead)
                return true
            })
        // About 131 seconds of audio in one delivery. The bytes differ from
        // slice to slice, so a lost, repeated, or reordered slice shows.
        let chunk = Data((0..<4 * 1024 * 1024).map { UInt8(truncatingIfNeeded: $0 % 251) })

        #expect(await feed.feed(chunk))

        #expect(fake.parsed == chunk)
        #expect(fake.furthestAhead < 18)  // 15 seconds, plus one slice of about 2.
        #expect(!fake.aheadAtPause.isEmpty)
        #expect(fake.aheadAtPause.allSatisfy { $0 >= 15 })
        #expect(fake.aheadAtResume.count == fake.aheadAtPause.count)
        #expect(fake.aheadAtResume.allSatisfy { (7..<8).contains($0) })
        #expect(!fake.parsedWhilePaused)
    }
}
