import AppKit
import Testing
import SkyfallSession

// ---------------------------------------------------------------------------
// DemoSession — the scripted timeline reproduces the mock's event order.
// ---------------------------------------------------------------------------

@Suite struct DemoTimelineTests {
    /// A headless test process has no WindowServer connection until AppKit
    /// asks for one; the demo target's app icon trips CGS_REQUIRE_INIT
    /// without it.
    private func initializeCoreGraphics() {
        _ = NSApplication.shared
    }

    @Test("Timeline emits target, request, steps, waveform, proposal, done")
    func timelineOrder() async throws {
        initializeCoreGraphics()
        let demo = DemoSession()
        demo.looping = false
        let session = SkyfallSession(driver: demo)
        let collector = startCollecting(session)

        await session.start()
        try await collector.waitUntil(timeout: 40) { events in
            events.lastResponse() != nil
        }

        let events = collector.all
        guard
            let targetIndex = events.firstIndexSatisfying({ if case .target = $0 { true } else { false } }),
            let requestIndex = events.firstIndexSatisfying({ if case .requestStarted = $0 { true } else { false } }),
            let stepsIndex = events.firstIndexSatisfying({ if case .stepsUpdated = $0 { true } else { false } }),
            let levelIndex = events.firstIndexSatisfying({ if case .inputLevel = $0 { true } else { false } }),
            let proposedIndex = events.firstIndexSatisfying({ if case .proposedAction = $0 { true } else { false } }),
            let doneIndex = events.firstIndexSatisfying({ if case .responseDone = $0 { true } else { false } })
        else {
            Issue.record("timeline lost a shape: \(events)")
            return
        }
        #expect(targetIndex < requestIndex)
        #expect(requestIndex < stepsIndex)
        #expect(stepsIndex < levelIndex)
        #expect(levelIndex < proposedIndex)
        #expect(proposedIndex < doneIndex)

        // The request content is the mock's.
        let started = events.compactMap { event -> (String, String)? in
            if case let .requestStarted(id, text) = event { return (id, text) }
            return nil
        }.first
        #expect(started?.0 == "demo")
        #expect(started?.1 == DemoSession.requestText)

        // Steps are the mock's three, with "Find files" current.
        let steps = events.allSteps().first
        #expect(steps == DemoSession.mockSteps)

        // 30 waveform beats, then the proposal.
        let levels = events.eventsSatisfying { if case .inputLevel = $0 { true } else { false } }.count
        #expect(levels == 31) // 30 beats + the settle to 0.42

        #expect(events.lastResponse() == .completed)
        #expect(events.state { $0 == .acting } == .acting)
        #expect(events.state { $0 == .listening } == .listening)
    }

    @Test("Cancel mid-timeline ends the request cancelled")
    func cancelMidTimeline() async throws {
        initializeCoreGraphics()
        let demo = DemoSession()
        demo.looping = false
        let session = SkyfallSession(driver: demo)
        let collector = startCollecting(session)

        // start() runs the timeline to completion (the app loops it), so the
        // cancel has to land while the timeline is still going.
        let starter = Task { await session.start() }
        try await collector.waitUntil(timeout: 15) { events in
            !events.eventsSatisfying({ if case .inputLevel = $0 { true } else { false } }).isEmpty
        }
        session.cancelCurrentRequest()

        try await collector.waitUntil(timeout: 15) { events in
            events.lastResponse() != nil
        }
        await starter.value
        #expect(collector.all.lastResponse() == .cancelled)
        // No proposal was ever emitted.
        #expect(collector.all.lastProposedAction() == nil)
    }
}