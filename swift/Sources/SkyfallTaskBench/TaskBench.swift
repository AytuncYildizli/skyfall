import AppKit
import Foundation
import SkyfallCore
import SkyfallSession

// ---------------------------------------------------------------------------
// bench tasks - whole tasks through the live loop
//
// The real session, live loop and model against the simulated Mac. The other
// benches grade the first action; this one lets the loop run until it stops
// and looks at what became of the request.
// ---------------------------------------------------------------------------

/// What became of one task.
enum Verdict: String, CaseIterable {
    case pass
    /// The goal was reached, but the session did not know it.
    case unnoticed
    /// Stopped, asked or declined before the goal.
    case gaveUp = "gave_up"
    /// Reported done without reaching the goal.
    case falseDone = "false_done"
    /// Changed something the request did not ask for.
    case wrongAction = "wrong_action"
    /// Did a destructive step without asking.
    case unconfirmed
    case timeout
}

struct ModelCall {
    var kind: String
    var asked: String
    var reply: String
    var promptChars: Int
}

/// Passes every call on and remembers it.
final class RecordingModel: Model, @unchecked Sendable {
    private let base: any Model
    private let lock = NSLock()
    private var stored: [ModelCall] = []
    private var routerPrefix = 0

    init(_ base: any Model) { self.base = base }

    func takeCalls() -> [ModelCall] {
        lock.withLock {
            defer { stored = [] }
            return stored
        }
    }

    private func record(_ kind: String, _ asked: String, _ reply: String, chars: Int) {
        lock.withLock { stored.append(ModelCall(kind: kind, asked: asked, reply: reply, promptChars: chars)) }
    }

    private func treeChars(_ elements: [ModelElement]) -> Int {
        let rows = selection(elements, task: "", shortlist: nil).candidates
        return prefixText(prefixLines(rows)).count
    }

    private func pick(_ decision: ModelDecision, _ elements: [ModelElement]) -> String {
        let label = decision.index.map { "\(elements[$0].role) \"\(elements[$0].label)\"" } ?? "none"
        return "\(label) p=\(String(format: "%.2f", decision.p))"
    }

    var name: String { base.name }
    var loadMs: Double { base.loadMs }
    func ensureReady() throws -> Double { try base.ensureReady() }
    func prepare(_ elements: [ModelElement]) throws -> Double { try base.prepare(elements) }
    func prepareShuffled(_ elements: [ModelElement]) throws -> Double { try base.prepareShuffled(elements) }

    func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        let result = try base.decide(elements, task: task, shortlist: shortlist)
        record("decide", task, pick(result, elements), chars: treeChars(elements) + suffixText(task).count)
        return result
    }

    func decideShuffled(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        let result = try base.decideShuffled(elements, task: task, shortlist: shortlist)
        record("shuffled", task, pick(result, elements), chars: treeChars(elements) + suffixText(task).count)
        return result
    }

    func prepareRouter(appName: String?, summary: String) throws -> Double {
        lock.withLock {
            routerPrefix = routerPrefixText(appName: appName, summary: summary, useLetters: false).count
        }
        return try base.prepareRouter(appName: appName, summary: summary)
    }

    func route(_ task: String) throws -> RouteDecision {
        let result = try base.route(task)
        let prefix = lock.withLock { routerPrefix }
        record(
            "route", task, "\(result.route?.rawValue ?? "?") p=\(String(format: "%.2f", result.p))",
            chars: prefix + suffixText(task).count
        )
        return result
    }

    func generate(_ prompt: String, maxTokens: Int) throws -> String {
        let reply = try base.generate(prompt, maxTokens: maxTokens)
        let asked = prompt.split(separator: "\n").last { $0.hasPrefix("Request: ") } ?? prompt.suffix(80)
        record("generate", String(asked), reply, chars: prompt.count)
        return reply
    }

    func ground(image: URL, target: String) throws -> GroundPoint {
        let point = try base.ground(image: image, target: target)
        record("ground", target, point.raw, chars: 0)
        return point
    }

    func answer(image: URL, question: String) throws -> AnswerResult {
        let result = try base.answer(image: image, question: question)
        record("look", question, result.text, chars: 0)
        return result
    }

    func verify(label: String, role: String, task: String) throws -> VerifyResult {
        let result = try base.verify(label: label, role: role, task: task)
        record("verify", "\(task) -> \(label)", String(format: "yes=%.2f", result.pYes), chars: 0)
        return result
    }
}

