import AppKit
import SwiftUI
import Testing
@testable import Hydrophone

/// The now-playing "LCD" has to fit the capsule macOS 27 draws around each
/// toolbar item, or the system stretches it past its neighbors and cuts off
/// its contents (#169).
@MainActor
@Suite(.serialized)
struct NowPlayingToolbarTests {
    private static var retainedWindows: [NSWindow] = []

    nonisolated private static var systemDrawsCapsules: Bool {
        if #available(macOS 27.0, *) { true } else { false }
    }

    /// Looks up the system's capsule views by class name. If a later macOS
    /// renames them this fails, which is the cue to re-check the LCD by eye.
    @Test(.enabled(if: systemDrawsCapsules)) func lcdFillsACapsuleTheSameHeightAsItsNeighbors() async throws {
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 1_180, height: 300),
                              styleMask: [.titled, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        Self.retainedWindows.append(window)
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        let host = NSHostingView(rootView: ToolbarFixture().environment(PlayerModel()))
        host.sceneBridgingOptions = [.all]
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        var capsules: [NSRect] = []
        for _ in 0..<250 {
            window.layoutIfNeeded()
            capsules = frames(ofClass: "NSToolbarPlatterView", in: window)
            if capsules.count == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(capsules.count == 2)
        let lcd = try #require(capsules.max { $0.width < $1.width })
        let transport = try #require(capsules.min { $0.width < $1.width })
        #expect(lcd.height == transport.height)
        #expect(lcd.midY == transport.midY)

        let contents = frames(ofClass: "ToolbarItemHostingView", in: window)
        #expect(contents.contains(lcd), "the LCD covers its capsule exactly")
    }

    @Test func artworkClearsTheCapsulesCurve() {
        let lcd = LCDGeometry.systemShaped
        let capsuleRadius = lcd.height / 2
        let artworkTop = (lcd.height - lcd.artworkSize) / 2
        // The farthest point of the artwork's rounded corner from the center
        // of the capsule's end must stay inside the capsule.
        let across = capsuleRadius - (lcd.leadingPadding + lcd.artworkRadius)
        let down = capsuleRadius - (artworkTop + lcd.artworkRadius)
        #expect((across * across + down * down).squareRoot() + lcd.artworkRadius <= capsuleRadius - 2)
        #expect(lcd.progressInset >= capsuleRadius)
    }

    private func frames(ofClass name: String, in window: NSWindow) -> [NSRect] {
        func collect(_ view: NSView) -> [NSRect] {
            let match = String(describing: type(of: view)).hasPrefix(name)
            return (match ? [view.convert(view.bounds, to: nil)] : []) + view.subviews.flatMap(collect)
        }
        return window.contentView?.superview.map(collect) ?? []
    }
}

private struct ToolbarFixture: View {
    var body: some View {
        Color.clear.toolbar {
            ToolbarItem(placement: .navigation) { TransportControls().padding(.horizontal, 8) }
            ToolbarItem(placement: .principal) { NowPlayingDisplay() }
        }
    }
}
