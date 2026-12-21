import Foundation

// ---------------------------------------------------------------------------
// Which elements of a large screen the model sees, and finding one again
//
// The decide prompt addresses 51 elements; a walk collects up to 400. The
// ranking puts the likely targets first - by shared words, by words that
// mean the same on a button ("sign out" / "Log Off"), then by what can be
// acted on - and the rest stays available as overflow for the click route.
// ---------------------------------------------------------------------------

/// Words that name the same control. Each group is one concept.
private let controlSynonyms: [Set<String>] = [
    ["sign", "log", "login", "logout", "signin", "signout"],
    ["out", "off", "logout", "signout"],
    ["delete", "remove", "trash", "discard", "erase", "bin"],
    ["settings", "preferences", "options", "configuration"],
    ["search", "find", "lookup"],
    ["send", "submit"],
    ["new", "create", "add", "compose"],
    ["close", "dismiss"],
    ["edit", "modify", "change", "rename"],
    ["photo", "picture", "image"],
    ["mail", "email", "message", "messages"],
    ["reload", "refresh"],
    ["buy", "purchase", "checkout", "order"],
    ["cart", "basket", "bag"],
    ["next", "continue", "proceed", "forward"],
    ["previous", "back"],
    ["ok", "accept", "agree", "allow", "confirm"],
    ["cancel", "decline", "reject", "deny"],
    ["profile", "account"],
    ["download", "downloads", "save"],
    ["play", "resume"],
    ["pause", "stop"],
    ["favorite", "favourite", "star", "like", "bookmark"],
    ["help", "support"],
    ["share", "export"],
]

private let synonymGroups: [String: Set<Int>] = {
    var groups: [String: Set<Int>] = [:]
    for (index, group) in controlSynonyms.enumerated() {
        for word in group { groups[word, default: []].insert(index) }
    }
    return groups
}()

/// Words that carry no target: they match half of any screen.
let rankingStopWords: Set<String> = STOP_WORDS.union([
    "to", "of", "in", "on", "for", "and", "it", "me", "this", "that", "with", "is", "at",
    "please", "click", "press", "tap",
])

/// How well a label answers the request's words: shared words first, then
/// words with the same meaning, then shared stems ("receipts" / "Receipt 2").
func labelScore(_ label: String, taskWords: Set<String>) -> Int {
    var score = 0
    for word in Set(words(label)) where !rankingStopWords.contains(word) {
        if taskWords.contains(word) {
            score += 10
        } else if let groups = synonymGroups[word],
            taskWords.contains(where: { !(synonymGroups[$0]?.isDisjoint(with: groups) ?? true) }) {
            score += 6
        } else if word.count >= 4,
            taskWords.contains(where: { $0.count >= 4 && ($0.hasPrefix(word) || word.hasPrefix($0)) }) {
            score += 3
        }
    }
    return score
}

/// Rank a screen for one request. `top` fits the decide prompt with ids
/// reassigned; `overflow` is everything else, still ranked. Fields get a
/// small bonus: a typing or search request rarely names the field it needs.
public func screenCandidates(
    _ elements: [Element], task: String
) -> (top: [Element], overflow: [Element]) {
    let ids = elementIds()
    guard elements.count > maxModelIds else {
        return (withIds(elements, ids), [])
    }
    let taskWords = Set(words(task)).subtracting(rankingStopWords)
    let displays = activeDisplays()
    let ranked = elements.enumerated().map { index, element in
        let center = element.center
        let onScreen = displays.isEmpty
            || displays.contains { $0.contains(x: center.x, y: center.y) }
        return (
            index: index,
            score: labelScore(element.label, taskWords: taskWords)
                + (element.enabled && isTextField(element.role) ? 2 : 0),
            usable: (element.enabled ? 1 : 0) + (onScreen ? 1 : 0),
            element: element
        )
    }.sorted { a, b in
        if a.score != b.score { return a.score > b.score }
        if a.usable != b.usable { return a.usable > b.usable }
        return a.index < b.index
    }.map(\.element)
    return (
        withIds(Array(ranked.prefix(maxModelIds)), ids),
        Array(ranked.dropFirst(maxModelIds))
    )
}

private func withIds(_ elements: [Element], _ ids: [String]) -> [Element] {
    elements.enumerated().map { position, element in
        var element = element
        if position < ids.count { element.id = ids[position] }
        return element
    }
}

