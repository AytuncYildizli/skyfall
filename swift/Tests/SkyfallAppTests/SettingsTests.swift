import Foundation
import Testing
import SkyfallSession
@testable import SkyfallApp

@MainActor @Suite struct SettingsTests {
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

    @Test("Limits are said in a few words, and an agent keeps its row while it is away")
    func limitsInWords() {
        let now = Date()
        #expect(AgentLimits().summary(at: now) == "No limits of its own")
        #expect(AgentLimits(readsOnly: true, apps: ["b": "Safari", "a": "Notes"]).summary(at: now)
            == "Reads only \u{00B7} Notes, Safari")
        #expect(AgentLimits(apps: [:]).summary(at: now) == "No apps")
        #expect(AgentLimits(until: now.addingTimeInterval(-1)).summary(at: now).hasPrefix("Ended"))
        #expect(AgentLimits(until: now.addingTimeInterval(60)).summary(at: now).hasPrefix("Until"))
        #expect(AgentLimitsSection.names(connected: ["Codex", "Codex"], limited: ["Claude Code"]) == ["Claude Code", "Codex"])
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
