import AppKit
import CoreGraphics
import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// DemoSession — the scripted timeline that reproduces the mock (GUI.png)
//
// For design review and the snapshot tests: the same events a real request
// emits, on a fixed script. Selected with `--demo`.
// ---------------------------------------------------------------------------

public final class DemoSession: SessionDriver, @unchecked Sendable {
    public weak var session: SkyfallSession?

    /// Restart the timeline after each pass (design review loops).
    public var looping: Bool = true

    private let cancelledFlag = CancelFlag()

    public init() {}

    // MARK: The mock's content

    public static let requestText = "Put the Q3 receipts in a folder named Finance"
    public static let statusText = "Organizing 4 files in Finder"

    /// The mock's steps: Understand ✓ → Find files (current) → Create folder.
    public static let mockSteps: [Step] = [
        Step(title: "Understand", status: .completed),
        Step(title: "Find files", status: .current),
        Step(title: "Create folder", status: .upcoming),
    ]

    /// The target chip: Finder / Desktop. The icon is the running Finder's
    /// when available, nil otherwise (the view falls back to a symbol). The
    /// thumbnail is the rendered miniature window (the real session shows the
    /// ScreenCaptureKit thumbnail when permission exists).
    public static func demoTarget() -> TargetInfo {
        let finder = NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == "com.apple.finder"
        }
        return TargetInfo(
            appName: "Finder",
            pid: Int32(finder?.processIdentifier ?? 0),
            icon: finder?.icon,
            windowThumbnail: windowThumbnail(),
            location: "Desktop"
        )
    }

    /// A rendered miniature window (title bar with traffic lights over a
    /// file grid) for the demo's target thumbnail.
    public static func windowThumbnail() -> NSImage {
        // NSImage drawing is main-thread-only; demo snapshots and tests can
        // reach this off the main thread, so marshal the painting.
        if Thread.isMainThread { return renderThumbnail() }
        return DispatchQueue.main.sync { renderThumbnail() }
    }

    private static func renderThumbnail() -> NSImage {
        let size = NSSize(width: 92, height: 60)
        func paint(_ path: NSBezierPath, _ color: NSColor) {
            color.setFill()
            path.fill()
        }
        return NSImage(size: size, flipped: false) { rect in
            // Window body and title bar.
            let window = rect.insetBy(dx: 0.5, dy: 0.5)
            paint(NSBezierPath(roundedRect: window, xRadius: 6, yRadius: 6), NSColor(white: 0.96, alpha: 1))
            let titleBar = NSRect(x: window.minX, y: window.maxY - 14, width: window.width, height: 14)
            paint(NSBezierPath(roundedRect: titleBar, xRadius: 6, yRadius: 6), NSColor(white: 0.88, alpha: 1))
            paint(NSBezierPath(rect: NSRect(x: titleBar.minX, y: titleBar.minY, width: titleBar.width, height: 4)), NSColor(white: 0.88, alpha: 1))
            // Traffic lights.
            let lights: [(NSColor, Int)] = [
                (NSColor.systemRed, 0), (NSColor.systemYellow, 1), (NSColor.systemGreen, 2),
            ]
            for (color, offset) in lights {
                paint(NSBezierPath(ovalIn: NSRect(
                    x: titleBar.minX + 6 + CGFloat(offset) * 7, y: titleBar.midY - 2.5,
                    width: 5, height: 5
                )), color)
            }
            // File grid: two rows of small tiles in the body.
            let bodyRect = NSRect(x: window.minX + 6, y: window.minY + 6, width: window.width - 12, height: titleBar.minY - window.minY - 12)
            let columns = 4, rows = 2
            let tile = NSSize(
                width: (bodyRect.width - CGFloat(columns - 1) * 4) / CGFloat(columns),
                height: (bodyRect.height - CGFloat(rows - 1) * 4) / CGFloat(rows)
            )
            for row in 0..<rows {
                for column in 0..<columns {
                    let x = bodyRect.minX + CGFloat(column) * (tile.width + 4)
                    let y = bodyRect.maxY - tile.height - CGFloat(row) * (tile.height + 4)
                    paint(
                        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: tile.width, height: tile.height), xRadius: 2, yRadius: 2),
                        (row + column) % 2 == 0
                            ? NSColor.systemBlue.withAlphaComponent(0.55)
                            : NSColor(white: 0.75, alpha: 1)
                    )
                }
            }
            return true
        }
    }

    /// A snapshot reproducing the exact moment of the mock: an acting request
    /// 28 seconds in, "Find files" current, progress 0.75. Used by the
    /// snapshot harness and the timeline test.
    public static func mockSnapshot(elapsed: TimeInterval = 28) -> SessionSnapshot {
        var snapshot = SessionSnapshot()
        snapshot.state = .acting
        snapshot.micEnabled = true
        snapshot.inputLevel = 0.42
        snapshot.request = RequestInfo(id: "demo", text: requestText, startedAt: Date().addingTimeInterval(-elapsed))
        snapshot.steps = mockSteps
        snapshot.progress = 0.75
        snapshot.statusText = statusText
        snapshot.target = demoTarget()
        snapshot.proposedAction = ProposedAction(
            kind: .click,
            label: "Q3_receipts.pdf",
            point: CGPoint(x: 960, y: 540),
            p: 1.0,
            needsConfirmation: false,
            stage: .rule
        )
        return snapshot
    }

    /// Deterministic waveform levels for the timeline (the mock's waveform is
    /// animating; the levels are a fixed sequence, not random).
    public static func demoLevel(beat: Int) -> Double {
        let sequence = [
            0.31, 0.52, 0.44, 0.63, 0.38, 0.57, 0.71, 0.49, 0.33, 0.61,
            0.42, 0.68, 0.36, 0.55, 0.47, 0.72, 0.40, 0.59, 0.34, 0.65,
            0.45, 0.51, 0.62, 0.37, 0.56, 0.48, 0.69, 0.41, 0.60, 0.43,
        ]
        return sequence[beat % sequence.count]
    }

    // MARK: SessionDriver

    public func start() async {
        session?.send(.target(Self.demoTarget()))
        session?.send(.state(.listening))
        while !Task.isCancelled {
            await runTimeline()
            guard looping else { return }
            // Linger (card hides a few seconds after responseDone), then loop.
            for _ in 0..<8 {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private func runTimeline() async {
        guard let session else { return }
        cancelledFlag.clear()

        func isCancelled() -> Bool {
            cancelledFlag.isSet || Task.isCancelled
        }

        session.send(.state(.acting))
        session.send(.requestStarted(id: "demo", text: Self.requestText))
        session.send(.stepsUpdated(Self.mockSteps))
        session.send(.statusText(Self.statusText))
        session.send(.progress(0.75))

        // The waveform animates while the request runs.
        for beat in 0..<30 {
            if isCancelled() { break }
            session.send(.inputLevel(Self.demoLevel(beat: beat)))
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        if isCancelled() {
            finish(.cancelled)
            return
        }

        session.send(
            .proposedAction(
                ProposedAction(
                    kind: .click,
                    label: "Q3_receipts.pdf",
                    point: CGPoint(x: 960, y: 540),
                    p: 1.0,
                    needsConfirmation: false,
                    stage: .rule
                )
            )
        )
        session.send(.inputLevel(0.42))
        finish(.completed)
    }

    private func finish(_ status: ResponseStatus) {
        session?.send(.responseDone(status))
        session?.send(.state(.listening))
    }

    public func cancelCurrentRequest() {
        cancelledFlag.set()
        session?.send(.state(.stopping))
    }

    public func setMicEnabled(_ enabled: Bool) {
        session?.send(.state(enabled ? .listening : .micMuted))
        if enabled { session?.send(.inputLevel(0.0)) }
    }

    @discardableResult
    public func confirmPendingRequest() -> Bool {
        session?.send(.responseDone(.completed))
        return true
    }

    @discardableResult
    public func confirmPendingRequestByVoice() -> Bool {
        confirmPendingRequest()
    }

    public func globalStop() {
        cancelCurrentRequest()
    }

    public func resumeLiveRequest() {}

    @discardableResult
    public func undoLastAction() -> Bool { false }

    public func setActingPolicy(_ policy: ActingPolicy) {
        session?.send(.actingPolicy(policy))
    }
}