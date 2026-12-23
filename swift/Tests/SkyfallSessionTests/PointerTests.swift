import CoreGraphics
import Foundation
import Testing
import SkyfallCore
@testable import SkyfallSession

@Suite struct PointerTests {
    /// The fixture window with the mouse over one of its buttons.
    private func makeHarness(over label: String?) throws -> LiveHarness {
        let url = SkyfallCore.repoRoot().appendingPathComponent("tests/fixtures/skyfall_fixture_tree.txt")
        let elements = try parseTreeFile(url)
        let harness = LiveHarness(tree: url, elements: elements, appName: "Skyfall Fixture")
        harness.enableLive()
        let under = elements.first { $0.label == label }
        harness.driver.pointerProvider = { CGPoint(x: 5, y: 5) }
        harness.driver.pointedControlProvider = { _ in
            under.map { PointedControl(element: $0, kind: "button", appName: "Skyfall Fixture", pid: 4242) }
        }
        return harness
    }

    private func actions(_ harness: LiveHarness) -> [ProposedAction] {
        harness.collector.all.compactMap { if case let .proposedAction(action) = $0 { action } else { nil } }
    }

    @Test("\u{201C}Click this\u{201D} clicks the control under the mouse")
    func click() async throws {
        let harness = try makeHarness(over: "Add One")
        harness.driver.processDecodedFinal("Click this.", decodeMs: 0, started: 0)
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(actions(harness).first?.label == "Add One")
        #expect(harness.poster.events.filter { $0.hasPrefix("mouseDown") }.count == 1)
    }

    @Test("A risky control under the mouse waits for a yes")
    func risky() async throws {
        let harness = try makeHarness(over: "Move to Trash")
        harness.driver.submitRequest("click here")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        #expect(!harness.driver.confirmPendingRequestByVoice())
        #expect(!harness.postedAnything())
        harness.driver.globalStop()
    }

    @Test("A question is answered at once and clicks nothing")
    func question() async throws {
        let harness = try makeHarness(over: "Search")
        harness.driver.processDecodedFinal("What does this do?", decodeMs: 0, started: 0)
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(actions(harness).first?.text?.contains("Search") == true)
        #expect(!harness.postedAnything())
    }

    @Test("Switched off, or over nothing, the mouse does not matter", arguments: [true, false])
    func unused(switchedOff: Bool) async throws {
        let harness = try makeHarness(over: switchedOff ? "Add One" : nil)
        harness.driver.modelOverride = FakeModel()
        if switchedOff { harness.driver.pointing = PointingSettings(clicks: false) }
        harness.driver.submitRequest("click this", previewOnly: true)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(actions(harness).first?.label != "Add One")
    }

    @Test("The mouse counts where it was at the last word")
    func trail() {
        var trail = PointerTrail()
        #expect(trail.point(atMs: 0) == nil)
        for (at, x) in [(0.0, 1.0), (1000, 1), (2000, 2), (2300, 3)] {
            trail.note(CGPoint(x: x, y: 0), atMs: at)
        }
        #expect(trail.point(atMs: 1900)?.x == 1)
        #expect(trail.point(atMs: 2100)?.x == 2)
        #expect(trail.point(atMs: 9000)?.x == 3)
        // A mouse that rested for long is still known.
        trail.note(CGPoint(x: 4, y: 0), atMs: 20_000)
        #expect(trail.point(atMs: 19_000)?.x == 3)
    }

    @Test("Both kinds are on until switched off")
    func stored() throws {
        let defaults = try #require(UserDefaults(suiteName: NSTemporaryDirectory() + "skyfall.pointing.\(UUID())"))
        #expect(PointingSettings.load(from: defaults) == PointingSettings())
        PointingSettings(clicks: false).save(to: defaults)
        #expect(PointingSettings.load(from: defaults) == PointingSettings(clicks: false))
    }
}
