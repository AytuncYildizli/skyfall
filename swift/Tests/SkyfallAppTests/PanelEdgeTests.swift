import CoreGraphics
import SkyfallSession
import SwiftUI
import Testing
@testable import SkyfallApp

/// The panels are exactly as large as their content, so anything drawn outside
/// the rounded shape, such as a shadow, is cut off at the window's edge and
/// stays visible as a faint rectangle.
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

    @Test func nothingIsDrawnOutsideTheRequestField() throws {
        #expect(try cornerAlphas(FieldBackdrop().frame(width: 400, height: 48)) == [0, 0, 0, 0])
    }

    private func cornerAlphas(_ view: some View) throws -> [UInt8] {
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
        // The middle is drawn, or empty corners would mean nothing.
        try #require(pixels[(height / 2 * width + width / 2) * 4 + 3] > 0)
        return [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)].map { x, y in
            pixels[(y * width + x) * 4 + 3]
        }
    }
}
