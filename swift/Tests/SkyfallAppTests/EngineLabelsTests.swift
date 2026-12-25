import Foundation
import Testing
import SkyfallSession
import SkyfallVoice
@testable import SkyfallApp

@Suite struct EngineLabelsTests {
    private func voiceSettings() throws -> VoiceSettings {
        VoiceSettings(defaults: try #require(UserDefaults(suiteName: "engine-labels-\(UUID().uuidString)")))
    }

    @Test("The model that runs is named, not the one chosen after it started")
    func runningModel() throws {
        let voice = try voiceSettings()
        func line(_ loaded: String?, configured: String) -> String {
            EngineLabels(
                loadedModel: loaded, configuredModel: configured, engine: .parakeet, voiceSettings: voice
            ).modelLine
        }
        #expect(line("openai-compat(DeepSeek-V4.1-Flash-1214)", configured: "") == "Model: DeepSeek-V4.1-Flash-1214")
        #expect(line("openai-compat(DeepSeek-V4.1-Flash-1214)", configured: "other") == "Model: DeepSeek-V4.1-Flash-1214")
        #expect(line(nil, configured: "gpt-5-nano") == "Model: gpt-5-nano")
        #expect(line(nil, configured: "") == "Model: auto-detect")
        #expect(line("ffi", configured: "") == "Model: ffi")
    }

    @Test("The voice line names the service, its model and the language it is asked for")
    func voiceEngine() throws {
        let voice = try voiceSettings()
        voice.speechLanguage = "tr-TR"
        func line(_ engine: VoiceEngineKind) -> String {
            EngineLabels(loadedModel: nil, configuredModel: "", engine: engine, voiceSettings: voice).voiceLine
        }
        #expect(line(.cloudSTT) == "Voice: OpenAI gpt-4o-transcribe (tr)")
        #expect(line(.appleSpeechAnalyzer) == "Voice: Apple SpeechAnalyzer (tr-TR)")
        #expect(line(.parakeet) == "Voice: Parakeet TDT 0.6B int8")
        voice.applyCloudPreset(.groq)
        voice.cloudLanguage = "en"
        #expect(line(.cloudSTT) == "Voice: Groq whisper-large-v3-turbo (en)")
        voice.cloudEndpoint = "https://stt.example.com/v1/audio/transcriptions"
        #expect(line(.cloudSTT) == "Voice: stt.example.com whisper-large-v3-turbo (en)")
    }

    @Test("The stop hint says the mouse pauses Yondu only when it does")
    func stopHint() throws {
        let settings = LiveSettings(defaults: try #require(UserDefaults(suiteName: "stop-hint-\(UUID().uuidString)")))
        #expect(settings.stopHint.hasPrefix("You can keep using your mouse"))
        settings.strictMouseTakeover = true
        #expect(settings.stopHint.hasPrefix("Move the mouse or press a key to pause"))
    }
}