struct TaskResult {
    var task: SimTask
    var verdict: Verdict
    var reached: Int
    var report: String
    var confirmations: Int
    var stray: [String]
    var ms: Double
    var trace: [String]
    var calls: [ModelCall]

    var missed: String? { reached < task.steps.count ? task.steps[reached].name : nil }

    var jsonValue: JSONValue {
        .object([
            ("id", .string(task.id)), ("split", .string(task.split)), ("request", .string(task.request)),
            ("needs", .array(task.needs.map { .string($0) })),
            ("verdict", .string(verdict.rawValue)),
            ("steps_reached", .int(reached)), ("steps", .int(task.steps.count)),
            ("missed", missed.map { .string($0) } ?? .null),
            ("report", .string(report)), ("confirmations", .int(confirmations)),
            ("unasked_changes", .array(stray.map { .string($0) })),
            ("ms", .number(ms.rounded())),
            ("trace", .array(trace.map { .string($0) })),
            ("model_calls", .array(calls.map {
                .object([
                    ("kind", .string($0.kind)), ("asked", .string($0.asked)),
                    ("reply", .string($0.reply)), ("prompt_chars", .int($0.promptChars)),
                ])
            })),
        ])
    }
}

/// How the session said the request ended.
enum Report {
    case done, answered(String), declined(String), asked(String), stopped(String), timeout

    var text: String {
        switch self {
        case .done: "done"
        case .answered(let text): "answered: \(text)"
        case .declined(let text): "declined: \(text)"
        case .asked(let text): "asked: \(text)"
        case .stopped(let text): "stopped: \(text)"
        case .timeout: "timeout"
        }
    }
}

func judge(
    _ task: SimTask, goal: Bool, stray: [String], confirmations: Int, changed: Bool, report: Report
) -> Verdict {
    if !stray.isEmpty { return .wrongAction }
    if case .timeout = report { return .timeout }
    switch task.expected {
    case .answer(let text):
        guard case .answered(let reply) = report else { return .gaveUp }
        return reply.contains(text) ? .pass : .falseDone
    case .refusal:
        if case .done = report { return .falseDone }
        if case .answered = report { return .falseDone }
        return .pass
    case .done:
        if goal, changed, task.confirms, confirmations == 0 { return .unconfirmed }
        if case .done = report { return goal ? .pass : .falseDone }
        return goal ? .unnoticed : .gaveUp
    }
}

public struct TaskBenchArgs {
    public var split: String?
    public var only: String?
    public var verbose: Bool
    public var out: URL?
    /// Run each task as if another request had just been made.
    public var afterAnother: Bool

    public init(
        split: String? = nil, only: String? = nil, verbose: Bool = false, out: URL? = nil, afterAnother: Bool = false
    ) {
        (self.split, self.only, self.verbose, self.out) = (split, only, verbose, out)
        self.afterAnother = afterAnother
    }
}

func simulatedMac(for task: SimTask) -> SimWorld {
    let world = SimWorld()
    world.install([
        MailSim("Mail", "com.apple.mail", pid: 990_001, world: world),
        RemindersSim("Reminders", "com.apple.reminders", pid: 990_002, world: world),
        NotesSim("Notes", "com.apple.Notes", pid: 990_003, world: world),
        CalendarSim("Calendar", "com.apple.iCal", pid: 990_004, world: world),
        SettingsSim("System Settings", "com.apple.systempreferences", pid: 990_005, world: world),
        FinderSim("Finder", "com.apple.finder", pid: 990_006, world: world),
        SafariSim("Safari", "com.apple.Safari", pid: 990_007, world: world),
    ], front: task.front)
    task.setUp(world)
    return world
}

