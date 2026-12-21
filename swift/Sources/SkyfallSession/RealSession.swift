import AVFoundation
import AppKit
import Foundation
import SkyfallCore
import SkyfallVoice

// ---------------------------------------------------------------------------
// RealSession — microphone + voice + the SkyfallCore cascade, as events
//
// A request arrives from the microphone (transcript final) or from the
// request field (typed). The request runs the cascade's stages itself, in
// the same order as `cascadeRun`, emitting an event at each stage boundary
// so the overlay shows the request's *actual* stages: Understand (request
// received) → Find target (rule / model / vision) → Preview action (the
// proposed click shown on screen). Stages that did not run never become
// steps. Preview is the default: nothing is injected unless live mode is on.
// ---------------------------------------------------------------------------

/// One in-flight request's mutable state (request pipeline + live plan).
final class ActiveRequest: @unchecked Sendable {
    let info: RequestInfo
    let cancelled = CancelFlag()
    private let lock = NSLock()

    // Confirmation.
    var pendingConfirm = false
    var confirmationIrreversible = false
    var confirmationGeneration = 0
    var confirmationTask: Task<Void, Never>?
    var hardwareProof: HardwareProof?
    var approvedIndex: Int?

    // Live plan.
    var plan: [PlannedAction] = []
    var planIndex = 0
    var target: TargetInfo?
    var decision: Decision?
    var expectedAppName: String?
    var expectedPid: Int32 = 0
    var actionCount = 0
    var currentTaskText: String
    var continuationText: String?
    /// Live mode re-reads the screen after a non-instant plan and decides
    /// the next step from the original request.
    var screenFollowUp = false
    var performedSummaries: [String] = []
    var lastActionSignature: String?
    var paused = false
    var executing = false
    var executionGeneration = 0

    /// A preview-only request (the onboarding practice request) shows the
    /// proposed action and completes without executing it, even in live mode.
    let previewOnly: Bool

    init(info: RequestInfo, previewOnly: Bool = false) {
        self.info = info
        self.previewOnly = previewOnly
        self.currentTaskText = info.text
    }

    func withLock<T>(_ body: (ActiveRequest) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }

    func clear() {
        lock.lock()
        value = false
        lock.unlock()
    }

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// A decision prepared from a stable partial. It is only consumed after the
/// final transcript normalizes to the same text.
private struct SpeculativeResult: @unchecked Sendable {
    let target: TargetInfo
    let decision: Decision
    let timings: Timings
    /// The tree the decide ran against: a changed tree re-runs safety.
    let treeFingerprint: String
}

private struct SpeculativeJob: Sendable {
    let normalizedText: String
    let startedAt: Double
    let task: Task<SpeculativeResult?, Never>
}

/// A held fragment (round 10b item 1): a final transcript with no request
/// phrase, kept for the join window while the rest of the utterance may
/// follow. Mutated only under the session lock.
private final class HeldFragment: @unchecked Sendable {
    let id: Int
    let text: String
    let heldAtMs: Double
    /// Speech resumed inside the window: the timer no longer releases.
    var speechResumed = false

    init(id: Int, text: String, heldAtMs: Double) {
        self.id = id
        self.text = text
        self.heldAtMs = heldAtMs
    }
}

/// A partial counts as a complete request when the instant-layer grammar
/// parses it, or it opens with a verb and carries an object (round 10).
func isCompleteRequest(_ text: String) -> Bool {
    if SkyfallCore.parseRequest(text) != nil { return true }
    let words = SkyfallCore.words(text)
    guard words.count >= 2 else { return false }
    return SkyfallCore.SELECTION_VERBS.contains(words[0])
        || SkyfallCore.OPERATION_VERBS.contains(words[0])
}

/// The step-tracker title of one planned action.
private func stepTitle(_ action: PlannedAction) -> String {
    switch action {
    case .click(let element, _, _): return element.label
    case .clickPoint(_, _, let target): return target
    case .press(let combo): return combo.display
    case .type(let text, _): return "Type \"\(text)\""
    case .scroll(let direction, _, _): return "Scroll \(direction.rawValue)"
    case .open(let app): return "Open \(app.name)"
    case .openURL(let url, _): return "Open \(url)"
    case .point(_, _, _, let target): return "Point at \(target)"
    case .highlight(let text, _, _, _, _): return "Highlight \(text)"
    case .answer: return "Answer"
    case .decline: return "Decline"
    case .ask: return "Ask"
    }
}

/// Compact identity of a live action, used to stop a follow-up that would
/// repeat the step that just ran.
private func liveActionSignature(_ action: PlannedAction) -> String {
    switch action {
    case .click(let element, _, _): return "click:\(element.id):\(element.label)"
    case .clickPoint(let x, let y, let target):
        return "clickPoint:\(Int(x)),\(Int(y)):\(target)"
    case .press(let combo): return "press:\(combo.keys)"
    case .type(let text, let into): return "type:\(text):\(into?.id ?? "")"
    case .scroll(let direction, let amount, _):
        return "scroll:\(direction.rawValue):\(amount)"
    case .open(let app): return "open:\(app.bundleId)"
    case .openURL(let url, let browser): return "openURL:\(url):\(browser?.bundleId ?? "")"
    case .point(_, let x, let y, let target): return "point:\(Int(x)),\(Int(y)):\(target)"
    case .highlight(let text, let x, let y, _, _): return "highlight:\(text):\(Int(x)),\(Int(y))"
    case .answer(let text): return "answer:\(text)"
    case .decline(let reason): return "decline:\(reason)"
    case .ask(let question): return "ask:\(question)"
    }
}

/// One line of live-loop history for the next decide prompt.
private func livePerformedSummary(_ action: PlannedAction) -> String {
    switch action {
    case .click(let element, _, _): return "click \(element.label)"
    case .clickPoint(_, _, let target): return "click \(target)"
    case .press(let combo): return "press \(combo.display)"
    case .type(let text, let into):
        if let into { return "type \"\(text)\" into \(into.label)" }
        return "type \"\(text)\""
    case .scroll(let direction, let amount, _):
        return "scroll \(direction.rawValue) \(amount)"
    case .open(let app): return "open \(app.name)"
    case .openURL(let url, let browser):
        if let browser { return "open \(url) in \(browser.name)" }
        return "open \(url)"
    case .point(_, _, _, let target): return "point at \(target)"
    case .highlight(let text, _, _, _, _): return "highlight \(text)"
    case .answer(let text): return "answer \(text)"
    case .decline(let reason): return "decline \(reason)"
    case .ask(let question): return "ask \(question)"
    }
}

/// The follow-up prompt: original goal, steps already taken, and a request
/// to decline when the screen shows the task is finished.
private func screenFollowUpTask(goal: String, history: [String]) -> String {
    var lines = ["Original request: \(goal)", "Already done:"]
    if history.isEmpty {
        lines.append("(nothing yet)")
    } else {
        for (index, step) in history.enumerated() {
            lines.append("\(index + 1). \(step)")
        }
    }
    lines.append("Look at the current screen and do the next step of the original request.")
    lines.append("If the original request is already complete, decline.")
    return lines.joined(separator: "\n")
}

/// The status line of one proposed action.
private func actionSummary(_ action: PlannedAction) -> String {
    switch action {
    case .click(let element, _, _): return "Proposed: \(element.label)"
    case .clickPoint(_, _, let target): return "Proposed: \(target)"
    case .press(let combo): return "Proposed: press \(combo.display)"
    case .type(let text, _): return "Proposed: type \"\(text)\""
    case .scroll(let direction, _, _): return "Proposed: scroll \(direction.rawValue)"
    case .open(let app): return "Proposed: open \(app.name)"
    case .openURL(let url, _): return "Proposed: open \(url)"
    case .point(_, _, _, let target): return "Proposed: point at \(target)"
    case .highlight(let text, _, _, _, _): return "Proposed: highlight \(text)"
    case .answer(let text):
        return "Answer: \(text.split(separator: "\n").first.map(String.init) ?? text)"
    case .decline(let reason): return "Declined: \(reason)"
    case .ask(let question): return question
    }
}

public final class RealSession: SessionDriver, @unchecked Sendable {
    public weak var session: SkyfallSession?

    // MARK: Injectables (tests, --real-check)

    /// A model to use instead of spawning the FFI backend (fake models in
    /// tests, the real one in production when nil).
    public var modelOverride: (any Model)?
    /// A tree file to walk instead of the live AX tree (fixture trees).
    public var treeFileOverride: URL?
    /// A screen image for the vision stage instead of a live capture.
    public var visionImageOverride: URL?
    /// Round 10 phase 3: the AXObserver-backed tree freshness cache.
    private let treeFreshness = TreeFreshness()
    /// Front-app override for the instant layer (tests).
    public var frontAppOverride: FrontAppInfo?
    /// Confidence floor for the model stage, like `ActArgs.threshold`.
    public var threshold: Double = 0.5
    /// Optional extra confirmation for low-risk actions; high-risk actions are
    /// still confirmed by the cascade regardless of these preferences.
    public var confirmAppLaunches = false
    public var confirmRoutineActions = false
    /// Hands-free is the default; hold-to-talk listens only while ⌥Space is held.
    public var voiceSettings = VoiceSettings()
    private var holdToTalkPressed = false
    private var lastScrollMemory: (direction: Direction, amount: Int)?
    private var prefetchingTree = false
    /// The thumbnail provider: `TargetReader.thumbnail` in production, a test's
    /// image in tests. A provider set alongside the fixture-tree or front-app
    /// override still captures — the override is the test seam.
    public var thumbnailProvider: (@Sendable (Int32) async -> NSImage?)?

    // MARK: Live control injectables (round 12)

    /// Live-mode preferences (persisted; OFF by default).
    public let liveSettings: LiveSettings
    /// The local action log (Application Support/Skyfall).
    public let actionLog: ActionLog
    /// Pause-latency samples (event -> paused and released).
    public let pauseMetrics = LivePauseMetrics()
    /// Tests: injected event poster instead of real CGEvents.
    public var eventPosterOverride: InputPosting?
    /// Tests: injected event tap instead of the listen-only CGEventTap.
    public var eventTapOverride: EventTapInstalling?
    /// Tests: injected screen probe instead of the live AX tree.
    public var screenProbeOverride: LiveScreenProbe?
    /// Tests/app: the front app as (pid, name) for per-step verification.
    public var liveFrontAppProvider: (@Sendable () -> (pid: Int32, name: String)?)?
    /// Tests: deterministic app launching for `open` actions.
    public var liveAppOpener: (@Sendable (AppRef) async -> LiveOpenedApp)?
    /// Tests: called right after one action posts, before settle waiting.
    public var liveEventPostedHook: (@Sendable (PlannedAction, Int, Int) -> Void)?
    /// App: called with the point whenever a click or vision-grounded click
    /// is about to be performed, so the UI can show a click ripple there.
    /// Invoked on the live loop's task — hop to the main actor in the UI.
    public var clickFeedback: ((CGPoint) -> Void)?
    /// Tests: fixed target chip instead of reading the frontmost app.
    public var targetOverride: TargetInfo?
    /// Tests: a scripted decision for a continuation request ("add 2 and 2").
    public var followUpDecisionProvider: (@Sendable (String) async -> Decision?)?
    /// Tests: a scripted decision after a live step, given the original goal
    /// and the actions already performed.
    public var screenFollowUpProvider: (@Sendable (String, [String]) async -> Decision?)?
    /// Confirmation auto-cancel timeout (15 s in production).
    public var confirmationTimeoutMs: Double = 15_000
    /// How recent a hardware event must be to confirm (500 ms).
    public var hardwareProofWindowMs: Double = 500
    /// Wait for an AX notification after each step (1.5 s at most).
    public var settleTimeoutMs: Double = 1500
    /// Settle poll granularity.
    public var settlePollMs: Double = 8

    /// Where the models live: the bundle's `models/` or the repo's (round 9).
    private let modelsRoot: URL
    private let ownPid = Int32(ProcessInfo.processInfo.processIdentifier)
    private let vadDebugEnabled = ProcessInfo.processInfo.environment["SKYFALL_VAD_DEBUG"] != nil

    private func vadDebugLog(_ message: String) {
        guard vadDebugEnabled else { return }
        FileHandle.standardError.write(
            "[\(String(format: "%.1f", uptimeMs()))] \(message)\n".data(using: .utf8)!
        )
    }

    private let lock = NSLock()
    private var mic: MicSource?
    /// The @MainActor voice session (Parakeet or Apple). Loaded lazily.
    private var voiceSession: UnifiedVoiceSession?
    private var voiceFeeder: VoiceAudioFeeder?
    private var micEnabled: Bool
    private var micStarting = false
    private var request: ActiveRequest?
    private var recentResponseTimesMs: [Double] = []
    private var liveModeValue: Bool
    private var liveInputStorage: LiveInputController?
    private var liveTap: EventTapInstalling?
    private var tapInstalled = false
    /// Anchor for takeover movement detection: the physical cursor position
    /// whenever no plan is executing. Tiny trackpad drift must not pause a
    /// plan; only deliberate movement past the threshold counts.
    private var takeoverAnchor: CGPoint?
    private var undoState: (offer: UndoOffer, appName: String?, requestText: String)?
    private lazy var defaultScreenProbe = TreeFreshnessProbe(treeFreshness)

