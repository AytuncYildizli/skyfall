import Foundation

// ---------------------------------------------------------------------------
// Safety: the second check and the confirmation extension
//
// - Consistency: the element decision runs twice - once on the tree in
//   document order, once on a deterministic shuffle of the same elements.
//   Both must agree on the element (and clear the threshold), or the
//   decision is order-sensitive and the cascade asks instead.
// - Grounding: a high-risk target (menu extra, dock item, trash, destructive
//   label) must be named by the request, or the cascade asks instead.
// - Confirmation extends to keystrokes: destructive shortcuts (cmd+q, cmd+w,
//   cmd+delete, force quit) and send-like ones (cmd+return in Mail/Messages).
// ---------------------------------------------------------------------------

/// Screen coordinates treated as high-risk regions (1440x900 reference).
public let VISION_MENU_EXTRA_X: Double = 1150
public let VISION_DOCK_Y: Double = 800

/// Deterministic Fisher-Yates permutation (splitmix-style LCG):
/// `permutation[i]` is the original index of the element at position `i`.
public func shufflePermutation(_ elements: [ModelElement], seed: UInt64? = nil) -> [Int] {
    var permutation = Array(0..<elements.count)
    guard permutation.count > 1 else { return permutation }
    var state = seed ?? shuffleSeed(elements)
    func next() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    for index in stride(from: permutation.count - 1, through: 1, by: -1) {
        let j = Int(next() % UInt64(index + 1))
        permutation.swapAt(index, j)
    }
    return permutation
}

/// The elements in the deterministic shuffle order.
public func shuffledModelElements(_ elements: [ModelElement], seed: UInt64? = nil) -> [ModelElement] {
    shufflePermutation(elements, seed: seed).map { elements[$0] }
}

/// FNV-1a over the elements' roles and labels: the shuffle seed.
public func shuffleSeed(_ elements: [ModelElement]) -> UInt64 {
    var hash: UInt64 = 0xCBF29CE484222325
    for element in elements {
        for byte in element.role.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001B3 }
        hash = (hash ^ 0x1F) &* 0x100000001B3
        for byte in element.label.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001B3 }
        hash = (hash ^ 0x1F) &* 0x100000001B3
    }
    return hash
}

/// Words that make an element high-risk regardless of the request.
public func isHighRisk(_ element: Element) -> Bool {
    if element.role == "AXMenuBarItem" && element.x >= VISION_MENU_EXTRA_X { return true }
    if element.y >= VISION_DOCK_Y { return true }
    let label = element.label
    if label.lowercased().contains("trash") { return true }
    for word in IRREVERSIBLE where containsPhrase(haystack: label, needle: word) { return true }
    return false
}

/// True when the request names the element: a shared content word, or an app
/// alias the request speaks ("switch to my email" -> Mail).
public func requestNamesElement(task: String, element: Element) -> Bool {
    let taskWords = Set(words(task))
    let labelWords = words(element.label)
    for word in labelWords where word.count >= 3 && taskWords.contains(word) { return true }
    if let app = AppIndex.shared.resolve(element.label).singleApp {
        let appWords = Set(words(app.name))
        for word in appWords where word.count >= 3 && taskWords.contains(word) { return true }
        for (alias, target) in AppIndex.aliases where target == app.name.lowercased() {
            if taskWords.contains(where: { $0 == alias }) { return true }
            let aliasWords = words(alias)
            for word in aliasWords where word.count >= 3 && taskWords.contains(word) { return true }
        }
    }
    return false
}

/// Nouns that name something visible but not in the accessibility tree:
/// a click miss on these grounds with vision instead of asking.
public let VISIBLE_TARGET_NOUNS: Set<String> = [
    "photo", "picture", "image", "icon", "banner", "video", "thumbnail",
    "avatar", "wallpaper", "logo", "screenshot", "chart", "graph", "button",
]

/// True when the request's object is something only vision can see.
public func namesVisibleTarget(_ task: String) -> Bool {
    let taskWords = Set(words(task))
    for noun in VISIBLE_TARGET_NOUNS where taskWords.contains(noun) { return true }
    return false
}

/// The confirmation extension: keystrokes that can do real damage.
public func needsConfirmationAction(task: String, action: PlannedAction, frontAppName: String?) -> Bool {
    switch action {
    case .click(let element, _, _):
        return needsConfirmation(task: task, label: element.label)
            || isHighRisk(element)
    case .clickPoint:
        return false
    case .press(let combo):
        return needsConfirmationPress(combo: combo, frontAppName: frontAppName)
    case .type(_, let into):
        return needsConfirmation(task: task, label: into?.label ?? "")
    default:
        return false
    }
}

/// Destructive or send-like shortcuts.
public func needsConfirmationPress(combo: KeyCombo, frontAppName: String?) -> Bool {
    let key = combo.key
    let hasCommand = combo.modifiers.contains("command")
    let others = Set(combo.modifiers.filter { $0 != "command" })
    if hasCommand {
        if key == "q" || key == "w" { return true }
        if key == "delete" { return true }
        if key == "escape" && others.contains("option") { return true }
        if key == "return" {
            if let front = frontAppName?.lowercased() {
                if front.contains("mail") || front.contains("messages") { return true }
            }
            return false
        }
    }
    if key == "delete" && others == ["command", "shift"] { return true }
    return false
}

extension AppResolution {
    /// The single match, when there is exactly one.
    public var singleApp: AppRef? {
        if case .found(let app) = self { return app }
        return nil
    }
}