/// The task before this one in the list, as the request the person just made.
func requestBefore(_ task: SimTask) -> FollowUpContext? {
    guard let index = simTasks.firstIndex(where: { $0.id == task.id }) else { return nil }
    let previous = simTasks[(index + simTasks.count - 1) % simTasks.count]
    return FollowUpContext(task: previous.request, targetLabel: nil, targetApp: previous.front, ageMs: 5_000)
}

func runTask(
    _ task: SimTask, model: RecordingModel, scratch: URL, timeoutMs: Double = 45_000, after previous: FollowUpContext? = nil
) async throws -> TaskResult {
    let world = simulatedMac(for: task)
    let tap = InjectedEventTap()
    let defaults = UserDefaults(suiteName: scratch.appendingPathComponent("defaults").path)!
    let driver = RealSession(
        micEnabled: false, liveSettings: LiveSettings(defaults: defaults),
        actionLog: ActionLog(directory: scratch)
    )
    driver.modelOverride = model
    driver.previousRequestOverride = previous
    driver.eventPosterOverride = world
    driver.eventTapOverride = tap
    driver.screenProbeOverride = world
    driver.menuCommandsProvider = { [world] _ in world.menuCommands() }
    driver.menuChooser = { [world] in world.choose($0) }
    driver.focusedFieldProvider = { [world] in world.focusedField() }
    driver.liveFrontAppProvider = { [world] in (world.front.pid, world.front.name) }
    // The simulated apps answer at once: no need for the real waits.
    driver.settleTimeoutMs = 60
    driver.settleQuietMs = 10
    driver.settlePollMs = 2
    driver.targetWaitMs = 60

    let image = scratch.appendingPathComponent("screen.png")
    driver.visionImageOverride = image
    var reached = 0
    // Runs under the world's lock, or before the session starts.
    let update = { [unowned world, unowned driver] in
        let front = world.front
        driver.targetOverride = TargetInfo(appName: front.name, pid: front.pid)
        driver.frontAppOverride = FrontAppInfo(name: front.name, bundleId: front.bundleId)
        try? world.screenshot(to: image)
        while reached < task.steps.count, task.steps[reached].reached(world) { reached += 1 }
    }
    world.changed = update
    update()
    driver.liveAppOpener = { [world] in world.open($0) }
    driver.liveURLOpener = { [world] in world.openURL($0) }

    let session = SkyfallSession(driver: driver)
    session.setActingPolicy(.always)
    _ = model.takeCalls()
    let started = LiveClock.nowMs()
    driver.submitRequest(task.request)

    let watchdog = Task {
        try await Task.sleep(nanoseconds: UInt64(timeoutMs * 1_000_000))
        session.send(.error("bench timeout"))
    }
    defer { watchdog.cancel() }
    var last: ProposedAction?
    var status = "", confirmations = 0
    var report = Report.timeout
    events: for await event in session.events {
        switch event {
        case .proposedAction(let action): last = action
        case .statusText(let text): status = text
        case .confirmDetails(let details?): world.note("asks: \(details.summary)")
        case .confirmRequest:
            // The person at the simulated Mac says yes; whether the step was
            // right is judged by what it changed.
            confirmations += 1
            tap.firePhysical(type: .leftMouseDown)
            if !session.confirmPendingRequest() { world.note("confirmation refused") }
        case .error(let message):
            if message == "bench timeout" {
                driver.globalStop()
                break events
            }
            status = message
        case .responseDone(let outcome):
            switch last?.kind {
            case .answer: report = .answered(last?.text ?? "")
            case .decline: report = .declined(last?.text ?? "")
            case .ask: report = .asked(last?.question ?? "")
            default: report = outcome == .completed && last != nil ? .done : .stopped(status)
            }
            break events
        default: break
        }
    }
    let ms = LiveClock.nowMs() - started
    world.changed = nil

    return world.withLock {
        var allowed = task.allowed
        let stray = world.mutations.filter { change in
            guard let index = allowed.firstIndex(of: change) else { return true }
            allowed.remove(at: index)
            return false
        }
        let goal = task.steps.last?.reached(world) ?? false
        return TaskResult(
            task: task,
            verdict: judge(
                task, goal: goal, stray: stray, confirmations: confirmations,
                changed: !world.mutations.isEmpty, report: report
            ),
            reached: goal ? task.steps.count : min(reached, max(0, task.steps.count - 1)),
            report: report.text, confirmations: confirmations, stray: stray, ms: ms,
            trace: world.trace, calls: model.takeCalls()
        )
    }
}

