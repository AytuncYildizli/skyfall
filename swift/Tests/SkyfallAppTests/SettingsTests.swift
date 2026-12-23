import Foundation
import Testing
import SkyfallSession
@testable import SkyfallApp

@MainActor @Suite struct SettingsTests {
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
