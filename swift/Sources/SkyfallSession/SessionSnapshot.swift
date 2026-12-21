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
    /// Latest `inputLevel` value.
    public var inputLevel: Double = 0
    /// Latest partial transcript (live speech).
    public var transcript: String = ""
    /// Last final transcript.
    public var lastTranscript: String = ""

    // Request lifecycle.
    /// The current (or just-finished) request; nil when nothing has run.
    public var request: RequestInfo?
    public var steps: [Step] = []
    public var progress: Double?
    public var statusText: String?
    /// True when `statusText` is an error message (red).
    public var statusIsError: Bool = false
    public var target: TargetInfo?
    public var proposedAction: ProposedAction?
    /// A confirmation is pending on the proposed action.
    public var confirming: Bool = false
    /// Exact action, target and app shown while confirming.
    public var confirmDetails: ConfirmationDetails?
    public var response: ResponseStatus?
    public var responseDoneAt: Date?
    public var errorMessage: String?

    // Live control (round 12).
    /// True while live mode is on (the bar always shows the Live badge).
    public var liveMode: Bool = false
    /// True when a live plan paused for physical takeover; needs an explicit
    /// resume action.
    public var paused: Bool = false
    public var pausedReason: String?
    public var pauseLatencyMs: Double?
    /// Undo offered after the latest live action; nil hides the undo control.
    public var undoOffer: UndoOffer?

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
        if request == nil { return false }
        if confirming || paused { return true }
        guard let responseDoneAt else { return true }
        return now.timeIntervalSince(responseDoneAt) < linger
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
            // On any state change (except errors), clear the custom status
            // text so the default for the new state is shown. Errors stay
            // until something replaces them.
            if !statusIsError {
                statusText = nil
            }
        case let .inputLevel(level):
            inputLevel = level
        case let .transcriptPartial(text):
            transcript = text
        case let .transcriptFinal(text):
            lastTranscript = text
            transcript = ""
        case let .requestStarted(id, text):
            request = RequestInfo(id: id, text: text)
            steps = []
            progress = nil
            statusText = nil
            statusIsError = false
            proposedAction = nil
            confirming = false
            confirmDetails = nil
            response = nil
            responseDoneAt = nil
            errorMessage = nil
            paused = false
            pausedReason = nil
            pauseLatencyMs = nil
            undoOffer = nil
        case let .stepsUpdated(steps):
            self.steps = steps
        case let .progress(progress):
            self.progress = progress
        case let .statusText(text):
            statusText = text
            statusIsError = false
        case let .target(target):
            self.target = target
        case let .proposedAction(action):
            proposedAction = action
        case .confirmRequest:
            confirming = true
        case .confirmResolved:
            confirming = false
            confirmDetails = nil
        case let .confirmDetails(details):
            confirmDetails = details
        case let .responseDone(status):
            response = status
            responseDoneAt = Date()
            confirming = false
            confirmDetails = nil
            paused = false
            pausedReason = nil
            progress = nil
        case let .error(message):
            errorMessage = message
            statusText = message
            statusIsError = true
        case let .liveMode(enabled):
            liveMode = enabled
        case let .livePaused(info):
            if let info {
                paused = true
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