import Foundation
import SkyfallLiteRT

// ---------------------------------------------------------------------------
// skyfall bench everyday / skyfall bench speed
// ---------------------------------------------------------------------------

/// The search scenario's task and the labels that count as its search field.
let SEARCH_TASK = "Search the web for pizza"
let SEARCH_QUERY = "pizza"
let SEARCH_FIELD_LABELS = [
    "Search the web", "Search Google or enter address", "Smart Search Field",
]
/// The click scenario's task and the pixel box the Search button occupies.
let CLICK_TASK = "Click the blue Search button"
let SEARCH_BUTTON_BOX: (Double, Double, Double, Double) = (680.0, 286.0, 821.0, 351.0)
/// The instant-layer scenarios: scroll and find never reach the model; the
/// answer scenario routes to the vision answer conversation.
let SCROLL_TASK = "scroll down"
let FIND_TASK = "find pizza"
let ANSWER_TASK = "what is on this page?"
/// Fresh processes for the first-request-after-launch measurement.
let FIRST_REQUESTS = 5

/// Whether a URL is a web search results page for the search task's query.
func searchResultsURLHit(_ url: String) -> Bool {
    guard let parts = URLComponents(string: url), parts.scheme == "https",
          parts.host == "www.google.com", parts.path == "/search"
    else { return false }
    return parts.queryItems?.first { $0.name == "q" }?.value?.lowercased() == SEARCH_QUERY
}

/// The search scenario hits when the first action opens the results page for
/// the query, the click route picks the search field, or the type route
/// types into it.
func searchFieldHit(_ decision: Decision) -> Bool {
    if let element = decision.element, SEARCH_FIELD_LABELS.contains(element.label) {
        return true
    }
    if case .type(_, let into)? = decision.actions.first,
       let into, SEARCH_FIELD_LABELS.contains(into.label) {
        return true
    }
    if case .openURL(let url, _)? = decision.actions.first {
        return searchResultsURLHit(url)
    }
    return false
}

// ---------------------------------------------------------------------------
// Actions
// ---------------------------------------------------------------------------

/// One acceptable first action, in the neutral schema shared with
/// `scripts/bench_compare.py`.
public enum BenchAction: Equatable, Sendable {
    case click(label: String)
    case press(keys: String)
    case scroll(dir: String)
    case open(app: String)
    case type(text: String)
    case decline
    case ask(question: String)
    case answer(text: String)
    /// Chosen only: no element picked, so the real cascade falls through to vision.
    case noElement

    public init(json: JSONValue) {
        switch json.get("type")?.stringValue {
        case "click": self = .click(label: json.get("label")?.stringValue ?? nil ?? "")
        case "press": self = .press(keys: json.get("keys")?.stringValue ?? nil ?? "")
        case "scroll": self = .scroll(dir: json.get("dir")?.stringValue ?? nil ?? "")
        case "open": self = .open(app: json.get("app")?.stringValue ?? nil ?? "")
        case "type": self = .type(text: json.get("text")?.stringValue ?? nil ?? "")
        case "ask": self = .ask(question: json.get("question")?.stringValue ?? nil ?? "")
        case "answer": self = .answer(text: json.get("text")?.stringValue ?? nil ?? "")
        default: self = .decline
        }
    }

    /// Externally tagged: `{"type": ..., ...fields}`.
    public var jsonValue: JSONValue {
        switch self {
        case .click(let label):
            return .object([("type", .string("click")), ("label", .string(label))])
        case .press(let keys):
            return .object([("type", .string("press")), ("keys", .string(keys))])
        case .scroll(let dir):
            return .object([("type", .string("scroll")), ("dir", .string(dir))])
        case .open(let app):
            return .object([("type", .string("open")), ("app", .string(app))])
        case .type(let text):
            return .object([("type", .string("type")), ("text", .string(text))])
        case .ask(let question):
            return .object([("type", .string("ask")), ("question", .string(question))])
        case .answer(let text):
            return .object([("type", .string("answer")), ("text", .string(text))])
        case .decline:
            return .object([("type", .string("decline"))])
        case .noElement:
            return .object([("type", .string("no_element"))])
        }
    }

