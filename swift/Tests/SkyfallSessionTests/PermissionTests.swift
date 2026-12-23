import AppKit
import Foundation
import SkyfallCore
import Testing
@testable import SkyfallSession

/// "Let Skyfall click and type in …?": asked once per app, answered by a
/// person, and no substitute for confirming a risky action.
@Suite(.serialized) struct PermissionTests {
    private func makeHarness() throws -> LiveHarness {
        let url = SkyfallCore.repoRoot().appendingPathComponent("tests/fixtures/skyfall_fixture_tree.txt")
        return LiveHarness(tree: url, elements: try parseTreeFile(url), appName: "Skyfall Fixture")
    }

    private func questions(_ harness: LiveHarness) -> [AppPermissionRequest] {
        harness.collector.all.compactMap { if case let .permissionRequest(app) = $0 { app } else { nil } }
    }

    private func confirmations(_ harness: LiveHarness) -> Int {
        harness.collector.all.filter { if case .confirmRequest = $0 { true } else { false } }.count
    }

    private func responses(_ harness: LiveHarness) -> [ResponseStatus] {
        harness.collector.all.compactMap { if case let .responseDone(status) = $0 { status } else { nil } }
    }

    /// Submit and wait for the `count`th question of this harness.
    private func ask(_ harness: LiveHarness, _ text: String, count: Int = 1) async throws {
        harness.driver.submitRequest(text)
        try await harness.collector.waitUntil { _ in questions(harness).count == count }
    }

    private func click(_ harness: LiveHarness, _ answer: PermissionAnswer) -> Bool {
        harness.tap.firePhysical(type: .leftMouseDown)
        return harness.session.answerPermission(answer)
    }

    @Test("The first action in an app asks, and nothing happens before the answer")
    func asksFirst() async throws {
        let harness = try makeHarness()
        try await ask(harness, "Search")
        #expect(questions(harness) == [AppPermissionRequest(bundleId: "test.fixture", name: "Skyfall Fixture")])
        #expect(harness.session.snapshot.confirming)
        #expect(!harness.postedAnything())

        #expect(harness.session.answerPermission(.showOnly))
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(harness.session.snapshot.shownOnly)
        #expect(harness.session.snapshot.permission == nil)
        #expect(!harness.postedAnything())
        #expect(harness.driver.liveSettings.allowedApps.isEmpty)
    }

    @Test("Allow once needs a physical click and lasts one request")
    func allowOnce() async throws {
        let harness = try makeHarness()
        try await ask(harness, "Search")
        #expect(!harness.session.answerPermission(.once))
        #expect(!harness.session.answerPermission(.always))
        #expect(harness.driver.liveSettings.allowedApps.isEmpty)
        #expect(!harness.postedAnything())

        #expect(click(harness, .once))
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.postedAnything())
        #expect(harness.driver.liveSettings.allowedApps.isEmpty)

