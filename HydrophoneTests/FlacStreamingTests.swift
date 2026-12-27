import Testing
import Foundation
import AVFoundation
@testable import Hydrophone

/// Regression: FLAC streams must decode fully through the progressive
/// pipeline. Constructing AVFoundation buffers inside the AudioFileStream
/// packets callback silently corrupts the FLAC parser — after a few frames
/// every ParseBytes returns 'wht?' and decode stops (~0.5s of audio from a
/// 4-minute track, no failure message). The fix defers all buffer building
/// until after ParseBytes returns. See PROGRESS 2026-07-16.
struct FlacStreamingTests {
    /// Encode a real .flac via AVAudioFile: 3s of stereo at 44.1k. The tone
    /// rises steadily, so no stretch of it repeats and a wrong seek offset shows.
    private func makeFlac() throws -> (data: Data, frames: AVAudioFramePosition) {
        let sampleRate = 44_100.0
        let frames = AVAudioFrameCount(sampleRate * 3)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let sweep = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        sweep.frameLength = frames
        for channel in 0..<2 {
            let samples = sweep.floatChannelData![channel]
            for i in 0..<Int(frames) {
                let time = Double(i) / sampleRate
                samples[i] = Float(sin(2 * .pi * (440 + 100 * time) * time) * 0.5)
            }
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("flac-regression-\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: url) }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatFLAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2
        ]
        // Scoped so the AVAudioFile deinits (flushing the header) before we
        // read the bytes back — close() needs macOS 15, the target is 14.
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                                       interleaved: false)
            try file.write(from: sweep)
        }
        let data = try Data(contentsOf: url)
        return (data, AVAudioFramePosition(frames))
    }

    /// Stream `flac` through the decoder in small chunks, so packetsProc fires
    /// many times mid-stream (the pattern that used to corrupt the parser).
    /// Returns the decoded samples of each channel.
    private func decode(_ flac: Data,
                        skipSeconds: TimeInterval = 0) async -> (channels: [[Float]], source: ProgressiveAudioSource) {
        let canonical = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let source = ProgressiveAudioSource(outputFormat: canonical, skipSeconds: skipSeconds)
        source.open(fileTypeHint: audioFileTypeHint(forSuffix: "flac"))

        let chunk = 4096
        var offset = 0
        while offset < flac.count {
            let end = min(offset + chunk, flac.count)
            source.parse(flac.subdata(in: offset..<end))
            offset = end
        }
        source.finish()

        var channels: [[Float]] = [[], []]
        for await box in source.buffers {
            for channel in 0..<2 {
                channels[channel] += UnsafeBufferPointer(start: box.buffer.floatChannelData![channel],
                                                         count: Int(box.buffer.frameLength))
            }
        }
        return (channels, source)
    }

    @Test func flacDecodesFullyWhenStreamedInChunks() async throws {
        let (flac, expectedFrames) = try makeFlac()
        #expect(flac.count > 10_000)

        let (channels, source) = await decode(flac)
        let decoded = AVAudioFramePosition(channels[0].count)
        #expect(source.failureMessage == nil)
        // Everything (minus at most a trailing converter block) must decode —
        // the corruption bug yielded well under 10% of the file.
        #expect(decoded > expectedFrames - 8_192)
        // The read-ahead throttle counts on this: every frame the consumer
        // receives was counted at yield time, synchronously with parse().
        #expect(source.yieldedFrames == decoded)
    }

    /// Regression: seeking in an untranscoded track restarted it from the
    /// beginning. The server sends the whole file, so the decoder has to drop
    /// everything before the seek point.
    @Test func skipStartsAtTheExactSeekFrame() async throws {
        let (flac, _) = try makeFlac()
        // 1.25s is frame 55,125. FLAC blocks have an even length, so an odd
        // frame always falls inside a decoded buffer, never on its edge.
        let seekFrame = 55_125
        let full = await decode(flac).channels
        let skipped = await decode(flac, skipSeconds: 1.25).channels

        for channel in 0..<2 {
            #expect(skipped[channel].count == full[channel].count - seekFrame)
            let firstWrongFrame = zip(skipped[channel], full[channel].dropFirst(seekFrame))
                .enumerated().first { $0.element.0 != $0.element.1 }?.offset
            #expect(firstWrongFrame == nil)
        }
    }
}
