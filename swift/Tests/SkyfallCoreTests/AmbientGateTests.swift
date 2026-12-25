import Testing
@testable import SkyfallCore

@Suite struct AmbientGateTests {
    private func dropped(_ text: String) -> Bool { ambientVerdict(text) == .drop }
    private func runs(_ text: String) -> Bool {
        if case .run = ambientVerdict(text) { return true }
        return false
    }

    @Test func roomAndTVSpeechIsDropped() {
        for text in [
            "huzurlu aile ortamındaki profesyonel bağı bozmamak için",
            "717 horsepower.",
            "ve sonra hep birlikte akşam yemeğine oturduk",
            "I think we should talk about it tomorrow morning",
            "bu arada dün çok güzel bir film izledik",
        ] {
            #expect(dropped(text), "\(text)")
        }
    }

    @Test func wakeWordIsStrippedAndRuns() {
        #expect(ambientVerdict("Yondu, bugün hava nasıl") == .run("bugün hava nasıl"))
        #expect(ambientVerdict("Hey Yondu bugün hava nasıl") == .run("bugün hava nasıl"))
        #expect(ambientVerdict("Yonda Slack'i aç") == .run("Slack'i aç"))
    }

    @Test func realCommandsRun() {
        for text in [
            "çok iyi bir sıcak şarap tarifi ara", "Safari'de sıcak şarap tarifi ara",
            "Slack'i aç", "bu sayfayı aşağı kaydır", "click the first link",
            "scroll down", "WhatsApp açar mısın?", "Chrome'u kapat", "go to the next tab",
        ] {
            #expect(runs(text), "\(text)")
        }
    }

    @Test func answersToYonduRun() {
        #expect(ambientVerdict("birincisi", awaitingAnswer: true) == .run("birincisi"))
    }
}
