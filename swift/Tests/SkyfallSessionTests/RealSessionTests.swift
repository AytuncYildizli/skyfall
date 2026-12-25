import AppKit
import CoreGraphics
import Foundation
import Testing
import SkyfallCore
import SkyfallVoice
@testable import SkyfallSession

// ---------------------------------------------------------------------------
// RealSession — the cascade pipeline behind the event stream, driven with a
// fake model and the Safari fixture tree (no Gemma, no microphone).
// ---------------------------------------------------------------------------

/// A model that answers from configuration: `decide` returns `decideResult`,
/// optionally blocking on `gate` first; `ground` returns `groundResult`.
final class FakeModel: Model, @unchecked Sendable {
    var name: String { "fake" }
    var loadMs: Double { 1.0 }

    var decideResult = ModelDecision(index: nil, p: 0)
    var groundResult = GroundPoint(y: 500, x: 500, raw: "fake")
    /// How often `decide` was called: the speculation seam's observable.
    private var decideCounter = 0
    var decideCalls: Int { decideCounter }
    /// The router's answer; the click route then calls `decide`.
    var routeDecision = RouteDecision(route: .click, p: 0.95)
    /// The consistency check's answer; the click route accepts `decide` only
    /// when this agrees.
    var shuffledResult = ModelDecision(index: nil, p: 0)
    /// Ordered `decide` answers popped before `decideResult` (the differs
    /// test: the speculation's decision, then the final's own).
    var decideQueue: [ModelDecision] = []
    /// Ordered `decideShuffled` answers popped before `shuffledResult`.
    var shuffledQueue: [ModelDecision] = []
    var generateReply = "fake answer"
    /// Ordered `generate` answers popped before `generateReply`.
    var generateQueue: [String] = []
    /// Picks from the offered elements by content, before the presets.
    var picker: (([ModelElement], String) -> Int?)?
    private(set) var tasks: [String] = []
    private(set) var prepareCalls = 0
    /// When set, the first model call waits on it before answering
    /// (cancellation test); the consistency check runs after the signal.
    var gate: DispatchSemaphore?
    private var gatedCalls = 0

    private func awaitGate() {
        if gatedCalls == 0 { gate?.wait() }
        gatedCalls += 1
    }

    func ensureReady() throws -> Double { loadMs }
    func prepare(_ elements: [ModelElement]) throws -> Double { prepareCalls += 1; return 0.5 }
    func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        decideCounter += 1
        tasks.append(task)
        awaitGate()
        if let picker { return ModelDecision(index: picker(elements, task), p: 0.97) }
        if !decideQueue.isEmpty { return decideQueue.removeFirst() }
        return decideResult
    }
    func ground(image: URL, target: String) throws -> GroundPoint { groundResult }
    func prepareShuffled(_ elements: [ModelElement]) throws -> Double { 0 }
    func decideShuffled(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        awaitGate()
        if let picker { return ModelDecision(index: picker(elements, task), p: 0.97) }
        if !shuffledQueue.isEmpty { return shuffledQueue.removeFirst() }
        return shuffledResult
    }
    func prepareRouter(appName: String?, summary: String) throws -> Double { 0 }
    func route(_ task: String) throws -> RouteDecision { routeDecision }
    func generate(_ prompt: String, maxTokens: Int) throws -> String {
        return generateQueue.isEmpty ? generateReply : generateQueue.removeFirst()
    }
    /// A reply written in pieces: each is the whole text so far. `onPart` runs
    /// after a piece was passed on.
    var replyParts: [String] = []
    var onPart: ((Int) -> Void)?
    func generate(_ prompt: String, maxTokens: Int, progress: ReplyProgress?) throws -> String {
        for (index, part) in replyParts.enumerated() {
            progress?(part)
            onPart?(index)
        }
        return try generate(prompt, maxTokens: maxTokens)
    }
    /// The second opinion: how likely "yes, ask the person" is; nil fails.
    var doubt: Double? = 0
    private(set) var judged: [String] = []
    func judge(instructions: String, question: String, answers: [String]) throws -> [Double] {
        judged.append(question)
        guard let doubt else { throw SkyfallError("no opinion") }
        return [doubt, 1 - doubt]
    }
    func answer(image: URL, question: String) throws -> AnswerResult {
        AnswerResult(text: generateReply, firstTokenMs: 0, totalMs: 0)
    }
}

@Suite struct RealSessionTests {
    // MARK: Helpers

    private var repoRoot: URL { SkyfallCore.repoRoot() }

