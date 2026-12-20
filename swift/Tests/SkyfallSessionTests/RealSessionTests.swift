import AppKit
import CoreGraphics
import Foundation
import Testing
import SkyfallCore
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
    var generateReply = "fake answer"
    /// When set, the first model call waits on it before answering
    /// (cancellation test); the consistency check runs after the signal.
    var gate: DispatchSemaphore?
    private var gatedCalls = 0

    private func awaitGate() {
        if gatedCalls == 0 { gate?.wait() }
        gatedCalls += 1
    }

    func ensureReady() throws -> Double { loadMs }
    func prepare(_ elements: [ModelElement]) throws -> Double { 0.5 }
    func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        decideCounter += 1
        awaitGate()
        return decideResult
    }
    func ground(image: URL, target: String) throws -> GroundPoint { groundResult }
    func prepareShuffled(_ elements: [ModelElement]) throws -> Double { 0 }
    func decideShuffled(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        awaitGate()
        return shuffledResult
    }
    func prepareRouter(appName: String?, summary: String) throws -> Double { 0 }
    func route(_ task: String) throws -> RouteDecision { routeDecision }
    func generate(_ prompt: String, maxTokens: Int) throws -> String { generateReply }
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
        let suiteName = "skyfall.session.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let logDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-session-log-\(UUID().uuidString)")
        let driver = RealSession(
            micEnabled: false,
            liveSettings: LiveSettings(defaults: defaults),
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

    @Test("An irreversible task asks for confirmation, then completes")
    func confirmation() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 0, p: 0.97)
        let (session, driver) = makeSession(model: model)
        let collector = startCollecting(session)

        // "delete" is irreversible → the proposed action needs confirmation.
        driver.submitRequest("Delete the Q3 receipts")
        try await collector.waitUntil { $0.contains { if case .confirmRequest = $0 { true } else { false } } }

        let events = collector.all
        let action = events.lastProposedAction()!
        #expect(action.needsConfirmation)
        #expect(events.lastResponse() == nil) // pending, not done

        session.confirmPendingRequest()
        try await collector.waitUntil { $0.lastResponse() != nil }
        #expect(collector.all.lastResponse() == .completed)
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
        #expect(collector.all.first?.state { $0 == .micMuted } != nil)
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
        try await collector.waitUntil { $0.contains { if case .confirmRequest = $0 { true } else { false } } }
        session.confirmPendingRequest()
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
}

private extension SessionEvent {
    func state(_ match: (SessionState) -> Bool) -> SessionState? {
        if case let .state(state) = self, match(state) { return state }
        return nil
    }
}