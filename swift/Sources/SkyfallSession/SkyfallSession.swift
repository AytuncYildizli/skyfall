import Foundation

// ---------------------------------------------------------------------------
// SkyfallSession — one event stream, any driver
//
// The session owns the `AsyncStream` the UI consumes and the snapshot the UI
// renders. Drivers (RealSession, DemoSession) emit events; everything the
// drivers can do to the session (cancel, confirm, mic toggle) goes through
// the driver protocol.
// ---------------------------------------------------------------------------

public protocol SessionDriver: AnyObject {
    /// Set by the session at init; drivers emit through it. Drivers store it
    /// `weak` (the session holds the driver weakly, so neither outlives the
    /// other); a weak stored property satisfies this requirement.
    var session: SkyfallSession? { get set }
    /// Begin producing events (mic, timeline, ...).
    func start() async
    /// Cancel the in-flight request, if any.
    func cancelCurrentRequest()
    /// Microphone on/off (menu bar extra, settings).
    func setMicEnabled(_ enabled: Bool)
    /// Confirm the pending proposed action (preview mode: nothing is
    /// injected, the request simply completes).
    func confirmPendingRequest()
}

/// Thread-safe by construction: the snapshot lives behind an NSLock, the
/// stream continuation yields from any thread, and the driver reference is
/// only read. The UI consumes `events` from its own task, so the class is
/// passed across isolation boundaries.
public final class SkyfallSession: @unchecked Sendable {
    /// The event stream the UI consumes.
    public let events: AsyncStream<SessionEvent>
    private let continuation: AsyncStream<SessionEvent>.Continuation

    private let lock = NSLock()
    private var snapshotValue = SessionSnapshot()
    private weak var driver: (any SessionDriver)?

    public init(driver: any SessionDriver) {
        var streamContinuation: AsyncStream<SessionEvent>.Continuation!
        events = AsyncStream(bufferingPolicy: .unbounded) { continuation in
            streamContinuation = continuation
        }
        continuation = streamContinuation
        self.driver = driver
        driver.session = self
    }

    deinit { continuation.finish() }

    /// Current value of every event so far.
    public var snapshot: SessionSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshotValue
    }

    /// Fold an event into the snapshot and yield it to the stream. Safe from
    /// any thread (mic tap, cascade task, main).
    public func send(_ event: SessionEvent) {
        lock.lock()
        snapshotValue.apply(event)
        lock.unlock()
        continuation.yield(event)
    }

    // MARK: Driver operations

    /// Begin the driver (spawns its run loop / timeline).
    public func start() async {
        await driver?.start()
    }

    /// Cancel the in-flight request.
    public func cancelCurrentRequest() {
        guard snapshot.request != nil else { return }
        driver?.cancelCurrentRequest()
    }

    /// Microphone on/off.
    public func setMicEnabled(_ enabled: Bool) {
        lock.lock()
        snapshotValue.micEnabled = enabled
        lock.unlock()
        driver?.setMicEnabled(enabled)
    }

    /// Confirm the pending proposed action.
    public func confirmPendingRequest() {
        driver?.confirmPendingRequest()
    }

    /// The active driver (nil only before the first send).
    public var currentDriver: (any SessionDriver)? { driver }
}