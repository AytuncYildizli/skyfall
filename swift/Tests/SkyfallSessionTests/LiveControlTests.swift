import AppKit
import CoreGraphics
import Foundation
import Testing
import SkyfallCore
@testable import SkyfallSession

// ---------------------------------------------------------------------------
// Round 12 live control: injected poster/tap/probe, no real CGEvents unless
// SKYFALL_LIVE_TESTS=1 and the fixture app is frontmost.
// ---------------------------------------------------------------------------

final class RecordingPoster: InputPosting, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    private var addressed: [pid_t] = []

    var events: [String] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    /// The apps that input went to directly, past the person's pointer.
    var pids: [pid_t] { lock.withLock { addressed } }
    /// False for an app that only the pointer can click.
    var reachesApps = true

    func keyDown(_ combo: KeyCombo, pid: pid_t) {
        lock.withLock { addressed.append(pid) }
        keyDown(combo)
    }
    func postText(_ text: String, pid: pid_t) {
        lock.withLock { addressed.append(pid) }
        postText(text)
    }
    func click(at point: CGPoint, pid: pid_t) -> Bool {
        guard reachesApps else { return false }
        lock.withLock { addressed.append(pid) }
        mouseDown(at: point)
        mouseUp(at: point)
        return true
    }

    private func add(_ event: String) {
        lock.lock()
        stored.append(event)
        lock.unlock()
    }

    func keyDown(_ combo: KeyCombo) { add("keyDown \(combo.keys)") }
    func keyUp(_ combo: KeyCombo) { add("keyUp \(combo.keys)") }
    func postText(_ text: String) { add("text \(text)") }
    /// Runs once, when the pointer is on its way to a click.
    var onMove: (@Sendable () -> Void)? {
        get { lock.withLock { moveHook } }
        set { lock.withLock { moveHook = newValue } }
    }
    private var moveHook: (@Sendable () -> Void)?

    func mouseMove(to point: CGPoint) {
        add("move \(Int(point.x)),\(Int(point.y))")
        let hook = onMove
        onMove = nil
        hook?()
    }
    func mouseDown(at point: CGPoint) { add("mouseDown \(Int(point.x)),\(Int(point.y))") }
    func mouseDrag(to point: CGPoint) {
        add("drag \(Int(point.x)),\(Int(point.y))")
        let hook = onDrag
        onDrag = nil
        hook?()
    }
    /// Runs once, in the middle of a line.
    var onDrag: (@Sendable () -> Void)? {
        get { lock.withLock { dragHook } }
        set { lock.withLock { dragHook = newValue } }
    }
    private var dragHook: (@Sendable () -> Void)?
    func mouseUp(at point: CGPoint) { add("mouseUp \(Int(point.x)),\(Int(point.y))") }
    func scroll(direction: Direction, amount: Int, at point: CGPoint?) {
        add("scroll \(direction.rawValue) \(amount)")
    }
}

final class ScriptedLiveProbe: LiveScreenProbe, @unchecked Sendable {
    private let lock = NSLock()
    private var storedElements: [Element]
    private var count = 0
    private var lastMs: Double?
    private var freshTreeCountValue = 0

    init(elements: [Element]) {
        storedElements = elements
    }

    var notificationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    var lastNotificationMs: Double? {
        lock.lock()
        defer { lock.unlock() }
        return lastMs
    }

    var freshTreeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return freshTreeCountValue
    }

    func setElements(_ elements: [Element]) {
        lock.lock()
        storedElements = elements
        lock.unlock()
    }

    func ack() {
        lock.lock()
        count += 1
        lastMs = LiveClock.nowMs()
        lock.unlock()
    }

    /// A browser that fetches a page for this long after the first look at it;
    /// nil when the app is no browser.
    var fetchMs: Double?
    private var fetchStartedMs: Double?

    func watchPage(pid: pid_t) -> Bool { fetchMs != nil }

    func isFetchingPage(pid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let fetchMs else { return false }
        let now = LiveClock.nowMs()
        if fetchStartedMs == nil { fetchStartedMs = now }
        return now - (fetchStartedMs ?? now) < fetchMs
    }

    func freshTree(frontPid: pid_t, excludePid: Int32?) throws -> [Element] {
        lock.lock()
        defer { lock.unlock() }
        freshTreeCountValue += 1
        return storedElements
    }
}

final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }
}

final class FrontAppBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pidValue: Int32
    private var nameValue: String

    init(pid: Int32, name: String) {
        pidValue = pid
        nameValue = name
    }

    var current: (pid: Int32, name: String) {
        lock.lock()
        defer { lock.unlock() }
        return (pidValue, nameValue)
    }

    func set(pid: Int32, name: String) {
        lock.lock()
        pidValue = pid
        nameValue = name
        lock.unlock()
    }
}

final class LiveHarness: @unchecked Sendable {
    let session: SkyfallSession
    let driver: RealSession
    let poster: RecordingPoster
    let tap: InjectedEventTap
    let probe: ScriptedLiveProbe
    let collector: EventCollector
    let log: ActionLog
    let front: FrontAppBox
    let treeURL: URL
    let defaultsSuite: String
    var autoAck = true

    init(
        tree: URL, elements: [Element], appName: String, pid: Int32 = 4242,
        model: FakeModel? = nil
    ) {
        _ = CGMainDisplayID()
        // A path, not a name: a named suite leaves a file in ~/Library/Preferences
        // even after its domain is removed.
        defaultsSuite = NSTemporaryDirectory() + "skyfall.live.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        defaults.removePersistentDomain(forName: defaultsSuite)
        let logDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-live-log-\(UUID().uuidString)")
        log = ActionLog(directory: logDir)
        poster = RecordingPoster()
        tap = InjectedEventTap()
        probe = ScriptedLiveProbe(elements: elements)
        front = FrontAppBox(pid: pid, name: appName)
        treeURL = tree
        driver = RealSession(
            micEnabled: false,
            liveSettings: LiveSettings(defaults: defaults),
            actionLog: log
        )
        // Not the speakers of the Mac that runs the tests.
        driver.playsAloud = { false }
        driver.treeFileOverride = tree
        driver.eventPosterOverride = poster
        driver.eventTapOverride = tap
        driver.screenProbeOverride = probe
        driver.settleTimeoutMs = 400
        driver.settlePollMs = 4
        driver.confirmationTimeoutMs = 2_000
        driver.targetOverride = TargetInfo(appName: appName, pid: pid)
        driver.frontAppOverride = FrontAppInfo(name: appName, bundleId: nil)
        driver.appIdentifierProvider = { _ in "test.fixture" }
        driver.liveFrontAppProvider = { [front] in front.current }
        if let model { driver.modelOverride = model }
        session = SkyfallSession(driver: driver)
        collector = startCollecting(session)
        driver.liveEventPostedHook = { [weak self] _, _, _ in
            guard let self, self.autoAck else { return }
            self.probe.ack()
        }
    }

    /// `strict`: what the person does with the mouse or the keyboard pauses.
    func enableLive(strict: Bool = false) {
        driver.liveSettings.strictMouseTakeover = strict
        session.setActingPolicy(.always)
    }

    func postedAnything() -> Bool { !poster.events.isEmpty }
}

@Suite struct LiveControlTests {
    private var repoRoot: URL { SkyfallCore.repoRoot() }

