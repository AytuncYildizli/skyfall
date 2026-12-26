import Foundation

// ---------------------------------------------------------------------------
// SessionSnapshot — the current value of every event, for first render and
// tests. The UI renders the stream through this: events fold into the
// snapshot, the snapshot is what the views read.
// ---------------------------------------------------------------------------

public struct SessionSnapshot: Sendable {
    // Session state.
    public var state: SessionState = .micMuted
    /// False when the microphone is off (menu/settings toggle or permission).
    public var micEnabled: Bool = false
    /// Speech counts only after "Hey Skyfall" now.
    public var awaitsPhrase = false
    /// Latest `inputLevel` value.
    public var inputLevel: Double = 0
    /// True while speech is being captured, and briefly until its transcript lands.
    public var speechActive = false
    /// Latest partial transcript (live speech).
    public var transcript: String = ""

    // Request lifecycle.
    /// The current (or just-finished) request; nil when nothing has run.
    public var request: RequestInfo?
    /// The coding agent that made it; nil for the person's own.
    public var requestedBy: String?
    public var steps: [Step] = []
    public var progress: Double?
    public var statusText: String?
    /// True when `statusText` is an error message (red).
    public var statusIsError: Bool = false
    /// True when `statusText` says what came of the finished request.
    public private(set) var statusIsResult = false
    public var target: TargetInfo?
    public var proposedAction: ProposedAction?
    /// The step being done, or done last; nil while one is only proposed.
    public var performing: ProposedAction?
    /// The answer so far while the model writes it; nil once it is finished.
    public var partialAnswer: String?
    /// A confirmation is pending on the proposed action.
    public var confirming: Bool = false
    /// Exact action, target and app shown while confirming.
    public var confirmDetails: ConfirmationDetails?
    public var response: ResponseStatus?
    public var responseDoneAt: Date?

    // Live control (round 12).
    /// What Skyfall does with an action it found.
    public var policy: ActingPolicy = .ask
    /// The app the pending question is about; nil for any other confirmation.
    public var permission: AppPermissionRequest?
    /// The proposed action was shown and not performed.
    public var shownOnly: Bool = false
    /// True when a live plan paused for physical takeover; needs an explicit
    /// resume action.
    public var paused: Bool = false
    public var pausedReason: String?
    public var pauseLatencyMs: Double?
    /// Undo offered after the latest live action; nil hides the undo control.
    public var undoOffer: UndoOffer?
    /// The person closed the finished request's card: it does not linger.
    public var dismissed = false

    public init() {}

    /// How long ago the request started, in seconds (nil when idle).
    public func elapsedSeconds(now: Date = Date()) -> TimeInterval? {
        guard let request else { return nil }
        return request.elapsed(until: responseDoneAt ?? now)
    }

    /// True while a request or confirmation is on screen: the bar is expanded
    /// and the card visible. A finished request stays visible for `linger`
    /// seconds after `responseDone` so the card can hide smoothly.
    public func isActive(now: Date = Date(), linger: TimeInterval = 4) -> Bool {
        if request == nil || dismissed { return false }
        if confirming || paused { return true }
        guard let responseDoneAt else { return true }
        // A question waits for its answer.
        // An action that was only shown stays while the person finds it.
        let stay: TimeInterval
        if isUnsureQuestion {
            // Nothing to answer: "I'm not sure what to do about ..." came from
            // speech that was not a request, so it folds away like any result.
            stay = Self.unsureLinger
        } else if proposedAction?.kind == .ask {
            stay = max(linger, 30)
        } else if let answerText {
            stay = max(linger, Self.answerDwell(for: answerText))
        } else {
            stay = shownOnly ? max(linger, 10) : linger
        }
        return now.timeIntervalSince(responseDoneAt) < stay
    }

    /// The status line now: the result of a request goes with its card.
    public func shownStatus(now: Date = Date()) -> String? {
        statusIsResult && !statusIsError && !isActive(now: now) ? nil : statusText
    }

