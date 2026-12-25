import Foundation
import SkyfallCore
import SkyfallSession
import SkyfallVoice

/// The language model and the speech engine at work, in words for the menu,
/// Settings and the HUD's tooltips.
struct EngineLabels: Equatable {
    var model: String
    var voice: String

    var modelLine: String { "Model: \(model)" }
    var voiceLine: String { "Voice: \(voice)" }

    /// `loadedModel` is the running model's own name, nil until it has
    /// loaded; until then the configured model is named.
    init(
        loadedModel: String?,
        configuredModel: String = OpenAICompatConfig.resolved(keychainReader: { nil }).model,
        engine: VoiceEngineKind,
        voiceSettings: VoiceSettings = VoiceSettings()
    ) {
        let configured = configuredModel.isEmpty ? "auto-detect" : configuredModel
        model = loadedModel.map(Self.modelID) ?? configured
        voice = Self.voice(engine, voiceSettings)
    }

    /// "openai-compat(DeepSeek-V4.1)" is the model DeepSeek-V4.1.
    private static func modelID(_ name: String) -> String {
        let prefix = "openai-compat("
        guard name.hasPrefix(prefix), name.hasSuffix(")") else { return name }
        return String(name.dropFirst(prefix.count).dropLast())
    }

    private static func voice(_ engine: VoiceEngineKind, _ settings: VoiceSettings) -> String {
        switch engine {
        case .parakeet:
            return engine.displayName
        case .appleSpeechAnalyzer:
            return "\(engine.displayName) (\(settings.speechLanguage))"
        case .cloudSTT:
            let endpoint = settings.cloudEndpoint
            let service = CloudSTTPreset.allCases.first { $0.endpoint == endpoint }?.title
                ?? URL(string: endpoint)?.host() ?? "Cloud"
            return "\(service) \(settings.cloudModel) (\(settings.cloudRequestLanguage))"
        }
    }
}
