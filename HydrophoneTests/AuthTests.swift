import Testing
import Foundation
@testable import Hydrophone

/// Auth token + salt behavior. See docs/02-opensubsonic-api.md, docs/08-testing.md.
struct AuthTests {
    @Test func md5TokenMatchesKnownVector() {
        // From the Subsonic API docs example: password "sesame", salt "c19b2d".
        let token = SubsonicClient.md5Hex("sesame" + "c19b2d")
        #expect(token == "26719a1196d2a940705a59634eb18eab")
    }

    @Test func saltIsRandomAndCorrectLength() {
        let saltA = SubsonicClient.randomSalt(length: 12)
        let saltB = SubsonicClient.randomSalt(length: 12)
        #expect(saltA.count == 12)
        #expect(saltB.count == 12)
        #expect(saltA != saltB)
    }
}
