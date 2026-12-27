import Testing
import Foundation
import AudioToolbox
@testable import Hydrophone

/// Transcoding-preference resolution and decoder file-type hints.
/// See docs/03-playback-engine.md, docs/08-testing.md.
struct PlaybackConfigTests {
    private func defaults() -> UserDefaults {
        let store = UserDefaults(suiteName: "PlaybackConfigTests-\(UUID().uuidString)")!
        return store
    }

    @Test func transcodeDisabledYieldsNoParams() {
        let store = defaults()
        store.set(false, forKey: "transcodeEnabled")
        let prefs = TranscodePrefs.current(store)
        #expect(prefs.format == nil)
        #expect(prefs.maxBitRate == nil)
    }

    @Test func transcodeEnabledUsesConfiguredValues() {
        let store = defaults()
        store.set(true, forKey: "transcodeEnabled")
        // Nothing chosen yet: fall back to a format every server can produce.
        let fallback = TranscodePrefs.current(store)
        #expect(fallback.format == "mp3")
        #expect(fallback.maxBitRate == 320)

        store.set("opus", forKey: "transcodeFormat")
        store.set(192, forKey: "transcodeMaxBitRate")
        let prefs = TranscodePrefs.current(store)
        #expect(prefs.format == "opus")
        #expect(prefs.maxBitRate == 192)
    }

    @Test func fileTypeHintMapsKnownSuffixes() {
        #expect(audioFileTypeHint(forSuffix: "mp3") == kAudioFileMP3Type)
        #expect(audioFileTypeHint(forSuffix: "flac") == kAudioFileFLACType)
        #expect(audioFileTypeHint(forSuffix: "weird") == 0)
        #expect(audioFileTypeHint(forSuffix: nil) == 0)
    }
}
