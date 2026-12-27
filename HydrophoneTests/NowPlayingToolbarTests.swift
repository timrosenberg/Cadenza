import AppKit
import SwiftUI
import Testing
@testable import Hydrophone

/// The now-playing "LCD" draws its own rounded rectangle. macOS 27 must not put
/// it in a glass capsule, which would cut off its corners and artwork (#169).
@MainActor
@Suite(.serialized)
struct NowPlayingToolbarTests {
    private static var retainedWindows: [NSWindow] = []

    nonisolated private static var systemDrawsCapsules: Bool {
        if #available(macOS 27.0, *) { true } else { false }
    }

    /// Looks up the system's toolbar views by class name. If a later macOS
    /// renames them this fails, which is the cue to re-check the LCD by eye.
    @Test(.enabled(if: systemDrawsCapsules)) func lcdHasNoSystemCapsuleAndLinesUpWithItsNeighbors() async throws {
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

        var items: [NSRect] = []
        for _ in 0..<250 {
            window.layoutIfNeeded()
            items = frames(ofClass: "ToolbarItemHostingView", in: window)
            if items.count == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(items.count == 2)
        let lcd = try #require(items.max { $0.width < $1.width })

        let capsules = frames(ofClass: "NSToolbarPlatterView", in: window)
        #expect(capsules.count == 1, "only the transport controls get a capsule")
        let transport = try #require(capsules.first)
        #expect(!transport.intersects(lcd))
        #expect(lcd.height == transport.height)
        #expect(lcd.midY == transport.midY)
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
            NowPlayingToolbarItem()
        }
    }
}
