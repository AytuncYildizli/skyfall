import AppKit
import CoreGraphics
import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// Session events — the contract between a driver and the UI
//
// Modelled on the duplex event contract (design reference only): every state
// change crosses the boundary as one of these events, so
// any driver (real or demo) drives the same overlay.
// ---------------------------------------------------------------------------

/// What Skyfall is doing right now.
public enum SessionState: String, Sendable {
    /// Microphone live, waiting for a request.
    case listening
    /// Speech output is playing (no speech output yet; kept for the contract).
    case speaking
    /// A request is being resolved.
    case acting
    /// A request is being cancelled.
    case stopping
    /// The microphone is off or muted.
    case micMuted
}

/// One row of the request card's step tracker.
public struct Step: Sendable, Equatable {
    public var title: String
    public var status: StepStatus
    /// Extra caption, e.g. the cascade stage behind "Find target".
    public var detail: String?

    public init(title: String, status: StepStatus, detail: String? = nil) {
        self.title = title
        self.status = status
        self.detail = detail
    }
}

public enum StepStatus: Sendable, Equatable {
    case completed
    case current
    case upcoming
}

/// The kind of action a request proposes: the whole action vocabulary.
public enum ActionKind: String, Sendable {
    case click
    case type
    case scroll
    case drag
    case key
    case open
    case openURL
    case point
    case highlight
    case answer
    case decline
    case ask
}

/// A proposed (never injected) action for the pointer preview and the card.
public struct ProposedAction: Sendable {
    public var kind: ActionKind
    public var label: String?
    /// Screen point in top-left-origin coordinates, like the AX walk; nil
    /// when the action carries no point (press, open, answer, ...).
    public var point: CGPoint?
    public var p: Double?
    public var needsConfirmation: Bool
    /// The cascade stage that produced it.
    public var stage: Stage
    /// Vision-stage target phrase (the pointer label for vision hits).
    public var visionTarget: String?
    /// The key combo for `press`, as `cmd+t`.
    public var keys: String?
    /// The text for `type`, the reply for `answer`, the reason for `decline`.
    public var text: String?
    /// The app name for `open`.
    public var app: String?
    /// The app bundle id for `open`/`openURL`, so the preview can load the
    /// icon from the installed bundle before the app is running.
    public var appBundleId: String?
    /// The clarification question for `ask`.
    public var question: String?
    /// Scroll direction and amount for `scroll`.
    public var direction: Direction?
    public var amount: Int?
    /// Highlight rectangle size in points.
    public var width: Double?
    public var height: Double?

    public init(
        kind: ActionKind, label: String? = nil, point: CGPoint? = nil, p: Double?,
        needsConfirmation: Bool, stage: Stage, visionTarget: String? = nil,
        keys: String? = nil, text: String? = nil, app: String? = nil,
        appBundleId: String? = nil,
        question: String? = nil, direction: Direction? = nil, amount: Int? = nil,
        width: Double? = nil, height: Double? = nil
    ) {
        self.kind = kind
        self.label = label
        self.point = point
        self.p = p
        self.needsConfirmation = needsConfirmation
        self.stage = stage
        self.visionTarget = visionTarget
        self.keys = keys
        self.text = text
        self.app = app
        self.appBundleId = appBundleId
        self.question = question
        self.direction = direction
        self.amount = amount
        self.width = width
        self.height = height
    }
}

