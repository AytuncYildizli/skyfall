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
// steps. Preview only: nothing is injected.
// ---------------------------------------------------------------------------

/// One in-flight request's mutable state.
final class ActiveRequest: @unchecked Sendable {
    let info: RequestInfo
    let cancelled = CancelFlag()
    /// Set by the request pipeline when the proposed action needs confirmation.
    private let lock = NSLock()
    private var pendingConfirmValue = false

    init(info: RequestInfo) {
        self.info = info
    }

    var pendingConfirm: Bool {
        lock.lock()
        defer { lock.unlock() }
        return pendingConfirmValue
    }

    func setPendingConfirm(_ value: Bool) {
        lock.lock()
        pendingConfirmValue = value
        lock.unlock()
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
    case .answer: return "Answer"
    case .decline: return "Decline"
    case .ask: return "Ask"
    }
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
    /// The thumbnail provider: `TargetReader.thumbnail` in production, a test's
    /// image in tests. A provider set alongside the fixture-tree or front-app
    /// override still captures — the override is the test seam.
    public var thumbnailProvider: (@Sendable (Int32) async -> NSImage?)?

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
    private var voice: VoiceEngine?
    private var micEnabled: Bool
    private var micStarting = false
    private var request: ActiveRequest?
    private var recentResponseTimesMs: [Double] = []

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
    /// The question of a pending yes/no `ask`: the next yes/no final is its
    /// answer, not a new request.
    private var pendingAsk: String?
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

    // Round 10: the per-utterance stage timeline.
    var timeline: UtteranceTimeline?
    private var completedTimelines: [UtteranceRecord] = []

