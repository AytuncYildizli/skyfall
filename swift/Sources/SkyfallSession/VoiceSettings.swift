import SkyfallCore
import SkyfallVoice
import Foundation

// ---------------------------------------------------------------------------
// Voice activation: hands-free, after "Hey Skyfall", or hold to talk
// ---------------------------------------------------------------------------

public enum VoiceActivation: String, Sendable {
    /// Everything said is a request.
    case handsFree
    /// Only what follows "Hey Skyfall".
    case wakePhrase
    case holdToTalk
}

/// The speech recognition engine to use.
public enum VoiceEngineKind: String, Sendable, CaseIterable {
    /// Parakeet TDT via sherpa-onnx (the default, recommended).
    case parakeet
    /// Apple's on-device SpeechAnalyzer + DictationTranscriber.
    case appleSpeechAnalyzer
    /// OpenAI-compatible cloud transcription (OpenAI, Groq): Turkish and English, mixed.
    case cloudSTT

    public var displayName: String {
        switch self {
        case .parakeet: return "Parakeet TDT 0.6B int8"
        case .appleSpeechAnalyzer: return "Apple SpeechAnalyzer"
        case .cloudSTT: return "Cloud STT (OpenAI / Groq)"
        }
    }

    public var detail: String {
        switch self {
        case .parakeet: return "Recommended · best at general commands, needs a download"
        case .appleSpeechAnalyzer: return "Best at the names of your apps · on this Mac, no extra model"
        case .cloudSTT: return "Turkish + English, mixed, detected automatically · fast cloud transcription"
        }
    }
}

/// What Yondu does when a whistle in a band is heard.
public enum WhistleAction: String, Codable, CaseIterable, Sendable {
    /// Wake and listen for the next voice command.
    case wake
    /// Confirm the pending action (same rules as a spoken "yes").
    case confirm
    /// Stop or cancel the current action.
    case stop
    /// Submit the band's custom command text as a request.
    case command
    case none

    public var title: String {
        switch self {
        case .wake: return "Wake / listen"
        case .confirm: return "Confirm"
        case .stop: return "Stop"
        case .command: return "Run command"
        case .none: return "Do nothing"
        }
    }
}

public struct VoiceSettings {
    public static let activationKey = "skyfall.voiceActivation"
    public static let engineKey = "skyfall.voiceEngine"
    public static let speakRepliesKey = "skyfall.speakReplies"
    public static let voiceInputKey = "skyfall.voiceInput"
    public static let inputDeviceKey = "skyfall.inputDevice"
    public static let speechLanguageKey = "skyfall.speechLanguage"
    public static let replyVoiceKey = "skyfall.replyVoice"
    public static let replySpeedKey = "skyfall.replySpeed"
    public static let whistleTriggerKey = "skyfall.whistleTrigger"

    public static let defaultSpeechLanguage = "en-US"
    /// Times the system's own speaking rate.
    public static let replySpeeds: ClosedRange<Double> = 0.6...1.4
    public static let defaultReplySpeed = 0.95
    static let nameAloneKey = "skyfall.wakeNameAlone"
    static let staysAwakeKey = "skyfall.wakeStaysAwake"
    /// The choices for `staysAwakeSeconds`.
    public static let staysAwakeChoices: [Double] = [0, 10, 30]

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var activation: VoiceActivation {
        get {
            VoiceActivation(rawValue: defaults.string(forKey: Self.activationKey) ?? "") ?? .handsFree
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.activationKey) }
    }

    public var holdToTalk: Bool { activation == .holdToTalk }

    /// "Skyfall, open Safari" wakes it too, without a "hey".
    public var wakesOnNameAlone: Bool {
        get { defaults.bool(forKey: Self.nameAloneKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.nameAloneKey) }
    }

    /// How long after a request another one needs no phrase.
    public var staysAwakeSeconds: Double {
        get { min(max(defaults.double(forKey: Self.staysAwakeKey), 0), 60) }
        nonmutating set { defaults.set(newValue, forKey: Self.staysAwakeKey) }
    }

    public var engine: VoiceEngineKind {
        get {
            VoiceEngineKind(rawValue: defaults.string(forKey: Self.engineKey) ?? "") ?? .parakeet
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.engineKey) }
    }

    /// Speak the agent's answers out loud with the system voice (opt-in).
    public var speakReplies: Bool {
        get { defaults.bool(forKey: Self.speakRepliesKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.speakRepliesKey) }
    }

    /// Whether Skyfall listens when it starts: the person's last choice.
    /// Typing a request mutes the microphone too, but is no such choice.
    public var voiceInput: Bool {
        get { defaults.object(forKey: Self.voiceInputKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.voiceInputKey) }
    }

    /// Wake Yondu or stop an active action with a narrowband whistle (1–3.2 kHz).
    public var whistleTrigger: Bool {
        get { defaults.object(forKey: Self.whistleTriggerKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.whistleTriggerKey) }
    }

    /// What a whistle in one pitch band does.
    public func whistleAction(for band: WhistleBand) -> WhistleAction {
        let fallback: WhistleAction = switch band {
        case .low: .stop
        case .mid: .wake
        case .high: .confirm
        }
        return defaults.string(forKey: Self.whistleActionKey(band)).flatMap(WhistleAction.init(rawValue:)) ?? fallback
    }

    public func setWhistleAction(_ action: WhistleAction, for band: WhistleBand) {
        defaults.set(action.rawValue, forKey: Self.whistleActionKey(band))
    }

    /// The request submitted when the band's action is `.command`.
    public func whistleCommand(for band: WhistleBand) -> String {
        defaults.string(forKey: Self.whistleCommandKey(band)) ?? ""
    }

    public func setWhistleCommand(_ command: String, for band: WhistleBand) {
        defaults.set(command, forKey: Self.whistleCommandKey(band))
    }

    static func whistleActionKey(_ band: WhistleBand) -> String { "skyfall.whistle.\(band.rawValue).action" }
    static func whistleCommandKey(_ band: WhistleBand) -> String { "skyfall.whistle.\(band.rawValue).command" }

    /// The UID of the microphone to use; nil follows the Sound settings.
    public var inputDevice: String? {
        get { defaults.string(forKey: Self.inputDeviceKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.inputDeviceKey) }
    }

    /// The language Apple SpeechAnalyzer listens for (BCP 47).
    public var speechLanguage: String {
        get { defaults.string(forKey: Self.speechLanguageKey) ?? Self.defaultSpeechLanguage }
        nonmutating set { defaults.set(newValue, forKey: Self.speechLanguageKey) }
    }

    /// The identifier of the voice that speaks replies; nil is the system's.
    public var replyVoice: String? {
        get { defaults.string(forKey: Self.replyVoiceKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.replyVoiceKey) }
    }

    public var replySpeed: Double {
        get {
            let speed = defaults.object(forKey: Self.replySpeedKey) as? Double ?? Self.defaultReplySpeed
            return min(max(speed, Self.replySpeeds.lowerBound), Self.replySpeeds.upperBound)
        }
        nonmutating set { defaults.set(newValue, forKey: Self.replySpeedKey) }
    }
}