    /// How long an "I'm not sure what to do about ..." card stays up.
    public static let unsureLinger: TimeInterval = 5

    /// How long an answer stays up: a moment to look over, then reading speed.
    public static func answerDwell(for text: String?) -> TimeInterval {
        max(8, min(18, 4 + Double((text ?? "").count) / 22))
    }

    /// The answer on the card, while the model writes it and after.
    public var answerText: String? {
        partialAnswer ?? (proposedAction?.kind == .answer ? proposedAction?.text : nil)
    }

    /// The model found nothing to do: the question asks for nothing back.
    public var isUnsureQuestion: Bool {
        proposedAction?.kind == .ask
            && (proposedAction?.question ?? "").hasPrefix("I'm not sure what to do about")
    }

    /// Fold one event in. The single place events mutate state, shared by the
    /// live session and the snapshot tests.
    public mutating func apply(_ event: SessionEvent) {
        switch event {
        case let .state(state):
            self.state = state
            // Keep micEnabled in sync with the state.
            if state == .listening {
                micEnabled = true
            } else if state == .micMuted {
                micEnabled = false
            }
            // On any state change, clear the custom status text so the default
            // for the new state is shown. Errors stay until something replaces
            // them, and what came of a request outlives the change that ends it.
            if !statusIsError, !statusIsResult {
                statusText = nil
            }
        case let .awaitsPhrase(awaits):
            awaitsPhrase = awaits
        case let .inputLevel(level):
            inputLevel = level
        case let .speechActive(active):
            speechActive = active
        case let .transcriptPartial(text):
            transcript = text
        case .transcriptFinal:
            transcript = ""
        case let .requestStarted(id, text):
            request = RequestInfo(id: id, text: text)
            requestedBy = nil
            steps = []
            progress = nil
            statusText = nil
            statusIsError = false
            statusIsResult = false
            proposedAction = nil
            performing = nil
            partialAnswer = nil
            confirming = false
            confirmDetails = nil
            permission = nil
            shownOnly = false
            response = nil
            responseDoneAt = nil
            paused = false
            pausedReason = nil
            pauseLatencyMs = nil
            undoOffer = nil
            dismissed = false
        case let .requestedBy(agent):
            requestedBy = agent
        case let .stepsUpdated(steps):
            self.steps = steps
        case let .progress(progress):
            self.progress = progress
        case let .statusText(text):
            statusText = text
            statusIsError = false
            statusIsResult = false
        case let .target(target):
            self.target = target
        case let .proposedAction(action):
            proposedAction = action
            performing = nil
            partialAnswer = nil
        case let .performing(action):
            performing = action
        case let .answerProgress(requestId, text):
            // The model writes on after a stop: that text is nobody's.
            guard request?.id == requestId, response == nil else { break }
            partialAnswer = text
        case .confirmRequest:
            confirming = true
            performing = nil
        case .confirmResolved:
            confirming = false
            confirmDetails = nil
            permission = nil
        case let .confirmDetails(details):
            confirmDetails = details
        case let .responseDone(status):
            response = status
            statusIsResult = statusText != nil
            partialAnswer = nil
            responseDoneAt = Date()
            confirming = false
            confirmDetails = nil
            permission = nil
            paused = false
            pausedReason = nil
            progress = nil
        case let .error(message):
            statusText = message
            statusIsError = true
        case let .actingPolicy(policy):
            self.policy = policy
        case let .permissionRequest(app):
            permission = app
            confirming = true
            performing = nil
        case .shownOnly:
            shownOnly = true
        case let .livePaused(info):
            if let info {
                paused = true
                performing = nil
                pausedReason = info.reason
                pauseLatencyMs = info.latencyMs
                statusText = "Paused — \(info.reason)"
                statusIsError = false
            } else {
                paused = false
                pausedReason = nil
                pauseLatencyMs = nil
            }
        case let .undoOffer(offer):
            undoOffer = offer
        }
    }
}