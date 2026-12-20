import Foundation

// ---------------------------------------------------------------------------
// App words and follow-up resolution (round 11)
//
// One table maps the spoken names of the apps Skyfall drives. "Find the
// latest email about the staging server" implies Mail even when Mail is not
// frontmost; a browser word - or a search verb followed by a site indicator -
// implies Safari. The front app's own keyword rules only apply when no other
// app is implied. A short request within FOLLOW_UP_WINDOW_MS of a decision
// ("give it a star") resolves against that decision and the current tree.
// ---------------------------------------------------------------------------

/// The app the browser words and the site indicators resolve to.
public let BROWSER_APP = "Safari"

/// Spoken words that name an app. The leftmost match wins; on a tie with the
/// browser pattern the app word wins, because it names the app outright.
public let APP_WORDS: [(app: String, words: [String])] = [
    (BROWSER_APP, [
        "safari", "chrome", "browser", "website", "websites", "web", "site",
        "repository", "repo", "github", "pull request",
    ]),
    ("Mail", ["mail", "email", "e-mail", "inbox"]),
    ("Reminders", ["reminders", "reminder"]),
    ("Calendar", ["calendar", "event"]),
    ("Notes", ["notes", "note"]),
    ("Messages", ["messages", "message"]),
    ("Finder", ["finder", "files", "file", "folder", "folders"]),
    ("Music", ["music", "songs", "song", "albums", "album", "playlists", "playlist"]),
]

/// Search verbs whose object can be a place rather than a page.
let SEARCH_VERBS: [[String]] = [["search"], ["look", "up"], ["look", "for"], ["find"]]

/// Tokens that follow a search verb and mark a web destination.
let SITE_INDICATORS: Set<String> = [
    "on", "web", "site", "wiki", "google", "youtube", "github", "wikipedia",
    "mozilla", "docs", "news", "amazon", "reddit", "stack", "overflow",
    "hacker",
]

/// The leading verbs an implied app can act on: a request that starts with
/// one and names or implies an app opens it; a request without one ("my
/// email") stays with the model route, which asks.
let IMPLICATION_VERBS: Set<String> = [
    "add", "check", "copy", "draft", "find", "forward", "look", "move",
    "open", "pin", "play", "reply", "rename", "search", "set", "show",
]

/// Standalone tokens that point back at something already decided.
let FOLLOW_UP_PRONOUNS: Set<String> = ["it", "that", "this", "one", "them", "its"]

/// Function words that carry no target of their own.
let FOLLOW_UP_STOPWORDS: Set<String> = [
    "a", "about", "all", "and", "another", "any", "as", "at", "back", "be",
    "been", "before", "being", "below", "both", "but", "by", "called", "can",
    "cannot", "could", "did", "do", "does", "doing", "down", "for", "from",
    "get", "had", "has", "have", "having", "he", "her", "here", "him", "his",
    "how", "i", "if", "in", "into", "is", "its", "me", "might", "more",
    "most", "my", "new", "next", "no", "not", "now", "of", "on", "onto",
    "or", "our", "out", "over", "page", "pages", "please", "previous",
    "scroll", "separate", "say", "saying", "second", "see", "set", "she",
    "should", "some", "tab", "tabs", "than", "that", "the", "their", "them",
    "then", "there", "these", "they", "third", "this", "those", "through",
    "to", "up", "us", "want", "was", "way", "we", "were", "what", "when",
    "where", "which", "while", "window", "with", "would", "you", "your",
]

/// Lowercased word tokens: everything that is not a letter or digit splits.
func appTokens(_ task: String) -> [String] {
    var tokens: [String] = []
    var current = ""
    for character in task.lowercased() {
        if character.isLetter || character.isNumber {
            current.append(character)
        } else if !current.isEmpty {
            tokens.append(current)
            current = ""
        }
    }
    if !current.isEmpty { tokens.append(current) }
    return tokens
}

/// The first index at which `run` appears in `tokens`, token by token.
func firstTokenRun(_ tokens: [String], _ run: [String]) -> Int? {
    guard run.count <= tokens.count else { return nil }
    for start in 0...(tokens.count - run.count) {
        if Array(tokens[start..<start + run.count]) == run { return start }
    }
    return nil
}

/// The position of the first site indicator that follows a search verb.
func browserPattern(_ tokens: [String]) -> Int? {
    for verb in SEARCH_VERBS {
        guard let at = firstTokenRun(tokens, verb) else { continue }
        let after = Array(tokens[(at + verb.count)...])
        if let offset = after.firstIndex(where: { SITE_INDICATORS.contains($0) }) {
            return at + verb.count + offset
        }
    }
    return nil
}

