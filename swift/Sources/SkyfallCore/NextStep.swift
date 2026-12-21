import Foundation

// ---------------------------------------------------------------------------
// The live loop's planner
//
// After a live step the loop asks what comes next. The request is read as
// parts ("open mail" / "reply to the invoice"). Words settle what they can:
// a part is finished when the steps done cover it, a new item is created
// before it is filled in, a typed search is submitted. For the rest the
// model gets the part that is still open as a plain request, with the same
// decide prompt every click uses. It is trained on that prompt; asked in
// other words it answers "none".
// ---------------------------------------------------------------------------

public enum NextStep: Sendable {
    case click(Element)
    /// Text taken from the request.
    case type(String)
    case press(KeyCombo)
    case open(AppRef)
    /// The request is finished.
    case complete
    /// It is not, or nobody can tell, and no step stands out.
    case stuck
}

public struct PlannedStep: Sendable {
    public var step: NextStep
    /// The model's probability; nil when a rule decided.
    public var p: Double?
}

/// Below this the pick is a guess, not a next step.
let nextStepThreshold = 0.5

/// Phrases that mean the request carries text to type.
private let textCues = [
    "type", "write", "enter", "says", "saying", "say", "called", "named", "titled",
    "search", "look up", "find", "add", "remind", "fill", "put",
]
/// Requests whose typed text is committed with Return.
private let submitCues = ["search", "look up", "find", "add", "remind"]
private let creationWords: Set<String> = ["new", "add", "create", "make", "compose", "remind"]

/// Words that carry no part of the goal once a step has been taken: how the
/// request asks, not what it asks for.
private let askingWords: Set<String> = [
    "open", "show", "go", "get", "find", "look", "up", "check", "view", "see", "switch", "bring",
    "select", "choose", "pick", "launch", "start", "make", "create", "compose", "new", "write", "type",
    "enter", "put", "add", "search", "says", "saying", "say", "called", "named", "titled",
    "word", "text", "then", "after", "now", "about", "from", "into", "by", "or", "be", "i",
    "you", "can", "could", "please", "want", "need", "let", "web", "there", "its",
]
/// Kinds of things: "open the news page" is about "news".
private let kindWords: Set<String> = [
    "page", "tab", "window", "app", "email", "mail", "message", "note", "reminder", "event",
    "repository", "repo", "link", "button", "item", "list", "file", "folder", "view", "screen",
    "website", "site", "one", "menu",
]
/// Verbs that name a control outright: only a click on it finishes the part.
private let clickVerbs: Set<String> = ["click", "tap", "press", "hit", "push", "select", "run"]

private func mentions(_ goal: String, _ cues: [String]) -> Bool {
    let padded = " " + words(goal).joined(separator: " ") + " "
    return cues.contains { padded.contains(" \($0) ") }
}

private func sameWord(_ a: String, _ b: String) -> Bool {
    if a == b { return true }
    // "receipts" / "receipt", "reminder" / "reminders"
    return min(a.count, b.count) >= 4 && (a.hasPrefix(b) || b.hasPrefix(a))
}

/// The app whose name has this very word. The index also matches loosely,
/// where "folder" finds a system helper called FolderActionsDispatcher.
private func appNamed(_ word: String) -> AppRef? {
    guard let app = AppIndex.shared.resolve(word).singleApp,
        words(app.name).contains(where: { $0 == word || $0 == word + "s" })
    else { return nil }
    return app
}

/// The goal's words no finished step accounts for.
func uncoveredWords(goal: String, done: [String], appName: String?) -> [String] {
    let covered = done.flatMap(words) + words(appName ?? "")
    return words(goal).filter { word in
        !rankingStopWords.contains(word) && !askingWords.contains(word)
            && !covered.contains { sameWord($0, word) }
    }
}

/// True when the steps done account for the whole request, by its words.
/// Strict on purpose: any other word left over goes to the model.
func isCovered(goal: String, done: [String], appName: String?) -> Bool {
    // The last step must itself be part of the request, or an unrelated
    // click could finish a request that is all filler words.
    guard let last = done.last, !last.hasPrefix("open ") || done.count == 1 else { return false }
    let goalWords = words(goal)
    let relevant = done.contains { step in
        words(step).dropFirst().contains { word in goalWords.contains { sameWord($0, word) } }
    }
    guard relevant else { return false }
    return uncoveredWords(goal: goal, done: done, appName: appName)
        .allSatisfy { word in
            // "notes" is a kind of thing, and an app still to be opened.
            kindWords.contains { sameWord($0, word) }
                && appNamed(word) == nil
        }
}

