import Foundation

/// Feeds a download into the decoder in small slices, and holds the download
/// back while enough decoded audio is waiting to play. Kept apart from
/// `PlaybackService` so it can be tested without a server or audio hardware.
/// See docs/03-playback-engine.md.
struct ReadAheadFeed {
    /// Cap how far decoding/scheduling runs ahead of the playhead. Both are well
    /// above the pre-roll so playback starts and never starves, but small enough
    /// to avoid scheduling a whole track in one burst (which starved the audio IO
    /// thread → a dropped cycle → a click) and to bound memory.
    static let maxSecondsAhead = 15.0
    static let minSecondsAhead = 8.0

    /// Parse at most this many bytes between read-ahead checks. URLSession
    /// can deliver jumbo coalesced chunks (seen right after a suspend/resume
    /// cycle: ~4 MB ≈ 2+ minutes of mp3 in one callback); parsing one whole
    /// would blow far past the read-ahead cap in a single step — and the
    /// resulting minutes-long transfer suspension outlived the server's idle
    /// timeout, truncating the track. Slicing keeps the cap honest and the
    /// suspend windows short (~7 s).
    static let sliceBytes = 64 * 1024

    /// False once the decode is cancelled or a newer timeline replaced it.
    let isCurrent: () -> Bool
    /// Audio decoded but not yet played.
    let secondsAhead: () -> Double
    let pauseDownload: (_ secondsAhead: Double) -> Void
    let resumeDownload: () -> Void
    /// Keep the continuation and resume it when playback moves on or the
    /// timeline is torn down.
    let wakeOnProgress: (CheckedContinuation<Void, Never>) -> Void
    /// Returns false when the stream can't be decoded.
    let parse: (Data) -> Bool

    /// Feeds one chunk. Returns false when the rest of the download isn't needed.
    /// Runs on the caller's actor, so nothing can slip in between checking the
    /// read-ahead and storing the continuation.
    func feed(_ chunk: Data, isolation: isolated (any Actor)? = #isolation) async -> Bool {
        var start = chunk.startIndex
        while start < chunk.endIndex {
            guard isCurrent() else { return false }
            await holdBack()
            guard isCurrent() else { return false }
            let end = min(start + Self.sliceBytes, chunk.endIndex)
            guard parse(chunk.subdata(in: start..<end)) else { return false }
            start = end
        }
        return true
    }

    /// Back-pressure: once we're `maxSecondsAhead` ahead, pause the network
    /// transfer and decoding until playback drains the buffer to
    /// `minSecondsAhead`, then resume. Suspending frees the actor so
    /// scheduling, buffer completions, and position ticks keep running.
    private func holdBack(isolation: isolated (any Actor)? = #isolation) async {
        let ahead = secondsAhead()
        guard ahead >= Self.maxSecondsAhead else { return }
        pauseDownload(ahead)
        // A wake is a hint, not a guarantee — the loop re-checks its
        // condition, so a spurious wake just suspends again. Scheduling moves
        // frames from pending to scheduled without changing the total, so
        // only playback progress releases the loop.
        while isCurrent(), secondsAhead() >= Self.minSecondsAhead {
            await withCheckedContinuation { wakeOnProgress($0) }
        }
        resumeDownload()
    }
}