    private func fixtureTree() throws -> (URL, [Element]) {
        let url = repoRoot.appendingPathComponent("tests/fixtures/skyfall_fixture_tree.txt")
        return (url, try parseTreeFile(url))
    }

    private func safariTree() throws -> (URL, [Element]) {
        let url = repoRoot.appendingPathComponent("bench/everyday/safari_tree.txt")
        return (url, try parseTreeFile(url))
    }

    private func finderTree() throws -> (URL, [Element]) {
        let url = repoRoot.appendingPathComponent("bench/everyday/finder_tree.txt")
        return (url, try parseTreeFile(url))
    }

    private func calculatorTree() throws -> (URL, [Element]) {
        let url = repoRoot.appendingPathComponent("bench/everyday/calculator_tree.txt")
        return (url, try parseTreeFile(url))
    }

    private func makeFixtureHarness(model: FakeModel? = nil) throws -> LiveHarness {
        let (url, elements) = try fixtureTree()
        return LiveHarness(tree: url, elements: elements, appName: "Skyfall Fixture", model: model)
    }

    // MARK: Defaults

    @Test("Asking is the default; an old live mode switch that was on stays on")
    func askingIsTheDefault() throws {
        // A path, not a name: a named suite leaves a file in ~/Library/Preferences
        // even after its domain is removed.
        let suite = NSTemporaryDirectory() + "skyfall.live.default.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = LiveSettings(defaults: defaults)
        #expect(settings.policy == .ask)
        #expect(try makeFixtureHarness().driver.actingPolicy == .ask)
        defaults.set(false, forKey: LiveSettings.liveModeKey)
        #expect(settings.policy == .ask)
        defaults.set(true, forKey: LiveSettings.liveModeKey)
        #expect(settings.policy == .always)
        settings.policy = .showOnly
        #expect(settings.policy == .showOnly)
        #expect(!defaults.bool(forKey: LiveSettings.liveModeKey))
    }

    @Test("Only showing posts nothing")
    func showOnlyPostsNothing() async throws {
        let harness = try makeFixtureHarness()
        harness.session.setActingPolicy(.showOnly)
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(!harness.postedAnything())
        #expect(harness.collector.all.lastProposedAction()?.label == "Search")
    }

    // MARK: Takeover and stop

