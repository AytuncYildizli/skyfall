import Foundation

// ---------------------------------------------------------------------------
// AmbientGate: in hands-free mode every sentence in the room is a request.
// TV and conversation ("huzurlu aile ortamındaki profesyonel bağı bozmamak
// için") went to the planner and came back as "I'm not sure what to do".
//
// Speech runs when it is an instant command, is addressed to Yondu, answers
// a question, or carries a computer-action verb. Anything else is dropped
// before the HUD or the planner sees it.
// ---------------------------------------------------------------------------

public enum AmbientVerdict: Sendable, Equatable {
    /// Run this text (a wake prefix already removed).
    case run(String)
    /// Room speech: drop it silently.
    case drop
}

/// Turkish computer-action verbs, folded, with common spoken endings.
private let turkishActionVerbs: Set<String> = {
    let turkish = [
        "aç", "kapat", "ara", "bul", "tıkla", "bas", "yaz", "kaydır", "büyüt", "küçült", "gizle",
        "git", "gönder", "kopyala", "yapıştır", "kes", "geri", "ileri", "yenile", "dur", "devam",
        "başlat", "değiştir", "geç", "seç", "sil", "kaydet", "indir", "oynat", "durdur", "göster",
        "küçük", "tam", "çık", "getir", "taşı", "yakınlaştır", "uzaklaştır", "sesi",
    ]
    var set = Set<String>()
    for verb in turkish {
        let folded = ambientFold(verb)
        set.insert(folded)
        // Imperative + request forms: "açar mısın", "açsana".
        for form in ["ar misin", "er misin", "sana", "sene", "abilir misin", "ebilir misin"] {
            set.insert(folded + form.replacingOccurrences(of: " ", with: ""))
        }
    }
    return set
}()

private let ambientActionVerbs = turkishActionVerbs.union([
    "open", "close", "quit", "search", "find", "click", "press", "type", "write", "scroll", "go",
    "copy", "paste", "cut", "back", "forward", "refresh", "reload", "play", "pause", "stop",
    "mute", "unmute", "volume", "screenshot", "switch", "show", "hide", "minimize", "maximize",
    "select", "delete", "save", "download", "zoom", "undo", "redo", "send", "launch", "start",
    "continue", "resume", "cancel", "next", "previous", "new", "fullscreen", "yes", "no",
])

private func ambientFold(_ text: String) -> String {
    lowercase(text)
        .replacingOccurrences(of: "\u{2019}", with: "'")
        .replacingOccurrences(of: "ı", with: "i")
        .replacingOccurrences(of: "ş", with: "s")
        .replacingOccurrences(of: "ğ", with: "g")
        .replacingOccurrences(of: "ç", with: "c")
        .replacingOccurrences(of: "ö", with: "o")
        .replacingOccurrences(of: "ü", with: "u")
}

private let ambientQuestionWords: Set<String> = [
    "what", "who", "where", "when", "why", "how", "which",
    "ne", "nedir", "nasil", "neden", "nicin", "kim", "hangi", "kac", "nerede", "nereye", "mi", "mu",
]

/// Words of `text`, punctuation and Turkish suffixes after ' removed.
private func ambientWords(_ text: String) -> [String] {
    ambientFold(text.trimmingCharacters(in: CharacterSet(charactersIn: ".?!,;: \n")))
        .split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "." }
        .map { word in
            let w = String(word)
            // "slack'i", "safari'de": the verb or name is before the apostrophe.
            return w
        }
}

/// Turkish verbs take suffixes: "açar", "açsana", "kaydırır", "tıkla".
/// A word counts when it starts with a verb and the rest is a short ending.
private func isActionWord(_ word: String, of verbs: Set<String> = ambientActionVerbs) -> Bool {
    let bare = word.split(separator: "'").first.map(String.init) ?? word
    if verbs.contains(bare) { return true }
    for verb in verbs where bare.hasPrefix(verb) && verb.count >= 2 {
        let tail = String(bare.dropFirst(verb.count))
        if ["r", "ar", "er", "ir", "ur", "sana", "sene", "yin", "in", "n", "rmisin", "armisin", "ermisin",
            "irmisin", "abilirmisin", "ebilirmisin", "abilir", "s", "ing", "ed"].contains(tail) {
            return true
        }
    }
    return false
}

/// True when `text` carries a Turkish action verb. The verb ends a Turkish
/// sentence, so the command is whole.
public func hasTurkishActionVerb(_ text: String) -> Bool {
    ambientWords(text).contains { isActionWord($0, of: turkishActionVerbs) }
}

/// Decide whether hands-free speech is for Yondu. `awaitingAnswer`: Yondu
/// asked something, so the reply is for it whatever its words.
public func ambientVerdict(_ text: String, awaitingAnswer: Bool = false) -> AmbientVerdict {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .drop }
    if let rest = afterWakePhrase(trimmed, nameAlone: true) {
        return rest.isEmpty ? .drop : .run(rest)
    }
    if awaitingAnswer { return .run(trimmed) }
    if parseRequest(trimmed) != nil { return .run(trimmed) }
    let words = ambientWords(trimmed)
    if words.contains(where: { isActionWord($0) }) { return .run(trimmed) }
    // Questions to Yondu ("What does this do?", "bu ne?") and spoken addresses.
    if trimmed.hasSuffix("?") || words.contains(where: { ambientQuestionWords.contains($0) }) {
        return .run(trimmed)
    }
    if words.contains(where: { $0.contains(".") }) || ambientFold(trimmed).contains(" dot ") {
        return .run(trimmed)
    }
    if addressQuestion(trimmed) != nil || parseOpenURL(trimmed) != nil { return .run(trimmed) }
    return .drop
}
