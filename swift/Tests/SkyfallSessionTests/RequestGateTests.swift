import Foundation
import Testing
import SkyfallCore
@testable import SkyfallSession

@Suite struct RequestGateTests {
    @Test("A hum or a thank you is no request", arguments: [
        "Mhm.", "Ah.", "Oh, thank you.", "Thanks.", "Teşekkürler.", "Teşekkür ederim.", "Sağ ol.",
    ])
    func hums(text: String) {
        #expect(RequestGate.isFiller(text))
    }

    @Test("What follows a thank you is still the request")
    func thanksBeforeARequest() {
        #expect(!RequestGate.isFiller("Thank you, open Safari."))
        #expect(RequestGate.stripPreamble("Teşekkürler, Safari aç") == "Safari aç")
    }

    @Test("Turkish yes and no answer a question")
    func turkishAnswers() {
        for yes in ["Evet.", "Tamam", "evet evet"] {
            #expect(RequestGate.isAnswer(yes) && !RequestGate.isNegative(yes), "\(yes)")
        }
        #expect(RequestGate.isAnswer("Hayır.") && RequestGate.isNegative("Hayır."))
        #expect(!RequestGate.isAnswer("evet Safari aç"))
    }

    @Test("Hayır at a confirmation cancels it")
    func turkishNo() async throws {
        let url = SkyfallCore.repoRoot().appendingPathComponent("tests/fixtures/skyfall_fixture_tree.txt")
        let harness = LiveHarness(tree: url, elements: try parseTreeFile(url), appName: "Skyfall Fixture")
        harness.enableLive()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil { $0.contains { if case .confirmRequest = $0 { true } else { false } } }
        harness.driver.processDecodedFinal("Hayır.", decodeMs: 0, started: 0)
        try await harness.collector.waitUntil { $0.lastResponse() == .cancelled }
        #expect(!harness.postedAnything())
    }
}