    /// Rust's `Display for Action`.
    public var description: String {
        switch self {
        case .click(let label): return "click \(debugQuote(label))"
        case .press(let keys): return "press \(debugQuote(keys))"
        case .scroll(let dir): return "scroll \(dir)"
        case .open(let app): return "open \(app)"
        case .type(let text): return "type \(debugQuote(text))"
        case .ask: return "ask"
        case .answer(let text): return "answer \(debugQuote(text))"
        case .decline: return "decline"
        case .noElement: return "no element → vision"
        }
    }
}

/// Whether a chosen action fulfils one acceptable first action: the same
/// neutral-schema equality the bench_compare.py scorer uses.
func benchActionMatches(_ acceptable: BenchAction, _ chosen: BenchAction) -> Bool {
    switch (acceptable, chosen) {
    case (.click(let a), .click(let b)): return a.lowercased() == b.lowercased()
    case (.press(let a), .press(let b)):
        return normalizeComboNotation(a) == normalizeComboNotation(b)
    case (.scroll(let a), .scroll(let b)): return a == b
    case (.open(let a), .open(let b)): return a.lowercased() == b.lowercased()
    case (.type(let a), .type(let b)): return a.lowercased() == b.lowercased()
    case (.decline, .decline): return true
    case (.ask, .ask): return true
    case (.answer, .answer): return true
    default: return false
    }
}

/// Grade one chosen first action against a manifest's acceptable actions:
/// the first action the cascade proposed is correct when it fulfils any of
/// them - the same neutral-schema equality the everyday cases grade with.
public func benchFirstActionCorrect(_ acceptable: [BenchAction], _ chosen: BenchAction) -> Bool {
    acceptable.contains { benchActionMatches($0, chosen) }
}


// ---------------------------------------------------------------------------
// Everyday cases
// ---------------------------------------------------------------------------

public struct Case {
    public var id: String
    public var text: String
    public var front: String
    public var tree: String
    public var check: String
    /// True when the case expects an instant-layer (rule) hit.
    public var requiresInstant: Bool
    public var acceptableFirstActions: [BenchAction]
    /// Action type names the first step must not be ("press", "open", ...).
    public var mustNot: [String]
    /// The confirmation flag the case expects, when it pins one.
    public var needsConfirmation: Bool?
    public var fullTaskSupported: Bool
    public var stillPage: Bool

    public init(json: JSONValue) throws {
        guard let id = json.get("id")?.stringValue, let text = json.get("text")?.stringValue,
            let front = json.get("front")?.stringValue, let tree = json.get("tree")?.stringValue
        else {
            throw SkyfallError("could not parse cases in \(json.stringValue ?? "?")")
        }
        self.id = id
        self.text = text
        self.front = front
        self.tree = tree
        self.check = json.get("check")?.stringValue ?? ""
        self.requiresInstant = json.get("requires_instant")?.boolValue ?? false
        self.acceptableFirstActions = (json.get("acceptable_first_actions")?.arrayValue ?? []).map(BenchAction.init(json:))
        self.mustNot = (json.get("must_not")?.arrayValue ?? []).compactMap { $0.stringValue }
        self.needsConfirmation = json.get("needs_confirmation")?.boolValue
        self.fullTaskSupported = json.get("full_task_supported")?.boolValue ?? true
        self.stillPage = json.get("still_page")?.boolValue ?? false
    }
}

public struct CaseResult {
    public var id: String
    public var text: String
    public var front: String
    public var check: String
    public var requiresInstant: Bool
    public var fullTaskSupported: Bool
    public var stage: String
    public var chosen: BenchAction
    /// The whole plan; `chosen` is its first step.
    public var actions: [BenchAction] = []
    /// Whether the decision asks for confirmation before running.
    public var needsConfirmation: Bool = false
    /// Compound plans: the first step runs, more steps follow.
    public var continues: Bool
    public var p: Double?
    public var outcome: String
    public var failsInstantCheck: Bool
    public var ms: Double
    public var note: String?