/// The app a task names or implies: the leftmost app word, or the browser
/// when a search verb is followed by a site indicator. `nil` when the task
/// names no app at all.
public func impliedApp(_ task: String) -> String? {
    let tokens = appTokens(task)
    guard let first = tokens.first, IMPLICATION_VERBS.contains(first) else { return nil }
    var best: (position: Int, app: String)?
    for entry in APP_WORDS {
        for word in entry.words {
            guard let at = firstTokenRun(tokens, appTokens(word)) else { continue }
            if best == nil || at < best!.position { best = (at, entry.app) }
        }
    }
    if let at = browserPattern(tokens), best == nil || at < best!.position {
        best = (at, BROWSER_APP)
    }
    return best?.app
}

/// True when a search verb is followed by a site indicator.
public func browserSearchIntent(_ task: String) -> Bool {
    browserPattern(appTokens(task)) != nil
}

/// True when the request points back at something already decided.
public func isFollowUpReference(_ task: String) -> Bool {
    appTokens(task).contains { FOLLOW_UP_PRONOUNS.contains($0) }
}

/// The words of a task that could name a target on screen.
public func followUpContentWords(_ task: String) -> [String] {
    appTokens(task).filter { $0.count >= 3 && !FOLLOW_UP_STOPWORDS.contains($0) }
}

/// Enabled elements whose label shares a content word with the task, best
/// (most shared words, then leftmost) first. Menu bar items never qualify.
func followUpCandidates(_ task: String, _ elements: [Element]) -> [Int] {
    let words = followUpContentWords(task)
    guard !words.isEmpty else { return [] }
    var scored: [(score: Int, index: Int)] = []
    for (index, element) in elements.enumerated() {
        guard element.enabled,
            element.role != "AXMenuBarItem", element.role != "AXMenuBar"
        else { continue }
        let label = normalizeLabel(element.label)
        let score = words.filter { label.contains($0) }.count
        if score > 0 { scored.append((score, index)) }
    }
    return scored.sorted {
        if $0.score != $1.score { return $0.score > $1.score }
        return $0.index < $1.index
    }.map { $0.index }
}

/// A decision the session keeps so a later short request can refer back.
public struct FollowUpContext: Sendable {
    public var task: String
    public var targetLabel: String?
    public var targetApp: String?
    public var ageMs: Double

    public init(task: String, targetLabel: String?, targetApp: String?, ageMs: Double) {
        self.task = task
        self.targetLabel = targetLabel
        self.targetApp = targetApp
        self.ageMs = ageMs
    }
}

/// How long a follow-up may refer back to the previous decision.
public let FOLLOW_UP_WINDOW_MS: Double = 60_000

/// The follow-up rule's steps: a click on the tree element the request - or,
/// for a bare pronoun, the previous request - names; otherwise the previous
/// decision's app when it is not frontmost already.
public func followUpPlan(
    _ context: FollowUpContext, task: String, elements: [Element],
    frontApp: FrontAppInfo?
) -> [PlannedAction]? {
    var indices = followUpCandidates(task, elements)
    if indices.isEmpty, isFollowUpReference(task) {
        indices = followUpCandidates(context.task, elements)
    }
    if let index = indices.first {
        let element = elements[index]
        let (x, y) = element.center
        return [.click(element: element, x: x, y: y)]
    }
    if isFollowUpReference(task), let app = context.targetApp,
        frontApp?.name.lowercased() != app.lowercased(),
        case .found(let resolved) = AppIndex.shared.resolve(app) {
        return [.open(app: resolved)]
    }
    return nil
}

/// The keymap-verb commands the front app's keyword rules answer.
func isKeymapVerbCommand(_ command: Command) -> Bool {
    switch command {
    case .zoomIn, .zoomOut, .actualSize, .nextTab, .prevTab, .newTab, .closeTab,
         .back, .forward, .reload, .find, .undo, .redo:
        return true
    default:
        return false
    }
}

/// The app implication for a keymap-verb request: the implied app opens when
/// it is not frontmost, and a browser that is already frontmost gets its
/// address or search field focused instead of the front app's keyword.
func impliedAppPlan(_ task: String, frontApp: FrontAppInfo?) -> InstantPlan? {
    guard let implied = impliedApp(task) else { return nil }
    // The front app's own keyword rules already ran; an implied app that is
    // frontmost needs no open step.
    if frontApp?.name.lowercased() == implied.lowercased() { return nil }
    guard case .found(let app) = AppIndex.shared.resolve(implied) else { return nil }
    return InstantPlan(
        steps: [.open(app: app)], continues: false,
        note: "app implication: \(implied) implies \(app.name)"
    )
}