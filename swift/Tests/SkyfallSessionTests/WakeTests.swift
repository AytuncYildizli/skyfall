import Foundation
import Testing
import SkyfallCore
@testable import SkyfallSession

/// Speech in "Hey Skyfall" mode.
@Suite struct WakeTests {
    private func makeHarness(staysAwake: Double = 0) throws -> LiveHarness {
        let url = SkyfallCore.repoRoot().appendingPathComponent("tests/fixtures/skyfall_fixture_tree.txt")
        let harness = LiveHarness(tree: url, elements: try parseTreeFile(url), appName: "Skyfall Fixture")
        harness.enableLive()
        let defaults = try #require(UserDefaults(suiteName: NSTemporaryDirectory() + "skyfall.wake.\(UUID())"))
        harness.driver.voiceSettings = VoiceSettings(defaults: defaults)
        harness.driver.voiceSettings.staysAwakeSeconds = staysAwake
        harness.driver.setVoiceActivation(.wakePhrase)
        return harness
    }

    private func say(_ text: String, to harness: LiveHarness) {
        harness.driver.processDecodedFinal(text, decodeMs: 0, started: 0)
    }

    private func requests(_ harness: LiveHarness) -> [String] {
        harness.collector.all.compactMap { if case let .requestStarted(_, text) = $0 { text } else { nil } }
    }

    private func confirm(_ harness: LiveHarness) async throws {
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
    }

    @Test("Talk in the room starts nothing and shows nothing")
    func ignored() async throws {
        let harness = try makeHarness()
        harness.driver.handleDecodedPartial("Click Search", decodeMs: 0, started: 0)
        say("Click Search.", to: harness)
        try await Task.sleep(for: .milliseconds(100))
        #expect(requests(harness).isEmpty)
        #expect(!harness.collector.all.contains {
            switch $0 {
            case .transcriptPartial, .transcriptFinal: true
            default: false
            }
        })
        #expect(harness.session.snapshot.awaitsPhrase)
    }

    @Test("The phrase and the request in one breath")
    func together() async throws {
        let harness = try makeHarness()
        say("Hey Skyfall, click Search.", to: harness)
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(requests(harness) == ["click Search."])
        say("Click Add One.", to: harness)
        try await Task.sleep(for: .milliseconds(100))
        #expect(requests(harness).count == 1)
    }

    @Test("The phrase, a pause, then the request; the wait ends by itself")
    func apart() async throws {
        let harness = try makeHarness()
        harness.driver.wakeWindowMs = 300
        say("Hey Skyfall.", to: harness)
        #expect(!harness.session.snapshot.awaitsPhrase)
        say("Click Search.", to: harness)
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(requests(harness) == ["Click Search."])

        say("Hey Skyfall.", to: harness)
        try await Task.sleep(for: .milliseconds(450))
        #expect(harness.session.snapshot.awaitsPhrase)
        say("Click Add One.", to: harness)
        try await Task.sleep(for: .milliseconds(100))
        #expect(requests(harness).count == 1)
    }

    @Test("A follow-up needs no phrase while that is on")
    func followUp() async throws {
        let harness = try makeHarness(staysAwake: 10)
        say("Hey Skyfall, click Search.", to: harness)
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        say("Click Add One.", to: harness)
        try await harness.collector.waitUntil { _ in self.requests(harness).count == 2 }
    }

    @Test("Stop and no work without the phrase", arguments: ["Stop.", "No.", "Cancel.", "No, click Search."])
    func ending(word: String) async throws {
        let harness = try makeHarness()
        harness.driver.submitRequest("Click Move to Trash")
        try await confirm(harness)
        say(word, to: harness)
        try await harness.collector.waitUntil { $0.lastResponse() == .cancelled }
        try await Task.sleep(for: .milliseconds(100))
        // "No, click Search" in the room is a no, and no new request.
        #expect(requests(harness).count == 1)
        #expect(!harness.postedAnything())
    }

    @Test("Longer talk over a question is no answer")
    func talkOverQuestion() async throws {
        let harness = try makeHarness()
        harness.driver.submitRequest("Click Move to Trash")
        try await confirm(harness)
        say("No, I think we should leave at eight tomorrow.", to: harness)
        say("Yes, and then we went home.", to: harness)
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.collector.all.lastResponse() == nil)
        say("Hey Skyfall, no, click Search instead.", to: harness)
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(requests(harness).last == "click Search")
    }

    @Test("Without this mode nothing changes")
    func otherModes() async throws {
        let harness = try makeHarness()
        harness.driver.setVoiceActivation(.handsFree)
        say("Click Search.", to: harness)
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(!harness.session.snapshot.awaitsPhrase)
    }
}