    @Test("Untagged physical input pauses a plan and releases every held input")
    func physicalTakeoverPausesAndReleases() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive(strict: true)
        harness.autoAck = false
        harness.driver.settleTimeoutMs = 1_500
        let hold = KeyCombo(machine: "a")!
        harness.driver.liveEventPostedHook = { _, _, _ in
            harness.driver.liveInputController().keyDown(hold)
        }

        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { events in
            events.contains { if case .livePaused = $0 { true } else { false } }
                || harness.driver.liveInputController().heldInputs.isEmpty == false
        }
        try await harness.collector.waitUntil { _ in
            !harness.driver.liveInputController().heldInputs.isEmpty
        }
        // The first mouseMoved calibrates the cursor anchor; deliberate
        // movement past the drift threshold is what pauses the plan.
        harness.tap.firePhysical(type: .mouseMoved)
        harness.tap.firePhysical(type: .mouseMoved, location: CGPoint(x: 400, y: 400))
        try await harness.collector.waitUntil { events in
            events.contains { event in
                if case let .livePaused(info) = event { return info != nil }
                return false
            }
        }
        #expect(harness.session.snapshot.paused)
        #expect(harness.session.snapshot.statusText == "Paused — you took over")
        #expect(harness.driver.liveInputController().heldInputs.isEmpty)
        #expect(harness.poster.events.contains("keyUp a"))
        // From the input event to every held input released, as the session
        // measured it. A clock around `waitUntil` would add its 20 ms polling,
        // which a busy machine stretches past the limit.
        let stats = harness.driver.pauseMetrics.stats
        #expect(stats.count == 1)
        #expect((stats.maxMs ?? 999) < 50)
    }

    private func clicks(_ harness: LiveHarness) -> Int {
        harness.poster.events.filter { $0.hasPrefix("mouseDown") }.count
    }

    @Test("A stop while the pointer moves to its target keeps the click from happening")
    func stopDuringPointerMovement() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.poster.reachesApps = false
        harness.poster.onMove = { harness.session.globalStop() }
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(clicks(harness) == 0)
    }

    @Test("Taking over while the pointer moves keeps the click for Resume")
    func takeoverDuringPointerMovement() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.poster.reachesApps = false
        harness.poster.onMove = { harness.tap.firePhysical(type: .leftMouseDown) }
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { self.paused($0) }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(clicks(harness) == 0)
        harness.session.resumeLiveRequest()
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(clicks(harness) == 1)
    }

    @Test("Trackpad drift does not pause a plan; deliberate movement does")
    func driftDoesNotPause() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive(strict: true)
        harness.autoAck = false
        harness.driver.settleTimeoutMs = 1_500
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { _ in
            harness.poster.events.contains { $0.hasPrefix("mouseDown") }
        }
        // Calibrate the anchor, then small drift around it: no pause.
        harness.tap.firePhysical(type: .mouseMoved, location: CGPoint(x: 100, y: 100))
        for step in 1...5 {
            harness.tap.firePhysical(
                type: .mouseMoved, location: CGPoint(x: 100 + step, y: 100)
            )
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!harness.session.snapshot.paused)
        // A deliberate flick past the threshold pauses at once.
        harness.tap.firePhysical(type: .mouseMoved, location: CGPoint(x: 400, y: 400))
        try await harness.collector.waitUntil { events in
            events.contains { event in
                if case .livePaused = event { return true }
                return false
            }
        }
        #expect(harness.session.snapshot.paused)
    }

    @Test("Pause latency stays under 50 ms across repeated takeovers")
    func pauseLatencyDistribution() async throws {
        var samples: [Double] = []
        for _ in 0..<21 {
            let harness = try makeFixtureHarness()
            harness.enableLive(strict: true)
            harness.autoAck = false
            harness.driver.settleTimeoutMs = 1_500
            harness.driver.submitRequest("Search")
            try await harness.collector.waitUntil { _ in
                harness.poster.events.contains { $0.hasPrefix("mouseDown") }
            }
            harness.tap.firePhysical(type: .leftMouseDown)
            try await harness.collector.waitUntil { events in
                events.contains { event in
                    if case let .livePaused(info) = event { return info != nil }
                    return false
                }
            }
            if let ms = harness.driver.pauseMetrics.stats.samples.last {
                samples.append(ms)
            }
        }
        let sorted = samples.sorted()
        let median = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int(ceil(0.95 * Double(sorted.count))) - 1)]
        print(
            "pause latency distribution n=\(sorted.count) "
                + "median=\(String(format: "%.3f", median)) "
                + "p95=\(String(format: "%.3f", p95)) "
                + "max=\(String(format: "%.3f", sorted.last ?? -1))"
        )
        #expect(sorted.count == 21)
        #expect(median < 50)
        #expect(p95 < 50)
    }

    @Test("Global stop during model inference cancels the request")
    func globalStopDuringInference() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 0, p: 0.97)
        let gate = DispatchSemaphore(value: 0)
        model.gate = gate
        let (url, elements) = try safariTree()
        let harness = LiveHarness(
            tree: url, elements: elements, appName: "Safari", model: model
        )
        harness.driver.treeFileOverride = repoRoot.appendingPathComponent(
            "bench/everyday/safari_tree.txt"
        )
        harness.enableLive()
        harness.driver.submitRequest("Open the weather forecast")
        try await harness.collector.waitUntil(timeout: 15) { events in
            events.allSteps().contains { steps in
                steps.contains { $0.status == .current && $0.detail == "model" }
            }
        }
        harness.session.globalStop()
        gate.signal()
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(!harness.postedAnything())
        #expect(harness.driver.liveInputController().heldInputs.isEmpty)
    }

    @Test("Escape while acting is a global stop")
    func escapeStopsActingPlan() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.autoAck = false
        harness.driver.settleTimeoutMs = 1_500
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { _ in
            harness.poster.events.contains { $0.hasPrefix("mouseDown") }
        }
        harness.tap.firePhysical(type: .keyDown, keyCode: 53)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(harness.driver.liveInputController().heldInputs.isEmpty)
    }

    // MARK: Typing over a request

    private func paused(_ events: [SessionEvent]) -> Bool {
        events.contains { if case .livePaused(.some) = $0 { true } else { false } }
    }

    private func requests(_ events: [SessionEvent]) -> [String] {
        events.compactMap { if case let .requestStarted(_, text) = $0 { text } else { nil } }
    }

    @Test("A plan does not start while the person types, and runs after Resume")
    func typingHoldsAPlanThatWasAboutToStart() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.holdForTyping(true)
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { self.paused($0) }
        #expect(!harness.postedAnything())
        // Esc closes the text field; it does not stop the request.
        harness.tap.firePhysical(type: .keyDown, keyCode: 53)
        #expect(harness.collector.all.lastResponse() == nil)
        harness.driver.holdForTyping(false)
        harness.session.resumeLiveRequest()
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(harness.postedAnything())
    }

    @Test("Typing pauses a plan that is acting")
    func typingPausesAnActingPlan() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.autoAck = false
        harness.driver.settleTimeoutMs = 1_500
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { _ in
            harness.poster.events.contains { $0.hasPrefix("mouseDown") }
        }
        harness.driver.holdForTyping(true)
        try await harness.collector.waitUntil { self.paused($0) }
        #expect(harness.session.snapshot.paused)
        #expect(harness.driver.liveInputController().heldInputs.isEmpty)
    }

    @Test("A typed request replaces the one that waits for a confirmation")
    func typedRequestReplacesAConfirmation() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        harness.driver.replaceRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
        #expect(requests(harness.collector.all) == ["Click Move to Trash", "Search"])
        #expect(harness.poster.events.filter { $0.hasPrefix("mouseDown") }.count == 1)
    }

    /// A plan paused by the text field.
    private func pausedByTyping() async throws -> LiveHarness {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.holdForTyping(true)
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { self.paused($0) }
        return harness
    }

    @Test("Esc in the field stops nothing, whoever hears of it first; the next Esc does", arguments: [false, true])
    func fieldEscapeThenEscape(tapFirst: Bool) async throws {
        let harness = try await pausedByTyping()
        if tapFirst { harness.tap.firePhysical(type: .keyDown, keyCode: 53) }
        harness.driver.typingEndedByEscape()
        harness.driver.holdForTyping(false)
        if !tapFirst { harness.tap.firePhysical(type: .keyDown, keyCode: 53) }
        #expect(harness.collector.all.lastResponse() == nil)
        #expect(harness.session.snapshot.paused)
        harness.tap.firePhysical(type: .keyDown, keyCode: 53)
        try await harness.collector.waitUntil { $0.lastResponse() == .cancelled }
    }

    @Test("Esc held down past the field's closing stops nothing; a new press does")
    func heldEscape() async throws {
        let harness = try await pausedByTyping()
        harness.tap.firePhysical(type: .keyDown, keyCode: 53)
        harness.driver.typingEndedByEscape()
        harness.driver.holdForTyping(false)
        for _ in 0..<3 {
            harness.tap.fire(TapEvent(type: .keyDown, keyCode: 53, isRepeat: true))
        }
        #expect(harness.collector.all.lastResponse() == nil)
        #expect(harness.session.snapshot.paused)
        harness.tap.firePhysical(type: .keyDown, keyCode: 53)
        try await harness.collector.waitUntil { $0.lastResponse() == .cancelled }
    }

    @Test("Resume waits until the app has the keyboard back")
    func resumeWaitsForTheKeyboard() async throws {
        let harness = try await pausedByTyping()
        harness.driver.keyboardReturns(withinMs: 400)
        let from = LiveClock.nowMs()
        harness.driver.holdForTyping(false)
        harness.session.resumeLiveRequest()
        try await harness.collector.waitUntil { _ in harness.postedAnything() }
        #expect(LiveClock.nowMs() - from >= 400)
        try await harness.collector.waitUntil { $0.lastResponse() == .completed }
    }

    @Test("Muting for typing leaves a running request its state and status")
    func mutingKeepsTheRequestsState() async throws {
        let harness = try await pausedByTyping()
        harness.driver.muteForTyping()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(harness.session.snapshot.state == .acting)
        #expect(harness.session.snapshot.statusText == "Paused — you are typing")
        harness.session.globalStop()
        try await harness.collector.waitUntil { _ in harness.session.snapshot.state == .micMuted }
    }

    @Test("A typed yes does not confirm what is irreversible; a typed no cancels it")
    func typedAnswerToAConfirmation() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        #expect(harness.driver.replaceRequest("yes"))
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(harness.session.snapshot.confirming)
        #expect(harness.driver.replaceRequest("no"))
        try await harness.collector.waitUntil { $0.lastResponse() == .cancelled }
        #expect(!harness.postedAnything())
        #expect(requests(harness.collector.all).count == 1)
    }

    @Test("When only showing, a typed request waits for the old one to stop", arguments: [false, true])
    func typedRequestWaitsForASlowStop(stoppedAgain: Bool) async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 0, p: 0.97)
        let gate = DispatchSemaphore(value: 0)
        model.gate = gate
        let (url, elements) = try safariTree()
        let harness = LiveHarness(tree: url, elements: elements, appName: "Safari", model: model)
        harness.session.setActingPolicy(.showOnly)
        harness.driver.submitRequest("Open the weather forecast")
        try await harness.collector.waitUntil(timeout: 15) { events in
            events.allSteps().contains { steps in
                steps.contains { $0.status == .current && $0.detail == "model" }
            }
        }
        harness.driver.replaceRequest("scroll down")
        #expect(requests(harness.collector.all).count == 1)
        // Stop means the typed request too.
        if stoppedAgain { harness.session.globalStop() }
        for _ in 0..<8 { gate.signal() }
        try await harness.collector.waitUntil(timeout: 15) {
            $0.lastResponse() == (stoppedAgain ? .cancelled : .completed)
        }
        #expect(requests(harness.collector.all).count == (stoppedAgain ? 1 : 2))
    }

    // MARK: Confirmations

    @Test("A synthetic click, AXPress-style confirm, CLI and non-HID events cannot confirm")
    func softwareCannotConfirm() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        #expect(harness.collector.all.lastProposedAction()?.needsConfirmation == true)
        let details = harness.session.snapshot.confirmDetails
        #expect(details?.action == "Click")
        #expect(details?.target.contains("Move to Trash") == true)
        #expect(details?.app == "Skyfall Fixture")

        harness.tap.fire(TapEvent(
            type: .leftMouseDown, userData: SKYFALL_EVENT_TAG,
            sourceStateID: SKYFALL_HID_EVENT_SOURCE_STATE
        ))
        #expect(harness.session.confirmPendingRequest() == false)

        harness.tap.fire(TapEvent(
            type: .leftMouseDown, userData: 0, sourceStateID: 0
        ))
        #expect(harness.session.confirmPendingRequest() == false)

        // AXPress / AppleScript / a bare API call: no hardware event.
        #expect(harness.session.confirmPendingRequest() == false)
        #expect(!harness.postedAnything())
        #expect(harness.session.snapshot.confirming)

        let cli = try String(
            contentsOf: repoRoot.appendingPathComponent("swift/Sources/skyfall/main.swift"),
            encoding: .utf8
        )
        #expect(!cli.lowercased().contains("confirm"))
        #expect(!cli.contains("live-mode"))
        #expect(ProcessInfo.processInfo.environment["SKYFALL_CONFIRM"] == nil)
    }

    @Test("Voice yes is refused for an irreversible action")
    func voiceYesRefusedForIrreversible() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        #expect(harness.session.confirmPendingRequestByVoice() == false)
        #expect(!harness.postedAnything())
        #expect(harness.session.snapshot.confirming)
    }

    private func waitingForConfirmation(_ request: String) async throws -> LiveHarness {
        let harness = try makeFixtureHarness()
        harness.driver.confirmRoutineActions = true
        harness.enableLive()
        harness.driver.submitRequest(request)
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        return harness
    }

    @Test(
        "A spoken no cancels, whatever else is said and whatever the action is",
        arguments: ["No.", "Nope", "nah", "Yeah, no.", "Don\u{2019}t do it", "do not", "No thanks", "never mind", "Cancel"],
        ["Click Put Back", "Click Move to Trash"]
    )
    func spokenNoCancels(reply: String, request: String) async throws {
        let harness = try await waitingForConfirmation(request)
        harness.driver.processDecodedFinal(reply, decodeMs: 0, started: 0)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() != .completed)
        #expect(!harness.session.snapshot.confirming)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(!harness.postedAnything())
    }

    @Test("A spoken yes still confirms a reversible action", arguments: ["Yes.", "okay", "go ahead"])
    func spokenYesConfirms(reply: String) async throws {
        let harness = try await waitingForConfirmation("Click Put Back")
        harness.driver.processDecodedFinal(reply, decodeMs: 0, started: 0)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.postedAnything())
    }

    @Test("A spoken yes after a physical click still cannot confirm an irreversible action")
    func spokenYeahAfterClickRefused() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        // A recent hardware event exists, but the confirmation comes by
        // voice: the answer path must take the voice route and refuse.
        harness.tap.firePhysical(type: .leftMouseDown)
        #expect(harness.driver.consumeAnswer("Yeah."))
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!harness.postedAnything())
        #expect(harness.session.snapshot.confirming)
    }

    @Test("Physical key presses never confirm, even Return; a click on confirm does")
    func keyPressesNeverConfirm() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        // Typing in another app while the prompt shows: a letter, Shift's
        // keyDown-free flags, Space, Return. None of them approve.
        for code: Int64 in [0, 49, 36, 76] {
            harness.tap.firePhysical(type: .keyDown, keyCode: code)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!harness.postedAnything())
        #expect(harness.session.snapshot.confirming)
        // A key press is not a proof for the confirm control either.
        #expect(harness.session.confirmPendingRequest() == false)
        #expect(!harness.postedAnything())
        // A physical click (landing on the confirm control) does.
        harness.tap.firePhysical(type: .leftMouseDown)
        #expect(harness.session.confirmPendingRequest() == true)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.postedAnything())
    }

    @Test("Without the event tap nothing acts, in any policy")
    func liveModeNeedsTheTap() async throws {
        let harness = try makeFixtureHarness()
        harness.tap.refuseStart = true
        harness.enableLive()
        try await harness.collector.waitUntil { events in
            events.contains { if case let .statusText(t) = $0 { t.contains("Input Monitoring") } else { false } }
        }
        #expect(harness.session.snapshot.policy == .ask)
        // Asking needs the tap as well: it proves the answer.
        harness.driver.submitRequest("type hello")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(!harness.postedAnything())
    }

    @Test("Undo is refused when another app is in front")
    func undoNeedsTheOriginalApp() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("type hello")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.session.snapshot.undoOffer?.kind == .typing)
        let typed = harness.poster.events.count
        // The user switched to Mail: ⌘Z there would undo the wrong thing.
        harness.driver.frontAppOverride = FrontAppInfo(name: "Mail", bundleId: "com.apple.mail")
        #expect(harness.session.undoLastAction() == false)
        #expect(harness.poster.events.count == typed)
        #expect(harness.session.snapshot.undoOffer?.kind == .typing)
        // Back in the original app, undo works.
        harness.driver.frontAppOverride = FrontAppInfo(name: "Skyfall Fixture", bundleId: nil)
        #expect(harness.session.undoLastAction())
        #expect(harness.poster.events.contains("keyDown cmd+z"))
    }

    @Test("A key already held is not pressed a second time")
    func heldKeyNotPressedTwice() throws {
        let poster = RecordingPoster()
        let input = LiveInputController(poster: poster)
        let combo = KeyCombo(machine: "a")!
        input.keyDown(combo)
        input.keyDown(combo)
        #expect(poster.events.filter { $0.hasPrefix("keyDown") }.count == 1)
        input.keyUp(combo)
    }

    @Test("Turning live mode off while a confirmation waits seals the timeline")
    func liveOffSealsTimeline() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        #expect(harness.driver.timeline != nil)
        harness.session.setActingPolicy(.showOnly)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.driver.timeline == nil)
    }

    @Test("A hardware click then confirm runs the irreversible action")
    func hardwareClickConfirms() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        harness.tap.firePhysical(type: .leftMouseDown)
        #expect(harness.session.confirmPendingRequest() == true)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(harness.postedAnything())
        // The history says who let it through.
        #expect(harness.log.entries().map(\.confirmed) == [.click])
    }

    @Test("Nothing is clicked while macOS asks for a password or a permission")
    func systemPromptStopsTheStep() async throws {
        let harness = try makeFixtureHarness()
        harness.driver.systemPromptProvider = { true }
        harness.enableLive()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        harness.tap.firePhysical(type: .leftMouseDown)
        #expect(harness.session.confirmPendingRequest() == true)
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() != .completed)
        #expect(!harness.postedAnything())
    }

    /// A harness whose apps open by name, after `openMs`.
    private func finderHarness(openMs: UInt64 = 0) throws -> LiveHarness {
        let (url, elements) = try finderTree()
        let harness = LiveHarness(tree: url, elements: elements, appName: "Finder")
        harness.enableLive()
        harness.driver.liveAppOpener = { app in
            try? await Task.sleep(nanoseconds: openMs * 1_000_000)
            harness.front.set(pid: 6001, name: app.name)
            harness.probe.ack()
            return LiveOpenedApp(ok: true, pid: 6001, message: "opened")
        }
        return harness
    }

    private func confirmations(_ harness: LiveHarness) -> Int {
        harness.collector.all.filter { if case .confirmRequest = $0 { true } else { false } }.count
    }

    @Test("Closing a named app runs without a confirmation")
    func closeNamedApp() async throws {
        let harness = try finderHarness()
        harness.driver.submitRequest("could you close safari please")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(confirmations(harness) == 0)
        #expect(harness.poster.events.contains("keyDown cmd+q"))
    }

    @Test("A ⌘Q that lands in another app than the one named asks, once")
    func quitInAnotherAppAsksOnce() async throws {
        let harness = try finderHarness()
        harness.driver.submitRequest("open calculator and quit finder")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        #expect(!harness.postedAnything())
        // The app is open already: what is asked about is the ⌘Q itself.
        #expect(harness.front.current.name == "Calculator")
        harness.tap.firePhysical(type: .leftMouseDown)
        #expect(harness.session.confirmPendingRequest())
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(confirmations(harness) == 1)
    }

    /// A plan confirmed by a click at (700, 60) and still running.
    private func confirmedByClick() async throws -> LiveHarness {
        let harness = try makeFixtureHarness()
        harness.enableLive(strict: true)
        harness.autoAck = false
        harness.driver.settleTimeoutMs = 1_500
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        harness.tap.firePhysical(type: .leftMouseDown, location: CGPoint(x: 700, y: 60))
        #expect(harness.session.confirmPendingRequest())
        return harness
    }

    @Test("Releasing the click on Confirm and moving away does not pause the plan")
    func confirmingClickIsNoTakeover() async throws {
        let harness = try await confirmedByClick()
        harness.tap.firePhysical(type: .leftMouseDragged, location: CGPoint(x: 703, y: 61))
        harness.tap.firePhysical(type: .leftMouseUp, location: CGPoint(x: 703, y: 61))
        harness.tap.firePhysical(type: .mouseMoved, location: CGPoint(x: 500, y: 400))
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(!harness.session.snapshot.paused)
        #expect(harness.collector.all.lastResponse() == .completed)
    }

    @Test("Right after a confirmation, a new click, a scroll or a key still takes over", arguments: [
        CGEventType.leftMouseDown, .scrollWheel, .keyDown,
    ])
    func takeoverAfterConfirming(type: CGEventType) async throws {
        let harness = try await confirmedByClick()
        harness.tap.firePhysical(type: .leftMouseUp, location: CGPoint(x: 700, y: 60))
        harness.tap.firePhysical(type: type, location: CGPoint(x: 700, y: 60))
        try await harness.collector.waitUntil { events in
            events.contains { if case .livePaused(let info) = $0 { info != nil } else { false } }
        }
        #expect(harness.session.snapshot.paused)
    }

    @Test("Movement takes over again after the grace period")
    func movementAfterGrace() async throws {
        let harness = try await confirmedByClick()
        harness.tap.firePhysical(type: .leftMouseUp, location: CGPoint(x: 700, y: 60))
        harness.tap.firePhysical(type: .mouseMoved, location: CGPoint(x: 600, y: 200))
        #expect(!harness.session.snapshot.paused)
        harness.tap.fire(TapEvent(
            type: .mouseMoved, location: CGPoint(x: 400, y: 400), userData: 0,
            sourceStateID: SKYFALL_HID_EVENT_SOURCE_STATE, keyCode: 0,
            timestampMs: LiveClock.nowMs() + RealSession.confirmMovementGraceMs
        ))
        try await harness.collector.waitUntil { events in
            events.contains { if case .livePaused(let info) = $0 { info != nil } else { false } }
        }
        #expect(harness.session.snapshot.paused)
    }

    @Test("A confirmation cancels itself after the timeout")
    func confirmationTimesOut() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.confirmationTimeoutMs = 80
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(!harness.postedAnything())
    }

    // MARK: Per-step verification

    @Test("A step whose only match moved is followed to its new place")
    func movedTargetIsFollowed() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        var moved = try fixtureTree().1
        let index = try #require(moved.firstIndex { $0.label == "Search" })
        moved[index].x += 50
        let center = moved[index].center
        harness.probe.setElements(moved)
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(harness.poster.events.contains("mouseDown \(Int(center.x)),\(Int(center.y))"))
    }

    @Test("A step whose target moved among look-alikes stops and asks")
    func ambiguousMovedTargetStops() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        var moved = try fixtureTree().1
        let index = try #require(moved.firstIndex { $0.label == "Search" })
        moved[index].x += 50
        var twin = moved[index]
        twin.y += 90
        moved.append(twin)
        harness.probe.setElements(moved)
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(!harness.postedAnything())
        #expect(harness.collector.all.lastProposedAction()?.question?.contains("moved") == true)
    }

    @Test("A step whose target changed label stops and asks")
    func changedLabelStops() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        var changed = try fixtureTree().1
        if let index = changed.firstIndex(where: { $0.label == "Search" }) {
            changed[index].label = "Find"
        }
        harness.probe.setElements(changed)
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(!harness.postedAnything())
        #expect(harness.collector.all.lastProposedAction()?.kind == .ask)
    }

    @Test("input_ack is recorded when the target app notifies")
    func inputAckRecorded() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        let records = harness.driver.completedTimelineRecords
        #expect(!records.isEmpty)
        let ack = records.last?.inputAckMs
        print("input_ack_ms: \(ack.map { String(format: "%.3f", $0) } ?? "nil")")
        #expect(ack != nil)
        #expect((ack ?? 999) < 400)
    }

    // MARK: Rate limit, undo, log, multi-step

    @Test("The 21st action in a request is refused")
    func twentyFirstActionRefused() async throws {
        let (url, elements) = try finderTree()
        let harness = LiveHarness(tree: url, elements: elements, appName: "Finder")
        harness.enableLive()
        harness.driver.liveAppOpener = { app in
            harness.front.set(pid: 5000, name: app.name)
            harness.probe.ack()
            return LiveOpenedApp(ok: true, pid: 5000, message: "opened")
        }
        harness.driver.followUpDecisionProvider = { _ in
            Decision(
                task: "again", stage: .rule, needsConfirmation: false,
                note: "continues: again",
                actions: [.press(KeyCombo(machine: "1")!)],
                continues: true
            )
        }
        harness.driver.submitRequest("open calculator and add 2 and 2")
        try await harness.collector.waitUntil(timeout: 20) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(
            harness.session.snapshot.statusText?.contains("20 actions") == true
                || harness.collector.all.contains { event in
                    if case let .statusText(text) = event { return text.contains("20 actions") }
                    return false
                }
        )
        let presses = harness.poster.events.filter { $0.hasPrefix("keyDown 1") }.count
        #expect(presses == 19)
    }

    @Test("A pause and Resume while the rest of a request is planned lose none of it")
    func resumeWhilePlanningTheRest() async throws {
        let (url, elements) = try finderTree()
        let harness = LiveHarness(tree: url, elements: elements, appName: "Finder")
        harness.enableLive()
        harness.driver.liveAppOpener = { app in
            harness.front.set(pid: 5000, name: app.name)
            harness.probe.ack()
            return LiveOpenedApp(ok: true, pid: 5000, message: "opened")
        }
        let plans = CounterBox()
        harness.driver.followUpDecisionProvider = { [unowned harness] _ in
            plans.increment()
            if plans.current == 1 {
                harness.driver.holdForTyping(true)
                harness.driver.holdForTyping(false)
                harness.driver.resumeLiveRequest()
                // Until the resumed run plans the rest as well.
                for _ in 0..<100 where plans.current < 2 {
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
            }
            return Decision(
                task: "again", stage: .rule, needsConfirmation: false,
                actions: [.press(KeyCombo(machine: "1")!)]
            )
        }
        harness.driver.submitRequest("open calculator and add 2 and 2")
        try await harness.collector.waitUntil(timeout: 20) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(plans.current == 2)
        #expect(harness.poster.events.filter { $0 == "keyDown 1" }.count == 1)
    }

    @Test("A plan from before a pause does not come back in the next pause")
    func secondPauseWhilePlanningTheRest() async throws {
        let (url, elements) = try finderTree()
        let harness = LiveHarness(tree: url, elements: elements, appName: "Finder")
        harness.enableLive()
        harness.driver.liveAppOpener = { app in
            harness.front.set(pid: 5000, name: app.name)
            harness.probe.ack()
            return LiveOpenedApp(ok: true, pid: 5000, message: "opened")
        }
        let plans = CounterBox(), pauses = pauseAfterTheFirstKey(harness), late = CounterBox()
        harness.driver.followUpDecisionProvider = { [unowned harness] _ in
            plans.increment()
            if plans.current == 1 {
                await self.resumeAndWait(harness, forPause: pauses)
                late.increment()
            }
            return Decision(
                task: "again", stage: .rule, needsConfirmation: false,
                actions: ["1", "2"].map { .press(KeyCombo(machine: $0)!) }
            )
        }
        harness.driver.submitRequest("open calculator and add 2 and 2")
        try await harness.collector.waitUntil(timeout: 10) { _ in late.current == 1 }
        // Time for the late plan to do harm.
        try await Task.sleep(nanoseconds: 100_000_000)
        harness.driver.resumeLiveRequest()
        try await harness.collector.waitUntil(timeout: 10) { $0.lastResponse() != nil }
        #expect(harness.poster.events.filter { $0.hasPrefix("keyDown") } == ["keyDown 1", "keyDown 2"])
    }

    /// The person takes over once, right after the first key.
    private func pauseAfterTheFirstKey(_ harness: LiveHarness) -> CounterBox {
        let pauses = CounterBox()
        harness.driver.liveEventPostedHook = { [unowned harness] action, _, _ in
            harness.probe.ack()
            guard case .press = action, pauses.current == 0 else { return }
            harness.driver.holdForTyping(true)
            harness.driver.holdForTyping(false)
            pauses.increment()
        }
        return pauses
    }

    /// A pause and Resume in the middle of planning; the plan is ready only
    /// after the resumed run was paused as well.
    private func resumeAndWait(_ harness: LiveHarness, forPause pauses: CounterBox) async {
        harness.driver.holdForTyping(true)
        harness.driver.holdForTyping(false)
        harness.driver.resumeLiveRequest()
        for _ in 0..<300 where pauses.current < 1 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    @Test("Undo after typing posts ⌘Z")
    func undoTyping() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("type hello")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(harness.session.snapshot.undoOffer?.kind == .typing)
        #expect(harness.session.undoLastAction())
        #expect(harness.poster.events.contains("keyDown cmd+z"))
        #expect(harness.session.snapshot.undoOffer == nil)
    }

    @Test("Undo after closing a tab posts ⌘⇧T")
    func undoCloseTab() async throws {
        let (url, elements) = try safariTree()
        let harness = LiveHarness(tree: url, elements: elements, appName: "Safari")
        harness.driver.frontAppOverride = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
        harness.enableLive()
        harness.driver.submitRequest("close tab")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(harness.session.snapshot.undoOffer?.kind == .reopenTab)
        #expect(harness.session.undoLastAction())
        #expect(harness.poster.events.contains("keyDown cmd+shift+t"))
    }

    @Test("Undo after moving to Trash posts Put Back")
    func undoPutBack() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("Click Move to Trash")
        try await harness.collector.waitUntil {
            $0.contains { if case .confirmRequest = $0 { true } else { false } }
        }
        harness.tap.firePhysical(type: .leftMouseDown)
        #expect(harness.session.confirmPendingRequest())
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.session.snapshot.undoOffer?.kind == .putBack)
        #expect(harness.session.undoLastAction())
        #expect(harness.poster.events.contains("keyDown cmd+z"))
    }

    @Test("A click with no undo path does not offer undo")
    func noUndoWhenImpossible() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.session.snapshot.undoOffer == nil)
    }

    @Test("Action log writes, reads and clears")
    func actionLogRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-log-test-\(UUID().uuidString)")
        let log = ActionLog(directory: dir)
        log.record(ActionLogEntry(
            request: "Search", action: "click \"Search\"",
            target: "Search", app: "Skyfall Fixture", result: "done"
        ))
        let rows = log.entries()
        #expect(rows.count == 1)
        #expect(rows[0].request == "Search")
        #expect(rows[0].target == "Search")
        #expect(rows[0].app == "Skyfall Fixture")
        #expect(rows[0].result == "done")
        log.clear()
        #expect(log.entries().isEmpty)
        #expect(log.logURL.path.contains("Application Support") || log.logURL.path.contains(dir.path))
    }

    @Test("The action log is kept in the Yondu folder")
    func actionLogFolder() {
        #expect(ActionLog().logURL.path.hasSuffix("/Library/Application Support/Yondu/action-log.jsonl"))
    }

    @Test("The history from the Skyfall folder moves along once, never over a newer one")
    func actionLogMovesAlong() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-log-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let older = ActionLog(directory: base.appendingPathComponent("Skyfall"))
        let log = ActionLog(directory: base.appendingPathComponent("Yondu"))
        func entry(_ request: String) -> ActionLogEntry {
            ActionLogEntry(request: request, action: "press 1", target: nil, app: nil, result: "done")
        }

        log.adoptOlderLog()
        #expect(log.entries().isEmpty)
        older.record(entry("First"))
        log.adoptOlderLog()
        log.record(entry("Second"))
        #expect(log.entries().map(\.request) == ["First", "Second"])
        #expect(older.entries().isEmpty)

        older.record(entry("Third"))
        log.adoptOlderLog()
        #expect(log.entries().map(\.request) == ["First", "Second"])
        #expect(older.entries().map(\.request) == ["Third"])
    }

    @Test("A log that cannot be opened for writing keeps what is in it")
    func actionLogKeepsItsEntries() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-log-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ActionLog(directory: dir)
        log.record(ActionLogEntry(request: "First", action: "press 1", target: nil, app: nil, result: "done"))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: log.logURL.path)
        log.record(ActionLogEntry(request: "Second", action: "press 2", target: nil, app: nil, result: "done"))
        #expect(log.entries().first?.request == "First")
    }

    @Test("Live action log records the request, action, target, app and result")
    func liveActionIsLogged() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        harness.driver.submitRequest("Search")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        let rows = harness.log.entries()
        #expect(rows.contains { $0.request == "Search" && $0.app == "Skyfall Fixture" && $0.result == "done" })
        #expect(rows.contains { $0.target == "Search" })
        #expect(rows.allSatisfy { $0.confirmed == nil })
    }

    @Test("Opening an app skips unnecessary screen verification")
    func openSkipsScreenVerification() async throws {
        let (url, elements) = try finderTree()
        let harness = LiveHarness(tree: url, elements: elements, appName: "Finder")
        harness.enableLive()
        harness.driver.liveAppOpener = { _ in
            LiveOpenedApp(ok: true, pid: 6002, message: "opened")
        }

        harness.driver.submitRequest("open calculator")
        try await harness.collector.waitUntil(timeout: 20) { $0.lastResponse() != nil }

        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(harness.probe.freshTreeCount == 0)
    }

    @Test("Open Calculator and add 2 and 2 runs end to end")
    func multiStepCalculator() async throws {
        let (finderURL, finderElements) = try finderTree()
        let calculator = try calculatorTree().1
        let harness = LiveHarness(tree: finderURL, elements: finderElements, appName: "Finder")
        harness.enableLive()
        harness.driver.liveAppOpener = { app in
            harness.front.set(pid: 6001, name: app.name)
            harness.probe.setElements(calculator)
            harness.driver.treeFileOverride = self.repoRoot
                .appendingPathComponent("bench/everyday/calculator_tree.txt")
            harness.probe.ack()
            return LiveOpenedApp(ok: true, pid: 6001, message: "opened")
        }
        harness.driver.submitRequest("open calculator and add 2 and 2")
        try await harness.collector.waitUntil(timeout: 20) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        let keys = harness.poster.events.filter { $0.hasPrefix("keyDown ") }.map {
            String($0.dropFirst("keyDown ".count))
        }
        #expect(keys.contains("2"))
        #expect(keys.contains("+"))
        #expect(keys.contains("="))
        // Every step is announced as it is done, not only the first one.
        let performed = harness.collector.all.compactMap { event -> ActionKind? in
            if case .performing(let action) = event { action.kind } else { nil }
        }
        #expect(performed.first == .open)
        #expect(performed.filter { $0 == .key }.count == keys.count)
    }

    @Test("The person can go to another app: the plan goes on in its own")
    func personGoesElsewhere() async throws {
        let (finderURL, finderElements) = try finderTree()
        let calculator = try calculatorTree().1
        let harness = LiveHarness(tree: finderURL, elements: finderElements, appName: "Finder")
        harness.enableLive()
        harness.driver.liveAppOpener = { app in
            harness.front.set(pid: 6001, name: app.name)
            harness.probe.setElements(calculator)
            harness.probe.ack()
            return LiveOpenedApp(ok: true, pid: 6001, message: "opened")
        }
        harness.driver.liveEventPostedHook = { _, index, _ in
            if index == 1 {
                harness.tap.firePhysical(type: .leftMouseDown)
                harness.front.set(pid: 77, name: "Mail")
            }
            harness.probe.ack()
        }
        harness.driver.submitRequest("open calculator and add 2 and 2")
        try await harness.collector.waitUntil(timeout: 20) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(harness.poster.events.contains("keyDown ="))
        #expect(Set(harness.poster.pids) == [6001])
    }

    @Test("A screen-dependent request keeps going after the first live step")
    func screenFollowUpRunsNextStep() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 6, p: 0.97)
        model.shuffledResult = ModelDecision(index: 6, p: 0.97)
        let harness = try makeFixtureHarness(model: model)
        harness.enableLive()
        let receipt2 = try fixtureTree().1.first { $0.label == "Receipt 2" }!
        harness.driver.liveEventPostedHook = { action, _, count in
            harness.probe.ack()
            if count == 1, case .click(let element, _, _) = action, element.label == "Receipt 1" {
                var next = try! self.fixtureTree().1
                next.append(Element(
                    id: "e-copied", role: "AXStaticText", label: "Copied Receipt 1",
                    x: 40, y: 260, width: 160, height: 20, enabled: true
                ))
                harness.probe.setElements(next)
            }
        }
        harness.driver.screenFollowUpProvider = { _, history in
            if history.count == 1 {
                return .act(Decision(
                    task: "copy receipts", stage: .model, needsConfirmation: false,
                    actions: [.click(
                        element: receipt2,
                        x: receipt2.x + receipt2.width / 2,
                        y: receipt2.y + receipt2.height / 2
                    )]
                ))
            }
            return .complete
        }
        harness.driver.submitRequest("Copy the newest receipts into a folder")
        try await harness.collector.waitUntil(timeout: 15) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        let clicks = harness.poster.events.filter { $0.hasPrefix("mouseDown") }
        #expect(clicks.count == 2)
    }

    @Test("What was planned before a pause and Resume does not end the resumed request")
    func resumeWhilePlanningFromTheScreen() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 6, p: 0.97)
        model.shuffledResult = ModelDecision(index: 6, p: 0.97)
        let harness = try makeFixtureHarness(model: model)
        harness.enableLive()
        let plans = CounterBox()
        harness.driver.screenFollowUpProvider = { [unowned harness] _, _ in
            plans.increment()
            guard plans.current == 1 else {
                // Time for the first answer to do harm.
                try? await Task.sleep(nanoseconds: 200_000_000)
                return .complete
            }
            harness.driver.holdForTyping(true)
            harness.driver.holdForTyping(false)
            harness.driver.resumeLiveRequest()
            for _ in 0..<100 where plans.current < 2 {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return .blocked("The screen before the pause.")
        }
        harness.driver.submitRequest("Copy the newest receipts into a folder")
        try await harness.collector.waitUntil(timeout: 15) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(plans.current == 2)
    }

    @Test("What was planned before a pause does not end the request in the next pause")
    func secondPauseWhilePlanningFromTheScreen() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 6, p: 0.97)
        model.shuffledResult = ModelDecision(index: 6, p: 0.97)
        let harness = try makeFixtureHarness(model: model)
        harness.enableLive()
        let plans = CounterBox(), pauses = pauseAfterTheFirstKey(harness), late = CounterBox()
        harness.driver.screenFollowUpProvider = { [unowned harness] _, _ in
            plans.increment()
            switch plans.current {
            case 1:
                await self.resumeAndWait(harness, forPause: pauses)
                late.increment()
                return .blocked("The screen before the pause.")
            case 2:
                return .act(Decision(
                    task: "x", stage: .model, needsConfirmation: false,
                    actions: ["1", "2"].map { .press(KeyCombo(machine: $0)!) }
                ))
            default:
                return .complete
            }
        }
        harness.driver.submitRequest("Copy the newest receipts into a folder")
        try await harness.collector.waitUntil(timeout: 10) { _ in late.current == 1 }
        try await Task.sleep(nanoseconds: 100_000_000)
        harness.driver.resumeLiveRequest()
        try await harness.collector.waitUntil(timeout: 10) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(harness.poster.events.filter { $0.hasPrefix("keyDown") } == ["keyDown 1", "keyDown 2"])
    }

    @Test("A request for one click is done after it, without another look at the screen")
    func oneClickDoesNotFollowUp() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 6, p: 0.97)
        model.shuffledResult = ModelDecision(index: 6, p: 0.97)
        let harness = try makeFixtureHarness(model: model)
        harness.enableLive()
        let followUps = CounterBox()
        harness.driver.screenFollowUpProvider = { _, _ in
            followUps.increment()
            return .blocked("I can't tell what comes next")
        }
        harness.driver.submitRequest("Receipt fişine tıkla")
        try await harness.collector.waitUntil(timeout: 15) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(followUps.current == 0)
        #expect(harness.poster.events.filter { $0.hasPrefix("mouseDown") }.count == 1)
    }

    @Test("A complete instant command still stops after its plan")
    func instantCommandDoesNotFollowUp() async throws {
        let harness = try makeFixtureHarness()
        harness.enableLive()
        let followUps = CounterBox()
        harness.driver.screenFollowUpProvider = { _, _ in
            followUps.increment()
            return .act(Decision(
                task: "scroll down", stage: .model, needsConfirmation: false,
                actions: [.scroll(direction: .down, amount: 1, at: nil)]
            ))
        }
        harness.driver.submitRequest("scroll down")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(followUps.current == 0)
        #expect(harness.poster.events.filter { $0.hasPrefix("scroll") }.count == 1)
    }

    @Test("Only showing proposes just the first step of a longer request")
    func showOnlyDoesNotFollowUp() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 6, p: 0.97)
        model.shuffledResult = ModelDecision(index: 6, p: 0.97)
        let harness = try makeFixtureHarness(model: model)
        let followUps = CounterBox()
        harness.driver.screenFollowUpProvider = { _, _ in
            followUps.increment()
            return .act(Decision(
                task: "copy receipts", stage: .model, needsConfirmation: false,
                actions: [.decline(reason: "done")]
            ))
        }
        harness.session.setActingPolicy(.showOnly)
        harness.driver.submitRequest("Copy the newest receipts into a folder")
        try await harness.collector.waitUntil { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(!harness.postedAnything())
        #expect(followUps.current == 0)
        #expect(harness.collector.all.lastProposedAction()?.label == "Receipt 1")
    }

    @Test("A follow-up ask stops the live loop")
    func screenFollowUpAskStops() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 6, p: 0.97)
        model.shuffledResult = ModelDecision(index: 6, p: 0.97)
        let harness = try makeFixtureHarness(model: model)
        harness.enableLive()
        harness.driver.screenFollowUpProvider = { _, _ in
            .act(Decision(
                task: "copy receipts", stage: .model, needsConfirmation: false,
                actions: [.ask(question: "Which folder should I use?")]
            ))
        }
        harness.driver.submitRequest("Copy the newest receipts into a folder")
        try await harness.collector.waitUntil(timeout: 15) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(harness.poster.events.filter { $0.hasPrefix("mouseDown") }.count == 1)
        #expect(harness.collector.all.lastProposedAction()?.kind == .ask)
        #expect(harness.collector.all.lastProposedAction()?.question == "Which folder should I use?")
    }

    @Test("A repeated follow-up action stops the loop without claiming success")
    func screenFollowUpRepeatStops() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 6, p: 0.97)
        model.shuffledResult = ModelDecision(index: 6, p: 0.97)
        let harness = try makeFixtureHarness(model: model)
        harness.enableLive()
        let receipt1 = try fixtureTree().1.first { $0.label == "Receipt 1" }!
        harness.driver.screenFollowUpProvider = { _, _ in
            .act(Decision(
                task: "copy receipts", stage: .model, needsConfirmation: false,
                actions: [.click(
                    element: receipt1,
                    x: receipt1.x + receipt1.width / 2,
                    y: receipt1.y + receipt1.height / 2
                )]
            ))
        }
        harness.driver.submitRequest("Copy the newest receipts into a folder")
        try await harness.collector.waitUntil(timeout: 15) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(!harness.collector.all.contains { if case .statusText(let text) = $0 { return text.hasPrefix("Done") }; return false })
        #expect(harness.poster.events.filter { $0.hasPrefix("mouseDown") }.count == 1)
    }

    @Test("Open Safari and Mail runs end to end")
    func multiStepSafariAndMail() async throws {
        let (url, elements) = try finderTree()
        let harness = LiveHarness(tree: url, elements: elements, appName: "Finder")
        harness.enableLive()
        let opened = FrontAppBox(pid: 0, name: "")
        harness.driver.liveAppOpener = { app in
            let next = opened.current.pid + 1
            let names = opened.current.name.isEmpty ? app.name : opened.current.name + "," + app.name
            opened.set(pid: next, name: names)
            harness.front.set(pid: 7000 + next, name: app.name)
            harness.probe.ack()
            return LiveOpenedApp(ok: true, pid: 7000 + next, message: "opened")
        }
        harness.driver.submitRequest("open safari and mail")
        try await harness.collector.waitUntil(timeout: 20) { $0.lastResponse() != nil }
        #expect(harness.collector.all.lastResponse() == .completed)
        #expect(opened.current.name == "Safari,Mail")
    }

    @Test("Hardware confirmation gate rejects tagged and non-HID events")
    func confirmationGate() {
        let hardware = TapEvent(type: .leftMouseDown)
        #expect(LiveConfirmationGate.isHardwareConfirmEvent(hardware))
        let tagged = TapEvent(
            type: .leftMouseDown, userData: SKYFALL_EVENT_TAG,
            sourceStateID: SKYFALL_HID_EVENT_SOURCE_STATE
        )
        #expect(!LiveConfirmationGate.isHardwareConfirmEvent(tagged))
        let synthetic = TapEvent(type: .leftMouseDown, userData: 0, sourceStateID: 0)
        #expect(!LiveConfirmationGate.isHardwareConfirmEvent(synthetic))
        // A program can claim the hardware state, but not hide that it sent it.
        let forged = TapEvent(type: .leftMouseDown, senderPid: 4242)
        #expect(!LiveConfirmationGate.isHardwareConfirmEvent(forged))
        // It still counts as someone taking over.
        #expect(forged.isPhysicalTakeoverInput)
        let escape = TapEvent(type: .keyDown, keyCode: 53)
        #expect(!LiveConfirmationGate.isHardwareConfirmEvent(escape))
    }
}

