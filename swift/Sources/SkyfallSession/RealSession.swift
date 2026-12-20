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
    /// Front-app override for the instant layer (tests).
    public var frontAppOverride: FrontAppInfo?
    /// Confidence floor for the model stage, like `ActArgs.threshold`.
    public var threshold: Double = 0.5
    /// Optional extra confirmation for low-risk actions; high-risk actions are
    /// still confirmed by the cascade regardless of these preferences.
    public var confirmAppLaunches = false
    public var confirmRoutineActions = false

    /// Where the models live: the bundle's `models/` or the repo's (round 9).
    private let modelsRoot: URL
    private let ownPid = Int32(ProcessInfo.processInfo.processIdentifier)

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
    private var lastLevelMs: Double = 0
    private var partialGeneration = 0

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
            withLock { pendingSpeech.removeAll() }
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
        let loaded = await Task.detached(priority: .userInitiated) {
            try? VoiceEngine(modelsRoot: root)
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
            voice.vad.accept(samples)
            if voice.vad.hasSegment {
                pendingSpeech.removeAll()
                // Completed segments: pop here (fast), transcribe on the
                // segment queue (the recognizer blocks for ~80 ms).
                while voice.vad.hasSegment, let segment = voice.vad.popSegment() {
                    segments.append(segment)
                }
            } else {
                pendingSpeech.append(contentsOf: samples)
                // A speculative partial every second while speech buffers.
                if now - lastPartialMs > 1000, pendingSpeech.count > 16000 {
                    lastPartialMs = now
                    partialGeneration += 1
                    generation = partialGeneration
                    partial = pendingSpeech
                    pendingSpeech.removeAll()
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
        guard withLock({ partialGeneration }) == generation else { return }
        guard let text = try? voice?.recognizer.transcribe(samples) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        send(.transcriptPartial(trimmed))
    }

    private func processSegment(_ samples: [Float]) {
        guard let text = try? voice?.recognizer.transcribe(samples) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        send(.transcriptFinal(trimmed))
        // Barge-in stop words (round 6's three): stop or wait. SkyfallCore
        // has its own internal STOP_WORDS for rule matching; qualify.
        if SkyfallVoice.STOP_WORDS.contains(trimmed.lowercased()) {
            cancelCurrentRequest()
            return
        }
        guard !withLock({ request != nil }) else { return }
        submitRequest(trimmed)
    }

    // MARK: Requests

    /// Start a request from typed text or a final transcript.
    public func submitRequest(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let active = withLock({ () -> ActiveRequest? in
            if request != nil { return nil }
            let active = ActiveRequest(info: RequestInfo(id: UUID().uuidString, text: trimmed))
            request = active
            return active
        }) else { return }

        send(.state(.acting))
        send(.requestStarted(id: active.info.id, text: active.info.text))
        Task.detached(priority: .userInitiated) { [weak self] in
            await self?.runRequest(active)
        }
    }

    private func finish(_ active: ActiveRequest, _ status: ResponseStatus) {
        withLock {
            if request?.info.id == active.info.id { request = nil }
        }
        send(.responseDone(status))
    }

    private func fail(_ active: ActiveRequest, _ message: String) {
        send(.error(message))
        finish(active, .failed)
    }

    private func runRequest(_ active: ActiveRequest) async {
        let requestStartedAt = DispatchTime.now().uptimeNanoseconds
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

        // The target chip: frontmost app, window title, thumbnail.
        let target = await TargetReader.read(excludePid: ownPid)
        send(.target(target))
        if checkCancelled() { return }
        send(.statusText("Finding target…"))
        send(.progress(0.2))

        // The tree: live AX walk (own panels excluded) or a fixture file.
        var elements: [Element]
        do {
            if let treeFile = treeFileOverride {
                elements = try parseTreeFile(treeFile)
            } else {
                elements = try liveTree(excludePid: ownPid).elements
            }
        } catch {
            fail(active, "screen walk failed (\(error))")
            return
        }
        if elements.count > maxModelIds {
            elements = shortlist(elements, task: active.info.text)
        }
        send(.stepsUpdated([
            Step(title: "Understand", status: .completed),
            Step(title: "Find target", status: .current),
        ]))
        if checkCancelled() { return }
        // The cascade may call the model; show it while it decides.
        send(.stepsUpdated([
            Step(title: "Understand", status: .completed),
            Step(title: "Find target", status: .current, detail: "model"),
        ]))

        // The cascade itself: instant layer, rule match, router and route turns.
        let frontApp = frontAppOverride ?? (
            target.pid > 0
                ? FrontAppInfo(
                    name: target.appName,
                    bundleId: NSRunningApplication(
                        processIdentifier: target.pid
                    )?.bundleIdentifier
                )
                : nil
        )
        var model: (any Model)? = modelOverride
        var timings = Timings()
        var decision: Decision
        do {
            decision = try cascadeDecide(
                ActArgs(
                    task: active.info.text, treeFile: treeFileOverride,
                    image: visionImageOverride, threshold: threshold, noVision: false,
                    shortlist: nil,
                    model: modelsRoot.appendingPathComponent(SkyfallCore.LITERT_MODEL_FILENAME),
                    litertLib: nil,
                    dispatchDir: nil, front: nil, noSafetyCheck: false
                ),
                elements: elements, frontApp: frontApp, model: &model,
                timings: &timings, totalStarted: DispatchTime.now()
            )
        } catch {
            fail(active, "cascade failed (\(error))")
            return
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
