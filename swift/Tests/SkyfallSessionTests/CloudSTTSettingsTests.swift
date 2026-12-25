import Foundation
import Testing
@testable import SkyfallSession
import SkyfallCore
import SkyfallVoice

@Suite struct CloudSTTSettingsTests {
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: NSTemporaryDirectory() + "skyfall.cloudstt.tests.\(UUID().uuidString)")!
    }

    @Test func defaultsAreOpenAIAuto() {
        let settings = VoiceSettings(defaults: makeDefaults())
        #expect(settings.cloudEndpoint == "https://api.openai.com/v1/audio/transcriptions")
        #expect(settings.cloudModel == "gpt-4o-transcribe")
        #expect(settings.cloudLanguage == "auto")
        #expect(VoiceEngineKind.allCases.contains(.cloudSTT))
        #expect(VoiceEngineKind.cloudSTT.rawValue == "cloudSTT")
        #expect(APIKeyStore.sttService == "com.aytunc.yondu.stt-api-key")
    }

    @Test func presetSwitchingAndCustomValuesPersist() {
        let defaults = makeDefaults()
        var settings = VoiceSettings(defaults: defaults)
        settings.applyCloudPreset(.groq)
        settings.cloudLanguage = "tr"
        var read = VoiceSettings(defaults: defaults)
        #expect(read.cloudEndpoint == CloudSTTPreset.groq.endpoint)
        #expect(read.cloudModel == "whisper-large-v3-turbo")
        #expect(read.cloudLanguage == "tr")
        settings.applyCloudPreset(.openai)
        settings.cloudLanguage = "klingon"
        read = VoiceSettings(defaults: defaults)
        #expect(read.cloudModel == "gpt-4o-transcribe")
        #expect(read.cloudLanguage == "auto")
        settings.cloudEndpoint = "https://stt.example.com/v1/audio/transcriptions"
        settings.cloudModel = "custom-model"
        settings.engine = .cloudSTT
        read = VoiceSettings(defaults: defaults)
        #expect(read.cloudEndpoint == "https://stt.example.com/v1/audio/transcriptions")
        #expect(read.cloudModel == "custom-model")
        #expect(read.engine == .cloudSTT)
    }

    @Test func keyResolutionOrder() {
        let openai = CloudSTTPreset.openai.endpoint
        #expect(CloudSTTKey.resolve(endpoint: openai, environment: [:], sttKeychain: { "stt" }, modelKeychain: { "sk-model" }) == "stt")
        #expect(CloudSTTKey.resolve(endpoint: openai, environment: ["SKYFALL_STT_API_KEY": "env"], sttKeychain: { nil }, modelKeychain: { nil }) == "env")
        #expect(CloudSTTKey.resolve(endpoint: openai, environment: ["OPENAI_API_KEY": "oa"], sttKeychain: { nil }, modelKeychain: { nil }) == "oa")
        #expect(CloudSTTKey.resolve(endpoint: openai, environment: [:], sttKeychain: { nil }, modelKeychain: { "sk-model" }) == "sk-model")
        #expect(CloudSTTKey.resolve(endpoint: openai, environment: [:], sttKeychain: { nil }, modelKeychain: { "other" }) == nil)
        // A Groq endpoint never borrows an OpenAI key.
        #expect(CloudSTTKey.resolve(endpoint: CloudSTTPreset.groq.endpoint, environment: ["OPENAI_API_KEY": "oa"], sttKeychain: { nil }, modelKeychain: { "sk-model" }) == nil)
        #expect(CloudSTTKey.resolve(endpoint: openai, environment: [:], sttKeychain: { nil }, modelKeychain: { nil }) == nil)
    }
}
