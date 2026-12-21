import Foundation
import Testing
@testable import SkyfallCore

@Suite struct KeymapLocationTests {
    @Test("The app's own keymap wins over the source checkout")
    func bundledKeymapWins() throws {
        let resources = FileManager.default.temporaryDirectory
            .appendingPathComponent("keymap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: resources) }
        let bundled = resources.appendingPathComponent("keymap.json")

        #expect(Keymap.defaultURL(resources: resources) != bundled)
        try Data(#"{"browsers":[],"commands":{}}"#.utf8).write(to: bundled)
        #expect(Keymap.defaultURL(resources: resources) == bundled)
    }
}