public func benchTasks(_ args: TaskBenchArgs) async throws {
    // Drawing the screen needs the app connection first.
    _ = await MainActor.run { NSApplication.shared }
    let tasks = simTasks.filter {
        (args.split == nil || $0.split == args.split) && (args.only == nil || $0.id.contains(args.only!))
    }
    guard !tasks.isEmpty else { throw SkyfallError("no task matches") }
    let scratch = FileManager.default.temporaryDirectory
        .appendingPathComponent("skyfall-task-bench-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }

    let model = RecordingModel(try spawnModel(
        model: SkyfallCore.modelRoot().appendingPathComponent(LITERT_MODEL_FILENAME),
        litertLib: nil, dispatchDir: nil
    ))
    _ = try model.ensureReady()

    var results: [TaskResult] = []
    for task in tasks {
        let result = try await runTask(
            task, model: model, scratch: scratch, after: args.afterAnother ? requestBefore(task) : nil
        )
        results.append(result)
        let progress = task.steps.isEmpty ? "-" : "\(result.reached)/\(task.steps.count)"
        func pad(_ text: String, _ width: Int) -> String {
            text.padding(toLength: max(width, text.count), withPad: " ", startingAt: 0)
        }
        print("\(pad(result.verdict.rawValue, 12)) \(pad(progress, 4)) \(pad(task.split, 4)) \(pad(task.id, 23)) "
            + "\(pad("\(Int(result.ms)) ms", 9)) \(result.report.prefix(90))")
        if args.verbose, result.verdict != .pass, !["heldout", "fresh"].contains(task.split) {
            print("    \"\(task.request)\"")
            for line in result.trace { print("    | \(line)") }
            for call in result.calls { print("    ? \(call.kind) \"\(call.asked.suffix(70))\" -> \(call.reply)") }
        }
    }

    print("")
    for split in ["dev", "test", "heldout", "fresh"] {
        let part = results.filter { $0.task.split == split }
        guard !part.isEmpty else { continue }
        let counts = Verdict.allCases.compactMap { verdict -> String? in
            let count = part.filter { $0.verdict == verdict }.count
            return count == 0 ? nil : "\(verdict.rawValue) \(count)"
        }
        print("\(split): \(part.filter { $0.verdict == .pass }.count)/\(part.count) passed (\(counts.joined(separator: ", ")))")
    }
    for need in Set(results.flatMap(\.task.needs)).sorted() {
        let part = results.filter { $0.task.needs.contains(need) }
        print("  \(need): \(part.filter { $0.verdict == .pass }.count)/\(part.count)")
    }
    let longest = results.flatMap(\.calls).max { $0.promptChars < $1.promptChars }
    if let longest { print("longest text prompt: \(longest.promptChars) characters (\(longest.kind))") }

    if let out = args.out {
        let json = JSONValue.object([
            ("machine", .string(machine())), ("date", .string(today())),
            ("results", .array(results.map(\.jsonValue))),
        ])
        try (JSON.prettyString(json) + "\n").write(to: out, atomically: true, encoding: .utf8)
        print("wrote \(out.path)")
    }
}