@Suite struct LiveFixtureAppTests {
    @Test("Real CGEvents run only when SKYFALL_LIVE_TESTS=1 and the fixture is frontmost")
    func gatedLiveFixtureClick() async throws {
        guard ProcessInfo.processInfo.environment["SKYFALL_LIVE_TESTS"] == "1" else {
            return
        }
        let fixture = SkyfallCore.repoRoot()
            .appendingPathComponent("swift/.build/debug/SkyfallFixtureApp")
        guard FileManager.default.isExecutableFile(atPath: fixture.path) else {
            Issue.record("SkyfallFixtureApp is not built")
            return
        }
        let process = Process()
        process.executableURL = fixture
        try process.run()
        defer { process.terminate() }

        let deadline = Date().addingTimeInterval(5)
        var frontName: String?
        while Date() < deadline {
            frontName = NSWorkspace.shared.frontmostApplication?.localizedName
            if frontName == "SkyfallFixtureApp" || frontName == "Skyfall Fixture" { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard frontName == "SkyfallFixtureApp" || frontName == "Skyfall Fixture" else {
            Issue.record("fixture app is not frontmost")
            process.terminate()
            return
        }

        let tap = CGEventTapMonitor()
        let sawPhysical = FrontAppBox(pid: 0, name: "ok")
        let started = tap.start { event in
            if event.isPhysical { sawPhysical.set(pid: 1, name: "physical") }
        }
        #expect(started)
        defer { tap.stop() }

        if sawPhysical.current.pid == 1 {
            tap.stop()
            process.terminate()
            Issue.record("aborted: untagged physical input")
            return
        }

        let poster = CGEventPoster()
        poster.mouseMove(to: CGPoint(x: 80, y: 80))
        #expect(sawPhysical.current.pid == 0)
    }
}
