import Network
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

    func testRequestsTurnThinkingOffAndLeaveRoomForTheAnswer() throws {
        let server = try ChatServer(rejects: nil)
        let answer = try treeTextAnswer("Screen:\nTuring testi", question: "bu sayfa ne hakkında", model: server.model(), mayPass: false)
        XCTAssertEqual(answer?.text, "tamam")
        let sent = try XCTUnwrap(server.requests.first)
        XCTAssertEqual((sent["thinking"] as? [String: String]), ["type": "disabled"])
        XCTAssertEqual((sent["chat_template_kwargs"] as? [String: Bool]), ["enable_thinking": false])
        // 40 Turkish words are up to 160 tokens.
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(sent["max_tokens"] as? Int), 256)
    }

    func testAServerThatKnowsNoThinkingSwitchIsAskedWithoutIt() throws {
        let server = try ChatServer(rejects: "thinking")
        let model = server.model()
        XCTAssertEqual(try model.generate("Merhaba", maxTokens: 32), "tamam")
        XCTAssertEqual(try model.generate("Merhaba", maxTokens: 32), "tamam")
        XCTAssertEqual(server.requests.map { $0["thinking"] != nil }, [true, false, false])
        XCTAssertNil(server.requests.last?["chat_template_kwargs"])
    }

    func testParseRouteAndDecideSingleCall() {
        let ids = ["a", "b", "c"]
        let clickHit = OpenAICompatParser.parseRouteAndDecide(
            raw: "<think>pick address bar</think>\n```json\n{\"route\":\"click\",\"confidence\":0.96,\"id\":\"b\",\"element_confidence\":0.94}\n```",
            validIDs: ids
        )
        XCTAssertEqual(clickHit.route, .click)
        XCTAssertEqual(clickHit.routeConfidence, 0.96, accuracy: 0.001)
        XCTAssertEqual(clickHit.candidatePosition, 1)
        XCTAssertEqual(clickHit.elementConfidence, 0.94, accuracy: 0.001)

        let clickNone = OpenAICompatParser.parseRouteAndDecide(
            raw: "{\"route\":\"click\",\"confidence\":0.91,\"id\":\"none\"}",
            validIDs: ids
        )
        XCTAssertEqual(clickNone.route, .click)
        XCTAssertNil(clickNone.candidatePosition)
        XCTAssertEqual(clickNone.elementConfidence, 0.91, accuracy: 0.001)

        let nonClick = OpenAICompatParser.parseRouteAndDecide(
            raw: "{\"route\":\"scroll\",\"confidence\":0.98}",
            validIDs: ids
        )
        XCTAssertEqual(nonClick.route, .scroll)
        XCTAssertEqual(nonClick.routeConfidence, 0.98, accuracy: 0.001)
        XCTAssertNil(nonClick.candidatePosition)
    }

    func testPresetsAndKeychainResolution() {
        XCTAssertEqual(APIKeyStore.service, "com.aytunc.yondu.api-key")

        XCTAssertEqual(
            OpenAICompatPreset.matching(apiBase: "http://127.0.0.1:8891/v1", model: ""),
            .sparkDeepSeek
        )
        XCTAssertEqual(
            OpenAICompatPreset.matching(apiBase: "https://api.openai.com/v1/", model: "gpt-4.1-nano"),
            .openAINano
        )
        XCTAssertEqual(
            OpenAICompatPreset.matching(apiBase: "https://api.x.ai/v1", model: "grok-4-fast"),
            .xAIGrokFast
        )
        XCTAssertEqual(
            OpenAICompatPreset.matching(apiBase: "https://example.invalid/v1", model: "custom-1"),
            .custom
        )
        XCTAssertFalse(OpenAICompatPreset.sparkDeepSeek.allowRemote)
        XCTAssertTrue(OpenAICompatPreset.openAINano.allowRemote)
        XCTAssertTrue(OpenAICompatPreset.xAIGrokFast.allowRemote)

        // Keychain fallback when env and explicit arg are absent.
        let fromKeychain = OpenAICompatConfig.resolved(
            environment: [:],
            keychainReader: { "sk-from-keychain" }
        )
        XCTAssertEqual(fromKeychain.apiKey, "sk-from-keychain")

        // SKYFALL_API_KEY env overrides Keychain.
        let fromEnv = OpenAICompatConfig.resolved(
            environment: ["SKYFALL_API_KEY": "sk-from-env"],
            keychainReader: { "sk-from-keychain" }
        )
        XCTAssertEqual(fromEnv.apiKey, "sk-from-env")

        // Explicit argument overrides both.
        let fromExplicit = OpenAICompatConfig.resolved(
            apiKey: "sk-explicit",
            environment: ["SKYFALL_API_KEY": "sk-from-env"],
            keychainReader: { "sk-from-keychain" }
        )
        XCTAssertEqual(fromExplicit.apiKey, "sk-explicit")
    }

    func testTurkishInstantCommands() {
        XCTAssertEqual(parseRequest("aşağı kaydır"), .single(.scroll(.down, amount: 1)))
        XCTAssertEqual(parseRequest("asagi kaydir"), .single(.scroll(.down, amount: 1)))
        XCTAssertEqual(parseRequest("AŞAĞI KAYDIR"), .single(.scroll(.down, amount: 1)))
        XCTAssertEqual(parseRequest("yukarı kaydır"), .single(.scroll(.up, amount: 1)))
        XCTAssertEqual(parseRequest("yukari kaydir"), .single(.scroll(.up, amount: 1)))
        XCTAssertEqual(parseRequest("sekmeyi kapat"), .single(.closeTab))
        XCTAssertEqual(parseRequest("yeni sekme"), .single(.newTab))
        XCTAssertEqual(parseRequest("yeni sekme aç"), .single(.newTab))
        XCTAssertEqual(parseRequest("geri git"), .single(.back))
        XCTAssertEqual(parseRequest("ileri git"), .single(.forward))
        XCTAssertEqual(parseRequest("İleri git"), .single(.forward))
        XCTAssertEqual(parseRequest("yenile"), .single(.reload))
        XCTAssertEqual(parseRequest("Safari aç"), .openList(names: ["safari"]))
        XCTAssertEqual(parseRequest("calculator ac"), .openList(names: ["calculator"]))
        XCTAssertEqual(parseRequest("dur"), .single(.sessionControl(verb: "stop")))
        XCTAssertEqual(parseRequest("iptal"), .single(.sessionControl(verb: "cancel")))
        XCTAssertEqual(parseRequest("geri"), .single(.back))
        XCTAssertEqual(parseRequest("ileri"), .single(.forward))
        XCTAssertEqual(parseRequest("Safari kapat"), .single(.quitApp(name: "safari")))
        XCTAssertEqual(parseRequest("pencereyi kapat"), .single(.closeWindow))
        XCTAssertEqual(normalizePhrase("Save tıkla"), "save")
        XCTAssertEqual(normalizePhrase("Gönder tikla"), "gönder")
    }
}

