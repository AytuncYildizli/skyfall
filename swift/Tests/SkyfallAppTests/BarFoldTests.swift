import AppKit
import SkyfallSession
import SwiftUI
import Testing
@testable import SkyfallApp

/// The bar folding to the orb and back.
@MainActor @Suite struct BarFoldTests {
    private func bar(listening: Bool) -> SkyfallBarView {
        var snapshot = SessionSnapshot()
        snapshot.state = listening ? .listening : .micMuted
        snapshot.speechActive = listening
        return SkyfallBarView(snapshot: snapshot)
    }

    private func update(_ panels: PanelController, listening: Bool) {
        panels.update(
            bar: bar(listening: listening), card: SkyfallCardView(snapshot: SessionSnapshot()),
            pointer: nil, targetPid: 0, hasPointer: false
        )
    }

    @Test func theSurfaceGrowsFromTheOrbToTheWholeBar() {
        func morph(_ progress: Double) -> BarMorph {
            BarMorph(
                progress: progress, bar: bar(listening: true), expanded: true,
                barSize: CGSize(width: 480, height: 56), orbCenter: CGPoint(x: 240, y: 34)
            )
        }
        #expect(morph(0).surface == CGRect(x: 218, y: 12, width: 44, height: 44))
        #expect(morph(0).markCenter == CGPoint(x: 240, y: 34))
        #expect(morph(1).surface == CGRect(x: 0, y: 0, width: 480, height: 56))
        #expect(morph(1).markCenter == CGPoint(x: 31, y: 28))
    }

    @Test func thePanelShrinksOnlyAfterTheBarHasFolded() async throws {
        _ = NSApplication.shared
        let panels = PanelController()
        update(panels, listening: true)
        let unfolded = panels.barPanel.frame
        #expect(unfolded.width > 300)
        update(panels, listening: false)
        #expect(panels.barPanel.frame == unfolded)
        // Other tests can hold the main thread, so wait for it, not for a time.
        let deadline = ContinuousClock.now + .seconds(10)
        while panels.barPanel.frame == unfolded, .now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(panels.barPanel.frame.size == NSSize(width: 44, height: 44))
    }

    @Test func unfoldingAgainWhileFoldingKeepsTheBar() async throws {
        _ = NSApplication.shared
        let panels = PanelController()
        update(panels, listening: true)
        let unfolded = panels.barPanel.frame
        update(panels, listening: false)
        update(panels, listening: true)
        try await Task.sleep(for: PanelController.foldTime + .milliseconds(300))
        #expect(panels.barPanel.frame == unfolded)
    }

    /// Set SKYFALL_FOLD_FRAMES to a folder to look at the steps in between.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SKYFALL_FOLD_FRAMES"] != nil))
    func renderFrames() throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SKYFALL_FOLD_FRAMES"]!)
        let view = bar(listening: true)
        let size = NSHostingView(rootView: view).fittingSize
        let orbCenter = CGPoint(x: size.width / 2, y: size.height - 22)
        let frames = VStack(spacing: 40) {
            ForEach([1, 0.8, 0.6, 0.4, 0.2, 0.05, 0], id: \.self) { progress in
                BarMorph(
                    progress: progress, bar: view, expanded: progress > 0, barSize: size,
                    orbCenter: orbCenter
                )
                .background {
                    FoldingBarShadow.Morph(progress: progress, barSize: size, orbCenter: orbCenter)
                        .padding(-PanelShadow.margin)
                }
            }
        }
        .padding(50).background(Color(white: 0.92)).environment(\.skyfallSnapshotSurface, true)
        let renderer = ImageRenderer(content: frames)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            .write(to: folder.appendingPathComponent("fold.png"))
    }
}