extension ProposedAction {
    /// The preview payload of one planned action.
    public init(
        action: PlannedAction, p: Double?, stage: Stage,
        needsConfirmation: Bool, visionTarget: String? = nil
    ) {
        switch action {
        case .click(let element, let x, let y):
            self.init(
                kind: .click, label: element.label, point: CGPoint(x: x, y: y), p: p,
                needsConfirmation: needsConfirmation, stage: stage
            )
        case .clickPoint(let x, let y, let target):
            self.init(
                kind: .click, label: target, point: CGPoint(x: x, y: y), p: p,
                needsConfirmation: needsConfirmation, stage: stage, visionTarget: target
            )
        case .press(let combo):
            self.init(
                kind: .key, label: combo.display, p: p,
                needsConfirmation: needsConfirmation, stage: stage, keys: combo.display
            )
        case .type(let text, let into):
            self.init(
                kind: .type, label: into?.label,
                point: into.map { CGPoint(x: $0.center.x, y: $0.center.y) }, p: p,
                needsConfirmation: needsConfirmation, stage: stage, text: text
            )
        case .scroll(let direction, let amount, let at):
            self.init(
                kind: .scroll,
                point: at.map { CGPoint(x: $0.center.x, y: $0.center.y) }, p: p,
                needsConfirmation: needsConfirmation, stage: stage,
                direction: direction, amount: amount
            )
        case .drag(_, let element):
            self.init(
                kind: .drag, label: element.label,
                point: CGPoint(x: element.center.x, y: element.center.y), p: p,
                needsConfirmation: needsConfirmation, stage: stage
            )
        case .open(let app):
            self.init(
                kind: .open, label: app.name, p: p,
                needsConfirmation: needsConfirmation, stage: stage, app: app.name,
                appBundleId: app.bundleId
            )
        case .openURL(let url, let browser):
            self.init(
                kind: .openURL, label: url, p: p,
                needsConfirmation: needsConfirmation, stage: stage,
                text: url, app: browser?.name, appBundleId: browser?.bundleId
            )
        case .point(_, let x, let y, let target):
            self.init(
                kind: .point, label: target, point: CGPoint(x: x, y: y), p: p,
                needsConfirmation: needsConfirmation, stage: stage, visionTarget: target
            )
        case .highlight(let text, let x, let y, let width, let height):
            self.init(
                kind: .highlight, label: text, point: CGPoint(x: x, y: y), p: p,
                needsConfirmation: needsConfirmation, stage: stage, text: text,
                width: width, height: height
            )
        case .answer(let text):
            self.init(
                kind: .answer, p: p, needsConfirmation: needsConfirmation, stage: stage,
                text: text
            )
        case .decline(let reason):
            self.init(
                kind: .decline, p: p, needsConfirmation: needsConfirmation, stage: stage,
                text: reason
            )
        case .ask(let question):
            self.init(
                kind: .ask, p: p, needsConfirmation: needsConfirmation, stage: stage,
                question: question
            )
        }
    }
}

/// The target window's application: chip content plus a small thumbnail.
/// `windowThumbnail` is nil when Screen Recording permission is missing.
public struct TargetInfo: @unchecked Sendable {
    public var appName: String
    public var pid: Int32
    public var icon: NSImage?
    public var windowThumbnail: NSImage?
    /// The focused window's title, e.g. "Desktop".
    public var location: String?

    public init(
        appName: String, pid: Int32, icon: NSImage? = nil,
        windowThumbnail: NSImage? = nil, location: String? = nil
    ) {
        self.appName = appName
        self.pid = pid
        self.icon = icon
        self.windowThumbnail = windowThumbnail
        self.location = location
    }
}

/// How a request ended.
public enum ResponseStatus: String, Sendable {
    case completed
    case cancelled
    case failed
}

/// One in-flight (or just-finished) request.
public struct RequestInfo: Sendable {
    public var id: String
    public var text: String
    public var startedAt: Date

    public init(id: String, text: String, startedAt: Date = Date()) {
        self.id = id
        self.text = text
        self.startedAt = startedAt
    }

    /// Elapsed time since the request started; stops when it ends.
    public func elapsed(until end: Date?) -> TimeInterval {
        max(0, (end ?? Date()).timeIntervalSince(startedAt))
    }
}

/// The session event stream.
public enum SessionEvent: Sendable {
    case state(SessionState)
    /// Speech counts only after "Hey Skyfall" now.
    case awaitsPhrase(Bool)
    /// Microphone RMS level (0...1-ish).
    case inputLevel(Double)
    /// True while the person is speaking, so the HUD unfolds only then.
    case speechActive(Bool)
    case transcriptPartial(String)
    case transcriptFinal(String)
    case requestStarted(id: String, text: String)
    /// A coding agent of this name made the request that just started.
    case requestedBy(String)
    case stepsUpdated([Step])
    case progress(Double?)
    case statusText(String)
    case target(TargetInfo)
    case proposedAction(ProposedAction)
    /// This step is being done right now, at the point it was checked at.
    case performing(ProposedAction)
    /// An answer being written: the whole text so far. The finished answer
    /// follows as `proposedAction`.
    case answerProgress(requestId: String, text: String)
    case confirmRequest
    /// The pending confirmation resolved (accepted, canceled or timed out).
    case confirmResolved
    /// The exact action/target/app of the pending confirmation.
    case confirmDetails(ConfirmationDetails?)
    case responseDone(ResponseStatus)
    case error(String)
    /// What Skyfall does with an action it found (at start and on change).
    case actingPolicy(ActingPolicy)
    /// The next step needs a yes for this app (`confirmDetails` names it).
    case permissionRequest(AppPermissionRequest)
    /// The proposed action stays on screen and is not performed.
    case shownOnly
    /// Live execution paused (reason non-nil) or resumed (nil).
    case livePaused(LivePauseInfo?)
    /// The undo affordance after the latest live action (nil hides it).
    case undoOffer(UndoOffer?)
}