    /// End-to-end time from request submission to the proposed action.
    public var performanceSummary: (lastMs: Double?, medianMs: Double?) {
        withLock {
            guard let last = recentResponseTimesMs.last else { return (nil, nil) }
            let sorted = recentResponseTimesMs.sorted()
            let middle = sorted.count / 2
            let median = sorted.count.isMultiple(of: 2)
                ? (sorted[middle - 1] + sorted[middle]) / 2
                : sorted[middle]
            return (last, median)
        }
    }

    // Voice plumbing (audio thread in, serial queue out).
    private let segmentQueue = DispatchQueue(label: "skyfall.session.voice.segments")
    private var pendingSpeech = [Float]()
    private var lastPartialMs: Double = 0
    /// The last time the VAD was inside speech: partials keep running for
    /// the endpoint's silence threshold plus one cadence tick after it, so
    /// the stabilizing partials (the text stops changing in the tail) still
    /// land. Idle listening - no recent speech - decodes nothing.
    private var lastSpeakingMs: Double = 0
    /// Speech has been buffered since the last endpoint: the trim that keeps
    /// idle listening bounded must not eat the earlier words of a paused
    /// utterance, so it only runs with no speech buffered.
    private var speechBuffered = false
    private var lastLevelMs: Double = 0
    private var partialGeneration = 0
    /// Absolute input samples since the current VAD was created/reset.
    private var audioSamplesProcessed = 0
    private var lastPartialText: String?
    private var samePartialCount = 0
    private var earlyEndpointTriggered = false
    private var speculativeJob: SpeculativeJob?
    /// A held fragment (round 10b item 1): a final with no request phrase,
    /// kept for the join window while the rest of the utterance may follow.
    private var heldFragment: HeldFragment?
    private var heldFragmentSeq = 0
    /// Round 11b item 7: the audio feed ended (endOfAudio). A fragment held
    /// from here on can never be joined - no later segment can arrive - so
    /// it goes through at once instead of waiting out the join window.
    private var audioEnded = false
    /// The question of a pending yes/no `ask`: the next yes/no final is its
    /// answer, not a new request.
    private var pendingAsk: String?
    /// The element a pending "Did you mean <label>?" ask proposes: "yes"
    /// clicks it. Nil for asks with nothing concrete to accept.
    private var pendingAskLabel: String?
    /// The target chip last sent: a thumbnail capture that lands late must not
    /// overwrite a newer chip for a different target.
    private var currentTarget: TargetInfo?
    /// The partial cadence in ms; the stable-partial speculation (round 10)
    /// needs a 250 ms cadence, the round-6 design used 1 s.
    public var partialIntervalMs: Double = 1000
    /// A partial decode still running: a new partial is dropped while it does.
    private var partialDecoding = false
    /// VAD silence threshold in ms: 300 is round 6's recommendation; the
    /// early-endpoint measurement runs 200.
    public var vadSilenceMs: Double = 300
    /// Round 10 phase 2: close the segment early on a stable complete
    /// partial (the endpoint fires on text stability, not VAD silence).
    public var earlyEndpoint: Bool = false
    /// Round 10 phase 2: run a speculative decide from the stable partial
    /// while the utterance is still open.
    public var speculativeDecide: Bool = false

    /// Round 10b item 1: the join window in ms - a held fragment waits this
    /// long for the rest of the utterance before it goes through alone.
    public var joinWindowMs: Double = 700
    /// A held fragment never outlives this, even when speech resumed inside
    /// its window (a cough, a dropped or empty decode): it is dropped, not
    /// glued onto an unrelated later utterance.
    public var maxHoldMs: Double = 8000

    // Round 10: the per-utterance stage timeline.
    var timeline: UtteranceTimeline?
    private var completedTimelines: [UtteranceRecord] = []

    /// The speech engine this session transcribes with.
    public let voiceEngineKind: VoiceEngineKind

    public init(
        micEnabled: Bool = true, modelsRoot: URL? = nil,
        liveSettings: LiveSettings = LiveSettings(),
        actionLog: ActionLog = .shared,
        voiceEngine: VoiceEngineKind? = nil
    ) {
        self.micEnabled = micEnabled
        self.modelsRoot = modelsRoot ?? SkyfallCore.modelRoot()
        self.liveSettings = liveSettings
        self.actionLog = actionLog
        self.liveModeValue = liveSettings.liveMode
        self.voiceEngineKind = voiceEngine ?? VoiceSettings().engine
    }

    /// True while live mode is on.
    public var liveMode: Bool { withLock { liveModeValue } }

    private func send(_ event: SessionEvent) {
        session?.send(event)
    }

    /// Lock-guarded access to the mutable state. NSLock's lock/unlock are
    /// unavailable directly from async contexts (region isolation), so every
    /// critical section goes through this synchronous helper.
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: SessionDriver

    public func start() async {
        KeyboardLayout.shared.startObserving()
        if liveMode {
            if configureLiveTap() {
                send(.liveMode(true))
            } else {
                refuseLiveMode()
            }
        }
        if micEnabled {
            await startMic()
        } else {
            send(.state(.micMuted))
        }
    }

    public func cancelCurrentRequest() {
        guard let active = withLock({ request }) else { return }
        if liveMode {
            globalStop()
            return
        }
        vadDebugLog("cancel: \(active.info.id.prefix(8)) \(active.info.text.prefix(30))")
        if active.withLock({ $0.pendingConfirm }) {
            // Preview: nothing is in flight; the pending confirmation is cancelled.
            finish(active, .cancelled)
            return
        }
        active.cancelled.set()
        send(.state(.stopping))
    }

    public func setLiveMode(_ enabled: Bool) {
        withLock {
            liveModeValue = enabled
            liveSettings.liveMode = enabled
        }
        if enabled {
            if configureLiveTap() {
                send(.liveMode(true))
            } else {
                refuseLiveMode()
            }
        } else {
            if let tap = withLock({ () -> EventTapInstalling? in
                let tap = liveTap
                tapInstalled = false
                return tap
            }) {
                tap.stop()
            }
            let released = withLock { liveInputStorage?.releaseAllHeld() }?.count ?? 0
            if released > 0 { vadDebugLog("live off: released \(released) held input(s)") }
            if let active = withLock({ request }) {
                active.withLock {
                    $0.cancelled.set()
                    $0.executionGeneration += 1
                    $0.executing = false
                    $0.paused = false
                    $0.pendingConfirm = false
                    $0.confirmationTask?.cancel()
                    $0.confirmationTask = nil
                }
                finish(active, .cancelled)
            }
            // A waiting or paused plan skipped the pipeline's seal: seal now
            // so the next request does not reuse this utterance's timeline.
            withLock {
                undoState = nil
                sealTimelineLocked(reason: "live-off", force: true)
            }
            send(.liveMode(false))
            send(.undoOffer(nil))
        }
    }

    /// Global stop: cancels any in-flight request (including during model
    /// inference), releases held inputs, and ends the plan at once.
    public func globalStop() {
        if !liveMode {
            cancelCurrentRequest()
            return
        }
        let released = withLock { liveInputStorage?.releaseAllHeld() }?.count ?? 0
        guard let active = withLock({ request }) else { return }
        active.withLock {
            $0.cancelled.set()
            $0.executionGeneration += 1
            $0.executing = false
            $0.pendingConfirm = false
            $0.paused = false
            $0.confirmationTask?.cancel()
            $0.confirmationTask = nil
        }
        withLock { sealTimelineLocked(reason: "global-stop", force: true) }
        send(.statusText(released > 0 ? "Stopped — released \(released) held input(s)" : "Stopped"))
        actionLog.record(ActionLogEntry(
            request: active.info.text, action: "Stop", target: nil,
            app: active.withLock { $0.expectedAppName },
            result: released > 0 ? "stopped (released \(released) held input)" : "stopped"
        ))
        finish(active, .cancelled)
    }

    public func setVoiceActivation(_ activation: VoiceActivation) {
        voiceSettings.activation = activation
        withLock { holdToTalkPressed = false }
        if activation == .holdToTalk {
            send(.statusText("Hold ⌥Space to talk"))
        }
    }

    public func setHoldToTalkPressed(_ pressed: Bool) {
        guard voiceSettings.holdToTalk else { return }
        let changed = withLock { () -> Bool in
            let was = holdToTalkPressed
            holdToTalkPressed = pressed
            return was != pressed
        }
        guard changed else { return }
        if pressed {
            send(.statusText("Listening…"))
            prefetchTree()
        } else {
            flushHoldToTalk()
        }
    }

    public func setMicEnabled(_ enabled: Bool) {
        withLock { micEnabled = enabled }
        if enabled {
            Task { await startMic() }
        } else {
            let stopped = withLock { () -> MicSource? in
                let mic = self.mic
                self.mic = nil
                return mic
            }
            stopped?.stop()
            Task { await self.resetVoiceSession() }
            withLock {
                pendingSpeech.removeAll()
                partialDecoding = false
                timeline = nil
                audioSamplesProcessed = 0
                lastPartialText = nil
                samePartialCount = 0
                earlyEndpointTriggered = false
                speculativeJob?.task.cancel()
                speculativeJob = nil
                heldFragment = nil
                pendingAsk = nil
                pendingAskLabel = nil
            }
            send(.inputLevel(0))
            send(.state(.micMuted))
        }
    }

    @discardableResult
    public func confirmPendingRequest() -> Bool {
        guard let active = withLock({ request }), active.withLock({ $0.pendingConfirm }) else {
            return false
        }
        if !liveMode {
            // Preview: confirmation completes the request; nothing is injected.
            withLock { request = nil }
            active.withLock {
                $0.pendingConfirm = false
                $0.confirmationTask?.cancel()
                $0.confirmationTask = nil
            }
            send(.progress(1.0))
            send(.responseDone(.completed))
            return true
        }
        let now = LiveClock.nowMs()
        let proof = active.withLock { $0.hardwareProof }
        guard let proof, now - proof.timestampMs <= hardwareProofWindowMs else {
            send(.statusText("Confirmation needs a physical click or key press"))
            send(.error("Confirmation refused: hardware input required"))
            return false
        }
        active.withLock {
            $0.hardwareProof = nil
            $0.pendingConfirm = false
            $0.confirmationTask?.cancel()
            $0.confirmationTask = nil
            $0.approvedIndex = $0.planIndex
            $0.confirmationGeneration += 1
        }
        send(.confirmResolved)
        return startOrResumeConfirmed(active)
    }

    @discardableResult
    public func confirmPendingRequestByVoice() -> Bool {
        guard let active = withLock({ request }), active.withLock({ $0.pendingConfirm }) else {
            return false
        }
        let irreversible = active.withLock { $0.confirmationIrreversible }
        if irreversible {
            send(.statusText("Irreversible actions need a click or key press"))
            return false
        }
        active.withLock {
            $0.pendingConfirm = false
            $0.confirmationTask?.cancel()
            $0.confirmationTask = nil
            $0.approvedIndex = $0.planIndex
            $0.confirmationGeneration += 1
        }
        if !liveMode {
            withLock { request = nil }
            send(.progress(1.0))
            send(.responseDone(.completed))
            return true
        }
        send(.confirmResolved)
        return startOrResumeConfirmed(active)
    }

    /// Resume a paused live plan. Only an explicit call does this.
    public func resumeLiveRequest() {
        guard liveMode, let active = withLock({ request }) else { return }
        let canResume: Int? = active.withLock {
            guard $0.paused, !$0.pendingConfirm, !$0.cancelled.isSet else { return nil }
            $0.paused = false
            $0.executing = true
            $0.executionGeneration += 1
            return $0.executionGeneration
        }
        guard let generation = canResume else { return }
        send(.livePaused(nil))
        send(.state(.acting))
        send(.statusText("Resumed"))
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let outcome = await self.executeLivePlan(active, generation: generation)
            await self.handleLiveOutcome(outcome, active: active)
        }
    }

    /// Undo the latest live action where the platform allows it.
    @discardableResult
    public func undoLastAction() -> Bool {
        guard liveMode else { return false }
        guard let state = withLock({ undoState }) else { return false }
        // The undo shortcut goes to the frontmost app: it must be the app the
        // action happened in, or ⌘Z would undo something else.
        if let expected = state.appName {
            let front = frontAppOverride?.name ?? NSWorkspace.shared.frontmostApplication?.localizedName
            guard front == expected else {
                send(.statusText("Switch back to \(expected) to undo"))
                return false
            }
        }
        let combo: KeyCombo
        let label: String
        switch state.offer.kind {
        case .typing:
            guard let c = KeyCombo(machine: "cmd+z") else { return false }
            combo = c
            label = "Undo typing"
        case .reopenTab:
            guard let c = KeyCombo(machine: "cmd+shift+t") else { return false }
            combo = c
            label = "Reopen tab"
        case .putBack:
            guard let c = KeyCombo(machine: "cmd+z") else { return false }
            combo = c
            label = "Put Back"
        }
        liveInput().press(combo)
        actionLog.record(ActionLogEntry(
            request: state.requestText,
            action: "undo: \(label) (\(state.offer.shortcut ?? combo.display))",
            target: state.offer.label, app: state.appName, result: "undone"
        ))
        withLock { undoState = nil }
        send(.undoOffer(nil))
        send(.statusText("\(label) — \(state.offer.shortcut ?? combo.display)"))
        return true
    }

    // MARK: Microphone

