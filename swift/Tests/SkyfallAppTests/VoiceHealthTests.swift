import Foundation
import SkyfallSession
import Testing
@testable import SkyfallApp

@MainActor @Suite struct VoiceHealthTests {
    @Test("The message about missing models goes once they are installed; other errors stay")
    func clearMissing() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)")
        var snapshot = SessionSnapshot()
        snapshot.apply(.error("voice stack unavailable"))
        VoiceHealth().process(.error("voice stack unavailable"), snapshot: &snapshot, modelsRoot: root)
        #expect(snapshot.statusText?.contains("not installed") == true)
        VoiceHealth.clearMissing(&snapshot)
        #expect(snapshot.statusText == nil)
        #expect(!snapshot.statusIsError)

        snapshot.apply(.error("microphone failed to start"))
        VoiceHealth.clearMissing(&snapshot)
        #expect(snapshot.statusIsError)
    }

    @Test("Without the voice models, another error keeps its own words")
    func otherErrors() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)")
        var snapshot = SessionSnapshot()
        let error = SessionEvent.error("Could not reach the window")
        snapshot.apply(error)
        VoiceHealth().process(error, snapshot: &snapshot, modelsRoot: root)
        #expect(snapshot.statusText == "Could not reach the window")
        #expect(snapshot.statusIsError)
    }
}