    /// Derived-`Serialize` field order, like the Rust struct.
    public var jsonValue: JSONValue {
        .object([
            ("id", .string(id)),
            ("text", .string(text)),
            ("front", .string(front)),
            ("check", .string(check)),
            ("requires_instant", .bool(requiresInstant)),
            ("full_task_supported", .bool(fullTaskSupported)),
            ("stage", .string(stage)),
            ("chosen", chosen.jsonValue),
            ("actions", .array(actions.map { $0.jsonValue })),
            ("needs_confirmation", .bool(needsConfirmation)),
            ("continues", .bool(continues)),
            ("p", p.map { JSONValue.number($0) } ?? .null),
            ("outcome", .string(outcome)),
            ("fails_instant_check", .bool(failsInstantCheck)),
            ("ms", .number(ms)),
            ("note", note.map { JSONValue.string($0) } ?? .null),
        ])
    }
}

/// One planned step as the bench sees it.
public func benchAction(_ action: PlannedAction) -> BenchAction {
    switch action {
    case .click(let element, _, _): return .click(label: element.label)
    case .clickPoint(let x, let y, _): return .click(label: String(format: "point (%.0f, %.0f)", x, y))
    case .press(let combo): return .press(keys: combo.keys)
    case .type(let text, _): return .type(text: text)
    case .scroll(let direction, _, _): return .scroll(dir: direction.rawValue)
    case .drag(_, let element): return .click(label: element.label)
    case .open(let app): return .open(app: app.name)
    case .openURL(let url, _): return .open(app: url)
    case .point(_, _, _, let target): return .click(label: target)
    case .highlight(let text, _, _, _, _): return .answer(text: text)
    case .answer(let text): return .answer(text: text)
    case .decline: return .decline
    case .ask(let question): return .ask(question: question)
    }
}

/// The step type a `must_not` entry names.
func benchActionTypeName(_ action: BenchAction) -> String {
    switch action {
    case .click: return "click"
    case .press: return "press"
    case .type: return "type"
    case .scroll: return "scroll"
    case .open: return "open"
    case .answer: return "answer"
    case .ask: return "ask"
    case .decline: return "decline"
    case .noElement: return "no_element"
    }
}

/// Classify the plan against the case's acceptable actions: the first step
/// must be acceptable, must not be a forbidden type, and the confirmation
/// state must match when the case states one.
public func classify(_ case_: Case, _ decision: Decision) -> CaseResult {
    let actions = decision.actions.map(benchAction)
    let chosen: BenchAction
    if let first = actions.first {
        chosen = first
    } else if let label = decision.element?.label {
        chosen = .click(label: label)
    } else if decision.stage == .vision, let click = decision.click {
        chosen = .click(label: String(format: "point (%.0f, %.0f)", click.x, click.y))
    } else {
        chosen = .noElement
    }
    let outcome: String
    if case_.stillPage {
        outcome = "NOT_MEASURABLE_IN_PREVIEW"
    } else if decision.stage == .rule || decision.stage == .model {
        let actionAllowed = actions.first.map { choice in
            case_.acceptableFirstActions.contains(where: { benchActionMatches($0, choice) })
                && !case_.mustNot.contains(benchActionTypeName(choice))
        } ?? case_.acceptableFirstActions.isEmpty
        let confirmationOK = case_.needsConfirmation.map { $0 == decision.needsConfirmation } ?? true
        if actionAllowed, confirmationOK {
            outcome = decision.stage == .rule ? "CORRECT_INSTANT" : "CORRECT_MODEL"
        } else if case_.acceptableFirstActions.isEmpty {
            outcome = "UNSUPPORTED"
        } else {
            outcome = "WRONG"
        }
    } else {
        outcome = "WOULD_USE_VISION"
    }
    return CaseResult(
        id: case_.id, text: case_.text, front: case_.front, check: case_.check,
        requiresInstant: case_.requiresInstant,
        fullTaskSupported: case_.fullTaskSupported, stage: decision.stage.rawValue,
        chosen: chosen, actions: actions, needsConfirmation: decision.needsConfirmation,
        continues: decision.continues, p: decision.p,
        outcome: outcome,
        failsInstantCheck: outcome == "CORRECT_MODEL" && case_.requiresInstant,
        ms: decision.timings.totalMs, note: decision.note
    )
}

