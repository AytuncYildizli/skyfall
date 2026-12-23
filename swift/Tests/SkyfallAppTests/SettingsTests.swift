import AppKit
import Foundation
import Testing
import SkyfallSession
@testable import SkyfallApp

@MainActor @Suite struct SettingsTests {
    @Test("Every tab has its place in the toolbar, none behind the arrow")
    func tabsFit() throws {
        _ = NSApplication.shared
        let settings = SettingsController()
        settings.select(.general)
        let window = try #require(settings.sheetWindow)
        window.layoutIfNeeded()
        let toolbar = try #require(window.toolbar)
        #expect(toolbar.items.count >= SettingsTab.allCases.count)
        #expect(toolbar.visibleItems?.count == toolbar.items.count, "width \(window.frame.width)")
    }

    @Test("A connected agent is listed with its requests until it goes")
    func connectedAgents() async throws {
        func untilCancelled(_: AgentCall) async -> AgentReply {
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) }
            return AgentReply("")
        }
        let model = AgentsModel()
        #expect(model.presence == nil)
        let one = Task {
            await model.handle(AgentCall(tool: .connect, client: "Claude Code", session: "a", folder: "site"), answer: untilCancelled)
        }
        let two = Task {
            await model.handle(AgentCall(tool: .connect, client: "Codex", session: "b"), answer: untilCancelled)
        }
        while model.connected.count < 2 { await Task.yield() }
        #expect(model.presence == "2 agents are connected")
        // Being there is no request.
        #expect(model.activity.isEmpty)
        _ = await model.handle(AgentCall(tool: .look, client: "Codex", session: "b")) { _ in AgentReply("") }
        #expect(model.connected.first { $0.session == "b" }?.requests == 1)
        #expect(model.connected.first { $0.session == "a" }?.use == "Not used yet")
        two.cancel()
        _ = await two.value
        #expect(model.presence == "Claude Code is connected")
        one.cancel()
        _ = await one.value
        #expect(model.connected.isEmpty)
    }

    @Test("The setup command survives a path with spaces and quotes")
    func setupCommand() throws {
        let path = "/Volumes/My Apps/Kim's/Skyfall.app/Contents/MacOS/Skyfall"
        #expect(AgentSetup.claudeCode.text(executable: path)
            == "claude mcp add --scope user skyfall -- '/Volumes/My Apps/Kim'\\''s/Skyfall.app/Contents/MacOS/Skyfall' --mcp")
        let json = try JSONSerialization.jsonObject(with: Data(AgentSetup.other.text(executable: path).utf8))
        let servers = (json as? [String: Any])?["mcpServers"] as? [String: Any]
        let skyfall = try #require(servers?["skyfall"] as? [String: Any])
        #expect(skyfall["command"] as? String == path)
        #expect(skyfall["args"] as? [String] == ["--mcp"])
    }
}
