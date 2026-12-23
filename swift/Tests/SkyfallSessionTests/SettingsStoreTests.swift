import Foundation
import Testing
@testable import SkyfallSession

@Suite struct SettingsStoreTests {
    private func makeDefaults() -> UserDefaults {
        // A path, not a name: a named suite leaves a file in ~/Library/Preferences.
        UserDefaults(suiteName: NSTemporaryDirectory() + "skyfall.settings.tests.\(UUID().uuidString)")!
    }

    private func makeLog(_ defaults: UserDefaults) -> ActionLog {
        ActionLog(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            settings: HistorySettings(defaults: defaults)
        )
    }

    private func entry(_ request: String, daysAgo: Double = 0) -> ActionLogEntry {
        ActionLogEntry(
            timestamp: Date(timeIntervalSinceNow: -daysAgo * 86_400), request: request, action: "Click", result: "done"
        )
    }

    @Test("Voice settings keep their old behavior until changed")
    func voiceDefaults() {
        let defaults = makeDefaults()
        let settings = VoiceSettings(defaults: defaults)
        #expect(settings.voiceInput)
        #expect(settings.inputDevice == nil)
        #expect(settings.speechLanguage == "en-US")
        #expect(settings.replyVoice == nil)
        #expect(settings.replySpeed == 0.95)

        settings.voiceInput = false
        settings.inputDevice = "mic"
        settings.speechLanguage = "ko-KR"
        settings.replyVoice = "voice"
        settings.replySpeed = 9
        let read = VoiceSettings(defaults: defaults)
        #expect(!read.voiceInput)
        #expect(read.inputDevice == "mic")
        #expect(read.speechLanguage == "ko-KR")
        #expect(read.replyVoice == "voice")
        #expect(read.replySpeed == VoiceSettings.replySpeeds.upperBound)

        settings.inputDevice = nil
        #expect(read.inputDevice == nil)
    }

    @Test("With history off nothing is added and nothing is lost")
    func historyOff() {
        let defaults = makeDefaults()
        let log = makeLog(defaults)
        log.record(entry("kept"))
        HistorySettings(defaults: defaults).saves = false
        log.record(entry("not saved"))
        #expect(log.entries().map(\.request) == ["kept"])
    }

    @Test("Old entries go when a limit is set, recent ones stay in order")
    func historyExpires() {
        let defaults = makeDefaults()
        let log = makeLog(defaults)
        for (name, age) in [("old", 40.0), ("week", 8), ("day", 2), ("now", 0)] {
            log.record(entry(name, daysAgo: age))
        }
        log.expire()
        #expect(log.entries().count == 4)
        #expect(log.countOlder(thanDays: 7) == 2)

        HistorySettings(defaults: defaults).days = 30
        // Recording applies the limit too.
        log.record(entry("new"))
        #expect(log.entries().map(\.request) == ["week", "day", "now", "new"])
        HistorySettings(defaults: defaults).days = 1
        log.expire()
        #expect(log.entries().map(\.request) == ["now", "new"])
        log.expire(now: Date(timeIntervalSinceNow: 5 * 86_400))
        #expect(log.entries().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: log.logURL.path))
    }

    @Test("The default microphone is in the list, under an identifier that finds it")
    func inputs() {
        // A build machine may have none.
        for input in AudioInputs.available() {
            #expect(AudioInputs.device(uid: input.id) != nil)
        }
        #expect(AudioInputs.device(uid: "no such device") == nil)
    }
}
