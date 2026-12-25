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

    public var displayName: String {
        switch self {
        case .parakeet: return "Parakeet TDT 0.6B int8"
        case .appleSpeechAnalyzer: return "Apple SpeechAnalyzer"
        }
    }

    public var detail: String {
        switch self {
        case .parakeet: return "Recommended · best at general commands, needs a download"
        case .appleSpeechAnalyzer: return "Best at the names of your apps · on this Mac, no extra model"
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
