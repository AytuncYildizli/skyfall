import AppKit
import Testing
@testable import SkyfallApp

/// The floating HUD keeps the spot the user dragged it to, and stays on screen.
@MainActor
@Suite struct HUDPositionTests {
    let suite = "yondu.hud.tests." + UUID().uuidString

    func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: suite))
    }

    @Test func aDraggedOffsetIsSavedAndLoadedBack() throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(PanelController.loadOffset(from: defaults) == nil)
        PanelController.saveOffset(NSPoint(x: -200, y: 204), to: defaults)
        #expect(PanelController.loadOffset(from: defaults) == NSPoint(x: -200, y: 204))
    }

    @Test func aBrokenSavedOffsetFallsBackToTheDefaultSpot() throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Double.nan, forKey: PanelController.offsetXKey)
        defaults.set(12.0, forKey: PanelController.offsetYKey)
        #expect(PanelController.loadOffset(from: defaults) == nil)
        defaults.set("left", forKey: PanelController.offsetXKey)
        #expect(PanelController.loadOffset(from: defaults) == nil)
    }

    @Test func anOffsetDraggedPastAnEdgeIsClampedBackOnScreen() {
        let visible = NSRect(x: 0, y: 0, width: 2560, height: 1410)
        let orb = NSSize(width: 44, height: 44)
        for proposed in [
            NSPoint(x: -500, y: 700), NSPoint(x: 4000, y: 700),
            NSPoint(x: 1200, y: -300), NSPoint(x: 1200, y: 3000),
        ] {
            let origin = PanelController.clampedBarOrigin(
                barSize: orb, cardSize: .zero, cardVisible: false,
                proposedBarOrigin: proposed, visible: visible
            )
            #expect(visible.contains(NSRect(origin: origin, size: orb)))
        }
    }

    @Test func anOffsetInsideTheScreenIsKept() {
        let visible = NSRect(x: 0, y: 0, width: 2560, height: 1410)
        let proposed = NSPoint(x: 1058, y: 218)
        let origin = PanelController.clampedBarOrigin(
            barSize: NSSize(width: 44, height: 44), cardSize: .zero, cardVisible: false,
            proposedBarOrigin: proposed, visible: visible
        )
        #expect(origin == proposed)
    }

    @Test func theHUDIconIsTheBundledYonduIcon() throws {
        let image = try #require(YonduHUDIcon.image)
        let pixels = try #require(image.representations.map(\.pixelsWide).max())
        // Sharp at 44 pt on a 2x display needs at least 88 px.
        #expect(pixels >= 256)
    }
}
