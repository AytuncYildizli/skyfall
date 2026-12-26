import Foundation
import SkyfallCore
import SkyfallVoice

// ---------------------------------------------------------------------------
// RequestGate — what a final transcript is before it becomes a request
//
// The 300 ms VAD endpoint splits natural speech into fragments; a live run
// found every fragment starting its own request ("Okay.", "That's", "Yeah.",
// "Show me"). The gate answers, for one final transcript: is it only fillers
// (drop), is it a fragment of a longer utterance (hold for the join window),
// is it a yes/no answer to a pending confirmation or ask (consume), or is it
// a request (submit)?
// ---------------------------------------------------------------------------

enum RequestGate {
    /// Filler-only finals: every word is an acknowledgement or a hesitation.
    /// Two-word phrases come first; matching is on normalised tokens, so
    /// case, punctuation and number words are already folded.
    static let fillers: [[String]] = [
        ["and", "then"], ["that", "s"], ["let", "s"], ["all", "right"],
        ["okay"], ["ok"], ["yeah"], ["yes"], ["no"], ["um"], ["uh"], ["hmm"],
        ["mm"], ["so"], ["well"], ["alright"], ["mhm"], ["ah"], ["oh"], ["er"], ["erm"],
        ["thank", "you"], ["thanks"], ["teşekkür", "ederim"], ["teşekkürler"], ["sağ", "ol"], ["ııı"], ["eee"],
        // Not "right" here: it opens real commands ("right click the file",
        // "right arrow"). It is a filler only as its own sentence ("Right.",
        // "Right, delete it") - see `acknowledgedRight`.
    ].map { tokens($0.joined(separator: " ")) }

    /// A yes/no answer to a pending confirmation or ask.
    /// Single-word affirmations and negations only — multi-word phrases like
    /// "go ahead" are handled separately in the confirmation path.
    static let answerWords: Set<String> = [
        "yes", "yeah", "yep", "yup", "no", "nope", "nah",
        "ok", "okay", "sure", "confirm", "confirmed", "approve", "approved",
        "correct",
        "evet", "tamam", "olur", "onayla", "hayır",
    ]

    /// Words a final can end on and still be mid-phrase ("Show me", "And
    /// then", "Open the"). Particles that can legitimately end a request
    /// ("scroll down", "zoom in", "turn it on") stay out of the set, and so
    /// do object pronouns: "close it", "delete this", "undo that" and
    /// "select all of them" are complete. "me" stays: "show me", "give me"
    /// and "tell me" need what follows.
    static let hanging: Set<String> = [
        "me", "the", "a", "an", "my", "your", "his", "her", "our", "their",
        "its", "to", "for", "of",
        "and", "then", "is", "are", "was", "were", "be", "being", "been",
        "going", "want", "need", "about", "with",
    ]

    /// Phrase words: the keymap's three verb sets and the app names. A final
    /// with none of them is a fragment, however long.
    private static let phraseWords: Set<String> = {
        var words = SkyfallCore.SELECTION_VERBS
            .union(SkyfallCore.OPERATION_VERBS)
            .union(SkyfallCore.KEYBOARD_VERBS)
        for key in SkyfallCore.AppIndex.aliases.keys { words.insert(key.lowercased()) }
        for app in SkyfallCore.AppIndex.shared.apps { words.insert(app.name.lowercased()) }
        return words
    }()

    /// Normalised tokens (the gate's own vocabulary).
    static func tokens(_ text: String) -> [String] {
        SkyfallVoice.normalizeText(text).split(separator: " ").map(String.init)
    }

    /// The filler phrase starting at `index`, if any.
    private static func fillerAt(_ toks: [String], _ index: Int) -> [String]? {
        for phrase in fillers {
            guard index + phrase.count <= toks.count else { continue }
            if Array(toks[index..<index + phrase.count]) == phrase { return phrase }
        }
        return nil
    }

    /// "Right" said as an acknowledgement: its own sentence, closed by
    /// punctuation or the end of the text. Returns the text after it, or nil
    /// when "right" is part of a command ("right click", "right-click",
    /// "right arrow").
    static func acknowledgedRight(_ text: String) -> Substring? {
        let trimmed = text.drop(while: { $0.isWhitespace || $0.isPunctuation })
        guard trimmed.lowercased().hasPrefix("right") else { return nil }
        let after = trimmed.dropFirst(5)
        if after.isEmpty { return after }
        guard let next = after.first, next.isPunctuation else { return nil }
        // A hyphen that a letter follows joins two words; it closes nothing.
        if "-\u{2010}\u{2011}".contains(next), after.dropFirst().first?.isLetter == true { return nil }
        return after.drop(while: { $0.isWhitespace || $0.isPunctuation })
    }

    /// Only fillers: every word is an acknowledgement or hesitation.
    static func isFiller(_ text: String) -> Bool {
        let rest = stripPreamble(text)
        if rest.isEmpty { return true }
        let toks = tokens(rest)
        guard !toks.isEmpty else { return true }
        var index = 0
        while index < toks.count, let phrase = fillerAt(toks, index) {
            index += phrase.count
        }
        return index == toks.count
    }

