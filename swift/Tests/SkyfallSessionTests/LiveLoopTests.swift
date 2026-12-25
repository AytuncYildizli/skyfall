import Foundation
import Synchronization
import Testing
@testable import SkyfallCore
@testable import SkyfallSession

// ---------------------------------------------------------------------------
// The live loop through its own planner: only the model's replies are
// scripted. Everything after them is the production path.
// ---------------------------------------------------------------------------

@Suite struct LiveLoopTests {
    private func control(_ label: String, _ role: String, y: Double) -> Element {
        Element(id: "?", role: role, label: label, x: 100, y: y, width: 80, height: 20, enabled: true)
    }

    private var screen: [Element] {
        [
            control("New Note", "AXButton", y: 100), control("Title", "AXTextField", y: 140),
            control("Body", "AXTextArea", y: 180), control("Share", "AXButton", y: 220),
            control("Remove", "AXButton", y: 260),
        ]
    }

    /// The first step clicks the element labelled `first`; a planned step
    /// picks the label next in `picks`, and nothing once they run out. `payload` is the model's reading of the
    /// text to type.
    private func harness(
        first: String = "New Note", picks: [String] = [], payload: String = "none",
        elements: [Element]? = nil
    ) throws -> (LiveHarness, FakeModel) {
        let model = FakeModel()
        let remaining = Picks(picks)
        model.generateReply = payload
        let elements = elements ?? screen
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-loop-\(UUID().uuidString).txt")
        try elements.map { "\($0.role)|\($0.label)|\($0.x)|\($0.y)|\($0.width)|\($0.height)" }
            .joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        let harness = LiveHarness(tree: url, elements: elements, appName: "Notepad", model: model)
        let poster = harness.poster
        model.picker = { options, _ in
            let wanted = poster.events.isEmpty ? first : remaining.next()
            return options.firstIndex { $0.label == wanted }
        }
        harness.enableLive()
        return (harness, model)
    }

    private final class Picks: @unchecked Sendable {
        private var left: [String]
        init(_ picks: [String]) { left = picks }
        func next() -> String? { left.isEmpty ? nil : left.removeFirst() }
    }

    private func run(_ harness: LiveHarness, _ request: String) async throws -> ResponseStatus? {
        harness.driver.submitRequest(request)
        try await harness.collector.waitUntil(timeout: 15) { $0.lastResponse() != nil }
        return harness.collector.all.lastResponse()
    }

    private func statuses(_ harness: LiveHarness) -> [String] {
        harness.collector.all.compactMap { if case .statusText(let text) = $0 { return text }; return nil }
    }

    private func speculation(_ harness: LiveHarness) -> String? {
        harness.driver.timeline?.speculation ?? harness.driver.completedTimelineRecords.last?.speculation
    }

    private func texts(_ harness: LiveHarness) -> [String] {
        harness.poster.events.filter { $0.hasPrefix("text ") }
    }

    @Test("A planned step types the user's text into a field, then finishes")
    func typesAndFinishes() async throws {
        let (harness, _) = try harness(payload: "Fresh milk")
        #expect(try await run(harness, "Make me a note that says fresh milk") == .completed)
        // The request's own spelling, not the model's.
        #expect(texts(harness) == ["text fresh milk"])
        #expect(harness.poster.events.contains("mouseDown 140,150"))
        #expect(statuses(harness).last?.hasPrefix("Done — typed into") == true)
    }

