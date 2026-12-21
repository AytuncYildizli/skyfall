import Foundation

// ---------------------------------------------------------------------------
// Voice activation: hands-free (always listening) or hold to talk
// ---------------------------------------------------------------------------

public enum VoiceActivation: String, Sendable {
    case handsFree
    case holdToTalk
}

public struct VoiceSettings {
    public static let activationKey = "skyfall.voiceActivation"
    public static let customWordsKey = "skyfall.customWords"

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
}
