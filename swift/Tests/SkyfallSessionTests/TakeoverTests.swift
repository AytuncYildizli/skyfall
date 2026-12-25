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

    @Test("Through speakers a request waits until the reply is over, and stop does not")
    func overSpeakers() async throws {
        let harness = try makeHarness()
        harness.driver.playsAloud = { true }
        harness.driver.replyStarted("You have three emails from Anna.")
        say("Click Search.", to: harness)
        say("Emails from Hannah.", to: harness)
        try await Task.sleep(for: .milliseconds(100))
        #expect(requests(harness).isEmpty)
        harness.driver.submitRequest("Archive")
        try await harness.collector.waitUntil { $0.contains { if case .requestStarted = $0 { true } else { false } } }
        say("Stop.", to: harness)
        try await harness.collector.waitUntil { $0.lastResponse() == .cancelled }
        harness.driver.replyEnded()
        try await Task.sleep(for: .milliseconds(500))
        say("Click Search.", to: harness)
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(requests(harness) == ["Archive", "Click Search."])
    }

    @Test("The end of a request says what was done, and when nothing came of it", arguments: [true, false])
    func saysWhatWasDone(changes: Bool) async throws {
        let harness = try makeHarness()
        harness.autoAck = changes
        harness.driver.submitRequest("Click Search")
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        let done = "Done — clicked Search"
        #expect(harness.session.snapshot.statusText == (changes ? done : done + ". Nothing on the screen changed"))
    }

    @Test("An address says where it opened, without the part that can hold a secret")
    func saysWhereItOpened() async throws {
        let harness = try makeHarness()
        harness.driver.liveURLOpener = { _ in
            harness.probe.ack()
            return true
        }
        harness.driver.submitRequest("open https://example.com/reset?token=abc")
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(harness.session.snapshot.statusText?.hasPrefix("Done — opened example.com in ") == true)
        #expect(harness.session.snapshot.statusText?.contains("token") == false)
    }

    @Test("A request said while another one runs is not dropped in silence")
    func stillBusy() async throws {
        let harness = try makeHarness()
        harness.driver.liveAppOpener = { app in
            try? await Task.sleep(for: .milliseconds(400))
            return LiveOpenedApp(ok: true, pid: nil, message: "opened")
        }
        harness.driver.submitRequest("open Safari")
        try await Task.sleep(for: .milliseconds(150))
        say("Click Search.", to: harness)
        try await harness.collector.waitUntil {
            $0.contains { if case .statusText(let text) = $0 { text.hasPrefix("Still busy") } else { false } }
        }
        #expect(requests(harness) == ["open Safari"])
        harness.driver.globalStop()
    }

    @Test("What is said into a password field is neither shown nor carried out")
    func saidIntoAPasswordField() async throws {
        let harness = try makeHarness()
        harness.driver.focusedFieldProvider = { FocusedField(role: SECURE_TEXT_ROLE, secure: true) }
        say("Click Search.", to: harness)
        try await harness.collector.waitUntil {
            $0.contains { if case .statusText(let text) = $0 { text.hasPrefix("Type passwords yourself") } else { false } }
        }
        let shown = harness.collector.all.compactMap { if case .transcriptFinal(let text) = $0 { text } else { nil } }
        #expect(shown == [PASSWORD_REDACTION])
        #expect(requests(harness).isEmpty)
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

    // MARK: The person's own mouse

    private func paused(_ harness: LiveHarness) -> Bool {
        harness.collector.all.contains { if case .livePaused(.some) = $0 { true } else { false } }
    }

    /// From one corner of the screen to the other and back.
    private static func sweepMouse(_ harness: LiveHarness) {
        harness.tap.firePhysical(type: .mouseMoved, location: CGPoint(x: 100, y: 100))
        for x in [900.0, 1700, 100] {
            var event = TapEvent(type: .mouseMoved, location: CGPoint(x: x, y: 900))
            event.movedPt = 800
            harness.tap.fire(event)
        }
    }

    @Test("Moving the mouse never stops a step, and the pointer stays the person's", arguments: [
        "open Safari", "Search", "type hello", "press 7",
    ])
    func movingIsNoTakeover(request: String) async throws {
        let harness = try makeHarness()
        harness.driver.liveAppOpener = { [unowned harness] _ in
            Self.sweepMouse(harness)
            return LiveOpenedApp(ok: true, pid: 4242, message: "opened")
        }
        let swept = CounterBox()
        harness.driver.liveEventPostedHook = { [unowned harness] _, _, _ in
            Self.sweepMouse(harness)
            swept.increment()
            harness.probe.ack()
        }
        harness.driver.submitRequest(request)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(swept.current == 1)
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(!paused(harness))
        #expect(!harness.poster.events.contains { $0.hasPrefix("move") })
        #expect(Set(harness.poster.pids) == (request == "open Safari" ? [] : [4242]))
    }

    @Test("Clicking and typing beside a running step does not stop it", arguments: [
        CGEventType.leftMouseDown, .keyDown, .scrollWheel, .leftMouseDragged,
    ])
    func workingBesideIt(type: CGEventType) async throws {
        let harness = try makeHarness()
        harness.driver.liveEventPostedHook = { [unowned harness] _, _, _ in
            harness.tap.firePhysical(type: type, keyCode: type == .keyDown ? 0 : nil)
            harness.probe.ack()
        }
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(!paused(harness))
    }

    @Test("Esc stops at once, whatever the setting", arguments: [true, false])
    func escapeStops(strict: Bool) async throws {
        let harness = try makeHarness()
        harness.enableLive(strict: strict)
        harness.driver.liveEventPostedHook = { [unowned harness] _, _, _ in
            harness.tap.firePhysical(type: .keyDown, keyCode: LiveConfirmationGate.escapeKeyCode)
        }
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .cancelled)
    }

    @Test("An app that only the pointer can click gets it for the click, and the person gets it back")
    func borrowedForAClick() async throws {
        let harness = try makeHarness()
        harness.poster.reachesApps = false
        harness.driver.mouseHomeProvider = { CGPoint(x: 900, y: 700) }
        harness.poster.onMove = { [unowned harness] in Self.sweepMouse(harness) }
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(!paused(harness))
        let kinds = harness.poster.events.map { $0.split(separator: " ")[0] }
        #expect(kinds == ["move", "mouseDown", "mouseUp", "move"])
        #expect(harness.poster.events.last == "move 900,700")
    }

    @Test("A click that changed nothing is made with the pointer when it is asked for again")
    func unansweredClick() async throws {
        let harness = try makeHarness()
        harness.autoAck = false
        harness.driver.settleTimeoutMs = 50
        for _ in 0..<2 {
            let before = harness.collector.all.count
            harness.driver.submitRequest("Search")
            try await harness.collector.waitUntil { Array($0.dropFirst(before)).lastResponse() != nil }
        }
        let kinds = harness.poster.events.map { $0.split(separator: " ")[0] }
        #expect(kinds == ["mouseDown", "mouseUp", "move", "mouseDown", "mouseUp"])
    }

    @Test("Strict: typing or opening an app is not stopped by movement, a click is")
    func strictMovement() async throws {
        for (request, pauses) in [("press 7", false), ("Search", true)] {
            let harness = try makeHarness()
            harness.enableLive(strict: true)
            harness.driver.liveEventPostedHook = { [unowned harness] _, _, _ in
                Self.sweepMouse(harness)
                harness.probe.ack()
            }
            harness.driver.submitRequest(request)
            try await harness.collector.waitUntil { events in
                events.lastResponse() != nil || events.contains { if case .livePaused(.some) = $0 { true } else { false } }
            }
            #expect(paused(harness) == pauses, "\(request)")
        }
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