/// A chat server on this Mac that keeps what it is sent and always says "tamam",
/// or returns 400 while a request has the key it `rejects`.
private final class ChatServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "chat-server")
    private let rejected: String?
    private var received: [[String: Any]] = []

    var requests: [[String: Any]] { queue.sync { received } }

    init(rejects key: String?) throws {
        rejected = key
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [unowned self] connection in
            connection.start(queue: queue)
            read(connection, Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw SkyfallError("the test server did not start") }
    }

    deinit { listener.cancel() }

    func model() -> OpenAICompatModel {
        OpenAICompatModel(config: OpenAICompatConfig(apiBase: "http://127.0.0.1:\(listener.port!.rawValue)/v1", model: "test"))
    }

    private func read(_ connection: NWConnection, _ sofar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isDone, error in
            guard let self, let data, error == nil else { return connection.cancel() }
            let all = sofar + data
            guard let head = all.range(of: Data("\r\n\r\n".utf8)) else { return isDone ? connection.cancel() : read(connection, all) }
            let headers = String(decoding: all[..<head.lowerBound], as: UTF8.self).lowercased()
            let length = headers.components(separatedBy: "content-length: ").dropFirst().first.map { Int($0.prefix { $0.isNumber }) ?? 0 } ?? 0
            let body = all[head.upperBound...]
            guard body.count >= length else { return read(connection, all) }
            reply(to: try? JSONSerialization.jsonObject(with: body) as? [String: Any], on: connection)
        }
    }

    private func reply(to request: [String: Any]?, on connection: NWConnection) {
        if let request { received.append(request) }
        let refused = rejected.map { request?[$0] != nil } ?? false
        let body = request == nil ? #"{"data":[{"id":"test"}]}"# : #"{"choices":[{"message":{"content":"tamam"}}]}"#
        let head = "HTTP/1.1 \(refused ? "400 Bad Request" : "200 OK")\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