        try await ask(harness, "Search", count: 2)
    }

    @Test("A click counts when the event tap sees it late, and is no takeover then")
    func tapIsLate() async throws {
        let harness = try makeHarness()
        try await ask(harness, "Search")
        // Software cannot report a click either.
        harness.driver.reportConfirmingClick(TapEvent(type: .leftMouseDown, userData: SKYFALL_EVENT_TAG))
        harness.driver.reportConfirmingClick(TapEvent(type: .leftMouseDown, sourceStateID: 0))
        harness.driver.reportConfirmingClick(TapEvent(type: .leftMouseDown, senderPid: 4242))
        #expect(!harness.session.answerPermission(.once))

        // Made a second ago: the main thread was busy.
        let click = TapEvent(type: .leftMouseDown, timestampMs: LiveClock.nowMs() - 1_000)
        harness.driver.reportConfirmingClick(click)
        #expect(harness.session.answerPermission(.once))
        harness.tap.fire(click)
        harness.tap.firePhysical(type: .leftMouseUp)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(responses(harness) == [.completed])
        #expect(harness.postedAnything())
        #expect(!harness.collector.all.contains { if case .livePaused(.some) = $0 { true } else { false } })
    }

    @Test("Always allow is remembered until it is removed")
    func allowAlways() async throws {
        let harness = try makeHarness()
        try await ask(harness, "Search")
        #expect(click(harness, .always))
        try await harness.collector.waitUntil { _ in responses(harness).count == 1 }
        #expect(harness.driver.liveSettings.allowedApps == ["test.fixture": "Skyfall Fixture"])

        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { _ in responses(harness).count == 2 }
        #expect(questions(harness).count == 1)

        harness.driver.liveSettings.removeAllowedApp(bundleId: "test.fixture")
        try await ask(harness, "Search", count: 2)
    }

    @Test("Never ask: a risky click runs with no question; allowing all apps still asks")
    func neverAsk() async throws {
        let harness = try makeHarness()
        harness.driver.confirmRoutineActions = true
        harness.driver.setActingPolicy(.neverAsk)
        #expect(harness.driver.liveSettings.policy == .neverAsk)
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil { _ in responses(harness).count == 1 }
        #expect(responses(harness) == [.completed])
        #expect(harness.postedAnything())
        #expect(harness.collector.all.lastProposedAction()?.needsConfirmation == false)
        #expect(confirmations(harness) == 0)
        #expect(questions(harness).isEmpty)

        let asking = try makeHarness()
        asking.driver.setActingPolicy(.always)
        asking.driver.submitRequest("Click Move to Trash")
        try await asking.collector.waitUntil { _ in confirmations(asking) == 1 }
        #expect(!asking.postedAnything())
    }

    private final class RefusedTap: EventTapInstalling, @unchecked Sendable {
        let isInstalled = false
        func start(handler: @escaping @Sendable (TapEvent) -> Void) -> Bool { false }
        func stop() {}
    }

    @Test("Never ask still needs the way to take over")
    func neverAskWithoutTap() async throws {
        let harness = try makeHarness()
        harness.driver.eventTapOverride = RefusedTap()
        harness.driver.setActingPolicy(.neverAsk)
        #expect(harness.driver.actingPolicy == .ask)
    }

    @Test("An app without an identifier is never remembered")
    func namelessApp() async throws {
        let harness = try makeHarness()
        harness.driver.appIdentifierProvider = { _ in nil }
        try await ask(harness, "Search")
        #expect(click(harness, .always))
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.postedAnything())
        #expect(harness.driver.liveSettings.allowedApps.isEmpty)
    }

    @Test("A spoken yes allows once, a spoken no only shows")
    func voice() async throws {
        for (answer, acts) in [("Yeah.", true), ("No", false)] {
            let harness = try makeHarness()
            try await ask(harness, "Search")
            #expect(harness.driver.consumeAnswer(answer))
            try await harness.collector.waitUntil { $0.lastResponse() != nil }
            #expect(harness.collector.all.lastResponse() == .completed)
            #expect(harness.postedAnything() == acts)
            #expect(harness.session.snapshot.shownOnly == !acts)
            #expect(harness.driver.liveSettings.allowedApps.isEmpty)
        }
    }

    @Test("A risky action in an allowed app still needs its own confirmation")
    func riskyInAllowedApp() async throws {
        let harness = try makeHarness()
        harness.driver.liveSettings.allowApp(bundleId: "test.fixture", name: "Skyfall Fixture")
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil { _ in confirmations(harness) == 1 }
        #expect(questions(harness).isEmpty)
        #expect(!harness.driver.confirmPendingRequestByVoice())
        #expect(!harness.postedAnything())
    }

    @Test("Confirming a risky action asks one question, not two, and allows nothing else")
    func riskyInNewApp() async throws {
        let harness = try makeHarness()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil { _ in confirmations(harness) == 1 }
        // Not a permission question: its answers do not apply.
        #expect(!click(harness, .always))
        harness.tap.firePhysical(type: .leftMouseDown)
        #expect(harness.session.confirmPendingRequest())
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.postedAnything())
        #expect(questions(harness).isEmpty)
        #expect(harness.driver.liveSettings.allowedApps.isEmpty)
    }

    @Test("A task that moves to another app asks about that one too")
    func otherApp() async throws {
        for (identifier, expected) in [("com.apple.Safari", 1), ("test.other", 2)] {
            let harness = try makeHarness()
            harness.driver.appIdentifierProvider = { $0 == 7 ? identifier : "test.fixture" }
            harness.driver.liveAppOpener = { [front = harness.front] app in
                front.set(pid: 7, name: app.name)
                return LiveOpenedApp(ok: true, pid: 7, message: "opened")
            }
            try await ask(harness, "open Safari and type hello")
            #expect(questions(harness).first?.name == "Safari")
            #expect(questions(harness).first?.opens == true)
            #expect(click(harness, .once))
            try await harness.collector.waitUntil { events in
                events.lastResponse() != nil || questions(harness).count == 2
            }
            #expect(questions(harness).count == expected)
            #expect(harness.postedAnything() == (expected == 1))
        }
    }

    @Test("A blocked app is left alone under every policy, also when it is allowed")
    func blockedApp() async throws {
        for policy in [ActingPolicy.ask, .always, .neverAsk] {
            for request in ["Search", "Click Move to Trash"] {
                let harness = try makeHarness()
                harness.driver.liveSettings.blockApp(bundleId: "Test.Fixture", name: "Skyfall Fixture")
                harness.driver.liveSettings.allowApp(bundleId: "test.fixture", name: "Skyfall Fixture")
                harness.driver.setActingPolicy(policy)
                harness.driver.submitRequest(request)
                try await harness.collector.waitUntil { $0.lastResponse() != nil }
                #expect(harness.collector.all.lastResponse() == .cancelled)
                #expect(!harness.postedAnything())
                #expect(questions(harness).isEmpty)
                #expect(confirmations(harness) == 0)
                #expect(harness.collector.all.lastProposedAction()?.kind == .decline)
            }
        }
    }

    @Test("An app blocked while its question waits stays untouched after a yes")
    func blockedMeanwhile() async throws {
        let harness = try makeHarness()
        try await ask(harness, "Search")
        harness.driver.liveSettings.blockApp(bundleId: "test.fixture", name: "Skyfall Fixture")
        #expect(click(harness, .once))
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(!harness.postedAnything())
    }

    @Test("A blocked app is not opened either")
    func blockedOpen() async throws {
        let harness = try makeHarness()
        let opened = FrontAppBox(pid: 0, name: "")
        harness.driver.liveAppOpener = { app in
            opened.set(pid: 7, name: app.name)
            return LiveOpenedApp(ok: true, pid: 7, message: "opened")
        }
        harness.driver.liveSettings.blockApp(bundleId: "com.apple.Safari", name: "Safari")
        harness.driver.setActingPolicy(.neverAsk)
        harness.driver.submitRequest("open Safari and type hello")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(opened.current.pid != 7)
        #expect(!harness.postedAnything())
    }

    @Test("Blocking takes an app off the allowed list, and it asks again once unblocked")
    func blockAndUnblock() throws {
        let settings = try makeHarness().driver.liveSettings
        settings.allowApp(bundleId: "test.bank", name: "Bank")
        settings.blockApp(bundleId: "test.bank", name: "Bank")
        #expect(settings.allowedApps.isEmpty)
        #expect(settings.isBlocked(bundleId: "TEST.bank", name: "Other"))
        #expect(settings.isBlocked(bundleId: nil, name: "bank"))
        #expect(!settings.isBlocked(bundleId: "test.other", name: "Bank"))
        settings.unblockApp(bundleId: "test.bank")
        #expect(!settings.isBlocked(bundleId: "test.bank", name: "Bank"))
        #expect(settings.allowedApps.isEmpty)
    }

    @Test("The screen is checked again after the answer")
    func targetGone() async throws {
        let harness = try makeHarness()
        harness.driver.targetWaitMs = 50
        try await ask(harness, "Search")
        harness.probe.setElements([])
        #expect(click(harness, .once))
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() != .completed)
        #expect(!harness.postedAnything())
    }

    @Test("No answer means no")
    func timeout() async throws {
        let harness = try makeHarness()
        harness.driver.permissionTimeoutMs = 50
        try await ask(harness, "Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(!harness.postedAnything())
    }

    @Test("The onboarding practice request is shown without a question")
    func practice() async throws {
        let harness = try makeHarness()
        harness.driver.submitRequest("Search", previewOnly: true)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(questions(harness).isEmpty)
        #expect(!harness.postedAnything())
    }
}
