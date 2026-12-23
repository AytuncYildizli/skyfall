import Foundation

// ---------------------------------------------------------------------------
// ReplyEcho — Skyfall's own voice, back through the microphone
//
// With "Speak replies" on, the microphone hears the reply. "Done — opened
// Safari" must not become the next request, nor a spoken question its answer.
// What was heard while a reply played is compared with that reply; anything
// else is the user talking over it and counts.
// ---------------------------------------------------------------------------

struct ReplyEcho {
    /// A room answers a little later than the speaker stops.
    static let tailMs: Double = 300

    private var words: [String] = []
    private var startedMs: Double = 0
    private var endedMs: Double?

    mutating func started(_ text: String, atMs now: Double) {
        words = RequestGate.tokens(text)
        startedMs = now
        endedMs = nil
    }

    mutating func ended(atMs now: Double) {
        if endedMs == nil { endedMs = now }
    }

    enum Heard: Equatable {
        case user
        case echo
        /// The user said stop while the reply played.
        case stopOverEcho
    }

    func judge(_ text: String, speechBeganMs: Double) -> Heard {
        guard !words.isEmpty, speechBeganMs >= startedMs, speechBeganMs <= (endedMs ?? .infinity) + Self.tailMs,
            !RequestGate.isStop(text)
        else { return .user }
        let heard = RequestGate.tokens(text)
        guard !heard.isEmpty else { return .user }
        if heard.count <= 3 {
            let repeats = words.indices.contains { words[$0...].starts(with: heard) }
            return repeats ? .echo : .user
        }
        // The recognizer gets some of it wrong.
        var left = words
        var others: [String] = []
        for word in heard {
            if let index = left.firstIndex(of: word) { left.remove(at: index) } else { others.append(word) }
        }
        guard Double(heard.count - others.count) >= 0.7 * Double(heard.count) else { return .user }
        return RequestGate.isStop(others.joined(separator: " ")) ? .stopOverEcho : .echo
    }
}