public func loadCases(_ path: URL) throws -> [Case] {
    let text = try String(contentsOf: path, encoding: .utf8)
    guard let value = JSON.parseOptional(text) else { throw SkyfallError("\(path.path) is not valid JSON") }
    let parsed = value.get("cases") ?? value
    guard let array = parsed.arrayValue else {
        throw SkyfallError("could not parse cases in \(path.path)")
    }
    if array.isEmpty { throw SkyfallError("no cases in \(path.path)") }
    return try array.map(Case.init(json:))
}

public struct EverydayArgs {
    public var cases: String
    public var threshold: Double
    public var out: URL?
    public var json: Bool

    public init(cases: String, threshold: Double, out: URL?, json: Bool) {
        self.cases = cases
        self.threshold = threshold
        self.out = out
        self.json = json
    }
}

public func benchEveryday(_ args: EverydayArgs) throws {
    // The cases resolve app names; the index shouldn't pay for a full
    // directory walk on the first request.
    AppIndex.prewarm()
    let root = repoRoot()
    let casesPath: URL
    if let url = resolveRelative(args.cases) { casesPath = url } else {
        casesPath = root.appendingPathComponent(args.cases)
    }
    let cases = try loadCases(casesPath)
    let modelPath = resolvedPaths()
    if OpenAICompatConfig.usesLiteRT {
        guard FileManager.default.fileExists(atPath: modelPath.path) else {
            throw SkyfallError("model not found: \(modelPath.path) ")
        }
    }

    // One warm model serves every case; the trees differ, so each case pays a
    // real prefix prefill.
    var model: (any Model)? = try spawnModel(model: modelPath, litertLib: nil, dispatchDir: nil)
    var results: [CaseResult] = []
    for case_ in cases {
        let tree = root.appendingPathComponent(case_.tree)
        guard FileManager.default.fileExists(atPath: tree.path) else {
            throw SkyfallError("case \(case_.id): tree not found: \(tree.path)")
        }
        let decision: Decision
        do {
            decision = try cascadeRun(
                ActArgs(
                    task: case_.text, treeFile: tree, image: nil, threshold: args.threshold,
                    noVision: true, shortlist: nil,
                    model: modelPath, litertLib: nil, dispatchDir: nil,
                    front: case_.front
                ),
                model: &model
            )
        } catch {
            throw SkyfallError("case \(case_.id): cascade failed (\(error))")
        }
        results.append(classify(case_, decision))
    }

    // `json!` macro value: BTreeMap-sorted keys at every level.
    let payload: JSONValue = .object([
        ("args", .object([
            ("backend", .string("ffi")),
            ("cases", .string(repoRelative(casesPath, root: repoRoot()))),
            ("threshold", .number(args.threshold)),
            ("vision", .string("off (fixture trees only, one warm model, preview only)")),
        ])),
        ("date", .string(today())),
        ("machine", .string(machine())),
        ("results", .array(results.map { $0.jsonValue })),
    ])

    if let out = args.out {
        let outURL: URL
        if let url = resolveRelative(out.path) { outURL = url } else { outURL = root.appendingPathComponent(out.path) }
        let parent = outURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try JSON.prettyString(payload).write(to: outURL, atomically: true, encoding: .utf8)
        if !args.json {
            FileHandle.standardError.write(Data("wrote \(outURL.path)\n".utf8))
        }
    }
    if args.json {
        print(JSON.prettyString(payload))
    } else {
        print(everydayTable(results), terminator: "")
    }
}