/// How many further screens of 51 the click route scores after a miss.
let maxOverflowBatches = 3
/// An overflow pick comes from scoring more candidates, so more chances to
/// be wrong: it needs more than the session's own threshold.
let overflowThreshold = 0.8

/// Score the rest of a large screen in batches. A pick must clear the higher
/// threshold, both safety checks and the verification question; anything
/// less stays a miss.
func overflowPick(
    _ model: any Model, args: ActArgs, note: inout String?, timings: inout Timings
) throws -> (element: Element, p: Double)? {
    let ids = elementIds()
    for batch in 0..<maxOverflowBatches {
        let slice = args.overflow.dropFirst(batch * maxModelIds).prefix(maxModelIds)
        if slice.isEmpty { return nil }
        let elements = withIds(Array(slice), ids)
        let modelElements = elements.map { ModelElement(role: $0.role, label: $0.label) }
        let decision = try model.decide(modelElements, task: args.task, shortlist: nil)
        timings.decideMs = (timings.decideMs ?? 0) + decision.prefillMs + decision.decideMs
        guard let index = decision.index, index < elements.count,
            decision.p >= max(args.threshold, overflowThreshold)
        else { continue }
        let element = elements[index]
        if try safetyQuestion(
            index: index, element: element, model: model, modelElements: modelElements,
            args: args, note: &note, timings: &timings
        ) != nil { continue }
        guard let verified = try? model.verify(
            label: element.label, role: element.role, task: args.task
        ), verified.pYes >= 0.5 else { continue }
        noteAppend(&note, "large screen: found \(element.label) in batch \(batch + 2)")
        return (element, decision.p)
    }
    return nil
}

// ---------------------------------------------------------------------------
// Finding a decided element again on a newer tree
// ---------------------------------------------------------------------------

public enum Relocation: Sendable {
    /// The same control, with its current frame.
    case found(Element)
    /// Several controls look like it and none is where it was.
    case ambiguous
    case missing
}

/// How far a control may shift and still be recognized by place when others
/// share its role and label.
public let relocateTolerance = 20.0

/// Find `target` on `elements`: the identical live element, else the one at
/// (nearly) the same place, else the only one with its role and label - a
/// layout shift moves a control without changing which one it is.
public func relocate(_ target: Element, in elements: [Element]) -> Relocation {
    let candidates = elements.filter { $0.role == target.role && $0.label == target.label }
    guard !candidates.isEmpty else { return .missing }
    if let ref = target.ref,
        let same = candidates.first(where: { $0.ref?.isSame(as: ref) == true }) {
        return .found(same)
    }
    func distance(_ element: Element) -> Double {
        let a = element.center, b = target.center
        return ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }
    let nearest = candidates.min { distance($0) < distance($1) }!
    if candidates.count == 1 || distance(nearest) <= relocateTolerance { return .found(nearest) }
    return .ambiguous
}

extension Decision {
    /// Move the decision to its element's current frame.
    public mutating func follow(_ current: Element) {
        guard let old = element else { return }
        element = current
        click = Click(x: current.center.x, y: current.center.y)
        actions = actions.map { $0.retargeted(from: old, to: current) }
    }
}

extension PlannedAction {
    /// The element this action lands on, when it has one.
    public var targetElement: Element? {
        switch self {
        case .click(let element, _, _): return element
        case .type(_, let into): return into
        case .scroll(_, _, let at): return at
        case .point(let element, _, _, _): return element
        default: return nil
        }
    }

    /// The same action on the target's current element and coordinates.
    public func retargeted(to element: Element) -> PlannedAction {
        let (x, y) = element.center
        switch self {
        case .click: return .click(element: element, x: x, y: y)
        case .type(let text, .some): return .type(text: text, into: element)
        case .scroll(let direction, let amount, .some):
            return .scroll(direction: direction, amount: amount, at: element)
        case .point(.some, _, _, let target):
            return .point(element: element, x: x, y: y, target: target)
        default: return self
        }
    }

    /// Retarget only when the action lands on `old`.
    func retargeted(from old: Element, to new: Element) -> PlannedAction {
        guard let target = targetElement, target.role == old.role, target.label == old.label,
            target.x == old.x, target.y == old.y
        else { return self }
        return retargeted(to: new)
    }
}
