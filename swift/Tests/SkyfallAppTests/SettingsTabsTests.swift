import AppKit
import Testing
@testable import SkyfallApp

@MainActor @Suite struct SettingsTabsTests {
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

    @Test("Only complete corrections are saved, without stray spaces")
    func corrections() {
        let rows = [
            SpeechCorrection(heard: " get hub ", meant: "GitHub "), SpeechCorrection(heard: "half", meant: " "),
            SpeechCorrection(), SpeechCorrection(heard: "duck line", meant: "Dockline"),
        ]
        let words = SpeechCorrection.words(rows)
        #expect(words == ["get hub": "GitHub", "duck line": "Dockline"])
        #expect(SpeechCorrection.rows(words).map(\.heard) == ["duck line", "get hub"])
    }
}
