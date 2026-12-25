import Foundation

// ---------------------------------------------------------------------------
// ReplyEcho — Skyfall's own voice, back through the microphone
//
// With "Speak replies" on, the microphone hears the reply. "Done — opened
// Safari" must not become the next request, nor a spoken question its answer.
// What was heard while a reply played is compared with that reply. On
// headphones anything else is the user talking over it, and counts. Through
// speakers the reply can be heard as anything, so there only "stop", "yes" and
// "no" count.
// ---------------------------------------------------------------------------

struct ReplyEcho {
    /// A room answers a little later than the speaker stops, and the sound
    /// takes a while through the microphone.
    static let tailMs: Double = 400

    private struct Reply {
        var words: [String]
        var startedMs: Double
        var endedMs = Double.infinity
        var aloud: Bool

        /// How long this was to be heard in `spoken`; nil when it was not.
        func overlap(_ spoken: ClosedRange<Double>) -> Double? {
            let from = max(spoken.lowerBound, startedMs), to = min(spoken.upperBound, endedMs + ReplyEcho.tailMs)
            return from <= to ? to - from : nil
        }
    }

    /// The last ones: a piece of a long answer is decoded after the next
    /// reply began.
    private var replies: [Reply] = []

    /// `aloud`: through speakers, which the microphone hears.
    mutating func started(_ text: String, atMs now: Double, aloud: Bool) {
        ended(atMs: now)
        replies = replies.suffix(3) + [Reply(words: RequestGate.tokens(text), startedMs: now, aloud: aloud)]
    }

    mutating func ended(atMs now: Double) {
        guard let last = replies.indices.last else { return }
        replies[last].endedMs = min(replies[last].endedMs, now)
    }

    enum Heard: Equatable {
        case user
        case echo
        /// The user said stop while the reply played.
        case stopOverEcho
    }

    /// `spoken`: from when to when it was said.
    func judge(_ text: String, spoken: ClosedRange<Double>) -> Heard {
        let playing = replies.filter { $0.overlap(spoken) != nil }
        let heard = RequestGate.tokens(text)
        guard !playing.isEmpty, !heard.isEmpty, !RequestGate.isStop(text) else { return .user }
        for reply in playing {
            let judged = Self.judge(heard, against: reply.words)
            if judged != .user { return judged }
        }
        let aloud = playing.filter(\.aloud)
        guard !aloud.isEmpty, !RequestGate.isAnswer(text), !RequestGate.isGoAhead(text) else { return .user }
        if let last = heard.last, RequestGate.isStop(last), !aloud.contains(where: { $0.words.contains(last) }) {
            return .stopOverEcho
        }
        let covered = aloud.compactMap { $0.overlap(spoken) }.reduce(0, +)
        return covered * 2 >= spoken.upperBound - spoken.lowerBound ? .echo : .user
    }

    private static func judge(_ heard: [String], against words: [String]) -> Heard {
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
