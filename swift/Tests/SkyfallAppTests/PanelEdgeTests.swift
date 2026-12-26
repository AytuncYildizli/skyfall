import AppKit
import SkyfallSession
import SwiftUI
import Testing
@testable import SkyfallApp

/// The panels are exactly as large as their content, so anything drawn outside
/// the rounded shape, such as a shadow, is cut off at the window's edge and
/// stays visible as a faint rectangle. The shadow has a larger panel of its own.
@MainActor
@Suite struct PanelEdgeTests {
    @Test func nothingIsDrawnOutsideTheBar() throws {
        var snapshot = SessionSnapshot()
        snapshot.state = .listening
        #expect(try cornerAlphas(SkyfallBarView(snapshot: snapshot)) == [0, 0, 0, 0])
    }

    @Test func nothingIsDrawnOutsideTheOrb() throws {
        #expect(try cornerAlphas(SkyfallOrbView()) == [0, 0, 0, 0])
    }

    @Test func nothingIsDrawnOutsideTheCard() throws {
        #expect(try cornerAlphas(SkyfallCardView(snapshot: SessionSnapshot())) == [0, 0, 0, 0])
    }

    @Test func theShadowFadesOutBeforeItsPanelEnds() throws {
        let margin = Int(PanelShadow.margin)
        let (alpha, width, height) = try render(
            PanelShadowBackdrop(cornerRadius: 22)
                .frame(width: 300 + PanelShadow.margin * 2, height: 56 + PanelShadow.margin * 2)
        )
        let edge = (0..<width).flatMap { [alpha($0, 0), alpha($0, height - 1)] }
            + (0..<height).flatMap { [alpha(0, $0), alpha(width - 1, $0)] }
        #expect(edge.max() == 0)
        // Nothing under the glass, and something to see right below it.
        #expect(alpha(width / 2, height / 2) == 0)
        #expect(alpha(width / 2, height - margin * 2 + 8) > 30)
    }

    @Test func aScreenshotShowsTheHUD() {
        _ = NSApplication.shared
        let panel = OverlayPanel(content: NSView())
        let shadow = ShadowPanel(behind: panel, content: PanelShadowBackdrop(cornerRadius: 22))
        let field = RequestFieldPanel(content: NSView())
        for window in [panel, shadow, field] as [NSPanel] { #expect(window.sharingType == .readOnly) }
    }

    @Test func theShadowShowsAndMovesWithItsPanel() {
        _ = NSApplication.shared
        let panel = OverlayPanel(content: NSView())
        let shadow = ShadowPanel(
            behind: panel, content: PanelShadowBackdrop(cornerRadius: 22)
        )
        panel.setFrame(NSRect(x: -9000, y: -9000, width: 300, height: 56), display: false)
        shadow.surround(panel.frame)
        #expect(!shadow.isVisible)
        for _ in 0..<2 {
            panel.orderFrontRegardless()
            #expect(shadow.isVisible)
            panel.orderOut(nil)
            #expect(!shadow.isVisible)
        }
        panel.orderFrontRegardless()
        panel.setFrameOrigin(NSPoint(x: -8900, y: -8950))
        #expect(shadow.frame == panel.frame.insetBy(dx: -PanelShadow.margin, dy: -PanelShadow.margin))
        #expect(shadow.ignoresMouseEvents)
        panel.orderOut(nil)
    }

    @Test("A window on a taller second screen is found there")
    func windowOnTheSecondScreen() {
        let first = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        // 100 points above the top of the first screen.
        let window = appKitFrame(CGRect(x: 1500, y: -100, width: 800, height: 600), firstScreen: first)
        #expect(window == CGRect(x: 1500, y: 400, width: 800, height: 600))
        #expect(second.contains(window))
    }

    private func cornerAlphas(_ view: some View) throws -> [UInt8] {
        let (alpha, width, height) = try render(view)
        // The middle is drawn, or empty corners would mean nothing.
        try #require(alpha(width / 2, height / 2) > 0)
        return [alpha(0, 0), alpha(width - 1, 0), alpha(0, height - 1), alpha(width - 1, height - 1)]
    }

    private func render(_ view: some View) throws -> (alpha: (Int, Int) -> UInt8, width: Int, height: Int) {
        let renderer = ImageRenderer(content: view.environment(\.skyfallSnapshotSurface, true))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let drawn = pixels
        return ({ drawn[($1 * width + $0) * 4 + 3] }, width, height)
    }
}
