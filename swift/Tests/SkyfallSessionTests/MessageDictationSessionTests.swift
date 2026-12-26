import AppKit
import Foundation
import Testing
import SkyfallCore
@testable import SkyfallSession

@Suite struct MessageDictationSessionTests {
    private func harness() throws -> LiveHarness {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("skyfall-chat-\(UUID().uuidString).txt")
        try "AXTextArea|Compose message|100|600|400|30".write(to: url, atomically: true, encoding: .utf8)
        let harness = LiveHarness(tree: url, elements: try parseTreeFile(url), appName: "WhatsApp", model: FakeModel())
        harness.driver.screenFollowUpProvider = { _, _ in .complete }
        return harness
    }

    private func started(_ harness: LiveHarness) -> [String] {
        harness.collector.all.compactMap { if case let .requestStarted(_, text) = $0 { text } else { nil } }
    }

    @Test("After a chat is opened for a message, the spoken message is typed")
    func dictatesMessage() async throws {
        let harness = try harness()
        harness.enableLive()
        harness.driver.voiceSettings.activation = .handsFree
        // Without a chat waiting, plain speech is room speech.
        harness.driver.routeFinal("inanıyorum 500e taşıyacağıma")
        // A plain sentence is held for the join window before it is dropped.
        try await Task.sleep(nanoseconds: 4_000_000_000)
        #expect(started(harness).isEmpty)

        harness.driver.armMessageDictationForTest()
        harness.driver.routeFinal("inanıyorum 500e taşıyacağıma.")
        try await harness.collector.waitUntil { events in
            events.contains { if case .requestStarted = $0 { true } else { false } }
        }
        #expect(started(harness) == ["type inanıyorum 500e taşıyacağıma"])
    }

    @Test("A send command after the chat is opened is not typed as the message")
    func sendStaysCommand() throws {
        let harness = try harness()
        harness.driver.armMessageDictationForTest()
        #expect(harness.driver.messageDictationRequest("gönder") == nil)
        harness.driver.armMessageDictationForTest()
        #expect(harness.driver.messageDictationRequest("where are you") == "type where are you")
    }
}