    public init(micEnabled: Bool = true, modelsRoot: URL? = nil) {
        self.micEnabled = micEnabled
        self.modelsRoot = modelsRoot ?? SkyfallCore.modelRoot()
    }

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
        if micEnabled {
            await startMic()
        } else {
            send(.state(.micMuted))
        }
    }

    public func cancelCurrentRequest() {
        guard let active = withLock({ request }) else { return }
        vadDebugLog("cancel: \(active.info.id.prefix(8)) \(active.info.text.prefix(30))")
        if active.pendingConfirm {
            // Nothing is in flight; the pending confirmation is cancelled.
            withLock { request = nil }
            send(.responseDone(.cancelled))
            return
        }
        active.cancelled.set()
        send(.state(.stopping))
    }

    public func setMicEnabled(_ enabled: Bool) {
        withLock { micEnabled = enabled }
        if enabled {
            Task { await startMic() }
        } else {
            let stopped = withLock { () -> (MicSource?, SherpaVad?) in
                let mic = self.mic
                self.mic = nil
                return (mic, self.voice?.vad)
            }
            stopped.0?.stop()
            stopped.1?.reset()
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
            }
            send(.inputLevel(0))
            send(.state(.micMuted))
        }
    }

    public func confirmPendingRequest() {
        guard let active = withLock({ request }), active.pendingConfirm else { return }
        withLock { request = nil }
        // Preview mode: confirmation completes the request; nothing is
        // injected either way.
        send(.progress(1.0))
        send(.responseDone(.completed))
    }

    // MARK: Microphone

    private func startMic() async {
        let proceed = withLock { () -> Bool in
            if micStarting || mic != nil { return false }
            micStarting = true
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
        if await loadVoice() == nil {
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

    /// Load the voice engine once; nil when the assets are missing.
    private func loadVoice() async -> VoiceEngine? {
        if let existing = withLock({ voice }) { return existing }
        send(.statusText("Loading voice model…"))
        let root = self.modelsRoot
        let silenceMs = self.vadSilenceMs
        let loaded = await Task.detached(priority: .userInitiated) {
            try? VoiceEngine(modelsRoot: root, silenceMs: silenceMs)
        }.value
        guard let loaded else {
            send(.error("voice stack unavailable (sherpa-onnx dylib, Parakeet model or Silero VAD missing)"))
            return nil
        }
        withLock { voice = loaded }
        return loaded
    }

    /// The audio thread's view of the mic: level for the waveform, samples
    /// for the VAD, and speculative partials while speech is buffered.
    private func handleMic(samples: [Float], rms: Double) {
        let now = uptimeMs()
        var segments = [(start: Int, samples: [Float])]()
        var partial: [Float]?
        var generation = 0

        withLock {
            if now - lastLevelMs >= 33 {
                lastLevelMs = now
                send(.inputLevel(rms))
            }
            guard let voice else { return }
            if timeline == nil {
                timeline = UtteranceTimeline(sampleOrigin: audioSamplesProcessed)
            }
            voice.vad.accept(samples)
            audioSamplesProcessed += samples.count
            if vadDebugEnabled, voice.vad.hasSegment {
                vadDebugLog("hasSegment true")
            }
            if voice.vad.hasSegment {
                // The endpoint: a completed segment is queued (the VAD's
                // Empty is inverted, so hasSegment is only true once the
                // segment closes). Pop here (fast), transcribe on the
                // segment queue (the recognizer blocks for ~80 ms); the
                // segment's sample indices give the speech start and end.
                while voice.vad.hasSegment, let segment = voice.vad.popSegment() {
                    segments.append(segment)
                    vadDebugLog("pop start=\(segment.start) count=\(segment.samples.count)")
                    timeline?.noteSegment(
                        startSample: segment.start,
                        endSample: segment.start + segment.samples.count
                    )
                    timeline?.noteEndpoint(at: timeline!.mark(now))
                }
                // The utterance is finished: the next idle stretch may trim
                // the buffer back to its pre-roll.
                if !segments.isEmpty {
                    speechBuffered = false
                }
            } else {
                pendingSpeech.append(contentsOf: samples)
                let speaking = voice.vad.isSpeaking
                if speaking {
                    speechBuffered = true
                    lastSpeakingMs = now
                }
                // Inside a speech segment, or within the endpoint's silence
                // threshold plus one cadence tick of it: keep the partial
                // cadence. Outside it - idle listening - no partial decodes:
                // the decoder on its 250 ms cadence was decoding silence
                // (~155 % cpu on the idle probe, round 10b item 2). The tail
                // window matters: the text stops changing in the silence
                // after the last word, and the two identical partials that
                // make it stable - the speculation's trigger - land there,
                // after speech ended but before the final.
                let inWindow = speaking
                    || now - lastSpeakingMs < vadSilenceMs + partialIntervalMs
                if !inWindow, !speechBuffered, pendingSpeech.count > 16000 {
                    // Idle: keep only a second of pre-roll. The VAD reports
                    // speech a few chunks late, and the partial that fires at
                    // onset must still hear the utterance's first words -
                    // buffering from detection alone decoded "Seven" where
                    // the pre-gate run heard "Press 7."
                    pendingSpeech.removeFirst(pendingSpeech.count - 16000)
                }
                // Speech resumed inside a join window: the held fragment's
                // timer must not release it while the utterance continues.
                if heldFragment != nil, speaking {
                    heldFragment?.speechResumed = true
                }
                // A speculative partial on the cadence while speech buffers.
                // Parakeet decodes the whole buffer, there is no seek: the
                // !partialDecoding guard is the cap - a decode still running
                // skips the tick instead of queueing behind it, so one decode
                // never overlaps the next.
                if inWindow, now - lastPartialMs > partialIntervalMs, pendingSpeech.count > 8000, !partialDecoding {
                    lastPartialMs = now
                    partialGeneration += 1
                    generation = partialGeneration
                    // The whole utterance so far, not the drained remainder:
                    // the next partial re-decodes everything the user has
                    // said, so the text grows monotonically and stability is
                    // two identical partials in a row on the cadence.
                    partial = pendingSpeech
                    partialDecoding = true
                }
            }
        }

        if let partial {
            let generationValue = generation
            segmentQueue.async { [weak self] in
                self?.processPartial(partial, generation: generationValue)
            }
        }
        for segment in segments {
            let samples = segment.samples
            segmentQueue.async { [weak self] in
                self?.processSegment(samples)
            }
        }
    }

    private func processPartial(_ samples: [Float], generation: Int) {
        defer { withLock { partialDecoding = false } }
        guard withLock({ partialGeneration }) == generation else {
            vadDebugLog("partial drop: stale gen \(generation)")
            return
        }
        let started = uptimeMs()
        guard let text = try? voice?.recognizer.transcribe(samples) else { return }
        let decodeMs = uptimeMs() - started
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        handleDecodedPartial(trimmed, decodeMs: decodeMs, started: started)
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
            timeline.notePartial(at: at, decodeMs: decodeMs, text: text, textEnabled: StageLog.shared.textEnabled)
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
        send(.transcriptPartial(heldText ?? text))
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
    private func startSpeculativeDecision(text: String) {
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
        let segment: [Float]? = withLock {
            guard !earlyEndpointTriggered, let voice else { return nil }
            earlyEndpointTriggered = true
            // An empty flush means the VAD holds no speech yet: no endpoint,
            // the VAD closes the segment itself when the silence arrives.
            guard let segment = voice.vad.flush(), !segment.samples.isEmpty else { return nil }
            timeline?.noteSegment(
                startSample: segment.start,
                endSample: segment.start + segment.samples.count
            )
            if let timeline { timeline.noteEndpoint(at: timeline.mark(uptimeMs())) }
            return segment.samples
        }
        if let segment {
            segmentQueue.async { [weak self] in self?.processSegment(segment) }
        }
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
        do {
            let decision = try cascadeDecide(
                ActArgs(
                    task: text, treeFile: treeFileOverride, image: visionImageOverride,
                    threshold: threshold, noVision: true, shortlist: nil,
                    model: modelsRoot.appendingPathComponent(SkyfallCore.LITERT_MODEL_FILENAME),
                    litertLib: nil, dispatchDir: nil, front: nil, noSafetyCheck: false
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

    private func processSegment(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let started = uptimeMs()
        guard let text = try? voice?.recognizer.transcribe(samples) else {
            vadDebugLog("segment: transcribe threw")
            return
        }
        vadDebugLog("segment decode \(Int(uptimeMs() - started)) ms: \(text.prefix(40))")
        let decodeMs = uptimeMs() - started
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        withLock {
            timeline?.noteFinal(
                at: started, decodeMs: decodeMs,
                text: trimmed, textEnabled: StageLog.shared.textEnabled
            )
            lastPartialText = nil
            samePartialCount = 0
            earlyEndpointTriggered = false
        }
        send(.transcriptFinal(trimmed))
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
        if let active = withLock({ request }) {
            vadDebugLog("segment: request already active, dropped (active \(active.info.id.prefix(8)): \(active.info.text.prefix(30)))")
            return
        }
        routeFinal(trimmed)
    }

    // MARK: Filler gate and fragment joining (round 10b item 1)

    /// The mic's final path: join a held fragment, strip a leading filler,
    /// then hold, drop or submit. The test seam (round 10b item 1).
    func routeFinal(_ text: String) {
        let joined = withLock { () -> String in
            guard let held = heldFragment else { return text }
            heldFragment = nil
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
        (id, window) = withLock {
            heldFragmentSeq += 1
            let newId = heldFragmentSeq
            heldFragment = HeldFragment(id: newId, text: text, heldAtMs: uptimeMs())
            return (newId, joinWindowMs)
        }
        vadDebugLog("final: fragment held (\(text))")
        Task.detached { [weak self] in
            // The window is in ms (round 10b item 1).
            try? await Task.sleep(nanoseconds: UInt64(window * 1_000_000))
            guard let self else { return }
            self.releaseHeldFragment(id: id, onlyIfQuiet: true)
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
        let confirming = withLock { request?.pendingConfirm == true }
        let asked = withLock { pendingAsk != nil }
        guard confirming || asked else { return false }
        vadDebugLog("answer: \(text)")
        if confirming {
            let negative = RequestGate.tokens(text).contains("no")
            if negative { cancelCurrentRequest() } else { confirmPendingRequest() }
        }
        withLock { pendingAsk = nil }
        return true
    }

    // MARK: Requests

    /// Start a request from typed text or a final transcript.
    public func submitRequest(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let (active, speculative) = withLock({ () -> (ActiveRequest, SpeculativeJob?)? in
            if request != nil { return nil }
            let active = ActiveRequest(info: RequestInfo(id: UUID().uuidString, text: trimmed))
            request = active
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
        withLock {
            if request?.info.id == active.info.id { request = nil }
        }
        vadDebugLog("finish \(status): \(active.info.id.prefix(8)) \(active.info.text.prefix(30))")
        send(.responseDone(status))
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
            withLock { sealTimelineLocked(reason: "request") }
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
            target = await TargetReader.read(excludePid: ownPid)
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
            do {
                decision = try cascadeDecide(
                    ActArgs(
                        task: active.info.text, treeFile: treeFileOverride,
                        image: visionImageOverride, threshold: threshold, noVision: false,
                        shortlist: nil,
                        model: modelsRoot.appendingPathComponent(SkyfallCore.LITERT_MODEL_FILENAME),
                        litertLib: nil, dispatchDir: nil, front: nil, noSafetyCheck: false
                    ),
                    elements: elements, frontApp: frontApp, model: &model,
                    timings: &timings, totalStarted: DispatchTime.now()
                )
            } catch {
                fail(active, "cascade failed (\(error))")
                return
            }
        }
        // finish() records the wall time on the decision's own copy of the
        // timings; carry it onto the inout copy the timeline logs.
        timings.totalMs = decision.timings.totalMs
        withLock { timeline?.noteDecisionReady(timings: timings) }
        if let discardedDecision {
            // A discarded speculation: would it have shown something
            // different from the final decision? It must not be shown.
            let differs = discardedDecision.element?.id != decision.element?.id
                || discardedDecision.stage != decision.stage
            withLock { timeline?.speculationDiffers = differs }
        }
        if !decision.needsConfirmation, let firstAction = decision.actions.first {
            switch firstAction {
            case .open:
                decision.needsConfirmation = confirmAppLaunches
            case .click, .clickPoint, .press, .type, .scroll:
                decision.needsConfirmation = confirmRoutineActions
            case .answer, .decline, .ask:
                break
            }
        }
        // An ask's question stays pending: the next yes/no final is its
        // answer, not a new request (round 10b item 1).
        if case .ask(let question)? = decision.actions.first {
            withLock { pendingAsk = question }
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

        if decision.needsConfirmation {
            active.setPendingConfirm(true)
            send(.confirmRequest)
            return
        }
        send(.progress(1.0))
        finish(active, .completed)
    }

    // MARK: Timeline seams (round 10: the WAV-replay bench, the app renderer)

    /// Load the voice engine without starting the mic (bench / WAV replay).
    public func prepareVoice() async throws -> VoiceEngine {
        if let existing = withLock({ voice }) { return existing }
        let root = modelsRoot
        let silenceMs = vadSilenceMs
        let loaded = try await Task.detached(priority: .userInitiated) {
            try VoiceEngine(modelsRoot: root, silenceMs: silenceMs)
        }.value
        withLock { voice = loaded }
        return loaded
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
    /// VAD waits for.
    public func endOfAudio() {
        guard let voice = withLock({ voice }) else { return }
        if let segment = voice.vad.flush() {
            vadDebugLog("endOfAudio pop start=\(segment.start) count=\(segment.samples.count)")
            let now = uptimeMs()
            withLock {
                timeline?.noteSegment(
                    startSample: segment.start,
                    endSample: segment.start + segment.samples.count
                )
                timeline?.noteEndpoint(at: timeline!.mark(now))
            }
            segmentQueue.async { [weak self] in
                self?.processSegment(segment.samples)
            }
        }
        // A held fragment with no more audio to join goes through as a
        // request (round 10b item 1).
        releaseHeldFragment(onlyIfQuiet: false)
    }

    /// Clear the voice state between replayed files (bench): VAD buffers,
    /// pending speech, partials, and any unfinished timeline.
    public func resetVoiceState() {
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
            pendingAsk = nil
        }
        withLock({ voice })?.vad.reset()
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
            sealTimelineLocked(reason: "rendered")
        }
    }

    /// Seal the current timeline into a record (under the lock). A proposal
    /// whose renderer has not reported yet gets one grace period; the grace
    /// seal records whatever anchors exist.
    private func sealTimelineLocked(
        target: UtteranceTimeline? = nil, reason: String = "?"
    ) {
        guard let timeline = target ?? self.timeline, !timeline.sealed else { return }
        vadDebugLog("seal via \(reason): sent=\(timeline.previewSent) shown=\(timeline.previewShownMs ?? -1)")
        if timeline.previewSent && timeline.previewShownMs == nil {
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
        let engine = try await Task.detached(priority: .userInitiated) { [modelsRoot] in
            try VoiceEngine(modelsRoot: modelsRoot)
        }.value
        let samples = try WavFile.read(wav).samples
        var transcripts = [String]()
        var offset = 0
        while offset < samples.count {
            let end = min(offset + 320, samples.count)
            engine.vad.accept(Array(samples[offset..<end]))
            if engine.vad.hasSegment, let segment = engine.vad.popSegment() {
                let text = try engine.recognizer.transcribe(segment.samples)
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { transcripts.append(trimmed) }
            }
            offset = end
        }
        if let tail = engine.vad.flush() {
            let text = try engine.recognizer.transcribe(tail.samples)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { transcripts.append(trimmed) }
        }
        return transcripts.joined(separator: " ")
    }
}
