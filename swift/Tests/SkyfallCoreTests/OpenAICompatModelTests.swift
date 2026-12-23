import XCTest
@testable import SkyfallCore

final class OpenAICompatModelTests: XCTestCase {
    func testPrivateAndLoopbackHosts() {
        XCTAssertTrue(isPrivateOrLoopbackHost("127.0.0.1"))
        XCTAssertTrue(isPrivateOrLoopbackHost("localhost"))
        XCTAssertTrue(isPrivateOrLoopbackHost("::1"))
        XCTAssertTrue(isPrivateOrLoopbackHost("10.0.0.5"))
        XCTAssertTrue(isPrivateOrLoopbackHost("192.168.1.108"))
        XCTAssertTrue(isPrivateOrLoopbackHost("172.16.0.1"))
        XCTAssertTrue(isPrivateOrLoopbackHost("100.88.1.2"))
        XCTAssertTrue(isPrivateOrLoopbackHost("studio.local"))
        XCTAssertTrue(isPrivateOrLoopbackHost("sparky1.tail1234.ts.net"))
        XCTAssertFalse(isPrivateOrLoopbackHost("api.openai.com"))
        XCTAssertFalse(isPrivateOrLoopbackHost("172.32.0.1"))
    }

    func testLocalURLPolicy() throws {
        let local = try localURL(endpoint: "http://127.0.0.1:8891/v1", suffix: "models", allowRemote: false)
        XCTAssertEqual(local.absoluteString, "http://127.0.0.1:8891/v1/models")

        let lan = try localURL(endpoint: "http://192.168.1.108:8812/v1/", suffix: "chat/completions", allowRemote: false)
        XCTAssertEqual(lan.absoluteString, "http://192.168.1.108:8812/v1/chat/completions")

        XCTAssertThrowsError(try localURL(endpoint: "https://api.openai.com/v1", suffix: "models", allowRemote: false))

        let remote = try localURL(endpoint: "https://api.openai.com/v1", suffix: "models", allowRemote: true)
        XCTAssertEqual(remote.absoluteString, "https://api.openai.com/v1/models")

        XCTAssertThrowsError(try localURL(endpoint: "http://user:pass@127.0.0.1:8891/v1", suffix: "models", allowRemote: true))
    }

    func testStripThinkingAndFences() {
        let raw = "<think>reasoning here</think>\n```json\n{\"id\":\"b\",\"confidence\":0.97}\n```"
        XCTAssertEqual(OpenAICompatParser.stripThinking(raw), "{\"id\":\"b\",\"confidence\":0.97}")
    }

    func testParseDecision() {
        let ids = ["a", "b", "c"]
        let hit = OpenAICompatParser.parseDecision(raw: "{\"id\":\"b\",\"confidence\":0.98}", validIDs: ids)
        XCTAssertEqual(hit.candidatePosition, 1)
        XCTAssertEqual(hit.confidence, 0.98, accuracy: 0.001)

        let none = OpenAICompatParser.parseDecision(raw: "{\"id\":\"none\",\"confidence\":0.91}", validIDs: ids)
        XCTAssertNil(none.candidatePosition)
        XCTAssertEqual(none.confidence, 0.91, accuracy: 0.001)

        let plain = OpenAICompatParser.parseDecision(raw: "c", validIDs: ids)
        XCTAssertEqual(plain.candidatePosition, 2)
    }

    func testParseRoute() {
        let r = OpenAICompatParser.parseRoute(raw: "{\"route\":\"press\",\"confidence\":0.96}")
        XCTAssertEqual(r.route, .press)
        XCTAssertEqual(r.confidence, 0.96, accuracy: 0.001)
    }

    func testParseVerifyAndJudge() {
        let v = OpenAICompatParser.parseVerify(raw: "{\"answer\":\"yes\",\"confidence\":0.92}")
        XCTAssertTrue(v.isYes)
        XCTAssertEqual(v.pYes, 0.92, accuracy: 0.001)

        let probs = OpenAICompatParser.parseJudge(raw: "{\"answer\":\"B\",\"confidence\":0.90}", answers: ["A", "B", "C"])
        XCTAssertEqual(probs.count, 3)
        XCTAssertEqual(probs[1], 0.90, accuracy: 0.001)
        XCTAssertEqual(probs.reduce(0, +), 1.0, accuracy: 0.001)
    }

    func testSplitGemmaTurns() {
        let prompt = "<|turn>system\nReply with one line: press <keys>.\n<turn|>\n"
        let split = OpenAICompatParser.splitGemmaTurns(prompt)
        XCTAssertNil(split.system)
        XCTAssertEqual(split.user, "Reply with one line: press <keys>.")
    }
    func testThinkingIsDisabledByDefault() {
        XCTAssertTrue(OpenAICompatConfig().disableThinking)
    }
}
