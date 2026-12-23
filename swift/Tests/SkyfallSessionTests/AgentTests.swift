import Foundation
import Testing
import SkyfallCore
@testable import SkyfallSession

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [[String: Any]] = []

    func add(_ data: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        lock.lock()
        defer { lock.unlock() }
        all.append(message)
    }

    var messages: [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return all
    }

    /// The tool answer to request `id`.
    func answer(_ id: Int) async throws -> (text: String, isError: Bool) {
        for _ in 0..<500 {
            if let result = messages.first(where: { $0["id"] as? Int == id })?["result"] as? [String: Any],
                let content = result["content"] as? [[String: Any]], let text = content.first?["text"] as? String {
                return (text, result["isError"] as? Bool ?? false)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw SkyfallError("no answer to \(id)")
    }
}

/// Short: a socket's path has a limit of about 100 characters.
private func socketURL() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sf-\(UUID().uuidString.prefix(8)).sock")
}

private func makeRelay(_ url: URL) -> (AgentRelay, Lines) {
    let lines = Lines()
    let relay = AgentRelay(url: url) { lines.add($0) }
    relay.receive(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-03-26","clientInfo":{"name":"test-agent"}}}"#)
    return (relay, lines)
}

private func call(_ id: Int, _ tool: String, _ arguments: String = "{}") -> String {
    #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#
}

@Suite struct AgentRelayTests {
    @Test("The handshake keeps a version both sides know")
    func handshake() {
        let (relay, lines) = makeRelay(socketURL())
        relay.receive(#"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        relay.receive(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        relay.receive(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#)
        let versions = lines.messages.compactMap { ($0["result"] as? [String: Any])?["protocolVersion"] as? String }
        #expect(versions == ["2025-03-26", AgentRelay.versions[0]])
        #expect(lines.messages.count == 3)
        #expect(lines.messages[1]["id"] as? String == "a")
    }

    @Test("There is a tool to read, one to act and one to stop, and none to approve")
    func tools() {
        #expect(AgentRelay.tools.compactMap { $0["name"] as? String } == ["look", "act", "stop"])
    }

    @Test("Bad messages get an error and nothing breaks", arguments: [
        ("{", -32700), ("[]", -32600), ("{\"id\":1}", -32600),
        (#"{"jsonrpc":"2.0","id":1,"method":"resources/list"}"#, -32601),
        (call(1, "approve"), -32602), (call(1, "act"), -32602), (call(1, "act", #"{"task":"  "}"#), -32602),
    ])
    func errors(line: String, code: Int) {
        let (relay, lines) = makeRelay(socketURL())
        relay.receive(line)
        #expect((lines.messages.last?["error"] as? [String: Any])?["code"] as? Int == code)
    }

    @Test("Without the app the agent hears what to do")
    func noApp() async throws {
        let (relay, lines) = makeRelay(socketURL())
        relay.receive(call(1, "look"))
        let answer = try await lines.answer(1)
        #expect(answer.isError)
        #expect(answer.text.contains("Settings"))
    }

    @Test("A name to show is short and has nothing hidden in it")
    func names() {
        #expect(AgentCall.shownName(" Claude Code ") == "Claude Code")
        #expect(AgentCall.shownName("a\u{202E}b\nc") == "abc")
        #expect(AgentCall.shownName("") == "A coding agent")
        #expect(AgentCall.shownName(String(repeating: "x", count: 99)).count == 32)
    }
}

@Suite struct AgentTaskTests {
    /// Relay, socket and session together, over the fixture window.
    private final class Setup {
        let harness: LiveHarness
        let server: AgentServer
        let relay: AgentRelay
        let lines: Lines

        init(_ settings: AgentSettings = AgentSettings(isOn: true), policy: ActingPolicy = .always) throws {
            let url = SkyfallCore.repoRoot().appendingPathComponent("tests/fixtures/skyfall_fixture_tree.txt")
            let harness = LiveHarness(tree: url, elements: try parseTreeFile(url), appName: "Skyfall Fixture")
            harness.session.setActingPolicy(policy)
            self.harness = harness
            let socket = socketURL()
            let driver = harness.driver
            server = AgentServer(url: socket) { await driver.answer($0, settings: settings) }
            try #require(server.start())
            (relay, lines) = makeRelay(socket)
        }

        deinit { server.stop() }

        func act(_ id: Int, _ task: String) { relay.receive(call(id, "act", "{\"task\":\"\(task)\"}")) }

        func wait(for what: @escaping (SessionEvent) -> Bool) async throws {
            try await harness.collector.waitUntil { $0.contains(where: what) }
        }

        /// The person clicks Allow or Confirm.
        func click() {
            harness.driver.reportConfirmingClick(TapEvent(type: .leftMouseDown))
        }
    }

    private static func isPermission(_ event: SessionEvent) -> Bool {
        if case .permissionRequest = event { true } else { false }
    }

    private static func isConfirm(_ event: SessionEvent) -> Bool {
        if case .confirmRequest = event { true } else { false }
    }

    @Test("Off means no answer at all")
    func off() async throws {
        let setup = try Setup(AgentSettings())
        setup.relay.receive(call(1, "look"))
        #expect(try await setup.lines.answer(1).isError)
        setup.act(2, "click Search")
        #expect(try await setup.lines.answer(2).isError)
        #expect(!setup.harness.postedAnything())
    }

    @Test("An app the person blocked is blocked for agents, whatever else is allowed")
    func blockedApp() async throws {
        let setup = try Setup(AgentSettings(isOn: true, asksForEachApp: false), policy: .neverAsk)
        setup.harness.driver.liveSettings.blockApp(bundleId: "test.fixture", name: "Skyfall Fixture")
        setup.act(1, "click Search")
        let answer = try await setup.lines.answer(1)
        #expect(answer.isError)
        #expect(answer.text.contains("never act in Skyfall Fixture"))
        #expect(!setup.harness.postedAnything())
        #expect(!setup.harness.collector.all.contains(where: Self.isPermission))
    }

    @Test("Look lists the controls")
    func look() async throws {
        let setup = try Setup()
        setup.relay.receive(call(1, "look"))
        let answer = try await setup.lines.answer(1)
        #expect(!answer.isError)
        #expect(answer.text.contains("- button \u{201C}Move to Trash\u{201D}"))
    }

    @Test("Reading only means reading only")
    func lookOnly() async throws {
        let setup = try Setup(AgentSettings(isOn: true, access: .look))
        setup.act(1, "click Search")
        #expect(try await setup.lines.answer(1).isError)
        #expect(!setup.harness.postedAnything())
    }

    @Test("The app is asked for even when the person allows all apps, and a spoken yes does not count")
    func asksForTheApp() async throws {
        let setup = try Setup()
        setup.act(1, "click Search")
        try await setup.wait(for: Self.isPermission)
        setup.harness.driver.processDecodedFinal("Yes.", decodeMs: 0, started: 0)
        #expect(!setup.harness.driver.answerPermission(.once))
        try await Task.sleep(for: .milliseconds(100))
        #expect(!setup.harness.postedAnything())
        #expect(setup.harness.session.snapshot.requestedBy == "test-agent")

        setup.click()
        #expect(setup.harness.driver.answerPermission(.once))
        let answer = try await setup.lines.answer(1)
        #expect(!answer.isError)
        #expect(answer.text.contains("Search"))
        #expect(setup.harness.log.entries().last?.request == "test-agent: click Search")
    }

    @Test("A risky step is confirmed even when Skyfall never asks its owner")
    func risky() async throws {
        let setup = try Setup(AgentSettings(isOn: true, asksForEachApp: false), policy: .neverAsk)
        setup.act(1, "click Move to Trash")
        try await setup.wait(for: Self.isConfirm)
        setup.harness.driver.processDecodedFinal("Yes, do it.", decodeMs: 0, started: 0)
        #expect(!setup.harness.driver.confirmPendingRequestByVoice())
        #expect(!setup.harness.driver.confirmPendingRequest())
        #expect(!setup.harness.postedAnything())
        setup.harness.driver.globalStop()
        #expect(try await setup.lines.answer(1).isError)
    }

    @Test("The owner's own request is not made stricter")
    func ownRequest() async throws {
        let setup = try Setup(policy: .neverAsk)
        setup.harness.driver.submitRequest("click Move to Trash")
        try await setup.harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(setup.harness.postedAnything())
        #expect(setup.harness.session.snapshot.requestedBy == nil)
    }

    @Test("Another request does not start over a running one")
    func busy() async throws {
        let setup = try Setup()
        setup.act(1, "click Search")
        try await setup.wait(for: Self.isPermission)
        setup.act(2, "click Add One")
        #expect(try await setup.lines.answer(2).text.contains("busy"))
        setup.relay.receive(call(3, "stop"))
        #expect(try await setup.lines.answer(3).text == "Stopped.")
        #expect(try await setup.lines.answer(1).isError)
    }

    @Test("Hanging up, a cancellation and switching agents off end the task", arguments: 0..<3)
    func endings(way: Int) async throws {
        let setup = try Setup()
        setup.act(1, "click Search")
        try await setup.wait(for: Self.isPermission)
        switch way {
        case 0: setup.relay.stopAll()
        case 1: setup.relay.receive(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#)
        default: setup.server.stop()
        }
        try await setup.harness.collector.waitUntil { $0.lastResponse() == .cancelled }
        #expect(!setup.harness.postedAnything())
    }

    @Test("An agent cannot stop the owner's own request")
    func stopIsForAgents() async throws {
        let setup = try Setup()
        setup.harness.driver.submitRequest("click Move to Trash")
        try await setup.wait(for: Self.isConfirm)
        setup.relay.receive(call(1, "stop"))
        #expect(try await setup.lines.answer(1).text != "Stopped.")
        #expect(setup.harness.collector.all.lastResponse() == nil)
        setup.harness.driver.globalStop()
    }

    @Test("A terminal is off limits, however it is reached", arguments: ["open Terminal", "click Search"])
    func terminal(task: String) async throws {
        let setup = try Setup(AgentSettings(isOn: true, asksForEachApp: false))
        if task != "open Terminal" {
            setup.harness.driver.targetOverride = TargetInfo(appName: "Terminal", pid: 4242)
            setup.harness.driver.frontAppOverride = FrontAppInfo(name: "Terminal", bundleId: nil)
            setup.harness.front.set(pid: 4242, name: "Terminal")
        }
        setup.act(1, task)
        let answer = try await setup.lines.answer(1)
        #expect(answer.isError, "\(answer.text)")
        #expect(answer.text.contains("Terminal"), "\(answer.text)")
        #expect(!setup.harness.postedAnything())
    }

    @Test("What Skyfall could not do is not reported as done")
    func notDone() async throws {
        let setup = try Setup()
        setup.harness.driver.modelOverride = FakeModel()
        setup.act(1, "press command t")
        let answer = try await setup.lines.answer(1)
        #expect(answer.isError || answer.text.contains("asks"), "\(answer.text)")
        #expect(!answer.text.contains("Done:"))
    }

    @Test("Apps an agent must not work", arguments: [
        ("System Settings", "com.apple.systempreferences"), ("iTerm2", "com.googlecode.iterm2"),
        ("Passwords", "com.apple.Passwords"), ("1Password", "com.1password.1password"),
        ("Shortcuts", "com.apple.shortcuts"), ("Ghostty", "com.mitchellh.ghostty"),
    ])
    func offLimits(name: String, bundleId: String) {
        #expect(isOffLimitsForAgents(name: name, bundleId: bundleId))
        #expect(!isOffLimitsForAgents(name: "Notes", bundleId: "com.apple.Notes"))
    }

    @Test("The socket is the owner's alone, and a file in its place is kept")
    func socketFile() throws {
        let url = socketURL()
        let server = AgentServer(url: url) { _ in AgentReply("") }
        #expect(server.start())
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try Data("mine".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(!AgentServer(url: url) { _ in AgentReply("") }.start())
        #expect(try Data(contentsOf: url) == Data("mine".utf8))
    }

    @Test("Off until switched on, and an unknown access is the narrow one")
    func stored() throws {
        let defaults = try #require(UserDefaults(suiteName: NSTemporaryDirectory() + "skyfall.agents.\(UUID())"))
        #expect(AgentSettings.load(from: defaults) == AgentSettings(isOn: false, access: .act, asksForEachApp: true))
        AgentSettings(isOn: true, access: .look, asksForEachApp: false).save(to: defaults)
        #expect(AgentSettings.load(from: defaults) == AgentSettings(isOn: true, access: .look, asksForEachApp: false))
        defaults.set("everything", forKey: "skyfall.agentAccess")
        #expect(AgentSettings.load(from: defaults).access == .look)
    }
}
