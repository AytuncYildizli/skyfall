import CoreGraphics
import Foundation
import Testing
import SkyfallCore
@testable import SkyfallSession

/// Spoken corrections over a running request, covered targets, and what the
/// user does during a pause.
@Suite struct TakeoverTests {
    private func makeHarness() throws -> LiveHarness {
        let url = SkyfallCore.repoRoot().appendingPathComponent("tests/fixtures/skyfall_fixture_tree.txt")
        let harness = LiveHarness(tree: url, elements: try parseTreeFile(url), appName: "Skyfall Fixture")
        harness.enableLive()
        return harness
    }

    private func requests(_ harness: LiveHarness) -> [String] {
        harness.collector.all.compactMap { if case let .requestStarted(_, text) = $0 { text } else { nil } }
    }

    private func say(_ text: String, to harness: LiveHarness) {
        harness.driver.processDecodedFinal(text, decodeMs: 0, started: 0)
    }

    private func confirming(_ events: [SessionEvent]) -> Bool {
        events.contains { if case .confirmRequest = $0 { true } else { false } }
    }

    @Test("Only the corrected request is carried out")
    func correctedRequest() async throws {
        let harness = try makeHarness()
        say("Click Move to Trash, no wait, click Search.", to: harness)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(requests(harness) == ["click Search."])
        #expect(!confirming(harness.collector.all))
    }

    @Test("\u{201C}No, do this instead\u{201D} at a confirmation cancels it and does this")
    func replacementAtAConfirmation() async throws {
        let harness = try makeHarness()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil { self.confirming($0) }
        say("No, click Search instead.", to: harness)
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(requests(harness) == ["Click Move to Trash", "click Search"])
        #expect(harness.poster.events.filter { $0.hasPrefix("mouseDown") }.count == 1)
    }

    @Test("A no that asks for nothing only cancels", arguments: ["No.", "No, don't click it.", "No, stop."])
    func plainNo(answer: String) async throws {
        let harness = try makeHarness()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil { self.confirming($0) }
        say(answer, to: harness)
        try await harness.collector.waitUntil { $0.lastResponse() == .cancelled }
        #expect(requests(harness).count == 1)
        #expect(!harness.postedAnything())
    }

    @Test("A request that is called off never starts")
    func calledOff() async throws {
        let harness = try makeHarness()
        say("Click Search, actually never mind.", to: harness)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(requests(harness).isEmpty)
    }

    @Test("A control's own name is not taken for a correction")
    func nameWithCorrectionWords() async throws {
        let harness = try makeHarness()
        harness.driver.submitRequest("click No, delete it", asWritten: true)
        try await harness.collector.waitUntil { $0.contains { if case .requestStarted = $0 { true } else { false } } }
        #expect(requests(harness) == ["click No, delete it"])
        harness.driver.globalStop()
    }

    @Test("Skyfall's own reply is no request")
    func ownReply() async throws {
        let harness = try makeHarness()
        harness.driver.replyStarted("Done — clicked Search")
        say("Click Search.", to: harness)
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(requests(harness) == ["Click Search."])
        say("Done, clicked Search.", to: harness)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(requests(harness).count == 1)
    }

    @Test("A transcript made at the pause is planned at once")
    func settledPartial() throws {
        let harness = try makeHarness()
        harness.driver.speculativeDecide = true
        harness.driver.handleDecodedPartial("Click Search", decodeMs: 1, started: 0)
        #expect(!harness.driver.isSpeculating)
        harness.driver.handleDecodedPartial("Click Search.", decodeMs: 1, started: 1, settled: true)
        #expect(harness.driver.isSpeculating)
    }

    @Test("A target under another app's window is not clicked")
    func coveredTarget() async throws {
        let harness = try makeHarness()
        harness.driver.coveringAppProvider = { _ in "Music" }
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .failed)
        #expect(!harness.postedAnything())
        #expect(harness.collector.all.contains {
            if case .error(let message) = $0 { message.hasPrefix("Music covers") } else { false }
        })
    }

    /// Paused before its first step, and the user clicked `label` meanwhile.
    private func pausedWithClick(on label: String) async throws -> LiveHarness {
        let harness = try makeHarness()
        harness.driver.clickedControlProvider = { _ in label }
        harness.driver.holdForTyping(true)
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil {
            $0.contains { if case .livePaused(.some) = $0 { true } else { false } }
        }
        harness.driver.holdForTyping(false)
        harness.tap.firePhysical(type: .leftMouseDown)
        harness.driver.waitForUserSteps()
        return harness
    }

    @Test("A step the user did during the pause is not done again")
    func doneByTheUser() async throws {
        let harness = try await pausedWithClick(on: "Search")
        harness.session.resumeLiveRequest()
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(!harness.postedAnything())
    }

    @Test("Another click does not stop the plan")
    func somethingElse() async throws {
        let harness = try await pausedWithClick(on: "Sidebar")
        harness.session.resumeLiveRequest()
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(harness.postedAnything())
    }

    // MARK: A stop in the middle of a check

    @Test("A key is not pressed when the stop comes during the last check before it")
    func stopDuringTheLastCheck() async throws {
        let harness = try makeHarness()
        harness.driver.systemPromptProvider = { [unowned harness] in
            harness.driver.globalStop()
            return false
        }
        harness.driver.submitRequest("press 7")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(!harness.postedAnything())
    }

    @Test("No question opens when the stop comes while the step is looked at")
    func stopBeforeTheQuestion() async throws {
        let harness = try makeHarness()
        harness.session.setActingPolicy(.ask)
        let looks = CounterBox()
        harness.driver.focusedFieldProvider = { [unowned harness] in
            looks.increment()
            // First for the preview, then for the step itself.
            if looks.current == 2 { harness.driver.globalStop() }
            return nil
        }
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(looks.current == 2)
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(!harness.collector.all.contains { if case .permissionRequest = $0 { true } else { false } })
        #expect(!harness.session.snapshot.confirming)
    }

    @Test("Of an answer and the end of its time only the first counts")
    func questionIsTakenOnce() {
        let active = ActiveRequest(info: RequestInfo(id: "1", text: "Search"))
        #expect(active.openQuestion(irreversible: true))
        let first = active.confirmationGeneration
        #expect(active.takeQuestion())
        #expect(!active.takeQuestion(generation: first))
        #expect(!active.takeQuestion())
        // The timer of the question before does not end the next one.
        #expect(active.openQuestion(irreversible: false))
        #expect(!active.takeQuestion(generation: first))
        #expect(active.pendingConfirm)
        // Nothing is asked or answered after a stop.
        active.cancelled.set()
        #expect(!active.takeQuestion())
        #expect(!active.openQuestion(irreversible: false))
    }
}