/// True when the part of the request that carries the text to type also asks
/// to submit it ("search for red shoes"). A "search" in another part does not
/// count: "type red shoes and click search" names a button.
private func submits(_ part: String, payload: String) -> Bool {
    mentions(part.replacingOccurrences(of: payload, with: " "), submitCues)
}

/// True when the steps done finish this part of the request.
func isFinished(part: String, payload: String?, done: [String], appName: String?) -> Bool {
    if let payload, part.contains(payload) {
        guard let typed = done.lastIndex(where: { $0.hasPrefix("type ") }) else { return false }
        return !submits(part, payload: payload)
            || done[typed...].contains { $0.hasPrefix("press ") }
    }
    let partWords = words(part)
    if let verb = partWords.first, clickVerbs.contains(verb) {
        let named = partWords.dropFirst().filter { !rankingStopWords.contains($0) && !kindWords.contains($0) }
        if !named.isEmpty {
            return done.contains { step in
                step.hasPrefix("click ") && words(step).dropFirst().contains { word in
                    named.contains { sameWord($0, word) }
                }
            }
        }
    }
    // An app named in passing ("open mail") is done once it is in front.
    let front = words(appName ?? "")
    return (partWords.contains { front.contains($0) }
        && uncoveredWords(goal: part, done: done, appName: appName).isEmpty)
        || isCovered(goal: part, done: done, appName: appName)
}

/// The control that creates what the goal wants to add ("Add Reminder" for
/// "add call mom to my reminders"), when it has not been used yet.
private func creationControl(_ elements: [Element], goal: String, done: [String]) -> Element? {
    let goalWords = words(goal)
    guard goalWords.contains(where: creationWords.contains) else { return nil }
    return elements.first { element in
        let label = words(element.label)
        guard element.enabled, !isTextField(element.role), label.count >= 2, label.count <= 3,
            ["new", "add", "create", "compose"].contains(label[0])
        else { return false }
        return label.dropFirst().allSatisfy { word in goalWords.contains { sameWord($0, word) } }
            && !done.contains("click \(element.label)")
    }
}

func payloadPrompt(_ goal: String) -> String {
    """
    What exact words does this request want typed into a text field? Reply with only those words, or none.

    Request: Write a note that says red shoes
    Words: red shoes

    Request: Open the archive
    Words: none

    Request: Add water the lawn to my list
    Words: water the lawn

    Request: Search for Sam in my contacts
    Words: Sam

    Request: Reply to the budget email
    Words: none

    Request: \(goal)
    Words:
    """
}

/// The text the goal wants typed; nil when it names none. The model only
/// points at it: text that is not in the request is dropped, not typed.
func goalPayload(_ goal: String, done: [String] = [], model: any Model) throws -> String? {
    // "Click search" names a button, and "add one" was the button's label
    // when a click on it is already done: neither carries text.
    let typing = goalParts(goal, payload: nil).first { part in
        let partWords = words(part)
        return mentions(part, textCues) && !clickVerbs.contains(partWords.first ?? "")
            && !done.contains { $0.hasPrefix("click ") && Set(partWords).isSubset(of: words($0)) }
    }
    guard let typing else { return nil }
    if let quoted = quotedString(goal) { return quoted }
    // Ask only from the part that types on: "open the issues and find the
    // login bug" types "login bug".
    let asked = goal.range(of: typing).map { String(goal[$0.lowerBound...]) } ?? goal
    let reply = try model.generate(payloadPrompt(asked), maxTokens: 32)
    let line = (reply.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
        .trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}'. "))
    guard !line.isEmpty, line.lowercased() != "none" else { return nil }
    // The request's own spelling, when the words appear in it in a row.
    return goal.range(of: line, options: [.caseInsensitive, .diacriticInsensitive])
        .map { String(goal[$0]) }
}

/// The parts of a request, in order. A connector inside the text to type
/// ("milk and eggs") does not split it.
func goalParts(_ goal: String, payload: String?) -> [String] {
    var masked = goal
    if let payload, let range = masked.range(of: payload) {
        masked.replaceSubrange(range, with: String(repeating: "\u{1}", count: payload.count))
    }
    var parts = [masked]
    for connector in [" and then ", " then ", " and ", ", "] {
        parts = parts.flatMap { part -> [String] in
            var pieces: [String] = []
            var rest = part[...]
            while let range = rest.range(of: connector, options: .caseInsensitive) {
                pieces.append(String(rest[..<range.lowerBound]))
                rest = rest[range.upperBound...]
            }
            return pieces + [String(rest)]
        }
    }
    return parts.map { part in
        guard let payload, let start = part.firstIndex(of: "\u{1}"),
            let end = part.lastIndex(of: "\u{1}")
        else { return part }
        return part.replacingCharacters(in: start...end, with: payload)
    }
    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?")) }
    .filter { !$0.isEmpty }
}