// ---------------------------------------------------------------------------
// Cloud STT settings: preset, endpoint, model, language. The key is in the
// Keychain (APIKeyStore.sttService), never in UserDefaults.
// ---------------------------------------------------------------------------

extension VoiceSettings {
    public static let cloudEndpointKey = "skyfall.cloudSTT.endpoint"
    public static let cloudModelKey = "skyfall.cloudSTT.model"
    public static let cloudLanguageKey = "skyfall.cloudSTT.language"
    public static let cloudLanguages = ["auto", "tr", "en"]

    public var cloudEndpoint: String {
        get { nonEmpty(defaults.string(forKey: Self.cloudEndpointKey)) ?? CloudSTTPreset.openai.endpoint }
        nonmutating set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.cloudEndpointKey) }
    }

    public var cloudModel: String {
        get { nonEmpty(defaults.string(forKey: Self.cloudModelKey)) ?? CloudSTTPreset.openai.model }
        nonmutating set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.cloudModelKey) }
    }

    /// The language sent with each Cloud STT request. An explicit "tr" or
    /// "en" wins. "auto" follows the speech language ("tr-TR" gives "tr"):
    /// left to detect, the model hears short Turkish commands as English
    /// ("Slack'i aç" came back as "Smacke aç").
    public var cloudRequestLanguage: String {
        let chosen = cloudLanguage
        if chosen != "auto" { return chosen }
        let base = speechLanguage.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)?.lowercased() ?? ""
        return base.isEmpty ? "auto" : base
    }

    /// "auto" (detect Turkish and English per utterance), "tr" or "en".
    public var cloudLanguage: String {
        get {
            let value = defaults.string(forKey: Self.cloudLanguageKey) ?? "auto"
            return Self.cloudLanguages.contains(value) ? value : "auto"
        }
        nonmutating set { defaults.set(newValue, forKey: Self.cloudLanguageKey) }
    }

    public func applyCloudPreset(_ preset: CloudSTTPreset) {
        cloudEndpoint = preset.endpoint
        cloudModel = preset.model
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

/// Where the Cloud STT key comes from, in order: the dedicated Keychain item,
/// SKYFALL_STT_API_KEY, then for OpenAI endpoints OPENAI_API_KEY or the
/// model key in the Keychain when it is an OpenAI key ("sk-…").
public enum CloudSTTKey {
    public static func resolve(
        endpoint: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        sttKeychain: () -> String? = { APIKeyStore.read(service: APIKeyStore.sttService) },
        modelKeychain: () -> String? = { APIKeyStore.read() }
    ) -> String? {
        if let key = clean(sttKeychain()) { return key }
        if let key = clean(environment["SKYFALL_STT_API_KEY"]) { return key }
        guard URL(string: endpoint)?.host?.lowercased() == "api.openai.com" else { return nil }
        if let key = clean(environment["OPENAI_API_KEY"]) { return key }
        if let key = clean(modelKeychain()), key.hasPrefix("sk-") { return key }
        return nil
    }

    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