    @Test(
        "A spoken stop ends a running request, as the recognizer writes it",
        arguments: ["stop", "Stop.", "Wait.", "Wait,", "Cancel.", "Stop it.", "No, stop!", "Oh, stop.", "Stop, stop, stop.", "Hold on.", "Never mind."]
    )
    func spokenStopEndsRequest(_ spoken: String) async throws {
        let (harness, model) = try harness(payload: "Fresh milk")
        // Still deciding when the stop comes, also on a slow machine: a step
        // that ran before it is none of its business.
        let gate = DispatchSemaphore(value: 0)
        model.gate = gate
        harness.driver.submitRequest("Make me a note that says fresh milk")
        harness.driver.processDecodedFinal(spoken, decodeMs: 0, started: 0)
        for _ in 0..<8 { gate.signal() }
        try await harness.collector.waitUntil(timeout: 15) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .cancelled)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(!harness.postedAnything())
    }

    @Test("After a pause the plan goes on from what the user did")
    func plansOnFromTheUsersStep() async throws {
        let (harness, _) = try harness(payload: "Fresh milk")
        harness.driver.clickedControlProvider = { _ in "New Note" }
        let seen = Mutex<[String]>([])
        harness.driver.screenFollowUpProvider = { _, history in
            seen.withLock { $0 = history }
            return .complete
        }
        harness.driver.holdForTyping(true)
        harness.driver.submitRequest("Make me a note that says fresh milk")
        try await harness.collector.waitUntil(timeout: 15) {
            $0.contains { if case .livePaused(.some) = $0 { true } else { false } }
        }
        harness.driver.holdForTyping(false)
        harness.tap.firePhysical(type: .leftMouseDown)
        harness.driver.waitForUserSteps()
        harness.session.resumeLiveRequest()
        try await harness.collector.waitUntil(timeout: 15) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(seen.withLock { $0 } == ["click New Note"])
        #expect(!harness.postedAnything())
    }

    @Test("A spoken stop between two steps keeps the next one from running")
    func spokenStopBetweenSteps() async throws {
        let (harness, _) = try harness(payload: "Fresh milk")
        // Said right after the first click, before the next step is planned.
        harness.driver.liveEventPostedHook = { [unowned harness] _, _, _ in
            harness.driver.processDecodedFinal("Stop.", decodeMs: 0, started: 0)
        }
        harness.driver.submitRequest("Make me a note that says fresh milk")
        try await harness.collector.waitUntil(timeout: 15) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .cancelled)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(harness.poster.events.contains("mouseDown 140,110"))
        #expect(texts(harness).isEmpty)
    }

    @Test(
        "Words that only contain a stop word do not stop",
        arguments: ["Stop the music.", "Don\u{2019}t stop.", "Cancel the meeting with Dana.", "Wait for the page to load.", "No.", "It.", ""]
    )
    func otherWordsDoNotStop(_ spoken: String) {
        #expect(!RequestGate.isStop(spoken))
    }

    /// A harness whose app has these commands in its closed menus, and the
    /// commands it was told to choose.
    private func menuHarness(_ labels: [String]) throws -> (LiveHarness, Chosen) {
        let (harness, _) = try harness()
        let chosen = Chosen(labels)
        harness.driver.menuCommandsProvider = { _ in chosen.offered }
        harness.driver.menuChooser = { chosen.choose($0); return true }
        return (harness, chosen)
    }

    private final class Chosen: @unchecked Sendable {
        private let lock = NSLock()
        private var labels: [String]
        private var names: [String] = []
        init(_ labels: [String]) { self.labels = labels }
        var all: [String] { lock.withLock { names } }
        func choose(_ command: Element) { lock.withLock { names.append(command.shownName) } }
        func offer(_ labels: [String]) { lock.withLock { self.labels = labels } }
        var offered: [Element] {
            lock.withLock { labels }.map {
                var command = Element(
                    id: "?", role: "AXMenuItem", label: $0, x: 40, y: 0, width: 40, height: 24, enabled: true
                )
                command.menu = ["File"]
                return command
            }
        }
    }

    @Test("A menu command is chosen without the pointer")
    func menuCommandIsChosen() async throws {
        let (harness, chosen) = try menuHarness(["Export as PDF…", "Print…"])
        #expect(try await run(harness, "Export as PDF, please") == .completed)
        #expect(chosen.all == ["File › Export as PDF…"])
        #expect(!harness.postedAnything())
        #expect(statuses(harness).contains("Choosing File › Export as PDF…"))
    }

    @Test("A menu command that is gone when its turn comes is not chosen")
    func menuCommandGone() async throws {
        let (harness, chosen) = try menuHarness(["Export as PDF…"])
        harness.driver.targetWaitMs = 100
        harness.driver.confirmRoutineActions = true
        harness.driver.submitRequest("Export as PDF")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        chosen.offer(["Print…"])
        harness.driver.processDecodedFinal("Yes.", decodeMs: 0, started: 0)
        try await harness.collector.waitUntil(timeout: 15) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(chosen.all.isEmpty)
        #expect(!harness.postedAnything())
    }

    @Test("A menu command that deletes waits for a confirmation")
    func riskyMenuCommandWaits() async throws {
        let (harness, chosen) = try menuHarness(["Delete Note"])
        harness.driver.submitRequest("Delete note")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        #expect(chosen.all.isEmpty)
    }

    @Test("A planned step can open another app")
    func opensAnApp() async throws {
        let (harness, _) = try harness()
        let opened = FrontAppBox(pid: 0, name: "")
        harness.driver.liveAppOpener = { app in
            opened.set(pid: 1, name: app.name)
            harness.front.set(pid: 5001, name: app.name)
            harness.probe.ack()
            return LiveOpenedApp(ok: true, pid: 5001, message: "opened")
        }
        _ = try await run(harness, "Make me a note and afterwards go to calculator")
        #expect(opened.current.name == "Calculator")
    }

    @Test("Being stuck is reported as stopped, not done")
    func stuckIsNotDone() async throws {
        let (harness, _) = try harness()
        #expect(try await run(harness, "Make me a note that sings") == .cancelled)
        #expect(statuses(harness).last?.hasPrefix("Stopped") == true)
        #expect(harness.collector.all.lastProposedAction()?.kind == .decline)
    }

    @Test("Done after a click nothing answered is not accepted")
    func doneWithoutEffect() async throws {
        let (harness, _) = try harness()
        harness.autoAck = false
        #expect(try await run(harness, "Make me a note") == .cancelled)
        #expect(statuses(harness).last?.contains("did not change") == true)
    }

    @Test("Text the user never said is not typed")
    func inventedTextIsNotTyped() async throws {
        let (harness, _) = try harness(payload: "Dear Dana")
        #expect(try await run(harness, "Make me a note that says something polite") == .cancelled)
        #expect(texts(harness).isEmpty)
    }

    @Test("A planned destructive step the user never named needs the hardware confirmation")
    func destructiveStepIsIrreversible() async throws {
        var elements = screen
        elements[4].label = "Delete"
        let (harness, _) = try harness(picks: ["Delete"], elements: elements)
        harness.driver.submitRequest("Make me a fresh note")
        try await harness.collector.waitUntil(timeout: 15) { events in
            events.contains { if case .confirmRequest = $0 { return true }; return false }
        }
        #expect(!harness.driver.confirmPendingRequestByVoice())
        #expect(harness.poster.events.filter { $0.hasPrefix("mouseDown") }.count == 1)
    }

    // MARK: Settling and verification

    @Test("The next step waits until the notifications pause")
    func settleWaitsForQuiet() async throws {
        let (harness, _) = try harness()
        let lastAck = FrontAppBox(pid: 0, name: "")
        harness.driver.settleTimeoutMs = 1500
        // Far longer than the 40 ms between notifications: on a busy machine
        // those arrive late.
        harness.driver.settleQuietMs = 400
        harness.driver.settleNoisyMs = 5000
        harness.driver.liveEventPostedHook = { _, _, _ in
            harness.probe.ack()
            Task {
                for _ in 0..<4 {
                    try? await Task.sleep(nanoseconds: 40_000_000)
                    harness.probe.ack()
                }
                lastAck.set(pid: 1, name: "finished")
            }
        }
        let walksBefore = CounterBox()
        harness.driver.screenFollowUpProvider = { _, _ in
            if lastAck.current.pid == 1 { walksBefore.increment() }
            return .complete
        }
        #expect(try await run(harness, "Make me a note") == .completed)
        #expect(walksBefore.current == 1)
    }

    @Test("Key presses check the front app without walking its tree")
    func keysSkipTheWalk() async throws {
        let (harness, _) = try harness()
        #expect(try await run(harness, "press 7") == .completed)
        #expect(harness.probe.freshTreeCount == 0)
        #expect(harness.poster.events.contains("keyDown 7"))
    }

    @Test("Keys are not sent to another app that came to the front")
    func keysStillCheckTheApp() async throws {
        let (harness, _) = try harness()
        harness.front.set(pid: 77, name: "Mail")
        #expect(try await run(harness, "press 7") == .cancelled)
        #expect(!harness.postedAnything())
    }

    @Test("A target that appears a moment later is still used")
    func lateTargetIsAwaited() async throws {
        let (harness, _) = try harness()
        harness.probe.setElements([])
        let elements = screen
        Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            harness.probe.setElements(elements)
        }
        #expect(try await run(harness, "Make me a note") == .completed)
    }

    // MARK: Speculation and loading

    @Test("Instant commands run while no model is available")
    func instantWithoutModel() async throws {
        let (harness, _) = try harness()
        harness.driver.modelOverride = nil
        #expect(try await run(harness, "scroll down") == .completed)
        #expect(harness.poster.events.contains { $0.hasPrefix("scroll down") })
    }

    private func speculate(_ harness: LiveHarness, _ text: String) async throws -> ResponseStatus? {
        harness.driver.speculativeDecide = true
        harness.driver.handleDecodedPartial(text, decodeMs: 1, started: 0)
        harness.driver.handleDecodedPartial(text, decodeMs: 1, started: 1)
        return try await run(harness, text)
    }

    @Test("A speculative decision on a large screen is reused without a false confirmation")
    func speculationOnLargeScreen() async throws {
        let large = (0..<90).map { control("Row \($0)", "AXButton", y: Double($0)) }
        let (harness, model) = try harness(first: "Row 3", elements: large)
        harness.session.setActingPolicy(.showOnly)
        #expect(try await speculate(harness, "Open the weather forecast") == .completed)
        #expect(speculation(harness) == "hit")
        #expect(model.decideCalls == 1)
        #expect(harness.collector.all.lastProposedAction()?.needsConfirmation == false)
    }

    @Test("A request that needs vision is decided again after a speculation")
    func speculationNeverReplacesVision() async throws {
        let (harness, model) = try harness()
        harness.session.setActingPolicy(.showOnly)
        harness.driver.visionImageOverride = SkyfallCore.repoRoot()
            .appendingPathComponent("tests/fixtures/bench-ui.png")
        model.picker = { _, _ in nil }
        #expect(try await speculate(harness, "Open the cat photo") == .completed)
        #expect(speculation(harness) == "miss")
        #expect(harness.collector.all.lastProposedAction()?.stage == .vision)
    }
}