    /// A headless test process has no WindowServer connection until AppKit
    /// asks for one; the first CoreGraphics call (NSBitmapImageRep, NSImage)
    /// otherwise trips CGS_REQUIRE_INIT.
    private func initializeCoreGraphics() {
        _ = NSApplication.shared
    }

    private func makeSession(model: FakeModel? = nil) -> (SkyfallSession, RealSession) {
        initializeCoreGraphics()
        // A path, not a name: a named suite leaves a file in ~/Library/Preferences
        // even after its domain is removed.
        let suiteName = NSTemporaryDirectory() + "skyfall.session.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let logDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-session-log-\(UUID().uuidString)")
        let settings = LiveSettings(defaults: defaults)
        // No tap and no poster here: these sessions must never act.
        settings.policy = .showOnly
        let driver = RealSession(
            micEnabled: false,
            liveSettings: settings,
            actionLog: ActionLog(directory: logDir)
        )
        driver.treeFileOverride = repoRoot.appendingPathComponent("bench/everyday/safari_tree.txt")
        if let model { driver.modelOverride = model }
        let session = SkyfallSession(driver: driver)
        return (session, driver)
    }

    /// A 2×2 PNG for the vision stage's screen override.
    private func writeTinyPNG() throws -> URL {
        initializeCoreGraphics()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-session-tests-vision.png")
        if !FileManager.default.fileExists(atPath: url.path) {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 8, bitsPerPixel: 32
            )!
            let data = rep.representation(using: .png, properties: [:])!
            try data.write(to: url)
        }
        return url
    }

    private func stepsWithCurrentDetail(_ detail: String, in events: [SessionEvent]) -> Bool {
        events.allSteps().contains { steps in
            steps.contains { $0.status == .current && $0.detail == detail }
        }
    }

    // MARK: Stages

    @Test("Rule stage: 'Reload this page' hits the fixture tree without a model")
    func ruleStage() async throws {
        let (session, driver) = makeSession()
        // The instant layer reads the front app for the keymap; the headless
        // runner's frontmost app is unpredictable, so pin it.
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        let collector = startCollecting(session)

        driver.submitRequest("Reload this page")
        try await collector.waitUntil { $0.lastResponse() != nil }
        let events = collector.all

        // Event order: request → target → steps → proposal → done.
        let requestIndex = events.firstIndexSatisfying { if case .requestStarted = $0 { true } else { false } }!
        let targetIndex = events.firstIndexSatisfying { if case .target = $0 { true } else { false } }!
        let proposedIndex = events.firstIndexSatisfying { if case .proposedAction = $0 { true } else { false } }!
        let doneIndex = events.firstIndexSatisfying { if case .responseDone = $0 { true } else { false } }!
        #expect(requestIndex < targetIndex)
        #expect(targetIndex < proposedIndex)
        #expect(proposedIndex < doneIndex)

        // The steps, "Find target" completed with the rule stage and the
        // instant layer's keymap hit as the current step.
        let lastSteps = events.allSteps().last!
        #expect(lastSteps == [
            Step(title: "Understand", status: .completed),
            Step(title: "Find target", status: .completed, detail: "rule"),
            Step(title: "⌘R", status: .current),
        ])

        let action = events.lastProposedAction()!
        #expect(action.kind == .key)
        #expect(action.keys == "⌘R")
        #expect(action.label == "⌘R")
        #expect(action.stage == .rule)
        #expect(!action.needsConfirmation)
        #expect(events.lastResponse() == .completed)
    }

    @Test("Model stage: a rule miss falls through to the model decision")
    func modelStage() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 0, p: 0.97)
        let (session, driver) = makeSession(model: model)
        let collector = startCollecting(session)

        driver.submitRequest("Open the weather forecast")
        try await collector.waitUntil { $0.lastResponse() != nil }
        let events = collector.all

        #expect(stepsWithCurrentDetail("model", in: events))
        let action = events.lastProposedAction()!
        #expect(action.stage == .model)
        #expect(action.p == 0.97)
        // Element 0 of the Safari fixture tree is whatever it is; the label
        // must be one of the tree's labels.
        #expect(events.allSteps().last!.contains { $0.detail == "model" })
        #expect(events.lastResponse() == .completed)
    }

    @Test("Vision stage: a model miss falls through to grounding")
    func visionStage() async throws {
        let model = FakeModel() // decide → none
        let (session, driver) = makeSession(model: model)
        // A tree without the target: the click route's model miss grounds
        // through vision when the task names a visible target.
        driver.treeFileOverride = repoRoot.appendingPathComponent(
            "bench/speed/safari_tree_no_search.txt"
        )
        driver.visionImageOverride = try writeTinyPNG()
        let collector = startCollecting(session)

        driver.submitRequest("Click the blue Search button")
        try await collector.waitUntil { $0.lastResponse() != nil }
        let events = collector.all

        #expect(events.allSteps().last!.contains { $0.detail == "vision" })
        let action = events.lastProposedAction()!
        #expect(action.stage == .vision)
        #expect(action.p == nil)
        #expect(action.visionTarget == "blue search")
        // No element label: the display label falls back to the grounding
        // target, which is what the card renders.
        #expect(action.label == "blue search")
        // 500/1000 of a 2×2 image is its centre.
        #expect(abs((action.point?.x ?? -1) - 1.0) < 0.001)
        #expect(abs((action.point?.y ?? -1) - 1.0) < 0.001)
        #expect(events.lastResponse() == .completed)
    }

    // MARK: Answers while they are written

    private func answeringModel() -> FakeModel {
        let model = FakeModel()
        model.routeDecision = RouteDecision(route: .answer, p: 0.97)
        model.replyParts = ["It", "It is", "It is a page"]
        model.generateReply = "It is a page about pizza."
        return model
    }

    private func answerTexts(_ events: [SessionEvent]) -> [String] {
        events.compactMap { if case .answerProgress(_, let text) = $0 { text } else { nil } }
    }

    @Test("An answer is shown while it is written, then replaced by the finished one")
    func answerProgress() async throws {
        let (session, driver) = makeSession(model: answeringModel())
        driver.answerUpdateMs = 0
        let collector = startCollecting(session)

        driver.submitRequest("what is this page about?")
        try await collector.waitUntil { $0.lastResponse() != nil }

        let events = collector.all
        #expect(answerTexts(events) == ["It", "It is", "It is a page"])
        #expect(events.lastProposedAction()?.text == "It is a page about pizza.")
        #expect(events.lastResponse() == .completed)

        var snapshot = SessionSnapshot()
        var shown: [String] = []
        for event in events {
            snapshot.apply(event)
            // The app takes a proposed action for the finished preview.
            if let partial = snapshot.partialAnswer {
                #expect(snapshot.proposedAction == nil)
                if shown.last != partial { shown.append(partial) }
            }
        }
        #expect(shown == ["It", "It is", "It is a page"])
        #expect(snapshot.partialAnswer == nil)
    }

    @Test("Fast text does not redraw the card for every token")
    func answerProgressIsPaced() async throws {
        let (session, driver) = makeSession(model: answeringModel())
        driver.answerUpdateMs = 60_000
        let collector = startCollecting(session)

        driver.submitRequest("what is this page about?")
        try await collector.waitUntil { $0.lastResponse() != nil }

        #expect(answerTexts(collector.all) == ["It"])
        #expect(collector.all.lastProposedAction()?.text == "It is a page about pizza.")
    }

    @Test("Nothing more is shown after a stop, though the model writes on")
    func answerStopped() async throws {
        let model = answeringModel()
        let (session, driver) = makeSession(model: model)
        driver.answerUpdateMs = 0
        model.onPart = { if $0 == 0 { session.cancelCurrentRequest() } }
        let collector = startCollecting(session)

        driver.submitRequest("what is this page about?")
        try await collector.waitUntil { $0.lastResponse() != nil }

        #expect(answerTexts(collector.all) == ["It"])
        #expect(collector.all.lastProposedAction() == nil)
        #expect(collector.all.lastResponse() == .cancelled)
    }

    @Test("An answer begun while the person speaks shows once their words are final")
    func speculativeAnswerProgress() async throws {
        let model = answeringModel()
        let reached = DispatchSemaphore(value: 0)
        let goOn = DispatchSemaphore(value: 0)
        model.onPart = { if $0 == 1 { reached.signal(); _ = goOn.wait(timeout: .now() + 10) } }
        let (session, driver) = makeSession(model: model)
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        driver.speculativeDecide = true
        driver.answerUpdateMs = 0
        let collector = startCollecting(session)

        // Only a request that starts with a verb is decided early.
        let question = "show me what this page is about"
        driver.handleDecodedPartial(question, decodeMs: 1, started: 0)
        driver.handleDecodedPartial(question, decodeMs: 1, started: 1)
        try await collector.waitUntil { _ in reached.wait(timeout: .now()) == .success }
        // Two pieces exist; the person is still speaking.
        #expect(answerTexts(collector.all).isEmpty)

        driver.submitRequest(question)
        // The text so far appears while the model is still held up.
        try await collector.waitUntil { self.answerTexts($0) == ["It is"] }
        #expect(collector.all.lastProposedAction() == nil)
        goOn.signal()
        try await collector.waitUntil { $0.lastResponse() != nil }

        #expect(driver.timeline?.speculation == "hit")
        #expect(answerTexts(collector.all) == ["It is", "It is a page"])
        #expect(collector.all.lastProposedAction()?.text == "It is a page about pizza.")
    }

    @Test("Text of another request, or after the end, is not shown")
    func strayAnswerText() {
        var snapshot = SessionSnapshot()
        snapshot.apply(.requestStarted(id: "2", text: "what is this?"))
        snapshot.apply(.answerProgress(requestId: "1", text: "old"))
        #expect(snapshot.partialAnswer == nil)
        snapshot.apply(.answerProgress(requestId: "2", text: "new"))
        #expect(snapshot.partialAnswer == "new")
        snapshot.apply(.requestStarted(id: "3", text: "and this?"))
        #expect(snapshot.partialAnswer == nil)
        snapshot.apply(.answerProgress(requestId: "3", text: "half an"))
        snapshot.apply(.responseDone(.cancelled))
        #expect(snapshot.partialAnswer == nil)
        snapshot.apply(.answerProgress(requestId: "3", text: "late"))
        #expect(snapshot.partialAnswer == nil)
    }

    // MARK: Cancellation

    @Test("Cancel during the model stage ends the request without a proposal")
    func cancelDuringModel() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        let gate = DispatchSemaphore(value: 0)
        model.gate = gate
        let (session, driver) = makeSession(model: model)
        let collector = startCollecting(session)

        driver.submitRequest("Open the weather forecast")
        try await collector.waitUntil(timeout: 15) { events in
            stepsWithCurrentDetail("model", in: events)
        }
        session.cancelCurrentRequest()
        gate.signal()

        try await collector.waitUntil { $0.lastResponse() != nil }
        let events = collector.all
        #expect(events.lastResponse() == .cancelled)
        #expect(events.lastProposedAction() == nil)
        // "Preview action" never became a step.
        #expect(!events.allSteps().contains { $0.contains { $0.title == "Preview action" } })
        #expect(events.state { $0 == .stopping } == .stopping)
    }

    // MARK: Confirmation

    @Test("Only showing: a risky action is flagged, shown and never asked about")
    func showOnlyNeverConfirms() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 0, p: 0.97)
        let (session, driver) = makeSession(model: model)
        let collector = startCollecting(session)

        driver.submitRequest("Delete the Q3 receipts")
        try await collector.waitUntil { $0.lastResponse() != nil }
        #expect(collector.all.lastProposedAction()?.needsConfirmation == true)
        #expect(!collector.all.contains { if case .confirmRequest = $0 { true } else { false } })
        #expect(collector.all.lastResponse() == .completed)
        #expect(session.snapshot.shownOnly)
    }

    // MARK: Mic state

    @Test("A muted mic reports micMuted at start")
    func micMutedAtStart() async throws {
        let (session, driver) = makeSession()
        // The session holds the driver weakly; keep it alive for the run.
        defer { withExtendedLifetime(driver) {} }
        let collector = startCollecting(session)

        await session.start()
        try await collector.waitUntil {
            $0.state { $0 == .micMuted } != nil
        }
        #expect(!collector.all.contains { if case .state(.listening) = $0 { true } else { false } })
        #expect(session.currentDriver === driver)
    }

    @Test("submitRequest ignores an empty or duplicate request")
    func requestGuards() async throws {
        let (session, driver) = makeSession()
        let collector = startCollecting(session)

        driver.submitRequest("   ")
        #expect(collector.all.isEmpty) // nothing emitted yet; wait below

        // A request in flight blocks a second submit.
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        let gate = DispatchSemaphore(value: 0)
        model.gate = gate
        driver.modelOverride = model

        driver.submitRequest("Open the weather forecast")
        try await collector.waitUntil { stepsWithCurrentDetail("model", in: $0) }
        driver.submitRequest("Open something else")
        gate.signal()
        try await collector.waitUntil { $0.lastResponse() != nil }

        // Exactly one requestStarted: the second submit was ignored.
        let starts = collector.all.eventsSatisfying { if case .requestStarted = $0 { true } else { false } }
        #expect(starts.count == 1)
    }

    // MARK: Speculation (round 10)

    @Test("isCompleteRequest: grammar parse or verb plus object")
    func completeRequestGate() {
        #expect(isCompleteRequest("open calculator"))
        #expect(isCompleteRequest("delete the Q3 receipts"))
        #expect(isCompleteRequest("Reload this page"))
        #expect(!isCompleteRequest("the blue"))
        #expect(!isCompleteRequest(""))
    }

    @Test("A stable partial speculates and the matching final reuses the result")
    func speculationHit() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 0, p: 0.97)
        let (session, driver) = makeSession(model: model)
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        driver.speculativeDecide = true
        let collector = startCollecting(session)

        // Two identical partials: stable, and a complete request - the
        // cascade runs in the background.
        driver.handleDecodedPartial("Open the weather forecast", decodeMs: 1, started: 0)
        driver.handleDecodedPartial("Open the weather forecast", decodeMs: 1, started: 1)

        driver.submitRequest("Open the weather forecast")
        try await collector.waitUntil { $0.lastResponse() != nil }

        let events = collector.all
        #expect(events.lastResponse() == .completed)
        #expect(driver.timeline?.speculation == "hit")
        // The final reused the speculation: decide ran once, for it.
        #expect(model.decideCalls == 1)
    }

    @Test("A differing partial cancels the speculation; the final runs the cascade")
    func speculationCancelledByDifferingPartial() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 0, p: 0.97)
        let (session, driver) = makeSession(model: model)
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        driver.speculativeDecide = true
        let collector = startCollecting(session)

        driver.handleDecodedPartial("Open the weather forecast", decodeMs: 1, started: 0)
        driver.handleDecodedPartial("Open the weather forecast", decodeMs: 1, started: 1)
        // The speculation runs in the background; let it finish.
        try await collector.waitUntil { _ in model.decideCalls >= 1 }
        // The utterance keeps growing: the running speculation is cancelled.
        driver.handleDecodedPartial("Open the weather forecast in Safari", decodeMs: 1, started: 2)
        #expect(driver.timeline?.speculation == "cancelled")

        driver.submitRequest("Open the weather forecast in Safari")
        try await collector.waitUntil { $0.lastResponse() != nil }

        #expect(collector.all.lastResponse() == .completed)
        #expect(driver.timeline?.speculation == "miss")
        // The final ran the cascade itself, on top of the cancelled one.
        #expect(model.decideCalls >= 2)
    }

    @Test("An irreversible request never speculates")
    func speculationSkipsIrreversible() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 0, p: 0.97)
        let (session, driver) = makeSession(model: model)
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        driver.speculativeDecide = true
        let collector = startCollecting(session)

        driver.handleDecodedPartial("Delete the Q3 receipts", decodeMs: 1, started: 0)
        driver.handleDecodedPartial("Delete the Q3 receipts", decodeMs: 1, started: 1)
        // Stable and complete, but "delete" is irreversible: no speculation.
        #expect(driver.timeline?.speculation == nil)
        #expect(model.decideCalls == 0)

        driver.submitRequest("Delete the Q3 receipts")
        try await collector.waitUntil { $0.lastResponse() != nil }
        #expect(collector.all.lastResponse() == .completed)
        #expect(model.decideCalls == 1)
    }

    // MARK: Target thumbnail (round 10b item 0)

    @Test("A thumbnail that never arrives in time does not delay the decision")
    func thumbnailOffCriticalPath() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 0, p: 0.97)
        let (session, driver) = makeSession(model: model)
        // The provider blocks until the test releases it: if the decision
        // waited for the thumbnail, the response could not finish first.
        final class Release: @unchecked Sendable {
            private let lock = NSLock()
            private var beganValue = false
            private var resumeValue: (@Sendable () -> Void)?
            var began: Bool { lock.withLock { beganValue } }
            /// Blocks until `resume`, recording the start atomically.
            func suspend() async {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    lock.withLock {
                        beganValue = true
                        resumeValue = { continuation.resume() }
                    }
                }
            }
            func resume() {
                lock.withLock { resumeValue?() }
            }
        }
        let release = Release()
        driver.thumbnailProvider = { _ in
            await release.suspend()
            return NSImage(size: NSSize(width: 4, height: 4))
        }
        let collector = startCollecting(session)

        driver.submitRequest("Open the weather forecast")
        // Completes while the provider is still blocked on the release.
        try await collector.waitUntil { $0.lastResponse() != nil }
        #expect(collector.all.lastResponse() == .completed)
        // The provider did run for the request's target, and was still blocked
        // when the response landed.
        try await collector.waitUntil { _ in release.began }
        release.resume()
        // The chip updates with the thumbnail once the image lands.
        try await collector.waitUntil { events in
            events.contains { event in
                if case let .target(info) = event { return info.windowThumbnail != nil }
                return false
            }
        }
    }

    // MARK: RequestGate - fillers, fragments, answers (round 10b item 1)

    @Test("The gate classifies fillers, answers, fragments and phrases")
    func requestGateClassification() async throws {
        #expect(RequestGate.isFiller("Okay."))
        #expect(RequestGate.isFiller("Yeah."))
        #expect(RequestGate.isFiller("Um, uh."))
        #expect(RequestGate.isFiller("And then."))
        #expect(RequestGate.isFiller("That's."))
        #expect(!RequestGate.isFiller("Okay. Open the calendar."))
        #expect(!RequestGate.isFiller("Press 7"))
        #expect(RequestGate.stripPreamble("Okay. Let's open the calendar up.") == "open the calendar up.")
        // No filler opens it: the speaker's text passes through unchanged.
        #expect(RequestGate.stripPreamble("Press 7") == "Press 7")
        #expect(RequestGate.stripPreamble("Okay. Press 7") == "Press 7")
        #expect(RequestGate.isAnswer("yes"))
        #expect(RequestGate.isAnswer("Yeah."))
        #expect(RequestGate.isAnswer("No"))
        #expect(!RequestGate.isAnswer("yes please"))
        #expect(RequestGate.isFragment("Show me"))
        #expect(RequestGate.isFragment("open the"))
        // An app name is a phrase: "the weather" alone is a request.
        #expect(!RequestGate.isFragment("the weather"))
        #expect(!RequestGate.isFragment("press 7"))
        #expect(!RequestGate.isFragment("open the calendar"))
        #expect(!RequestGate.isFragment("zoom in"))
    }

    @Test("A filler-only final never becomes a request")
    func fillerDropped() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 0, p: 0.97)
        let (session, driver) = makeSession(model: model)
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        driver.speculativeDecide = true
        let collector = startCollecting(session)

        // A stable filler partial: complete or not, the filler gate keeps it
        // from ever speculating.
        driver.handleDecodedPartial("Okay.", decodeMs: 1, started: 0)
        driver.handleDecodedPartial("Okay.", decodeMs: 1, started: 1)
        #expect(driver.timeline?.speculation == nil)
        #expect(model.decideCalls == 0)

        driver.routeFinal("Okay.")
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(requestTexts(collector.all).isEmpty)
        #expect(model.decideCalls == 0)
    }

    @Test("A fragment is held for the join window and joined by the next final")
    func fragmentJoin() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 0, p: 0.97)
        let (session, driver) = makeSession(model: model)
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        let collector = startCollecting(session)

        driver.routeFinal("Show me")
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(requestTexts(collector.all).isEmpty)

        // The held fragment keeps showing as the live transcript.
        driver.handleDecodedPartial("Show me the weather", decodeMs: 1, started: 2)
        try await collector.waitUntil { events in
            events.contains {
                if case let .transcriptPartial(shown) = $0, shown == "Show me" { return true }
                return false
            }
        }

        // The next final joins: one request, the joined text. The gate keeps
        // the speaker's text when no filler opens it.
        driver.routeFinal("the weather")
        try await collector.waitUntil { events in
            events.contains { if case .requestStarted = $0 { true } else { false } }
        }
        #expect(requestTexts(collector.all) == ["Show me the weather"])
    }

    @Test("A held fragment goes through when the window passes, unless speech resumed")
    func fragmentRelease() async throws {
        // The window passes with no speech: the fragment is the request.
        let (session, driver) = makeSession()
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        driver.joinWindowMs = 300
        let collector = startCollecting(session)
        driver.routeFinal("Show me")
        try await collector.waitUntil { events in
            events.contains { if case .requestStarted = $0 { true } else { false } }
        }
        #expect(requestTexts(collector.all) == ["Show me"])

        // Speech resumed inside the window: the timer must not release it,
        // and the next final joins.
        let (session2, driver2) = makeSession()
        driver2.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        driver2.joinWindowMs = 300
        let collector2 = startCollecting(session2)
        driver2.routeFinal("Show me")
        driver2.noteSpeechResumed()
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(requestTexts(collector2.all).isEmpty)
        driver2.routeFinal("the weather")
        try await collector2.waitUntil { events in
            events.contains { if case .requestStarted = $0 { true } else { false } }
        }
        #expect(requestTexts(collector2.all) == ["Show me the weather"])
    }

    @Test("The join window runs from the segment close, not the decode start")
    func joinWindowFromEndpoint() async throws {
        let (session, driver) = makeSession()
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        driver.joinWindowMs = 700
        // The segment closed 500 ms ago: ~200 ms of the window are left.
        let timeline = UtteranceTimeline()
        timeline.noteEndpoint(at: timeline.mark(uptimeMs()) - 500)
        driver.timeline = timeline
        let collector = startCollecting(session)
        let started = uptimeMs()
        driver.routeFinal("Show me")
        // Wait for the release instead of sleeping a fixed time (slow CI
        // runners), then check it came well before the full 700 ms window.
        try await collector.waitUntil(timeout: 3) { events in
            events.contains { if case .requestStarted = $0 { true } else { false } }
        }
        let elapsed = uptimeMs() - started
        #expect(requestTexts(collector.all) == ["Show me"])
        #expect(elapsed < 650, "released after \(Int(elapsed)) ms; the remaining window was ~200 ms")
    }

    @Test("The timeline keeps what was said only when that is turned on")
    func timelineText() {
        let timeline = UtteranceTimeline()
        timeline.noteFinal(at: uptimeMs(), decodeMs: 1, text: "Type my secret plan", textEnabled: false)
        timeline.noteDecision(
            requestText: "type my secret plan", stage: "grammar", plan: [.type(text: "my secret plan")]
        )
        let line = JSON.stringify(timeline.makeRecord(textEnabled: false).jsonValue)
        #expect(!line.contains("secret"))
        #expect(line.contains("grammar"))

        let full = timeline.makeRecord(textEnabled: true)
        #expect(full.requestText == "type my secret plan")
        #expect(full.decisionPlan == [.type(text: "my secret plan")])
    }

    @Test("A fragment held after the audio feed ended goes through at once")
    func fragmentAfterEndOfAudio() async throws {
        // The feed ended: nothing can join the fragment, so it does not wait
        // out the window (round 11b item 7 - the whole latency tail of the
        // natural set was fragments held across a clip's end of audio).
        let (session, driver) = makeSession()
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        driver.joinWindowMs = 300
        let collector = startCollecting(session)
        await driver.endOfAudio()
        driver.routeFinal("Show me")
        try await collector.waitUntil { events in
            events.contains { if case .requestStarted = $0 { true } else { false } }
        }
        #expect(requestTexts(collector.all) == ["Show me"])
    }

    @Test("An ask's question stays pending: the next yes/no is its answer")
    func answerToAsk() async throws {
        let model = FakeModel()
        model.routeDecision = RouteDecision(route: .ask, p: 0.9)
        let (session, driver) = makeSession(model: model)
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        let collector = startCollecting(session)

        // The model routes to ask: the decision carries the question, the
        // request completes, but the question stays pending. (Nothing on
        // screen is named "forecast", so the display rule stays out.)
        driver.submitRequest("Show me the forecast")
        try await collector.waitUntil { $0.lastResponse() != nil }
        #expect(collector.all.lastResponse() == .completed)

        // The yes/no final answers the ask. This ask proposes no element, so
        // the user is told to say the request again; a second yes is a filler.
        #expect(driver.consumeAnswer("Yeah."))
        try await collector.waitUntil { events in
            events.contains { if case let .statusText(t) = $0 { t.contains("Say the whole request again") } else { false } }
        }
        driver.routeFinal("Yeah.")
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(requestTexts(collector.all).count == 1)
    }

    @Test("Yes to \"Did you mean <element>?\" clicks that element; no cancels")
    func answerToElementAsk() async throws {
        for answer in ["Yes.", "No."] {
            let model = FakeModel()
            model.routeDecision = RouteDecision(route: .click, p: 0.95)
            // The pick and the shuffled-tree check disagree: the safety step
            // asks about the picked element instead of clicking it.
            model.decideResult = ModelDecision(index: 0, p: 0.97)
            model.shuffledResult = ModelDecision(index: 1, p: 0.97)
            let (session, driver) = makeSession(model: model)
            driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
            let collector = startCollecting(session)

            driver.submitRequest("Open the weather forecast")
            try await collector.waitUntil { $0.lastResponse() != nil }
            #expect(driver.consumeAnswer(answer))
            if answer == "Yes." {
                try await collector.waitUntil { requestTexts($0).count == 2 }
                let second = requestTexts(collector.all)[1]
                #expect(second.hasPrefix("click "))
            } else {
                try await collector.waitUntil { events in
                    events.contains { if case let .statusText(t) = $0 { t.contains("cancelled") } else { false } }
                }
                #expect(requestTexts(collector.all).count == 1)
            }
        }
    }

    @Test("The gate keeps \"right\" commands, the speaker's casing, and pronoun endings")
    func requestGateReviewFixes() async throws {
        // "right" opening a command is a command word; "Right." as its own
        // sentence is an acknowledgement.
        #expect(RequestGate.stripPreamble("Right click the file") == "Right click the file")
        #expect(RequestGate.stripPreamble("Right-click the file") == "Right-click the file")
        #expect(RequestGate.stripPreamble("Okay, right-click the file") == "right-click the file")
        #expect(RequestGate.stripPreamble("Right\u{2014}open Safari") == "open Safari")
        #expect(RequestGate.stripPreamble("Okay, right arrow") == "right arrow")
        #expect(!RequestGate.isFiller("right arrow"))
        #expect(RequestGate.isFiller("Right."))
        #expect(RequestGate.isFiller("Okay, right."))
        #expect(RequestGate.stripPreamble("Right. Delete the Q3 receipts.") == "Delete the Q3 receipts.")
        #expect(RequestGate.stripPreamble("Okay, right, open Safari") == "open Safari")
        // Stripping a filler keeps the rest verbatim: case and punctuation.
        #expect(RequestGate.stripPreamble("Okay, type Dear John, thanks.") == "type Dear John, thanks.")
        #expect(RequestGate.stripPreamble("So, um, open Safari.") == "open Safari.")
        #expect(RequestGate.stripPreamble("Okay.") == "")
        // A command ending on an object pronoun is complete; "show me" is not.
        #expect(!RequestGate.isFragment("close it"))
        #expect(!RequestGate.isFragment("delete this"))
        #expect(!RequestGate.isFragment("undo that"))
        #expect(!RequestGate.isFragment("select all of them"))
        #expect(RequestGate.isFragment("Show me"))
    }

    @Test("A held fragment expires instead of joining a much later utterance")
    func heldFragmentExpires() async throws {
        let (session, driver) = makeSession()
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        driver.joinWindowMs = 100
        driver.maxHoldMs = 300
        let collector = startCollecting(session)

        // Speech resumed (a cough) but produced no final: the timer keeps the
        // fragment past its window, and the hard limit drops it.
        driver.routeFinal("Show me")
        driver.noteSpeechResumed()
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(requestTexts(collector.all).isEmpty)

        driver.routeFinal("open Safari")
        try await collector.waitUntil { requestTexts($0).count == 1 }
        #expect(requestTexts(collector.all) == ["open Safari"])
    }

    @Test("A speculative decision whose partial differs from the final is never shown")
    func speculationDiffersNeverShown() async throws {
        let model = FakeModel()
        // The round 10 speculation run flagged two files whose stable partial
        // was not the final's, so the speculation's decision would have shown
        // a different element: `everyday-8` pink ("zoom in") and `everyday-9`
        // clean ("type hello world"). "zoom in" is an instant-layer command -
        // the rule stage decides it without a model call - so the test uses a
        // rule miss on both sides: the speculation decides element e0 from
        // the partial, the final decides element e1, and only e1 may show.
        model.decideQueue = [ModelDecision(index: 0, p: 0.97), ModelDecision(index: 1, p: 0.97)]
        model.shuffledQueue = [ModelDecision(index: 0, p: 0.97), ModelDecision(index: 1, p: 0.97)]
        let (session, driver) = makeSession(model: model)
        driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        driver.speculativeDecide = true
        let collector = startCollecting(session)

        driver.handleDecodedPartial("Open the weather forecast", decodeMs: 1, started: 0)
        driver.handleDecodedPartial("Open the weather forecast", decodeMs: 1, started: 1)
        // The speculation finishes on the partial's words (element e0).
        try await collector.waitUntil { _ in model.decideCalls >= 1 }
        // The final differs: the speculation is discarded (miss + differs),
        // and the final's own decision - a different element - is what the
        // overlay shows.
        driver.submitRequest("Open the weather forecast in Safari")
        try await collector.waitUntil { $0.lastResponse() != nil }

        #expect(driver.timeline?.speculation == "miss")
        #expect(driver.timeline?.speculationDiffers == true)
        let action = collector.all.lastProposedAction()!
        // e1 is "Safari", not e0 "Apple": the discarded decision's element.
        #expect(action.label == "Safari")
        #expect(model.decideCalls == 2)
    }
}

/// The request texts the event stream saw, in order.
private func requestTexts(_ events: [SessionEvent]) -> [String] {
    events.compactMap { event in
        if case let .requestStarted(_, text) = event { return text }
        return nil
    }
}

private extension SessionEvent {
    func state(_ match: (SessionState) -> Bool) -> SessionState? {
        if case let .state(state) = self, match(state) { return state }
        return nil
    }
}