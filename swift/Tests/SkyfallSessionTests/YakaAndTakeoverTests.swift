import CoreGraphics
import Foundation
import Testing
import SkyfallCore
@testable import SkyfallSession

@Suite struct CloudLanguageDerivationTests {
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: NSTemporaryDirectory() + "yondu.cloudlang.\(UUID().uuidString)")!
    }

    @Test("Cloud STT auto follows the speech language: tr-TR sends tr")
    func autoFollowsSpeechLanguage() {
        let settings = VoiceSettings(defaults: makeDefaults())
        settings.speechLanguage = "tr-TR"
        #expect(settings.cloudLanguage == "auto")
        #expect(settings.cloudRequestLanguage == "tr")
        settings.speechLanguage = "en-US"
        #expect(settings.cloudRequestLanguage == "en")
    }

    @Test("An explicit Cloud STT language wins over the speech language")
    func explicitOverride() {
        let settings = VoiceSettings(defaults: makeDefaults())
        settings.speechLanguage = "tr-TR"
        settings.cloudLanguage = "en"
        #expect(settings.cloudRequestLanguage == "en")
        settings.cloudLanguage = "tr"
        settings.speechLanguage = "en-US"
        #expect(settings.cloudRequestLanguage == "tr")
    }
}

@Suite struct TakeoverAnchorTests {
    private func makeFixtureHarness() throws -> LiveHarness {
        let url = SkyfallCore.repoRoot().appendingPathComponent("tests/fixtures/skyfall_fixture_tree.txt")
        return LiveHarness(tree: url, elements: try parseTreeFile(url), appName: "Skyfall Fixture", model: nil)
    }

    @Test("A lone cursor update far from where the cursor was does not say you took over")
    func loneCursorUpdateIsNoTakeover() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive(strict: true)
        harness.autoAck = false
        harness.driver.settleTimeoutMs = 1_500
        // Before this request the cursor was seen somewhere else.
        harness.tap.firePhysical(type: .mouseMoved, location: CGPoint(x: 1256, y: 1357))
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { _ in
            harness.poster.events.contains { $0.hasPrefix("mouseDown") }
        }
        // One mouseMoved reported at another place, as when an app comes to
        // the front, without the person moving anything.
        harness.tap.firePhysical(type: .mouseMoved, location: CGPoint(x: 207, y: 174))
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(!harness.session.snapshot.paused)
        // Small drift around that place still does not pause.
        harness.tap.firePhysical(type: .mouseMoved, location: CGPoint(x: 210, y: 176))
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!harness.session.snapshot.paused)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(!harness.session.snapshot.paused)
    }

    @Test("Real movement after that still pauses with you took over")
    func realMovementStillPauses() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive(strict: true)
        harness.autoAck = false
        harness.driver.settleTimeoutMs = 1_500
        harness.tap.firePhysical(type: .mouseMoved, location: CGPoint(x: 1256, y: 1357))
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { _ in
            harness.poster.events.contains { $0.hasPrefix("mouseDown") }
        }
        harness.tap.firePhysical(type: .mouseMoved, location: CGPoint(x: 207, y: 174))
        harness.tap.firePhysical(type: .mouseMoved, location: CGPoint(x: 300, y: 250))
        try await harness.collector.waitUntil { events in
            events.contains { if case .livePaused = $0 { true } else { false } }
        }
        #expect(harness.session.snapshot.paused)
        #expect(harness.session.snapshot.statusText == "Paused — you took over")
    }

    @Test("A click or a key during the plan still pauses at once")
    func clickStillPauses() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive(strict: true)
        harness.autoAck = false
        harness.driver.settleTimeoutMs = 1_500
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { _ in
            harness.poster.events.contains { $0.hasPrefix("mouseDown") }
        }
        harness.tap.firePhysical(type: .leftMouseDown, location: CGPoint(x: 50, y: 50))
        try await harness.collector.waitUntil { events in
            events.contains { if case .livePaused = $0 { true } else { false } }
        }
        #expect(harness.session.snapshot.statusText == "Paused — you took over")
    }

    @Test("The arrow whistle keeps the microphone shut for its length plus a short tail")
    func ownSoundSuppression() async throws {
        let harness = try makeFixtureHarness()
        #expect(!harness.driver.isIgnoringOwnSound)
        harness.driver.ignoreOwnSound(forSeconds: 0.46)
        #expect(harness.driver.isIgnoringOwnSound)
        try await Task.sleep(nanoseconds: 800_000_000)
        #expect(!harness.driver.isIgnoringOwnSound)
    }
}