    private func startMic() async {
        let proceed = withLock { () -> Bool in
            if micStarting || mic != nil { return false }
            micStarting = true
            audioEnded = false
            return true
        }
        guard proceed else { return }
        defer { withLock { micStarting = false } }

        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            await beginListening()
        case .notDetermined:
            // Ask in the background: a prompt nobody answers (headless run)
            // must not block session start; the mic stays muted until it is.
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                let granted = await AVCaptureDevice.requestAccess(for: .audio)
                if granted { await self.beginListening() }
            }
            send(.state(.micMuted))
        default:
            // Denied or restricted: the waveform shows a muted state.
            send(.state(.micMuted))
        }
    }

    private func beginListening() async {
        // Round 6's stack loads lazily (~0.7 s, ~1.1 GB): on the first mic
        // start, not on session start.
        if await loadVoice() == false {
            send(.state(.micMuted))
            return
        }
        let mic = MicSource()
        mic.onChunk = { [weak self] samples, rms in
            self?.handleMic(samples: samples, rms: rms)
        }
        do {
            try mic.start()
        } catch {
            send(.error("microphone failed to start (\(error))"))
            send(.state(.micMuted))
            return
        }
        withLock { self.mic = mic }
        send(.state(.listening))
    }

    /// Load the voice session once; false when the assets are missing.
    private func loadVoice() async -> Bool {
        if withLock({ voiceSession != nil }) { return true }
        send(.statusText(voiceEngineKind == .parakeet ? "Loading voice model…" : "Starting Apple speech…"))
        do {
            try await startVoiceSession()
        } catch {
            send(.error(voiceLoadError(error)))
            return false
        }
        // Round 11, section D: listening has started - load the language
        // model in the background so the first request does not pay it.
        warmModel()
        return true
    }

    private func voiceLoadError(_ error: Error) -> String {
        switch voiceEngineKind {
        case .parakeet:
            return "voice stack unavailable (sherpa-onnx dylib, Parakeet model or Silero VAD missing)"
        case .appleSpeechAnalyzer:
            return "Apple speech unavailable (\(error))"
        }
    }

    /// Create, start, and subscribe to the @MainActor voice session.
    private func startVoiceSession() async throws {
        if withLock({ voiceSession != nil }) { return }
        let kind = voiceEngineKind
        let session = await MainActor.run { UnifiedVoiceSession(kind: kind) }
        await session.setHandler { [weak self] event in
            self?.handleVoiceEvent(event)
        }
        try await session.start(
            modelsRoot: modelsRoot,
            silenceMs: vadSilenceMs,
            partialIntervalMs: partialIntervalMs
        )
        let feeder = session.feeder
        withLock {
            voiceSession = session
            voiceFeeder = feeder
        }
    }

    private func handleVoiceEvent(_ event: VoicePipelineEvent) {
        switch event {
        case .activity(let speaking):
            if speaking {
                prefetchTree()
                withLock {
                    lastSpeakingMs = uptimeMs()
                    if heldFragment != nil {
                        heldFragment?.speechResumed = true
                    }
                }
            }
        case .partial(let text, let decodeMs, let startedAt):
            handleDecodedPartial(text, decodeMs: decodeMs, started: startedAt)
        case .endpoint(let start, let end):
            let now = uptimeMs()
            withLock {
                if timeline == nil {
                    timeline = UtteranceTimeline(sampleOrigin: audioSamplesProcessed)
                }
                timeline?.noteSegment(startSample: start, endSample: end)
                if let timeline { timeline.noteEndpoint(at: timeline.mark(now)) }
            }
        case .final(let text, let decodeMs, let startedAt):
            processDecodedFinal(text, decodeMs: decodeMs, started: startedAt)
        }
    }

    private func resetVoiceSession() async {
        let session = withLock { voiceSession }
        await session?.reset()
    }

    /// The audio thread's view of the mic: level for the waveform, samples
    /// handed to the @MainActor voice session.
    private func handleMic(samples: [Float], rms: Double) {
        let now = uptimeMs()
        let holdBlocked = voiceSettings.holdToTalk && !withLock({ holdToTalkPressed })
        let feeder = withLock { () -> VoiceAudioFeeder? in
            if now - lastLevelMs >= 33 {
                lastLevelMs = now
                send(.inputLevel(holdBlocked ? 0 : rms))
            }
            guard voiceFeeder != nil else { return nil }
            if holdBlocked { return nil }
            if timeline == nil {
                timeline = UtteranceTimeline(sampleOrigin: audioSamplesProcessed)
            }
            audioSamplesProcessed += samples.count
            return voiceFeeder
        }
        feeder?.feed(samples)
    }

    /// Stability detection, the speculation gate and the early endpoint, from
    /// one decoded partial transcript (the mic cadence or the test seam).
    func handleDecodedPartial(_ text: String, decodeMs: Double, started: Double) {
        var stable = false
        withLock {
            if timeline == nil {
                timeline = UtteranceTimeline(sampleOrigin: audioSamplesProcessed)
            }
            guard let timeline else { return }
            let at = timeline.mark(started)
            let logged = SkyfallCore.redactIfSecureSpeech(text, spoken: true)
            timeline.notePartial(at: at, decodeMs: decodeMs, text: logged, textEnabled: StageLog.shared.textEnabled)
            let normalized = SkyfallVoice.normalizeText(text)
            if !normalized.isEmpty, normalized == lastPartialText {
                samePartialCount += 1
            } else {
                lastPartialText = normalized
                samePartialCount = normalized.isEmpty ? 0 : 1
                // A differing partial cancels a running speculation: the
                // utterance is still growing.
                if let speculativeJob, !normalized.isEmpty,
                    speculativeJob.normalizedText != normalized
                {
                    speculativeJob.task.cancel()
                    self.speculativeJob = nil
                    timeline.speculation = "cancelled"
                }
            }
            stable = samePartialCount >= 2
            if stable { timeline.noteStable(at: at) }
        }
        // A held fragment keeps showing as the live transcript until it is
        // joined or released (round 10b item 1).
        let heldText = withLock { heldFragment?.text }
        let shown = SkyfallCore.redactIfSecureSpeech(heldText ?? text, spoken: true)
        send(.transcriptPartial(shown))
        if shown == SkyfallCore.PASSWORD_REDACTION { return }
        guard stable else { return }
        // Speculate and close early only on a complete request: a stable
        // fragment ("open calculator") of a longer one must not decide, and
        // a filler-only partial never does (round 10b item 1).
        guard isCompleteRequest(text), !RequestGate.isFiller(text) else { return }

        if speculativeDecide { startSpeculativeDecision(text: text) }
        if earlyEndpoint { closeEndpointEarly() }
    }

    /// Begin one background cascade when the partial is stable. A later
    /// matching final transcript can reuse this result; a mismatch discards it.
    private func startSpeculativeDecision(text spoken: String) {
        // The final is submitted with its leading filler stripped; key the
        // speculation on the same text so "okay open safari" can hit.
        let text = RequestGate.stripPreamble(spoken)
        let normalized = SkyfallVoice.normalizeText(text)
        guard !normalized.isEmpty else { return }
        // Never speculate on filler-only partials (round 10b item 1).
        guard !RequestGate.isFiller(text) else { return }
        // Never speculate on irreversible requests: they wait for the final
        // transcript (round 10 phase 2).
        guard !SkyfallCore.needsConfirmation(task: normalized, label: "") else { return }
        withLock {
            // A held fragment means the utterance is still being joined: the
            // final text is not the partial's (round 10b item 1).
            guard request == nil, speculativeJob == nil, heldFragment == nil else { return }
            let startedAt = uptimeMs()
            let task = Task.detached(priority: .userInitiated) { [weak self] () -> SpeculativeResult? in
                guard let self else { return nil }
                return await self.prepareSpeculativeDecision(text: text)
            }
            speculativeJob = SpeculativeJob(normalizedText: normalized, startedAt: startedAt, task: task)
            timeline?.speculation = "started"
        }
    }

    /// Force the VAD to emit its current speech before its normal silence
    /// timeout. Called only after two identical partials.
    private func closeEndpointEarly() {
        let shouldFlush = withLock { () -> Bool in
            guard !earlyEndpointTriggered, voiceSession != nil else { return false }
            earlyEndpointTriggered = true
            return true
        }
        guard shouldFlush else { return }
        Task { await self.flushVoiceSession() }
    }

    private func flushVoiceSession() async {
        let session = withLock { voiceSession }
        await session?.flush()
    }

    /// Run the same target/tree/cascade work as a request, without publishing
    /// events. The result is cached until the matching final transcript arrives.
    private func prepareSpeculativeDecision(text: String) async -> SpeculativeResult? {
        let target = await TargetReader.read(excludePid: ownPid)
        var timings = Timings()
        var elements: [Element]
        do {
            if let treeFile = treeFileOverride {
                elements = try parseTreeFile(treeFile)
            } else {
                let tree = try treeFreshness.liveTree(frontPid: target.pid, excludePid: ownPid)
                elements = tree.tree.elements
                timings.axWalkMs = tree.walkMs
            }
        } catch { return nil }
        if elements.count > maxModelIds { elements = shortlist(elements, task: text) }
        let frontApp = frontAppOverride ?? (
            target.pid > 0
                ? FrontAppInfo(
                    name: target.appName,
                    bundleId: NSRunningApplication(processIdentifier: target.pid)?.bundleIdentifier
                )
                : nil
        )
        var model: (any Model)? = modelOverride
        if model == nil { model = await warmedModelOrWaiting() }
        do {
            let decision = try cascadeDecide(
                ActArgs(
                    task: text, treeFile: treeFileOverride, image: visionImageOverride,
                    threshold: threshold, noVision: true, shortlist: nil,
                    model: modelsRoot.appendingPathComponent(SkyfallCore.LITERT_MODEL_FILENAME),
                    litertLib: nil, dispatchDir: nil, front: nil, noSafetyCheck: false,
                    followUp: currentFollowUpContext(),
                    lastScroll: withLock { lastScrollMemory }
                ),
                elements: elements, frontApp: frontApp, model: &model,
                timings: &timings, totalStarted: DispatchTime.now()
            )
            return SpeculativeResult(
                target: target, decision: decision, timings: timings,
                treeFingerprint: SkyfallCore.treeFingerprint(elements)
            )
        } catch { return nil }
    }

    private func processDecodedFinal(_ text: String, decodeMs: Double, started: Double) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let collecting = withLock { () -> Bool in
            guard voiceCheckFinals != nil else { return false }
            voiceCheckFinals?.append(trimmed)
            return true
        }
        if collecting { return }
        vadDebugLog("segment decode \(Int(decodeMs)) ms: \(trimmed.prefix(40))")
        withLock {
            timeline?.noteFinal(
                at: started, decodeMs: decodeMs,
                text: SkyfallCore.redactIfSecureSpeech(trimmed, spoken: true),
                textEnabled: StageLog.shared.textEnabled
            )
            lastPartialText = nil
            samePartialCount = 0
            earlyEndpointTriggered = false
        }
        let display = SkyfallCore.redactIfSecureSpeech(trimmed, spoken: true)
        send(.transcriptFinal(display))
        let spoken = trimmed.lowercased().trimmingCharacters(in: .punctuationCharacters)
        if let active = withLock({ request }), active.withLock({ $0.pendingConfirm }) {
            // Affirmative confirmations: single words from the answer set,
            // plus common multi-word phrases.
            let affirmativePhrases: Set<String> = ["do it", "go ahead", "go for it", "sounds good", "looks good"]
            let toks = RequestGate.tokens(spoken)
            let isAffirmative = (!toks.isEmpty && toks.allSatisfy { RequestGate.answerWords.contains($0) })
                || affirmativePhrases.contains(spoken)
            if isAffirmative {
                _ = confirmPendingRequestByVoice()
                return
            }
            let negativePhrases: Set<String> = ["cancel", "don't", "dont", "never mind", "no thanks", "not now"]
            let isNegative = toks.contains("no") || negativePhrases.contains(spoken)
            if isNegative {
                cancelCurrentRequest()
                return
            }
        }
        // Barge-in stop words (round 6's three): stop or wait. SkyfallCore
        // has its own internal STOP_WORDS for rule matching; qualify.
        if SkyfallVoice.STOP_WORDS.contains(trimmed.lowercased()) {
            cancelCurrentRequest()
            // A stop word can arrive with no request in flight (barge-in
            // before any submit): seal here or the timeline never closes.
            withLock { sealTimelineLocked(reason: "stop") }
            return
        }
        // A yes/no answer to a pending confirmation or ask is the answer,
        // not a request (round 10b item 1). Checked before the active-request
        // drop: a pending confirmation keeps its request active.
        if consumeAnswer(trimmed) { return }
        if display == SkyfallCore.PASSWORD_REDACTION {
            send(.statusText("Type passwords yourself; voice is not used for password fields."))
            withLock { sealTimelineLocked(reason: "password") }
            return
        }
        if let active = withLock({ request }) {
            vadDebugLog("segment: request already active, dropped (active \(active.info.id.prefix(8)): \(active.info.text.prefix(30)))")
            return
        }
        routeFinal(trimmed)
    }

    private func prefetchTree() {
        let already = withLock { () -> Bool in
            if prefetchingTree { return true }
            prefetchingTree = true
            return false
        }
        guard !already, treeFileOverride == nil else {
            if treeFileOverride != nil { withLock { prefetchingTree = false } }
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let target = await TargetReader.read(excludePid: self.ownPid)
            _ = try? self.treeFreshness.liveTree(frontPid: target.pid, excludePid: self.ownPid)
            self.withLock { self.prefetchingTree = false }
        }
    }

    private func flushHoldToTalk() {
        Task { await self.flushVoiceSession() }
        send(.statusText("Hold ⌥Space to talk"))
    }

    // MARK: Filler gate and fragment joining (round 10b item 1)

    /// The mic's final path: join a held fragment, strip a leading filler,
    /// then hold, drop or submit. The test seam (round 10b item 1).
    func routeFinal(_ text: String) {
        let joined = withLock { () -> String in
            guard let held = heldFragment else { return text }
            heldFragment = nil
            if uptimeMs() - held.heldAtMs > maxHoldMs {
                vadDebugLog("held fragment expired, not joined: \(held.text)")
                return text
            }
            return held.text + " " + text
        }
        let stripped = RequestGate.stripPreamble(joined)
        if RequestGate.isFiller(stripped) {
            vadDebugLog("final: filler dropped (\(stripped))")
            return
        }
        if RequestGate.isFragment(stripped) {
            holdFragment(stripped)
            return
        }
        submitRequest(stripped)
    }

    /// Hold a fragment for the join window: if speech resumes, the next final
    /// prepends it; if the window passes with no speech, it goes through as a
    /// request (it is not a filler - the gate ran first).
    private func holdFragment(_ text: String) {
        let id: Int
        let window: Double
        let maxHold: Double
        let ended: Bool
        (id, window, maxHold, ended) = withLock {
            heldFragmentSeq += 1
            let newId = heldFragmentSeq
            heldFragment = HeldFragment(id: newId, text: text, heldAtMs: uptimeMs())
            // Round 11b item 7: the window measures the speaker's pause from
            // when the segment closed, not from when the decode finished -
            // the decode's own milliseconds used to come on top of it.
            let sinceEndpoint = timeline?.msSinceEndpoint(uptimeMs()) ?? 0
            let remaining = max(0, joinWindowMs - sinceEndpoint)
            return (newId, remaining, max(maxHoldMs, joinWindowMs), audioEnded)
        }
        // Round 11b item 7: the feed ended while this fragment was being
        // held - the end-of-audio release was queued before this final got
        // routed, or ran and found nothing yet. Nothing can join the
        // fragment any more, so it goes through now instead of waiting out
        // the window.
        if ended {
            releaseHeldFragment(onlyIfQuiet: false)
            return
        }
        vadDebugLog("final: fragment held (\(text))")
        Task.detached { [weak self] in
            // The window is in ms (round 10b item 1).
            try? await Task.sleep(nanoseconds: UInt64(window * 1_000_000))
            guard let self else { return }
            self.releaseHeldFragment(id: id, onlyIfQuiet: true)
            // Speech resumed but never produced a final that joined it: drop
            // the fragment at the hard limit.
            try? await Task.sleep(nanoseconds: UInt64((maxHold - window) * 1_000_000))
            self.dropHeldFragment(id: id)
        }
    }

    /// Release a held fragment as a request. The timer path also checks that
    /// speech never resumed; the end-of-audio path cannot (there is none).
    private func releaseHeldFragment(id: Int? = nil, onlyIfQuiet: Bool) {
        let text: String? = withLock {
            guard let held = heldFragment else { return nil }
            if let id, held.id != id { return nil }
            if onlyIfQuiet, held.speechResumed { return nil }
            heldFragment = nil
            return held.text
        }
        guard let text else { return }
        vadDebugLog("held fragment released: \(text)")
        submitRequest(text)
    }

    /// Drop a held fragment that outlived `maxHoldMs` without being joined.
    private func dropHeldFragment(id: Int) {
        let dropped: String? = withLock {
            guard let held = heldFragment, held.id == id else { return nil }
            heldFragment = nil
            return held.text
        }
        if let dropped { vadDebugLog("held fragment expired, dropped: \(dropped)") }
    }

    /// Speech resumed under the held fragment (the mic path sets it under the
    /// lock; this is the test seam): the timer no longer releases it.
    func noteSpeechResumed() {
        withLock { heldFragment?.speechResumed = true }
    }

    /// A yes/no final answers a pending confirmation or ask instead of
    /// starting a request; false when nothing is pending or it is not an
    /// answer. The test seam (round 10b item 1).
    func consumeAnswer(_ text: String) -> Bool {
        guard RequestGate.isAnswer(text) else { return false }
        let confirming = withLock({ request })?.withLock { $0.pendingConfirm } ?? false
        let asked = withLock { pendingAsk != nil }
        guard confirming || asked else { return false }
        vadDebugLog("answer: \(text)")
        let negativeWords: Set<String> = ["no", "nope", "nah"]
        let negative = RequestGate.tokens(text).contains { negativeWords.contains($0) }
        if confirming {
            // A spoken yes goes through the voice path: it confirms
            // reversible actions only (round 12), never the hardware one.
            if negative { cancelCurrentRequest() } else { _ = confirmPendingRequestByVoice() }
            withLock { pendingAsk = nil; pendingAskLabel = nil }
            return true
        }
        // An answer to an ask: "yes" accepts what it proposed, "no" drops it.
        // Either way the user hears back.
        let label = withLock { () -> String? in
            let label = pendingAskLabel
            pendingAsk = nil
            pendingAskLabel = nil
            return label
        }
        if negative {
            send(.statusText("Okay, cancelled. Say the request again."))
        } else if let label {
            submitRequest("click \(label)")
        } else {
            send(.statusText("Say the whole request again, for example \u{201C}open Safari\u{201D}."))
        }
        return true
    }

    // MARK: Requests

    /// Start a request from typed text or a final transcript.
    /// `previewOnly`: show the proposed action and complete without
    /// executing it or asking for confirmation (the onboarding practice
    /// request — its window is frontmost, so there is no real target app to
    /// act in, and the step promises nothing is executed).
    public func submitRequest(_ text: String, previewOnly: Bool = false) {
        let trimmed = SkyfallCore.CustomWords.apply(
            text.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard !trimmed.isEmpty else { return }
        guard let (active, speculative) = withLock({ () -> (ActiveRequest, SpeculativeJob?)? in
            if request != nil { return nil }
            let active = ActiveRequest(
                info: RequestInfo(id: UUID().uuidString, text: trimmed),
                previewOnly: previewOnly
            )
            request = active
            undoState = nil
            // A typed request has no mic timeline; the speech anchors stay
            // unset and the decision anchors carry the latency.
            let started = self.timeline ?? UtteranceTimeline(sampleOrigin: audioSamplesProcessed)
            self.timeline = started
            let candidate = speculativeJob
            let matching = candidate.flatMap {
                $0.normalizedText == SkyfallVoice.normalizeText(trimmed) ? $0 : nil
            }
            speculativeJob = nil
            if speculativeDecide { started.speculation = matching == nil ? "miss" : "pending" }
            started.noteDecisionStart(at: started.mark(matching?.startedAt ?? uptimeMs()))
            // A new request replaces a pending ask (round 10b item 1).
            self.pendingAsk = nil
            self.pendingAskLabel = nil
            self.vadDebugLog("submit: \(trimmed.prefix(40))")
            return (active, candidate)
        }) else {
            vadDebugLog("submit dropped: request active")
            return
        }

        send(.state(.acting))
        send(.requestStarted(id: active.info.id, text: active.info.text))
        Task.detached(priority: .userInitiated) { [weak self] in
            await self?.runRequest(active, speculative: speculative)
        }
    }

    private func finish(_ active: ActiveRequest, _ status: ResponseStatus) {
        let shouldFinish = withLock { () -> Bool in
            guard request?.info.id == active.info.id else { return false }
            request = nil
            return true
        }
        active.withLock {
            $0.pendingConfirm = false
            $0.confirmationTask?.cancel()
            $0.confirmationTask = nil
            $0.executing = false
            $0.paused = false
        }
        guard shouldFinish else { return }
        vadDebugLog("finish \(status): \(active.info.id.prefix(8)) \(active.info.text.prefix(30))")
        send(.responseDone(status))
        // Leave `.acting`: otherwise the bar keeps its spinner and the card
        // its Stop button after the request is over.
        let listening = withLock { micEnabled && mic != nil }
        send(.state(listening ? .listening : .micMuted))
    }

    private func fail(_ active: ActiveRequest, _ message: String) {
        send(.error(message))
        finish(active, .failed)
    }

    /// Send the target chip, record it as the current one, and start the
    /// thumbnail capture off the critical path: the decision never waits for
    /// it. When the image lands, an updated `.target` replaces the chip; on
    /// timeout the chip simply keeps its name. A fixture tree or a front-app
    /// override (bench, eval) skips the capture: those runs have no Screen
    /// Recording grant.
    private func emitTarget(_ target: TargetInfo) {
        withLock { currentTarget = target }
        send(.target(target))
        let provider = thumbnailProvider
        guard target.pid > 0,
            provider != nil || (treeFileOverride == nil && frontAppOverride == nil)
        else { return }
        let pid = target.pid
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let image: NSImage?
            if let provider {
                image = await provider(pid)
            } else {
                image = await TargetReader.thumbnail(pid: pid)
            }
            guard let image else { return }
            // A stale capture must not overwrite a newer chip.
            guard let current = withLock({ currentTarget }), current.pid == pid else { return }
            var updated = current
            updated.windowThumbnail = image
            send(.target(updated))
        }
    }

    private func runRequest(_ active: ActiveRequest, speculative: SpeculativeJob? = nil) async {
        let requestStartedAt = DispatchTime.now().uptimeNanoseconds
        // Every exit seals the timeline: a proposal waits for the renderer's
        // handoff (with a grace period), anything else seals at once.
        defer {
            withLock {
                // A live plan awaiting a confirmation, paused for takeover or
                // sleeping between steps keeps the timeline open: handleLiveOutcome
                // (or stop/timeout) seals it after input_ack is recorded.
                if liveModeValue, request != nil, timeline?.sealed == false {
                    return
                }
                sealTimelineLocked(reason: "request")
            }
        }
        func cancelled() -> Bool { active.cancelled.isSet }
        func checkCancelled() -> Bool {
            if cancelled() {
                finish(active, .cancelled)
                return true
            }
            return false
        }

        // Stage: Understand — the request was received.
        send(.stepsUpdated([Step(title: "Understand", status: .completed)]))

        var target: TargetInfo
        var timings = Timings()
        var decision: Decision
        /// The frontmost app the decision saw, for the follow-up context.
        var frontAppNameForContext: String?
        var precomputed: SpeculativeResult?
        var discardedDecision: Decision?
        if let speculative {
            let result = await speculative.task.value
            if speculative.normalizedText == SkyfallVoice.normalizeText(active.info.text) {
                precomputed = result
            }
            if precomputed == nil {
                discardedDecision = result?.decision
                withLock {
                    timeline?.speculation = "miss"
                    timeline?.noteDecisionStart(at: timeline?.mark(uptimeMs()) ?? 0)
                }
            } else {
                withLock { timeline?.speculation = "hit" }
            }
        }

        if let precomputed {
            target = precomputed.target
            timings = precomputed.timings
            decision = precomputed.decision
            emitTarget(target)
            // The tree may have moved while the user spoke: re-run the
            // safety checks when it changed since the speculation.
            let fresh: [Element]
            do {
                if let treeFile = treeFileOverride {
                    fresh = try parseTreeFile(treeFile)
                } else {
                    fresh = try treeFreshness.liveTree(frontPid: target.pid, excludePid: ownPid).tree.elements
                }
            } catch {
                fresh = []
            }
            if SkyfallCore.treeFingerprint(fresh) != precomputed.treeFingerprint {
                var recheckModel: (any Model)? = modelOverride
                if recheckModel == nil { recheckModel = await warmedModelOrWaiting() }
                let recheckArgs = ActArgs(
                    task: active.info.text, treeFile: treeFileOverride,
                    image: visionImageOverride, threshold: threshold, noVision: false,
                    shortlist: nil,
                    model: modelsRoot.appendingPathComponent(SkyfallCore.LITERT_MODEL_FILENAME),
                    litertLib: nil, dispatchDir: nil, front: nil, noSafetyCheck: false
                )
                decision.needsConfirmation = (try? SkyfallCore.safetyRecheck(
                    decision, freshElements: fresh, args: recheckArgs,
                    model: &recheckModel, timings: &timings
                )) ?? decision.needsConfirmation
            }
        } else {
            // The target chip: frontmost app, window title; the thumbnail
            // arrives as an update, off the decision path.
            if let override = targetOverride {
                target = override
            } else {
                target = await TargetReader.read(excludePid: ownPid)
            }
            emitTarget(target)
            send(.statusText("Finding target…"))
            send(.progress(0.2))
            if checkCancelled() { return }

            // The tree: live AX walk (own panels excluded) or a fixture file.
            var elements: [Element]
            do {
                if let treeFile = treeFileOverride {
                    elements = try parseTreeFile(treeFile)
                } else {
                    let tree = try treeFreshness.liveTree(frontPid: target.pid, excludePid: ownPid)
                    elements = tree.tree.elements
                    timings.axWalkMs = tree.walkMs
                }
            } catch {
                fail(active, "screen walk failed (\(error))")
                return
            }
            if elements.count > maxModelIds { elements = shortlist(elements, task: active.info.text) }
            send(.stepsUpdated([
                Step(title: "Understand", status: .completed),
                Step(title: "Find target", status: .current),
            ]))
            if checkCancelled() { return }
            send(.stepsUpdated([
                Step(title: "Understand", status: .completed),
                Step(title: "Find target", status: .current, detail: "model"),
            ]))

            let frontApp = frontAppOverride ?? (
                target.pid > 0
                    ? FrontAppInfo(
                        name: target.appName,
                        bundleId: NSRunningApplication(processIdentifier: target.pid)?.bundleIdentifier
                    )
                    : nil
            )
            var model: (any Model)? = modelOverride
            if model == nil { model = await warmedModelOrWaiting() }
            do {
                decision = try cascadeDecide(
                    ActArgs(
                        task: active.info.text, treeFile: treeFileOverride,
                        image: visionImageOverride, threshold: threshold, noVision: false,
                        shortlist: nil,
                        model: modelsRoot.appendingPathComponent(SkyfallCore.LITERT_MODEL_FILENAME),
                        litertLib: nil, dispatchDir: nil, front: nil, noSafetyCheck: false,
                        followUp: currentFollowUpContext(),
                        lastScroll: withLock { lastScrollMemory }
                    ),
                    elements: elements, frontApp: frontApp, model: &model,
                    timings: &timings, totalStarted: DispatchTime.now()
                )
            } catch {
                fail(active, "cascade failed (\(error))")
                return
            }
            frontAppNameForContext = frontApp?.name
        }
        // finish() records the wall time on the decision's own copy of the
        // timings; carry it onto the inout copy the timeline logs.
        timings.totalMs = decision.timings.totalMs
        withLock { timeline?.noteDecisionReady(timings: timings) }
        withLock {
            timeline?.noteDecision(
                requestText: active.info.text,
                stage: decision.stage.rawValue,
                plan: decision.actions.map(SkyfallCore.benchAction)
            )
        }
        // Round 11: remember this decision so a short follow-up within the
        // window ("give it a star") can resolve against it.
        withLock {
            followUpRecord = FollowUpRecord(
                task: active.info.text,
                targetLabel: decision.element?.label ?? Self.followUpTargetLabel(decision),
                targetApp: frontAppNameForContext ?? (target.pid > 0 ? target.appName : nil),
                atMs: uptimeMs()
            )
        }
        if let discardedDecision {
            // A discarded speculation: would it have shown something
            // different from the final decision? It must not be shown.
            let differs = discardedDecision.element?.id != decision.element?.id
                || discardedDecision.stage != decision.stage
            withLock { timeline?.speculationDiffers = differs }
        }
        // Capture whether the cascade's first action is inherently
        // irreversible before preference confirmations are layered on: voice
        // "yes" may confirm reversible actions only.
        let cascadeIrreversible = decision.needsConfirmation
            || (decision.actions.first.map {
                liveActionIsIrreversible($0, task: active.info.text, frontAppName: target.appName)
            } ?? false)
        if !decision.needsConfirmation, let firstAction = decision.actions.first {
            switch firstAction {
            case .open, .openURL:
                decision.needsConfirmation = confirmAppLaunches
            case .click, .clickPoint, .press, .type, .scroll:
                decision.needsConfirmation = confirmRoutineActions
            case .point, .highlight, .answer, .decline, .ask:
                break
            }
        }
        // An ask's question stays pending: the next yes/no final is its
        // answer, not a new request (round 10b item 1).
        if case .ask(let question)? = decision.actions.first {
            let label = decision.element?.label
            withLock {
                pendingAsk = question
                pendingAskLabel = label.flatMap { question.hasPrefix("Did you mean \($0)?") ? $0 : nil }
            }
        }
        if checkCancelled() { return }

        // The planned steps, then the first one as the preview.
        var steps = [
            Step(title: "Understand", status: .completed),
            Step(
                title: "Find target", status: .completed,
                detail: decision.stage.rawValue
            ),
        ]
        for (index, action) in decision.actions.enumerated() {
            steps.append(
                Step(title: stepTitle(action), status: index == 0 ? .current : .upcoming)
            )
        }
        if decision.continues {
            steps.append(Step(title: "Next step after this one runs", status: .upcoming))
        }
        send(.stepsUpdated(steps))

        guard let first = decision.actions.first else {
            // Every stage missed: nothing to propose.
            send(.statusText("No action proposed"))
            send(.progress(1.0))
            finish(active, .completed)
            return
        }
        let responseMs = Double(DispatchTime.now().uptimeNanoseconds - requestStartedAt) / 1_000_000
        withLock {
            recentResponseTimesMs.append(responseMs)
            if recentResponseTimesMs.count > 10 {
                recentResponseTimesMs.removeFirst(recentResponseTimesMs.count - 10)
            }
        }
        send(.proposedAction(
            ProposedAction(
                action: first, p: decision.p, stage: decision.stage,
                needsConfirmation: decision.needsConfirmation
            )
        ))
        withLock { timeline?.notePreviewSent() }
        send(.progress(0.75))
        send(.statusText(actionSummary(first)))

        if liveMode, !active.previewOnly,
           let first = decision.actions.first, !isConversational(first) {
            active.withLock {
                $0.plan = decision.actions
                $0.planIndex = 0
                $0.target = target
                $0.decision = decision
                $0.expectedAppName = target.appName
                $0.expectedPid = target.pid
                $0.actionCount = 0
                $0.currentTaskText = active.info.text
                $0.continuationText = continuationRemainder(decision)
                $0.screenFollowUp = decision.stage != .rule
                $0.performedSummaries = []
                $0.lastActionSignature = nil
                $0.approvedIndex = nil
                $0.paused = false
                $0.executing = false
            }
            if decision.needsConfirmation || cascadeIrreversible {
                active.withLock {
                    $0.pendingConfirm = true
                    $0.confirmationIrreversible = cascadeIrreversible
                    $0.hardwareProof = nil
                    $0.confirmationGeneration += 1
                }
                scheduleConfirmationTimeout(active)
                send(.confirmDetails(liveConfirmationDetails(
                    first, appName: target.appName
                )))
                send(.confirmRequest)
                return
            }
            let generation: Int = active.withLock {
                $0.executing = true
                $0.executionGeneration += 1
                return $0.executionGeneration
            }
            let outcome = await executeLivePlan(active, generation: generation)
            await handleLiveOutcome(outcome, active: active)
            return
        }
        if decision.needsConfirmation, !active.previewOnly {
            active.withLock { $0.pendingConfirm = true }
            send(.confirmRequest)
            return
        }
        send(.progress(1.0))
        finish(active, .completed)
    }

    // MARK: Live control (round 12)

    private enum LiveRunOutcome {
        case done
        case asked
        case paused
        case stopped
        case rateLimited
        case verificationFailed(String)
        case waitingConfirmation
        case failed(String)
        case superseded
    }

    private enum LiveVerifyError: Error {
        case failed(String)
        case interrupted

        var reason: String {
            switch self {
            case .failed(let reason): return reason
            case .interrupted: return "interrupted"
            }
        }
    }

    private struct LivePostResult {
        var ok: Bool
        var message: String
    }

    private func isConversational(_ action: PlannedAction) -> Bool {
        switch action {
        case .answer, .decline, .ask: return true
        default: return false
        }
    }

    /// Test seam: the controller holding inputs (and posting through the
    /// injected poster).
    func liveInputController() -> LiveInputController { liveInput() }

    private func liveInput() -> LiveInputController {
        withLock {
            if let existing = liveInputStorage { return existing }
            let poster = eventPosterOverride ?? CGEventPoster()
            let controller = LiveInputController(poster: poster)
            liveInputStorage = controller
            return controller
        }
    }

    private func liveScreen() -> LiveScreenProbe {
        if let override = screenProbeOverride { return override }
        return defaultScreenProbe
    }

    /// Install the listen-only tap; false when macOS refuses it (no Input
    /// Monitoring / Accessibility grant). Live mode never runs without it:
    /// takeover, Esc and hardware confirmation all depend on the tap.
    @discardableResult
    private func configureLiveTap() -> Bool {
        let tap: EventTapInstalling? = withLock {
            if liveTap == nil {
                liveTap = eventTapOverride ?? CGEventTapMonitor()
            }
            if tapInstalled { return nil }
            tapInstalled = true
            return liveTap
        }
        guard let tap else { return true }
        let ok = tap.start { [weak self] event in
            self?.handleTapEvent(event)
        }
        if !ok {
            withLock { tapInstalled = false }
        }
        return ok
    }

    /// The message when the tap cannot be installed.
    static let liveTapUnavailableMessage =
        "Live mode is off: Skyfall needs Input Monitoring (System Settings › Privacy & Security) to notice when you take over."

    /// Turn live mode back off after a refused tap, and say why.
    private func refuseLiveMode() {
        withLock {
            liveModeValue = false
            liveSettings.liveMode = false
        }
        send(.liveMode(false))
        send(.statusText(Self.liveTapUnavailableMessage))
        send(.error(Self.liveTapUnavailableMessage))
    }

    /// Listen-only event handling: physical takeover pauses an executing
    /// plan at once and releases every held input; a hardware click/key
    /// press while a confirmation is pending is the only valid proof.
    private func handleTapEvent(_ event: TapEvent) {
        let live = liveMode
        guard live else { return }
        guard let active = withLock({ request }) else { return }
        trackPhysicalCursor(event, active: active)
        if event.isPhysical, event.type == .keyDown, event.keyCode == LiveConfirmationGate.escapeKeyCode {
            globalStop()
            return
        }
        if active.withLock({ $0.pendingConfirm }) {
            if LiveConfirmationGate.isHardwareConfirmEvent(event) {
                active.withLock {
                    $0.hardwareProof = HardwareProof(
                        type: event.type, timestampMs: event.timestampMs, location: event.location
                    )
                }
                // The click still has to land on the confirm control, which
                // then calls confirmPendingRequest with this proof.
            } else if !event.isHardware {
                // A tagged/Skyfall or non-HID synthetic event never proves a
                // confirmation, and clears any proof so a stale click cannot
                // stand in for a person.
                active.withLock { $0.hardwareProof = nil }
            }
            return
        }
        guard event.isPhysicalTakeoverInput else { return }
        if event.type == .mouseMoved, !isDeliberateMovement(event) { return }
        let shouldPause = active.withLock { $0.executing && !$0.paused && !$0.cancelled.isSet }
        guard shouldPause else { return }
        withLock { takeoverAnchor = event.location }
        active.withLock {
            $0.paused = true
            $0.executing = false
            $0.executionGeneration += 1
        }
        let released = liveInput().releaseAllHeld()
        let latency = max(0, LiveClock.nowMs() - event.timestampMs)
        pauseMetrics.record(latency)
        send(.livePaused(LivePauseInfo(
            reason: "you took over", releasedInputs: released.count, latencyMs: latency
        )))
        send(.statusText("Paused — you took over"))
        actionLog.record(ActionLogEntry(
            request: active.info.text, action: "Pause", target: nil,
            app: active.withLock { $0.expectedAppName },
            result: "paused (released \(released.count) held input\(released.count == 1 ? "" : "s"))",
            event: Self.describe(event)
        ))
    }

    /// Tiny trackpad drift must not read as a takeover. Remember where the
    /// physical cursor is whenever no plan is executing, and treat
    /// `.mouseMoved` as takeover only once the cursor has moved deliberately
    /// past ``takeoverMovementThresholdPt`` from that anchor. Clicks, drags,
    /// scrolls and key presses always count as takeover.
    private func trackPhysicalCursor(_ event: TapEvent, active: ActiveRequest) {
        guard !event.isSkyfallEvent else { return }
        let executing = active.withLock { $0.executing && !$0.paused && !$0.cancelled.isSet }
        withLock {
            if takeoverAnchor == nil || !executing { takeoverAnchor = event.location }
        }
    }

    private func isDeliberateMovement(_ event: TapEvent) -> Bool {
        withLock { () -> Bool in
            guard let anchor = takeoverAnchor else { return true }
            return hypot(
                event.location.x - anchor.x, event.location.y - anchor.y
            ) > Self.takeoverMovementThresholdPt
        }
    }

    /// Points of cursor travel that count as deliberate takeover movement.
    /// Trackpad drift and ghost events stay well below this; a deliberate
    /// flick crosses it within a few events.
    private static let takeoverMovementThresholdPt: CGFloat = 24

    /// Human-readable event description for the action log's pause diagnostics.
    private static func describe(_ event: TapEvent) -> String {
        let name: String
        switch event.type {
        case .mouseMoved: name = "mouseMoved"
        case .leftMouseDown: name = "leftMouseDown"
        case .leftMouseUp: name = "leftMouseUp"
        case .rightMouseDown: name = "rightMouseDown"
        case .rightMouseUp: name = "rightMouseUp"
        case .otherMouseDown: name = "otherMouseDown"
        case .otherMouseUp: name = "otherMouseUp"
        case .leftMouseDragged: name = "leftMouseDragged"
        case .rightMouseDragged: name = "rightMouseDragged"
        case .otherMouseDragged: name = "otherMouseDragged"
        case .scrollWheel: name = "scrollWheel"
        case .keyDown: name = "keyDown"
        default: name = "type=\(event.type.rawValue)"
        }
        return "\(name) @ (\(Int(event.location.x)), \(Int(event.location.y))) src=\(event.sourceStateID)"
    }

    private func scheduleConfirmationTimeout(_ active: ActiveRequest) {
        let generation = active.withLock { $0.confirmationGeneration }
        let timeoutMs = confirmationTimeoutMs
        active.withLock { $0.confirmationTask?.cancel() }
        let task = Task.detached(priority: .utility) { [weak self] in
            let nanos = UInt64(max(1, timeoutMs) * 1_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.confirmationTimedOut(active, generation: generation)
        }
        active.withLock { $0.confirmationTask = task }
    }

    private func confirmationTimedOut(_ active: ActiveRequest, generation: Int) {
        let stillPending = active.withLock {
            $0.pendingConfirm && $0.confirmationGeneration == generation
        }
        guard stillPending else { return }
        active.withLock {
            $0.pendingConfirm = false
            $0.confirmationTask = nil
        }
        send(.statusText("Confirmation timed out"))
        withLock { sealTimelineLocked(reason: "confirm-timeout", force: true) }
        finish(active, .cancelled)
    }

    private func startOrResumeConfirmed(_ active: ActiveRequest) -> Bool {
        let generation: Int? = active.withLock {
            guard !$0.paused, !$0.cancelled.isSet else { return nil }
            $0.executing = true
            $0.executionGeneration += 1
            return $0.executionGeneration
        }
        guard let generation else { return false }
        // A confirmation that arrived after the proposal returned starts its
        // own timeline so input_ack is recorded on the utterance.
        withLock {
            if timeline == nil {
                timeline = UtteranceTimeline(sampleOrigin: audioSamplesProcessed)
            }
        }
        send(.progress(0.85))
        send(.statusText("Acting…"))
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let outcome = await self.executeLivePlan(active, generation: generation)
            await self.handleLiveOutcome(outcome, active: active)
        }
        return true
    }

    private func continuationRemainder(_ decision: Decision) -> String? {
        guard decision.continues, let note = decision.note else { return nil }
        let prefix = "continues: "
        guard note.hasPrefix(prefix) else { return nil }
        let remainder = String(note.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        return remainder.isEmpty ? nil : remainder
    }

    private func liveActionIsIrreversible(
        _ action: PlannedAction, task: String, frontAppName: String?
    ) -> Bool {
        switch action {
        case .press(let combo) where combo.keys == "cmd+w":
            // "close tab"/"close window" is reversible (the undo offer reopens
            // the tab); "delete this page" and other destructive phrasings
            // still need a hardware confirmation.
            let first = task.lowercased().split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
            return first != "close"
        case .click, .clickPoint, .press, .type:
            return SkyfallCore.needsConfirmationAction(
                task: task, action: action, frontAppName: frontAppName,
                focused: SkyfallCore.focusedField()
            )
        default:
            return false
        }
    }

    private func livePrefRequiresConfirmation(_ action: PlannedAction) -> Bool {
        switch action {
        case .open, .openURL:
            return confirmAppLaunches
        case .click, .clickPoint, .press, .type, .scroll:
            return confirmRoutineActions
        case .point, .highlight, .answer, .decline, .ask:
            return false
        }
    }

    private func liveConfirmationSummary(
        _ action: PlannedAction, appName: String?
    ) -> String {
        let app = appName ?? "the front app"
        switch action {
        case .click(let element, _, _):
            return "click \(element.label) in \(app)"
        case .clickPoint(_, _, let target):
            return "click \(target) in \(app)"
        case .press(let combo):
            return "press \(combo.display) in \(app)"
        case .type(let text, let into):
            if let into { return "type \"\(text)\" into \(into.label) in \(app)" }
            return "type \"\(text)\" in \(app)"
        case .scroll(let direction, let amount, _):
            return "scroll \(direction.rawValue) \(amount) in \(app)"
        case .open(let appRef):
            return "open \(appRef.name)"
        case .openURL(let url, _):
            return "open \(url)"
        case .point(_, _, _, let target):
            return "point at \(target)"
        case .highlight(let text, _, _, _, _):
            return "highlight \(text)"
        case .answer, .decline, .ask:
            return "complete the request"
        }
    }

    private func liveConfirmationDetails(
        _ action: PlannedAction, appName: String?
    ) -> ConfirmationDetails {
        let app = appName ?? "the front app"
        switch action {
        case .click(let element, _, _):
            return ConfirmationDetails(action: "Click", target: "\"\(element.label)\"", app: app)
        case .clickPoint(_, _, let target):
            return ConfirmationDetails(action: "Click", target: "\"\(target)\"", app: app)
        case .press(let combo):
            return ConfirmationDetails(action: "Press", target: combo.display, app: app)
        case .type(let text, let into):
            let target = into.map { "\"\($0.label)\"" } ?? "\"\(text)\""
            return ConfirmationDetails(action: "Type", target: target, app: app)
        case .scroll(let direction, let amount, _):
            return ConfirmationDetails(action: "Scroll \(direction.rawValue) \(amount)", target: "the page", app: app)
        case .open(let appRef):
            return ConfirmationDetails(action: "Open", target: appRef.name, app: app)
        case .openURL(let url, _):
            return ConfirmationDetails(action: "Open", target: url, app: app)
        case .point(_, _, _, let target):
            return ConfirmationDetails(action: "Point", target: "\"\(target)\"", app: app)
        case .highlight(let text, _, _, _, _):
            return ConfirmationDetails(action: "Highlight", target: "\"\(text)\"", app: app)
        case .answer, .decline, .ask:
            return ConfirmationDetails(action: "Complete", target: "the request", app: app)
        }
    }

    private func liveActionProgress(_ action: PlannedAction) -> String {
        switch action {
        case .click(let element, _, _): return "Clicking \(element.label)…"
        case .clickPoint(_, _, let target): return "Clicking \(target)…"
        case .press(let combo): return "Pressing \(combo.display)…"
        case .type(let text, _): return "Typing \"\(text)\"…"
        case .scroll(let direction, _, _): return "Scrolling \(direction.rawValue)…"
        case .open(let app): return "Opening \(app.name)…"
        case .openURL(let url, _): return "Opening \(url)…"
        case .point(_, _, _, let target): return "Pointing at \(target)…"
        case .highlight(let text, _, _, _, _): return "Highlighting \(text)…"
        case .answer, .decline, .ask: return "Finishing…"
        }
    }

    private func executeLivePlan(
        _ active: ActiveRequest, generation: Int
    ) async -> LiveRunOutcome {
        // No tap, no live input: without it a person could not take over,
        // stop with Esc, or confirm (the tap may have been refused or lost).
        guard withLock({ tapInstalled }) else {
            return .failed(Self.liveTapUnavailableMessage)
        }
        while true {
            let state: (
                paused: Bool, cancelled: Bool, generation: Int, index: Int,
                planCount: Int, continuation: String?, count: Int, followUp: Bool
            ) = active.withLock {
                (
                    $0.paused, $0.cancelled.isSet, $0.executionGeneration,
                    $0.planIndex, $0.plan.count, $0.continuationText, $0.actionCount,
                    $0.screenFollowUp
                )
            }
            if state.generation != generation { return .superseded }
            if state.cancelled { return .stopped }
            if state.paused { return .paused }
            if state.index >= state.planCount {
                if let remainder = state.continuation, !remainder.isEmpty {
                    active.withLock { $0.continuationText = nil }
                    if let failure = await beginContinuation(active, text: remainder) {
                        return failure
                    }
                    continue
                }
                if state.followUp {
                    if let outcome = await beginScreenFollowUp(active) {
                        return outcome
                    }
                    continue
                }
                return .done
            }
            if state.count >= LIVE_MAX_ACTIONS_PER_REQUEST {
                return .rateLimited
            }
            let plan = active.withLock { $0.plan }
            let index = state.index
            let action = plan[index]
            let taskText = active.withLock { $0.currentTaskText }
            let expected = active.withLock {
                ($0.expectedAppName ?? $0.target?.appName ?? "", $0.expectedPid)
            }
            let expectedName = expected.0
            let expectedPid = expected.1

            if isConversational(action) {
                active.withLock {
                    $0.planIndex = index + 1
                    $0.actionCount += 1
                }
                continue
            }

            // Confirmations: irreversible actions (and preference-flagged
            // ones) need a hardware confirmation before they run.
            let irreversible = liveActionIsIrreversible(
                action, task: taskText, frontAppName: expectedName
            )
            let prefConfirm = livePrefRequiresConfirmation(action)
            let approved = active.withLock { $0.approvedIndex == index }
            if !approved && (irreversible || prefConfirm) {
                let details = liveConfirmationDetails(action, appName: expectedName)
                active.withLock {
                    $0.pendingConfirm = true
                    $0.confirmationIrreversible = irreversible
                    $0.hardwareProof = nil
                    $0.confirmationGeneration += 1
                    $0.executing = false
                }
                scheduleConfirmationTimeout(active)
                send(.confirmDetails(details))
                send(.statusText("Confirm: \(details.summary)"))
                send(.confirmRequest)
                return .waitingConfirmation
            }

            // Check every step against the current screen before posting.
            do {
                try await verifyLiveAction(
                    action, active: active, expectedName: expectedName,
                    expectedPid: expectedPid, generation: generation
                )
            } catch let error as LiveVerifyError {
                switch error {
                case .interrupted:
                    let after = active.withLock {
                        (paused: $0.paused, cancelled: $0.cancelled.isSet, generation: $0.executionGeneration)
                    }
                    if after.generation != generation { return .superseded }
                    if after.cancelled { return .stopped }
                    if after.paused { return .paused }
                    return .superseded
                case .failed(let reason):
                    return .verificationFailed(reason)
                }
            } catch {
                return .verificationFailed("could not read the current screen")
            }

            let beforePost = active.withLock {
                (paused: $0.paused, cancelled: $0.cancelled.isSet, generation: $0.executionGeneration)
            }
            if beforePost.generation != generation { return .superseded }
            if beforePost.cancelled { return .stopped }
            if beforePost.paused { return .paused }

            send(.statusText(liveActionProgress(action)))
            let probe = liveScreen()
            let beforeCount = probe.notificationCount
            let postedAt = LiveClock.nowMs()
            let result = await performLiveAction(action, active: active)
            active.withLock {
                $0.planIndex = index + 1
                $0.actionCount += 1
                $0.performedSummaries.append(livePerformedSummary(action))
                $0.lastActionSignature = liveActionSignature(action)
                if $0.approvedIndex == index { $0.approvedIndex = nil }
            }
            let afterPost = active.withLock {
                (paused: $0.paused, cancelled: $0.cancelled.isSet, generation: $0.executionGeneration)
            }
            if afterPost.generation != generation {
                logLiveAction(action, active: active, appName: expectedName, result: afterPost.cancelled ? "stopped" : "paused")
                return afterPost.cancelled ? .stopped : .superseded
            }
            if afterPost.cancelled {
                logLiveAction(action, active: active, appName: expectedName, result: "stopped")
                return .stopped
            }
            if afterPost.paused {
                logLiveAction(action, active: active, appName: expectedName, result: "paused")
                return .paused
            }
            if !result.ok {
                logLiveAction(action, active: active, appName: expectedName, result: "failed: \(result.message)")
                return .failed(result.message)
            }
            offerUndo(after: action, active: active, appName: expectedName)
            liveEventPostedHook?(action, index, active.withLock { $0.actionCount })

            let settle = await waitForSettle(
                active, generation: generation, probe: probe,
                notificationsBefore: beforeCount, postedAt: postedAt
            )
            switch settle {
            case .interrupted(let ackMs):
                if let ackMs {
                    withLock { timeline?.noteInputAck(durationMs: ackMs) }
                }
                let after = active.withLock {
                    (paused: $0.paused, cancelled: $0.cancelled.isSet, generation: $0.executionGeneration)
                }
                let result = after.cancelled ? "stopped" : (after.paused ? "paused" : "superseded")
                logLiveAction(action, active: active, appName: expectedName, result: result)
                if after.generation != generation { return .superseded }
                if after.cancelled { return .stopped }
                if after.paused { return .paused }
                return .superseded
            case .settled(let ackMs, _):
                if let ackMs {
                    withLock { timeline?.noteInputAck(durationMs: ackMs) }
                }
                logLiveAction(action, active: active, appName: expectedName, result: "done")
            }
        }
    }

    private enum LiveSettleOutcome {
        case settled(ackMs: Double?, notifications: Int)
        case interrupted(ackMs: Double?)
    }

    private func waitForSettle(
        _ active: ActiveRequest, generation: Int, probe: LiveScreenProbe,
        notificationsBefore: Int, postedAt: Double
    ) async -> LiveSettleOutcome {
        let deadline = postedAt + settleTimeoutMs
        let pollMs = max(1, settlePollMs)
        while true {
            if probe.notificationCount > notificationsBefore {
                let ackAt = probe.lastNotificationMs ?? LiveClock.nowMs()
                let ackMs = max(0, ackAt - postedAt)
                return .settled(ackMs: ackMs, notifications: probe.notificationCount - notificationsBefore)
            }
            let state = active.withLock {
                (paused: $0.paused, cancelled: $0.cancelled.isSet, generation: $0.executionGeneration)
            }
            if state.generation != generation || state.paused || state.cancelled {
                if probe.notificationCount > notificationsBefore {
                    let ackAt = probe.lastNotificationMs ?? LiveClock.nowMs()
                    return .interrupted(ackMs: max(0, ackAt - postedAt))
                }
                return .interrupted(ackMs: nil)
            }
            let now = LiveClock.nowMs()
            if now >= deadline { return .settled(ackMs: nil, notifications: 0) }
            let sleepMs = min(pollMs, max(1, deadline - now))
            try? await Task.sleep(nanoseconds: UInt64(sleepMs * 1_000_000))
        }
    }

    private func liveFrontApp() -> (pid: Int32, name: String)? {
        if let provider = liveFrontAppProvider { return provider() }
        if let override = frontAppOverride {
            let expectedPid = withLock { request }?.withLock { $0.expectedPid } ?? 0
            return (expectedPid, override.name)
        }
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return (app.processIdentifier, app.localizedName ?? app.bundleIdentifier ?? "")
    }

    private func liveFrontAppMatches(expectedName: String, expectedPid: Int32) -> Bool {
        guard let actual = liveFrontApp() else { return false }
        if expectedPid > 0, actual.pid > 0, actual.pid != expectedPid { return false }
        if !expectedName.isEmpty {
            let a = actual.name.lowercased()
            let b = expectedName.lowercased()
            if a != b && !a.contains(b) && !b.contains(a) { return false }
        }
        return true
    }

    private func freshLiveTree(frontPid: pid_t, expectedPid: Int32) throws -> [Element] {
        if let probe = screenProbeOverride {
            return try probe.freshTree(frontPid: frontPid, excludePid: ownPid)
        }
        if let treeFile = treeFileOverride {
            return try parseTreeFile(treeFile)
        }
        return try defaultScreenProbe.freshTree(frontPid: frontPid, excludePid: ownPid)
    }

    private static func center(_ element: Element) -> (x: Double, y: Double) {
        (element.x + element.width / 2, element.y + element.height / 2)
    }

    private func verifyLiveAction(
        _ action: PlannedAction, active: ActiveRequest,
        expectedName: String, expectedPid: Int32, generation: Int
    ) async throws {
        let state = active.withLock {
            (paused: $0.paused, cancelled: $0.cancelled.isSet, generation: $0.executionGeneration)
        }
        if state.generation != generation || state.paused || state.cancelled {
            throw LiveVerifyError.interrupted
        }
        // These actions do not inspect or match screen elements. In
        // particular, opening an app must not pay for a fresh AX walk before
        // the launch can start.
        if case .open = action { return }
        if case .openURL = action { return }
        if case .point = action { return }
        if case .highlight = action { return }
        if isConversational(action) { return }
        let elements: [Element]
        do {
            elements = try freshLiveTree(frontPid: pid_t(expectedPid), expectedPid: expectedPid)
        } catch {
            throw LiveVerifyError.failed("could not read the current screen")
        }
        let afterTree = active.withLock {
            (paused: $0.paused, cancelled: $0.cancelled.isSet, generation: $0.executionGeneration)
        }
        if afterTree.generation != generation || afterTree.paused || afterTree.cancelled {
            throw LiveVerifyError.interrupted
        }
        guard liveFrontAppMatches(expectedName: expectedName, expectedPid: expectedPid) else {
            throw LiveVerifyError.failed("the front app changed")
        }
        let targetElement: Element?
        switch action {
        case .click(let element, _, _): targetElement = element
        case .type(_, let into): targetElement = into
        case .scroll(_, _, let at): targetElement = at
        case .point(let element, _, _, _): targetElement = element
        default: targetElement = nil
        }
        guard let targetElement else { return }
        let original = Self.center(targetElement)
        let candidates = elements.filter {
            $0.role == targetElement.role && $0.label == targetElement.label
        }
        guard !candidates.isEmpty else {
            throw LiveVerifyError.failed("the target no longer exists")
        }
        let nearest = candidates.min { lhs, rhs in
            let cl = Self.center(lhs)
            let cr = Self.center(rhs)
            let dl = hypot(cl.x - original.x, cl.y - original.y)
            let dr = hypot(cr.x - original.x, cr.y - original.y)
            return dl < dr
        }!
        let found = Self.center(nearest)
        let distance = hypot(found.x - original.x, found.y - original.y)
        if distance > LIVE_VERIFY_TOLERANCE_PT {
            throw LiveVerifyError.failed("the target moved")
        }
    }

    private func performLiveAction(
        _ action: PlannedAction, active: ActiveRequest
    ) async -> LivePostResult {
        let input = liveInput()
        let pid = active.withLock { $0.expectedPid }
        let liveAX = screenProbeOverride == nil && pid > 0
        switch action {
        case .click(let element, let x, let y):
            let point = CGPoint(x: x, y: y)
            clickFeedback?(point)
            if liveAX {
                // Glide the cursor there first so the AX press (which does
                // not move the pointer) still shows where the click lands.
                liveInput().easeMouseTo(point)
                if AXActions.press(at: point, pid: pid_t(pid), label: element.label) {
                    return LivePostResult(ok: true, message: "pressed")
                }
            }
            input.click(at: point)
            return LivePostResult(ok: true, message: "clicked")
        case .clickPoint(let x, let y, let target):
            let point = CGPoint(x: x, y: y)
            clickFeedback?(point)
            if liveAX {
                liveInput().easeMouseTo(point)
                if AXActions.press(at: point, pid: pid_t(pid), label: target) {
                    return LivePostResult(ok: true, message: "pressed")
                }
            }
            input.click(at: point)
            return LivePostResult(ok: true, message: "clicked")
        case .press(let combo):
            input.press(combo)
            return LivePostResult(ok: true, message: "pressed")
        case .type(let text, let into):
            if SkyfallCore.isDeniedTypedText(text) {
                return LivePostResult(ok: false, message: "refused to type that command")
            }
            if liveAX, let into, AXActions.insert(text, into: into, pid: pid_t(pid)) {
                return LivePostResult(ok: true, message: "typed")
            }
            if let into {
                let c = Self.center(into)
                input.click(at: CGPoint(x: c.x, y: c.y))
            }
            input.postText(text)
            return LivePostResult(ok: true, message: "typed")
        case .scroll(let direction, let amount, let at):
            let point: CGPoint?
            if let at {
                let c = Self.center(at)
                point = CGPoint(x: c.x, y: c.y)
            } else {
                // No target element: move the mouse to the center of the
                // frontmost app's window so the scroll reaches it.
                if let frontApp = NSWorkspace.shared.frontmostApplication,
                   let frame = frontWindowFrame(pid: frontApp.processIdentifier) {
                    point = CGPoint(x: frame.midX, y: frame.midY)
                } else {
                    point = nil
                }
            }
            input.scroll(direction: direction, amount: max(1, amount), at: point)
            withLock { lastScrollMemory = (direction, amount) }
            return LivePostResult(ok: true, message: "scrolled")
        case .open(let app):
            let opened: LiveOpenedApp
            if let opener = liveAppOpener {
                opened = await opener(app)
            } else {
                opened = await openApplication(app)
            }
            if opened.ok {
                active.withLock {
                    $0.expectedAppName = app.name
                    if let pid = opened.pid, pid > 0 { $0.expectedPid = pid }
                }
                if screenProbeOverride == nil, let openedPid = opened.pid, openedPid > 0 {
                    treeFreshness.observeApp(pid_t(openedPid))
                    _ = AXActions.waitForWindow(
                        pid: pid_t(openedPid),
                        cancelled: { active.cancelled.isSet }
                    )
                }
            }
            return LivePostResult(
                ok: opened.ok,
                message: opened.message.isEmpty ? "open \(app.name)" : opened.message
            )
        case .openURL(let url, let browser):
            if let browser {
                let opened = liveAppOpener != nil ? await liveAppOpener!(browser) : await openApplication(browser)
                if opened.ok, screenProbeOverride == nil, let openedPid = opened.pid, openedPid > 0 {
                    _ = AXActions.waitForWindow(pid: pid_t(openedPid), cancelled: { active.cancelled.isSet })
                    active.withLock {
                        $0.expectedAppName = browser.name
                        $0.expectedPid = openedPid
                    }
                }
            }
            guard let parsed = URL(string: url) else {
                return LivePostResult(ok: false, message: "could not open \(url)")
            }
            let ok = NSWorkspace.shared.open(parsed)
            return LivePostResult(ok: ok, message: ok ? "opened \(url)" : "could not open \(url)")
        case .point, .highlight:
            return LivePostResult(ok: true, message: "shown")
        case .answer, .decline, .ask:
            return LivePostResult(ok: true, message: "finished")
        }
    }

    private func openApplication(_ app: AppRef) async -> LiveOpenedApp {
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == app.bundleId
        }) {
            // AppKit activation must run on the main thread: this path is
            // invoked from a detached task, and activating off the main
            // thread is flaky and can silently fail to switch apps.
            let ok = await MainActor.run {
                running.activate(options: [.activateAllWindows])
            }
            if ok {
                return LiveOpenedApp(ok: true, pid: running.processIdentifier, message: "activated")
            }
            // Fallback: activate the running instance through LaunchServices.
            if let url = running.bundleURL
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleId) {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                do {
                    let launched = try await NSWorkspace.shared.openApplication(
                        at: url, configuration: configuration
                    )
                    return LiveOpenedApp(ok: true, pid: launched.processIdentifier, message: "activated")
                } catch {
                    // Fall through to the failure below.
                }
            }
            return LiveOpenedApp(ok: false, pid: running.processIdentifier, message: "could not activate")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleId) {
            do {
                let running = try await NSWorkspace.shared.openApplication(
                    at: url, configuration: configuration
                )
                return LiveOpenedApp(ok: true, pid: running.processIdentifier, message: "opened")
            } catch {
                return LiveOpenedApp(ok: false, message: "could not open \(app.name) (\(error.localizedDescription))")
            }
        }
        if let urlString = app.url, let url = URL(string: urlString) {
            let ok = NSWorkspace.shared.open(url)
            return LiveOpenedApp(ok: ok, message: ok ? "opened" : "could not open \(app.name)")
        }
        return LiveOpenedApp(ok: false, message: "could not find \(app.name)")
    }

    private func logLiveAction(
        _ action: PlannedAction, active: ActiveRequest, appName: String?, result: String
    ) {
        let target: String?
        switch action {
        case .click(let element, _, _): target = element.label
        case .clickPoint(_, _, let name): target = name
        case .type(let text, let into):
            if into?.role == "AXSecureTextField" || SkyfallCore.focusedFieldIsSecure() {
                target = SkyfallCore.PASSWORD_REDACTION
            } else {
                target = into?.label ?? text
            }
        case .scroll(_, _, let at): target = at?.label
        case .open(let app): target = app.name
        case .openURL(let url, _): target = url
        case .point(_, _, _, let name): target = name
        case .highlight(let text, _, _, _, _): target = text
        case .press(let combo): target = combo.display
        case .answer, .decline, .ask: target = nil
        }
        let loggedAction: String
        if case .type = action,
            SkyfallCore.focusedFieldIsSecure()
                || (target == SkyfallCore.PASSWORD_REDACTION)
        {
            loggedAction = "type \(SkyfallCore.PASSWORD_REDACTION)"
        } else {
            loggedAction = action.description
        }
        actionLog.record(ActionLogEntry(
            request: active.info.text, action: loggedAction,
            target: target, app: appName, result: result
        ))
    }

    private func offerUndo(after action: PlannedAction, active: ActiveRequest, appName: String) {
        let offer: UndoOffer?
        switch action {
        case .type:
            offer = UndoOffer(kind: .typing, label: "Undo typing", shortcut: "⌘Z", appName: appName)
        case .press(let combo):
            if combo.keys == "cmd+w" {
                offer = UndoOffer(kind: .reopenTab, label: "Reopen tab", shortcut: "⌘⇧T", appName: appName)
            } else {
                offer = nil
            }
        case .click(let element, _, _):
            let label = element.label.lowercased()
            if label.contains("trash") || label.contains("move to trash") {
                offer = UndoOffer(kind: .putBack, label: "Put Back", shortcut: "⌘Z", appName: appName)
            } else {
                offer = nil
            }
        default:
            offer = nil
        }
        withLock {
            undoState = offer.map { ($0, appName, active.info.text) } ?? undoState
            if offer == nil { undoState = nil }
        }
        send(.undoOffer(offer))
    }

    private func beginContinuation(
        _ active: ActiveRequest, text: String
    ) async -> LiveRunOutcome? {
        send(.statusText("Continuing: \(text)"))
        let decision: Decision?
        if let provider = followUpDecisionProvider {
            decision = await provider(text)
        } else {
            decision = await computeFollowUpDecision(text, active: active)
        }
        guard let decision else {
            return .failed("Could not plan the next step: \(text)")
        }
        active.withLock {
            $0.plan = decision.actions
            $0.planIndex = 0
            $0.decision = decision
            $0.currentTaskText = text
            $0.continuationText = continuationRemainder(decision)
            $0.approvedIndex = nil
        }
        return nil
    }

    private func computeFollowUpDecision(
        _ text: String, active: ActiveRequest, skipInstant: Bool = false
    ) async -> Decision? {
        let expected = active.withLock { ($0.expectedAppName ?? "", $0.expectedPid) }
        let target: TargetInfo
        if let override = targetOverride {
            target = override
        } else if expected.1 > 0 {
            target = TargetInfo(appName: expected.0, pid: expected.1)
        } else {
            target = await TargetReader.read(excludePid: ownPid)
        }
        var elements: [Element]
        do {
            elements = try freshLiveTree(frontPid: pid_t(target.pid), expectedPid: target.pid)
        } catch {
            return nil
        }
        if elements.count > maxModelIds { elements = shortlist(elements, task: text) }
        let frontApp = frontAppOverride ?? FrontAppInfo(
            name: target.appName,
            bundleId: NSRunningApplication(processIdentifier: target.pid)?.bundleIdentifier
        )
        var timings = Timings()
        var model: (any Model)? = modelOverride
        if model == nil { model = await warmedModelOrWaiting() }
        do {
            return try cascadeDecide(
                ActArgs(
                    task: text, treeFile: treeFileOverride, image: visionImageOverride,
                    threshold: threshold, noVision: false, shortlist: nil,
                    model: modelsRoot.appendingPathComponent(SkyfallCore.LITERT_MODEL_FILENAME),
                    litertLib: nil, dispatchDir: nil, front: nil, noSafetyCheck: false,
                    skipInstant: skipInstant,
                    lastScroll: withLock { lastScrollMemory }
                ),
                elements: elements, frontApp: frontApp, model: &model,
                timings: &timings, totalStarted: DispatchTime.now()
            )
        } catch {
            return nil
        }
    }

    /// After a live plan that was not a complete instant command, re-read
    /// the screen and decide the next step from the original request.
    /// Returns a terminal outcome, or nil when a new plan was installed.
    private func beginScreenFollowUp(_ active: ActiveRequest) async -> LiveRunOutcome? {
        let snapshot = active.withLock {
            (goal: $0.info.text, history: $0.performedSummaries, last: $0.lastActionSignature)
        }
        send(.statusText("Looking at the screen…"))
        let decision: Decision?
        if let provider = screenFollowUpProvider {
            decision = await provider(snapshot.goal, snapshot.history)
        } else {
            let task = screenFollowUpTask(goal: snapshot.goal, history: snapshot.history)
            decision = await computeFollowUpDecision(task, active: active, skipInstant: true)
        }
        guard let decision else {
            return .failed("Could not plan the next step")
        }
        guard let first = decision.actions.first else {
            return .done
        }
        switch first {
        case .decline:
            return .done
        case .answer:
            send(.proposedAction(ProposedAction(
                action: first, p: decision.p, stage: decision.stage,
                needsConfirmation: false
            )))
            send(.statusText(actionSummary(first)))
            return .done
        case .ask(let question):
            withLock {
                pendingAsk = question
                pendingAskLabel = decision.element.flatMap {
                    question.hasPrefix("Did you mean \($0.label)?") ? $0.label : nil
                }
            }
            send(.proposedAction(ProposedAction(
                action: first, p: decision.p, stage: decision.stage,
                needsConfirmation: false
            )))
            send(.statusText(question))
            return .asked
        default:
            break
        }
        if let last = snapshot.last, liveActionSignature(first) == last {
            return .done
        }
        active.withLock {
            $0.plan = decision.actions
            $0.planIndex = 0
            $0.decision = decision
            $0.currentTaskText = snapshot.goal
            $0.continuationText = continuationRemainder(decision)
            $0.approvedIndex = nil
        }
        send(.proposedAction(ProposedAction(
            action: first, p: decision.p, stage: decision.stage,
            needsConfirmation: decision.needsConfirmation
        )))
        send(.statusText(actionSummary(first)))
        return nil
    }

    private func handleLiveOutcome(
        _ outcome: LiveRunOutcome, active: ActiveRequest
    ) async {
        switch outcome {
        case .done:
            withLock { sealTimelineLocked(reason: "live-done", force: true) }
            send(.progress(1.0))
            send(.statusText("Done"))
            finish(active, .completed)
        case .asked:
            withLock { sealTimelineLocked(reason: "live-asked", force: true) }
            send(.progress(1.0))
            finish(active, .completed)
        case .paused, .waitingConfirmation, .superseded:
            break
        case .stopped:
            withLock { sealTimelineLocked(reason: "live-stopped", force: true) }
            finish(active, .cancelled)
        case .rateLimited:
            send(.statusText("Stopped — limit of \(LIVE_MAX_ACTIONS_PER_REQUEST) actions per request. Please make a new request."))
            send(.proposedAction(ProposedAction(
                kind: .ask, p: nil, needsConfirmation: false, stage: .rule,
                question: "I reached the limit of \(LIVE_MAX_ACTIONS_PER_REQUEST) actions for one request. Please make a new request."
            )))
            withLock { sealTimelineLocked(reason: "live-rate-limit", force: true) }
            finish(active, .cancelled)
        case .verificationFailed(let reason):
            send(.statusText("Stopped — \(reason). Try again?"))
            send(.proposedAction(ProposedAction(
                kind: .ask, p: nil, needsConfirmation: false, stage: .rule,
                question: "The screen changed (\(reason)). Should I try again?"
            )))
            withLock { sealTimelineLocked(reason: "live-verify-failed", force: true) }
            finish(active, .cancelled)
        case .failed(let message):
            send(.error(message))
            withLock { sealTimelineLocked(reason: "live-failed", force: true) }
            finish(active, .failed)
        }
    }

    // MARK: Timeline seams (round 10: the WAV-replay bench, the app renderer)

    /// Load the voice engine without starting the mic (bench / WAV replay).
    public func prepareVoice() async throws {
        try await startVoiceSession()
    }

    /// Load the language model in the background (round 11, section D): the
    /// app calls this when listening starts, so the first request after a
    /// fresh launch finds the model already there.
    public func warmModel() {
        let root = modelsRoot
        let started = withLock { () -> Bool in
            if warmedModel != nil || warmingModel { return false }
            warmingModel = true
            return true
        }
        guard started else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let loaded = try? spawnModel(
                model: root.appendingPathComponent(SkyfallCore.LITERT_MODEL_FILENAME),
                litertLib: nil, dispatchDir: nil
            )
            guard let self else { return }
            withLock { self.warmedModel = loaded; self.warmingModel = false }
        }
    }

    /// The warm-loaded model, waiting while the load is still in flight.
    /// `nil` when no warm load was started or it failed: the cascade then
    /// spawns its own and reports the error as it always did.
    private func warmedModelOrWaiting() async -> (any Model)? {
        if let model = withLock({ warmedModel }) { return model }
        guard withLock({ warmingModel }) else { return nil }
        while withLock({ warmingModel }) {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return withLock({ warmedModel })
    }

    /// Round 11b item 6: settle the warm load and drop the model. The bench
    /// exits right after the last clip; a warm model - loaded or still
    /// loading - tearing down inside process exit raced it and aborted
    /// (Abort trap: 6).
    public func finishWarming() async {
        _ = await warmedModelOrWaiting()
        withLock { warmedModel = nil }
    }

    /// Feed one 16 kHz mono chunk as if the mic produced it (bench / WAV
    /// replay): the level and the samples go through the real mic path.
    public func injectAudio(samples: [Float]) {
        var sum = 0.0
        for sample in samples { sum += Double(sample) * Double(sample) }
        let rms = sqrt(sum / Double(max(1, samples.count)))
        handleMic(samples: samples, rms: rms)
    }

    /// The audio feed ended (mic off, or a replay finished): flush the VAD's
    /// buffered tail so a segment that never saw its silence threshold still
    /// closes - a replayed fixture can end before the 300 ms of silence the
    /// VAD waits for - and a fragment held from here on can no longer be
    /// joined (round 11b item 7).
    public func endOfAudio() async {
        withLock { audioEnded = true }
        if let feeder = withLock({ voiceFeeder }) {
            await feeder.drain()
        }
        await flushVoiceSession()
        // A held fragment with no more audio to join goes through as a
        // request (round 10b item 1) - after the flushed segment above.
        releaseHeldFragment(onlyIfQuiet: false)
    }

    /// The last decision a short follow-up may refer back to (round 11).
    private struct FollowUpRecord {
        var task: String
        var targetLabel: String?
        var targetApp: String?
        var atMs: Double
    }
    private var followUpRecord: FollowUpRecord?

    // Round 11, section D: the model a warm load produced, and whether a
    // load is still in flight, so the first request after a fresh launch does
    // not pay the model load.
    private var warmedModel: (any Model)?
    private var warmingModel = false
    /// When non-nil, decoded finals are collected for `--real-check` instead
    /// of being routed as requests.
    private var voiceCheckFinals: [String]?

    /// The kept decision as a context with its age, for the cascade's
    /// follow-up rule. `nil` when the record is absent or stale.
    private func currentFollowUpContext() -> FollowUpContext? {
        let record = withLock { followUpRecord }
        guard let record else { return nil }
        let ageMs = uptimeMs() - record.atMs
        guard ageMs <= SkyfallCore.FOLLOW_UP_WINDOW_MS else { return nil }
        return FollowUpContext(
            task: record.task, targetLabel: record.targetLabel,
            targetApp: record.targetApp, ageMs: ageMs
        )
    }

    /// The label of the decision's first click or open, for the context.
    private static func followUpTargetLabel(_ decision: Decision) -> String? {
        guard let action = decision.actions.first else { return nil }
        switch action {
        case .click(let element, _, _): return element.label
        case .open(let app): return app.name
        case .openURL(let url, _): return url
        case .point(_, _, _, let target): return target
        default: return nil
        }
    }

    /// Clear the voice state between replayed files (bench): VAD buffers,
    /// pending speech, partials, and any unfinished timeline.
    public func resetVoiceState() async {
        vadDebugLog("reset")
        withLock {
            pendingSpeech.removeAll()
            partialDecoding = false
            partialGeneration += 1
            lastPartialMs = uptimeMs()
            lastSpeakingMs = 0
            speechBuffered = false
            timeline = nil
            audioSamplesProcessed = 0
            lastPartialText = nil
            samePartialCount = 0
            earlyEndpointTriggered = false
            speculativeJob?.task.cancel()
            speculativeJob = nil
            heldFragment = nil
            audioEnded = false
            pendingAsk = nil
            pendingAskLabel = nil
            followUpRecord = nil
        }
        await resetVoiceSession()
    }

    /// The completed utterance timelines, in order (bench / debug).
    public var completedTimelineRecords: [UtteranceRecord] {
        withLock { completedTimelines }
    }

    /// The renderer (the app's panels, the bench's event consumer) has shown
    /// the proposal: the timeline records the handoff and seals.
    public func notePreviewRendered() {
        withLock {
            guard let timeline, timeline.previewSent, timeline.previewShownMs == nil,
                !timeline.sealed
            else {
                vadDebugLog("rendered: no-op (sent=\(timeline?.previewSent ?? false) shown=\(timeline?.previewShownMs ?? -1))")
                return
            }
            timeline.previewShownMs = timeline.mark(uptimeMs())
            // A live plan is still acting (or waiting for its confirmation):
            // keep the timeline open until the plan finishes so the AX
            // acknowledge lands on this utterance.
            if liveModeValue, request != nil {
                return
            }
            sealTimelineLocked(reason: "rendered")
        }
    }

    /// Seal the current timeline into a record (under the lock). A proposal
    /// whose renderer has not reported yet gets one grace period; the grace
    /// seal records whatever anchors exist.
    private func sealTimelineLocked(
        target: UtteranceTimeline? = nil, reason: String = "?", force: Bool = false
    ) {
        guard let timeline = target ?? self.timeline, !timeline.sealed else { return }
        vadDebugLog("seal via \(reason): sent=\(timeline.previewSent) shown=\(timeline.previewShownMs ?? -1)")
        if !force && timeline.previewSent && timeline.previewShownMs == nil {
            guard !timeline.graceScheduled else { return }
            timeline.graceScheduled = true
            // The grace seals this timeline, not whatever is current when it
            // fires: the next file may already have started its own.
            let pending = timeline
            Task.detached { [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.withLock { self?.sealTimelineLocked(target: pending, reason: "grace") }
            }
            return
        }
        timeline.sealed = true
        vadDebugLog(
            "sealed [\(reason)]: speech=\(timeline.speechStartMs ?? -1) end=\(timeline.speechEndMs ?? -1) "
                + "endpoint=\(timeline.endpointMs ?? -1) final=\(timeline.finalMs ?? -1) "
                + "preview=\(timeline.previewShownMs ?? -1)"
        )
        let record = timeline.makeRecord(textEnabled: StageLog.shared.textEnabled)
        completedTimelines.append(record)
        if self.timeline === timeline { self.timeline = nil }
        StageLog.shared.record(record)
    }

    // MARK: Voice check (--real-check): a fixture WAV through VAD + ASR

    /// Feed one 16 kHz mono WAV through the voice stack without the mic and
    /// return the joined transcripts of its segments.
    public func voiceCheck(wav: URL) async throws -> String {
        try await startVoiceSession()
        let samples = try WavFile.readMono16k(wav).samples
        withLock { voiceCheckFinals = [] }
        var offset = 0
        while offset < samples.count {
            let end = min(offset + 320, samples.count)
            injectAudio(samples: Array(samples[offset..<end]))
            offset = end
        }
        await endOfAudio()
        let joined = withLock { () -> String in
            let text = (voiceCheckFinals ?? []).joined(separator: " ")
            voiceCheckFinals = nil
            return text
        }
        await resetVoiceState()
        return joined
    }
}