/// The first part of "do this and then do that", nil when the request is not
/// put that way. Only an explicit "then" splits here: a bare "and" may join
/// one step's words.
public func leadingPart(_ request: String) -> String? {
    guard quotedString(request) == nil, words(request).first != "if" else { return nil }
    let cut = [" and then ", ", then ", " then "]
        .compactMap { request.range(of: $0, options: .caseInsensitive)?.lowerBound }.min()
    guard let cut else { return nil }
    let part = String(request[..<cut])
    return words(part).count >= 2 ? part : nil
}

/// The app a part asks to go to: "open notes", "go to calculator".
private func appToOpen(_ part: String, appName: String?, done: [String]) -> AppRef? {
    let partWords = words(part)
    for (before, word) in zip(partWords, partWords.dropFirst())
    where ["open", "launch", "start", "to"].contains(before) {
        let found = before == "to" ? appNamed(word) : AppIndex.shared.resolve(word).singleApp
        if let app = found, app.name != appName,
            !done.contains("open \(app.name)") {
            return app
        }
    }
    return nil
}

/// How to ask for a part. "Reply to the invoice" is two steps, and neither
/// the invoice row nor the Reply button is the whole of it: when the part
/// matches nothing, ask for its object first, and once that is open for
/// what is left ("reply").
private func phrasings(of part: String, done: [String], appName: String?) -> [String] {
    let all = uncoveredWords(goal: part, done: [], appName: appName)
    let left = uncoveredWords(goal: part, done: done, appName: appName)
    if left.isEmpty { return [part] }
    if left.count < all.count { return [part, left.joined(separator: " ")] }
    return left.count >= 2 ? [part, "open " + left.dropFirst().joined(separator: " ")] : [part]
}

/// Choose the next step of `goal` on this screen. `done` holds the finished
/// steps in history form ("click Send", `type "hello" into Body`).
public func planNextStep(
    goal: String, done: [String], elements: [Element], appName: String?, model: any Model
) throws -> PlannedStep {
    // Text already typed is in the history; no need to ask for it again.
    let payload = try done.last { $0.hasPrefix("type ") }.map(quotedString)
        ?? goalPayload(goal, done: done, model: model)
    let parts = goalParts(goal, payload: payload)
    if done.last?.hasPrefix("type ") == true, let payload,
        parts.contains(where: { $0.contains(payload) && submits($0, payload: payload) }) {
        return PlannedStep(step: .press(KeyCombo(modifiers: [], key: "return")))
    }
    let open = parts.filter { !isFinished(part: $0, payload: payload, done: done, appName: appName) }
    if open.isEmpty, !done.isEmpty { return PlannedStep(step: .complete) }

    // What was just clicked is not offered again.
    let usable = elements.filter { $0.enabled && !done.contains("click \($0.label)") }
    var weakest: Double?
    for part in open {
        if let app = appToOpen(part, appName: appName, done: done) {
            return PlannedStep(step: .open(app))
        }
        if let payload, part.contains(payload) {
            // "find the wifi passwords" with that very row on screen.
            let named = Set(words(payload))
            if mentions(part, ["find", "look up"]), let row = usable.first(where: {
                !isTextField($0.role) && !words($0.label).isEmpty && named.isSuperset(of: words($0.label))
                    && words($0.label).count >= 2
            }) { return PlannedStep(step: .click(row)) }
            if let control = creationControl(elements, goal: goal, done: done) {
                return PlannedStep(step: .click(control))
            }
            return PlannedStep(step: .type(payload))
        }
        if let control = creationControl(elements, goal: part, done: done) {
            return PlannedStep(step: .click(control))
        }
        let offered = screenCandidates(usable, task: part).top
        guard !offered.isEmpty else { continue }
        for task in phrasings(of: part, done: done, appName: appName) {
            let pick = try model.decide(
                offered.map { ModelElement(role: $0.role, label: $0.label) }, task: task, shortlist: nil
            )
            weakest = pick.p
            if let index = pick.index, index < offered.count, pick.p >= nextStepThreshold {
                return PlannedStep(step: .click(offered[index]), p: pick.p)
            }
        }
        // Nothing here for this part. If no step was taken yet it is still
        // ahead; otherwise the words may just differ, so try the next part.
        if done.isEmpty { break }
    }
    return PlannedStep(step: .stuck, p: weakest)
}
