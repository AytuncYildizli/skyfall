import Foundation

// ---------------------------------------------------------------------------
// Message dictation
//
// 26 Dec 2026 19:40: "Send message to Alp." opened Alp's WhatsApp chat, then
// the spoken message itself was never typed. A message with no command verb
// is dropped as room speech, and one that reaches the planner is asked
// "Which field did you mean?". After a request that opened a chat to send a
// message, the next thing said is the message: it is typed into the composer.
// ---------------------------------------------------------------------------

private let messageNouns: Set<String> = ["message", "messages", "msg", "mesaj", "mesajı", "mesaji"]
private let messageSendWords: Set<String> = [
    "send", "write", "gönder", "gonder", "at", "yaz", "ilet",
]
/// Words that introduce the body: "send a message to Alp saying hello".
private let bodyCues: Set<String> = [
    "say", "says", "saying", "that", "type", "write", "text", ":",
    "yaz", "diye", "yazan",
]

private func dictationWords(_ text: String) -> [String] {
    text.lowercased()
        .replacingOccurrences(of: "\u{2019}", with: "'")
        .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
        .map(String.init)
}

/// True when `request` asks to send a message to someone and does not say
/// what the message is: "Send message to Alp.", "Send a message to Gizem",
/// "Alp'e mesaj gönder".
public func opensChatForMessage(_ request: String) -> Bool {
    let w = dictationWords(request)
    guard w.contains(where: messageNouns.contains) else { return false }
    guard w.contains(where: { word in
        messageSendWords.contains(word) || messageSendWords.contains(where: { verb in
            verb.count >= 2 && word.hasPrefix(verb) && word.count - verb.count <= 4
        })
    }) else { return false }
    // A body in the same request is typed by the request itself.
    if w.contains(where: { ["say", "says", "saying"].contains($0) }) { return false }
    if let noun = w.firstIndex(where: messageNouns.contains) {
        let after = w[(noun + 1)...]
        if let to = after.firstIndex(where: { ["to", "için"].contains($0) }) {
            // "to Alp saying hello": a cue after the recipient starts the body.
            let recipient = after[after.index(after: to)...]
            return !recipient.dropFirst().contains(where: bodyCues.contains)
        }
        // Turkish: "Alp'e merhaba diye mesaj gönder" carries its body before the noun.
        if w[..<noun].contains(where: { ["diye", "yazan"].contains($0) }) { return false }
    }
    if request.contains(":") || request.contains("\"") { return false }
    return true
}

/// What the next utterance means while a chat waits for its message.
public enum MessageDictation: Sendable, Equatable {
    /// Type this text into the composer.
    case type(String)
    /// A command ("send", "stop", "open Safari"): handle it as usual and
    /// stop waiting for a message.
    case command
}

private let dictationCommandStarts: Set<String> = [
    "open", "close", "quit", "click", "press", "scroll", "search", "go", "switch",
    "undo", "delete", "clear", "send", "stop", "cancel", "yes", "no",
    "aç", "kapat", "tıkla", "bas", "gönder", "dur", "sil", "geri",
]

/// The utterance after a chat was opened for a message.
public func messageDictation(_ text: String) -> MessageDictation {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let w = dictationWords(trimmed)
    guard let first = w.first else { return .command }
    if sendWordKey(trimmed) != nil || RequestGateStop.isStop(trimmed) { return .command }
    if dictationCommandStarts.contains(first) { return .command }
    if opensChatForMessage(trimmed) { return .command }
    // "write hello", "yaz hello": the verb is not part of the message.
    for prefix in ["type ", "write ", "yaz ", "şunu yaz ", "bunu yaz "] where trimmed.lowercased().hasPrefix(prefix) {
        let rest = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { return .type(rest) }
    }
    return .type(trimmed.trimmingCharacters(in: CharacterSet(charactersIn: " .")))
}

/// Stop words, kept behind a small wrapper so the core file does not depend
/// on the session's gate.
enum RequestGateStop {
    static func isStop(_ text: String) -> Bool {
        let w = Set(dictationWords(text))
        return !w.isDisjoint(with: ["stop", "cancel", "dur", "iptal"]) && w.count <= 3
    }
}