    /// A leading filler opens a longer utterance ("Okay. Let's open the
    /// calendar up."): strip it so the request text is the request.
    /// The rest keeps the speaker's original words, case and punctuation
    /// ("Okay, type Dear John." -> "type Dear John."): only the filler words
    /// are cut.
    static func stripPreamble(_ text: String) -> String {
        // Fillers and a sentence-like "Right." can alternate ("Okay, right.
        // Delete it"): strip both until neither applies.
        var current = text
        while true {
            let next = stripFillerWords(current)
            if let rest = acknowledgedRight(next) {
                current = String(rest)
                continue
            }
            return next
        }
    }

    private static func stripFillerWords(_ text: String) -> String {
        let toks = tokens(text)
        var index = 0
        while index < toks.count, let phrase = fillerAt(toks, index) {
            index += phrase.count
        }
        guard index > 0 else { return text }
        guard index < toks.count else { return "" }
        // Walk the original words, counting the tokens each one normalises
        // to, until the filler's tokens are used up; keep the rest verbatim.
        var consumed = 0
        var rest = Substring(text)
        while consumed < index {
            rest = rest.drop(while: { $0.isWhitespace })
            guard let end = rest.firstIndex(where: { $0.isWhitespace }) ?? (rest.isEmpty ? nil : rest.endIndex)
            else { break }
            consumed += tokens(String(rest[rest.startIndex..<end])).count
            rest = rest[end...]
        }
        // A word that normalised across the filler boundary: fall back to
        // the normalised tokens rather than cut a word in half.
        guard consumed == index else { return toks[index...].joined(separator: " ") }
        let kept = rest.drop(while: { $0.isWhitespace || $0.isPunctuation })
        return kept.isEmpty ? toks[index...].joined(separator: " ") : String(kept)
    }

    /// A yes/no answer: every word is an answer word.
    static func isAnswer(_ text: String) -> Bool {
        let toks = tokens(text)
        return !toks.isEmpty && toks.allSatisfy { answerWords.contains($0) }
    }

    /// A yes of more than one word.
    static func isGoAhead(_ text: String) -> Bool {
        ["do it", "go ahead", "go for it", "sounds good", "looks good"]
            .contains(text.lowercased().trimmingCharacters(in: .punctuationCharacters))
    }

    private static let negativeWords: Set<String> = ["no", "nope", "nah", "cancel", "dont", "hayır", "iptal", "vazgeç"]
    /// Tokens of "don't", "do not", "never mind" and "not now".
    private static let negativePairs = [["don", "t"], ["do", "not"], ["never", "mind"], ["not", "now"]]

    /// A no, wherever it is in the reply: "yeah no" and "don't do it" are not
    /// a yes. Check this before looking for one.
    static func isNegative(_ text: String) -> Bool {
        let toks = tokens(text)
        return toks.contains(where: negativeWords.contains)
            || zip(toks, toks.dropFirst()).contains { negativePairs.contains([$0, $1]) }
    }

    private static let stopPhrases = SkyfallVoice.STOP_WORDS.map { [$0] }
        + [["abort"], ["hold", "on"], ["never", "mind"], ["nevermind"], ["forget", "it"]]
        + [["dur"], ["durdur"], ["iptal"], ["iptal", "et"], ["vazgeç"]]
    /// What may stand around them and change nothing: "No, stop it please."
    /// As tokens: "oh" is also a digit, and becomes "0".
    private static let aroundStop = Set(
        tokens("it that this please now right there no oh okay ok hey just skyfall")
    )

    /// A call to stop: a stop phrase and nothing that asks for anything else,
    /// so "stop the music" and "don't stop" are none. The recognizer writes
    /// "Stop.", so this must not compare the text itself.
    static func isStop(_ text: String) -> Bool {
        let toks = tokens(text)
        var index = 0
        var stops = false
        while index < toks.count {
            if let phrase = stopPhrases.first(where: { toks[index...].starts(with: $0) }) {
                stops = true
                index += phrase.count
            } else if aroundStop.contains(toks[index]) {
                index += 1
            } else {
                return false
            }
        }
        return stops
    }

    /// A request phrase: the grammar parses it, or it carries a Turkish action
    /// verb or one from the keymap's sets, or names an app.
    static func hasPhrase(_ text: String) -> Bool {
        if SkyfallCore.parseRequest(text) != nil || SkyfallCore.hasTurkishActionVerb(text) { return true }
        let toks = tokens(text)
        return toks.contains { phraseWords.contains($0) }
    }

    /// A fragment of a longer utterance: no request phrase, or it ends
    /// mid-phrase ("Show me", "And then", "Open the").
    static func isFragment(_ text: String) -> Bool {
        let toks = tokens(text)
        guard !toks.isEmpty else { return true }
        if let last = toks.last, hanging.contains(last) { return true }
        return !hasPhrase(text)
    }
}