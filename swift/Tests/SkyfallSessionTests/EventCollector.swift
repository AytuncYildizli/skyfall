import Foundation
import SkyfallSession

// ---------------------------------------------------------------------------
// Event collection helper: drain the session's stream into a lock-guarded
// array, with a polling wait for an event shape.
// ---------------------------------------------------------------------------

final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [SessionEvent] = []

    func append(_ event: SessionEvent) {
        lock.lock()
        stored.append(event)
        lock.unlock()
    }

    var all: [SessionEvent] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    /// Poll until `predicate` holds over the collected events.
    func waitUntil(
        timeout: TimeInterval = 15, _ predicate: @escaping ([SessionEvent]) -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate(all) { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw SkyfallTestError.timeout(all)
    }
}

enum SkyfallTestError: Error, CustomStringConvertible {
    case timeout([SessionEvent])

    var description: String {
        switch self {
        case let .timeout(events):
            return "timed out; collected \(events.count) events: \(events)"
        }
    }
}

/// Start draining a session's stream. The stream is unbounded, so events
/// sent before the drain task runs are buffered, never lost.
func startCollecting(_ session: SkyfallSession) -> EventCollector {
    let collector = EventCollector()
    Task {
        for await event in session.events {
            collector.append(event)
        }
    }
    return collector
}

// MARK: Event queries

extension Array where Element == SessionEvent {
    func firstIndexSatisfying(_ match: (SessionEvent) -> Bool) -> Int? {
        firstIndex(where: match)
    }

    func eventsSatisfying(_ match: (SessionEvent) -> Bool) -> [SessionEvent] {
        filter(match)
    }

    func state(_ match: (SessionState) -> Bool) -> SessionState? {
        compactMap { event -> SessionState? in
            if case let .state(state) = event, match(state) { return state }
            return nil
        }.first
    }

    func lastProposedAction() -> ProposedAction? {
        compactMap { event -> ProposedAction? in
            if case let .proposedAction(action) = event { return action }
            return nil
        }.last
    }

    func lastResponse() -> ResponseStatus? {
        compactMap { event -> ResponseStatus? in
            if case let .responseDone(status) = event { return status }
            return nil
        }.last
    }

    func allSteps() -> [[Step]] {
        compactMap { event -> [Step]? in
            if case let .stepsUpdated(steps) = event { return steps }
            return nil
        }
    }
}