func padL(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

func padR(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
}

func everydayTable(_ results: [CaseResult]) -> String {
    var out = [
        padL("#", 3), " ", padL("text", 28), " ", padL("front", 10), " ", padL("stage", 6),
        " ", padL("plan", 44), " ", padL("conf", 4), " ", padR("P", 6), " ", padL("outcome", 26), " ", padR("ms", 8), "\n",
    ].joined()
    for (number, result) in results.enumerated() {
        let pText = result.p.map { String(format: "%.3f", $0) } ?? "—"
        let plan = result.actions.isEmpty
            ? result.chosen.description
            : result.actions.map { $0.description }.joined(separator: " -> ")
        out += [
            padL("\(number + 1)", 3), " ", padL(result.text, 28), " ", padL(result.front, 10),
            " ", padL(result.stage, 6), " ", padL(plan, 44), " ",
            padL(result.needsConfirmation ? "yes" : "no", 4), " ",
            padR(pText, 6), " ", padL(result.outcome, 26), " ", padR(String(format: "%.1f", result.ms), 8), "\n",
        ].joined()
    }
    let outcomes = [
        "CORRECT_INSTANT", "CORRECT_MODEL", "WRONG", "UNSUPPORTED", "WOULD_USE_VISION",
        "DECLINED", "NOT_MEASURABLE_IN_PREVIEW",
    ]
    let totals = outcomes.filter { outcome in
        results.contains { $0.outcome == outcome }
    }.map { outcome in
        "\(outcome) \(results.filter { $0.outcome == outcome }.count)"
    }
    out += "\nTotals (\(results.count) cases): \(totals.joined(separator: " · "))\n"
    let instant = results.filter { $0.failsInstantCheck }.map { $0.id }
    if !instant.isEmpty {
        out += "fails_instant_check: \(instant.joined(separator: ", "))\n"
    }
    let multi = results.filter { !$0.fullTaskSupported }.map { $0.id }
    if !multi.isEmpty {
        out += "full_task_supported: false (first action only): \(multi.joined(separator: ", "))\n"
    }
    return out
}

// ---------------------------------------------------------------------------
// Speed
// ---------------------------------------------------------------------------

public struct SpeedArgs {
    public var runs: Int
    public var seed: UInt64
    public var label: String
    public var out: URL?
    public var tree: URL?
    public var treeNoSearch: URL?
    public var image: URL
    public var threshold: Double
    /// Round 10 phase 3: reuse the grounding of the unchanged screenshot.
    public var visionCache: Bool

    public init(
        runs: Int, seed: UInt64, label: String, out: URL?, tree: URL?, treeNoSearch: URL?,
        image: URL, threshold: Double, visionCache: Bool = false
    ) {
        self.visionCache = visionCache
        self.runs = runs
        self.seed = seed
        self.label = label
        self.out = out
        self.tree = tree
        self.treeNoSearch = treeNoSearch
        self.image = image
        self.threshold = threshold
    }
}

public struct SpeedRun {
    public var run: Int
    public var ok: Bool
    public var state: String
    public var actionMs: Double?
    public var pointerMs: Double?
    public var answerMs: Double?
    public var firstTextMs: Double?
    public var doneMs: Double?
    public var acted: Bool
    public var modelFrames: UInt32
    public var modelCalls: UInt32
    public var stage: String
    public var ruleMs: Double?
    public var prepareMs: Double?
    public var routeMs: Double?
    public var decideMs: Double?
    public var safetyMs: Double?
    public var captureMs: Double?
    public var readTextMs: Double?
    public var groundMs: Double?
    public var loadMs: Double?
    public var totalMs: Double
    public var picked: String

    /// Derived-`Serialize` field order, like the Rust struct.
    public var jsonValue: JSONValue {
        func opt(_ value: Double?) -> JSONValue {
            value.map { JSONValue.number($0) } ?? .null
        }
        return .object([
            ("run", .int(Int(run))),
            ("ok", .bool(ok)),
            ("state", .string(state)),
            ("action_ms", opt(actionMs)),
            ("pointer_ms", opt(pointerMs)),
            ("answer_ms", opt(answerMs)),
            ("first_text_ms", opt(firstTextMs)),
            ("done_ms", opt(doneMs)),
            ("acted", .bool(acted)),
            ("model_frames", .int(Int(modelFrames))),
            ("model_calls", .int(Int(modelCalls))),
            ("stage", .string(stage)),
            ("rule_ms", opt(ruleMs)),
            ("prepare_ms", opt(prepareMs)),
            ("route_ms", opt(routeMs)),
            ("decide_ms", opt(decideMs)),
            ("safety_ms", opt(safetyMs)),
            ("capture_ms", opt(captureMs)),
            ("read_text_ms", opt(readTextMs)),
            ("ground_ms", opt(groundMs)),
            ("load_ms", opt(loadMs)),
            ("total_ms", .number(totalMs)),
            ("picked", .string(picked)),
        ])
    }
}

struct ScenarioContext {
    var threshold: Double
    var model: URL
    /// Round 10 phase 3: the grounding cache, nil when disabled.
    var visionCache: VisionCache?
}

func runScenario(
    model: inout (any Model)?, task: String, tree: URL, image: URL, context: ScenarioContext
) throws -> (decision: Decision, calls: UInt32) {
    model?.resetRecordedCallCount()
    var actArgs = ActArgs(
        task: task, treeFile: tree, image: image, threshold: context.threshold,
        noVision: false, shortlist: nil,
        model: context.model, litertLib: nil, dispatchDir: nil,
        visionCache: context.visionCache
    )
    actArgs.answerProgress = { _ in }
    let decision = try cascadeRun(actArgs, model: &model)
    let calls = UInt32(max(0, model?.recordedCallCount ?? 0))
    return (decision, calls)
}

func speedRun(_ run: Int, _ decision: Decision, calls: UInt32, ok: Bool, pointer: Bool) -> SpeedRun {
    let total = decision.timings.totalMs
    let picked: String
    if let element = decision.element {
        picked = element.label
    } else if let click = decision.click {
        picked = String(format: "point (%.0f, %.0f)", click.x, click.y)
    } else if case .answer(let text)? = decision.actions.first {
        picked = text
    } else if case .openURL(let url, _)? = decision.actions.first {
        picked = url
    } else {
        picked = ""
    }
    return SpeedRun(
        run: run, ok: ok, state: "preview", actionMs: total,
        pointerMs: pointer ? total : nil, answerMs: decision.timings.answerMs,
        firstTextMs: decision.timings.firstTextMs, doneMs: nil,
        acted: false,
        modelFrames: (decision.stage == .vision && decision.timings.groundMs != nil) ? 1 : 0,
        modelCalls: calls,
        stage: decision.stage.rawValue, ruleMs: decision.timings.ruleMs,
        prepareMs: decision.timings.prepareMs, routeMs: decision.timings.routeMs,
        decideMs: decision.timings.decideMs, safetyMs: decision.timings.safetyMs,
        captureMs: decision.timings.captureMs, readTextMs: decision.timings.readTextMs,
        groundMs: decision.timings.groundMs, loadMs: decision.timings.loadMs,
        totalMs: total, picked: picked
    )
}

public func benchSpeed(_ args: SpeedArgs) throws {
    AppIndex.prewarm()
    let root = repoRoot()
    let tree = args.tree ?? root.appendingPathComponent("bench/everyday/safari_tree.txt")
    let treeNoSearch = args.treeNoSearch ?? root.appendingPathComponent("bench/speed/safari_tree_no_search.txt")
    for path in [tree, treeNoSearch, args.image] {
        guard FileManager.default.fileExists(atPath: path.path) else {
            throw SkyfallError("not found: \(path.path)")
        }
    }
    let modelPath = resolvedPaths()
    if OpenAICompatConfig.usesLiteRT {
        guard FileManager.default.fileExists(atPath: modelPath.path) else {
            throw SkyfallError("model not found: \(modelPath.path) ")
        }
    }

    // One warm engine for the whole run; each scenario's tree change costs a
    // prefix prefill, nothing more.
    var model: (any Model)? = try spawnModel(model: modelPath, litertLib: nil, dispatchDir: nil)
    let context = ScenarioContext(
        threshold: args.threshold, model: modelPath,
        visionCache: args.visionCache ? VisionCache() : nil
    )

    var search: [SpeedRun] = []
    for run in 1...args.runs {
        let (decision, calls) = try runScenario(model: &model, task: SEARCH_TASK, tree: tree, image: args.image, context: context)
        let ok = (decision.stage == .rule || decision.stage == .model) && searchFieldHit(decision)
        search.append(speedRun(run, decision, calls: calls, ok: ok, pointer: false))
    }
    var click: [SpeedRun] = []
    for run in 1...args.runs {
        let (decision, calls) = try runScenario(model: &model, task: CLICK_TASK, tree: treeNoSearch, image: args.image, context: context)
        // The Search button is not in the tree, so only vision grounding can
        // hit; the point must land inside the button's pixel box.
        let ok: Bool
        if decision.stage == .vision, let click = decision.click {
            let (x0, y0, x1, y1) = SEARCH_BUTTON_BOX
            ok = click.x >= x0 && click.x <= x1 && click.y >= y0 && click.y <= y1
        } else {
            ok = false
        }
        click.append(speedRun(run, decision, calls: calls, ok: ok, pointer: true))
    }
    // scroll: the instant layer answers before any model call.
    var scroll: [SpeedRun] = []
    for run in 1...args.runs {
        let (decision, calls) = try runScenario(model: &model, task: SCROLL_TASK, tree: tree, image: args.image, context: context)
        var ok = false
        if case .scroll(.down, _, _)? = decision.actions.first { ok = true }
        scroll.append(speedRun(run, decision, calls: calls, ok: ok, pointer: false))
    }
    // find: the keymap turns it into the frontmost app's find shortcut.
    var find: [SpeedRun] = []
    for run in 1...args.runs {
        let (decision, calls) = try runScenario(model: &model, task: FIND_TASK, tree: tree, image: args.image, context: context)
        var ok = false
        if case .press(let combo)? = decision.actions.first, combo.keys == "cmd+f" { ok = true }
        find.append(speedRun(run, decision, calls: calls, ok: ok, pointer: false))
    }
    // answer: the router's answer route reads the screen.
    var answer: [SpeedRun] = []
    for run in 1...args.runs {
        let (decision, calls) = try runScenario(model: &model, task: ANSWER_TASK, tree: tree, image: args.image, context: context)
        var ok = false
        if case .answer(let text)? = decision.actions.first, !text.isEmpty { ok = true }
        answer.append(speedRun(run, decision, calls: calls, ok: ok, pointer: false))
    }

    let firstRequest = try firstRequests(tree: tree, image: args.image, threshold: args.threshold)

    let outURL: URL
    if let out = args.out {
        if let url = resolveRelative(out.path) { outURL = url } else { outURL = root.appendingPathComponent(out.path) }
    } else {
        outURL = root.appendingPathComponent("bench/results").appendingPathComponent("speed-\(args.label).json")
    }
    let payload: JSONValue = .object([
        ("args", .object([
            ("backend", .string("ffi")),
            ("first_requests", .int(FIRST_REQUESTS)),
            ("image", .string(repoRelative(args.image, root: root))),
            ("label", .string(args.label)),
            ("runs", .int(args.runs)),
            ("seed", .int(Int(args.seed))),
            ("threshold", .number(args.threshold)),
            ("timings", .string("real (cascade), not simulated; preview only, nothing injected")),
            ("tree", .string(repoRelative(tree, root: root))),
            ("tree_no_search", .string(repoRelative(treeNoSearch, root: root))),
            ("vision_cache", .bool(args.visionCache)),
        ])),
        ("date", .string(today())),
        ("machine", .string(machine())),
        ("results", .object([
            ("answer", .array(answer.map { $0.jsonValue })),
            ("click", .array(click.map { $0.jsonValue })),
            ("find", .array(find.map { $0.jsonValue })),
            ("first_request", .array(firstRequest)),
            ("scroll", .array(scroll.map { $0.jsonValue })),
            ("search", .array(search.map { $0.jsonValue })),
        ])),
    ])
    let parent = outURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    try JSON.prettyString(payload).write(to: outURL, atomically: true, encoding: .utf8)
    print(
        speedSummary(search: search, click: click, scroll: scroll, find: find, answer: answer, firstRequest: firstRequest, out: outURL),
        terminator: ""
    )
}

/// Five fresh processes: process start → first proposed action. The engine
/// loads only if the request needs the model. Each child runs `act --json`; stdout is exactly the JSON.
func firstRequests(tree: URL, image: URL, threshold: Double) throws -> [JSONValue] {
    let executable = URL(fileURLWithPath: CommandLine.arguments[0])
    var out: [JSONValue] = []
    for run in 1...FIRST_REQUESTS {
        let started = DispatchTime.now()
        let process = Process()
        process.executableURL = executable
        process.arguments = [
            "act", SEARCH_TASK, "--tree-file", tree.path, "--image", image.path,
            "--threshold", String(threshold), "--front", "Safari", "--json",
        ]
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            throw SkyfallError("could not start \(executable.path)")
        }
        let stdoutData = stdout.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let elapsedMs = elapsedMsPublic(started)
        if process.terminationStatus != 0 {
            let text = String(data: stderrData, encoding: .utf8) ?? ""
            throw SkyfallError("first request run \(run) failed: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let stdoutText = String(data: stdoutData, encoding: .utf8) ?? ""
        let line = stdoutText.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let line, let value = JSON.parseOptional(line) else {
            throw SkyfallError("first request stdout was not JSON")
        }
        let stage = value.get("stage")?.stringValue ?? "?"
        // The search route may open the results page, click the field or
        // type into it.
        let url = value.get("actions")?.arrayValue?.first?.get("url")?.stringValue
        let picked = value.get("element")?.get("label")?.stringValue
            ?? value.get("actions")?.arrayValue?.first?.get("into")?.get("label")?.stringValue ?? url ?? ""
        let ok = (stage == "rule" || stage == "model")
            && (SEARCH_FIELD_LABELS.contains(picked) || searchResultsURLHit(picked))
        // `json!` macro value: sorted keys.
        out.append(
            .object([
                ("first_request_ms", .number(elapsedMs)),
                ("ok", .bool(ok)),
                ("picked", .string(picked)),
                ("run", .int(run)),
                ("stage", .string(stage)),
            ])
        )
    }
    return out
}

func speedSummary(
    search: [SpeedRun], click: [SpeedRun], scroll: [SpeedRun], find: [SpeedRun], answer: [SpeedRun],
    firstRequest: [JSONValue], out: URL
) -> String {
    var outText = ""
    for (name, runs) in [("search", search), ("click", click), ("scroll", scroll), ("find", find), ("answer", answer)] {
        let ok = runs.filter { $0.ok }.count
        let action = runs.compactMap { $0.actionMs }
        var stages: [String: Int] = [:]
        for run in runs { stages[run.stage, default: 0] += 1 }
        let stageText = stages.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        let timing: String
        if action.isEmpty {
            timing = "—"
        } else {
            timing = String(format: "%.0f / %.0f ms", pct(action, 0.5), pct(action, 0.95))
        }
        outText += String(
            format: "%@ %@ runs · ok %@ · action p50/p95 %@ · %@\n",
            padL(name, 7), "\(runs.count)", padL("\(ok)", 2), padR(timing, 16), stageText
        )
    }
    let times = firstRequest.compactMap { $0.get("first_request_ms")?.doubleValue }
    outText += String(
        format: "\nfirst request after launch (%d fresh processes): %.0f / %.0f ms\n",
        firstRequest.count, pct(times, 0.5), pct(times, 0.95)
    )
    outText += "wrote \(out.path)\n"
    return outText
}

/// A path inside the repository without the repository prefix, so results can
/// be committed; other paths keep only their file name.
func repoRelative(_ url: URL, root: URL) -> String {
    let path = url.standardizedFileURL.path
    let prefix = root.standardizedFileURL.path + "/"
    return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : url.lastPathComponent
}

/// Relative path → absolute against the current directory, absolute as-is.
public func resolveRelative(_ path: String) -> URL? {
    guard !path.isEmpty else { return nil }
    if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
    return URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).standardized
}

// ---------------------------------------------------------------------------
// Shared helpers
// ---------------------------------------------------------------------------

/// Linear-interpolation percentile, the same definition the baseline harness uses.
public func pct(_ xs: [Double], _ q: Double) -> Double {
    let sorted = xs.sorted()
    if sorted.isEmpty { return Double.nan }
    if sorted.count == 1 { return sorted[0] }
    let position = q * Double(sorted.count - 1)
    let lo = Int(position)
    let hi = min(lo + 1, sorted.count - 1)
    let frac = position - Double(lo)
    return sorted[lo] * (1.0 - frac) + sorted[hi] * frac
}

/// The bench machine stamp.
public func machine() -> String {
    func run(_ program: String, _ args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [program] + args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return "" }
        return (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let chip = run("sysctl", ["-n", "machdep.cpu.brand_string"])
    let version = run("sw_vers", ["-productVersion"])
    let swift = run("swift", ["--version"]).split(separator: "\n").first.map(String.init) ?? ""
    return "\(chip), macOS \(version), \(swift)"
}

public func today() -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/date")
    process.arguments = ["+%Y-%m-%d"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    do {
        try process.run()
    } catch {
        return ""
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return "" }
    return (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
}