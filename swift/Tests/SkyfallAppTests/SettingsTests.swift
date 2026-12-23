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
