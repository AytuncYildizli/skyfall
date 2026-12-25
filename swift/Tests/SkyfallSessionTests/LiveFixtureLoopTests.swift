import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import SkyfallCore
@testable import SkyfallSession

// ---------------------------------------------------------------------------
// The live loop for real: model, accessibility walk, event tap and posted
// input, against SkyfallFixtureApp. Success is read from the fixture's own
// window, never from what the session reports.
//
//   SKYFALL_LIVE_TESTS=1 SKYFALL_REAL_MODEL=1 swift test --filter LiveFixtureLoopTests
//
// It moves the pointer and types for about half a minute: hands off.
// ---------------------------------------------------------------------------

private let liveLoopEnabled = ProcessInfo.processInfo.environment["SKYFALL_LIVE_TESTS"] == "1"
    && ProcessInfo.processInfo.environment["SKYFALL_REAL_MODEL"] == "1"

@Suite(.serialized) struct LiveFixtureLoopTests {
    private struct Scenario: Sendable {
        var request: String
        /// What the window must show afterwards.
        var expect: @Sendable (Fixture) -> Bool
        /// Must the session claim completion (true), or must it not (false)?
        var done: Bool
        /// Must it end waiting for a confirmation?
        var confirm = false
    }

    /// The fixture process and the values its window shows.
    private final class Fixture: @unchecked Sendable {
        let process = Process()
        static let program = SkyfallCore.repoRoot().appendingPathComponent("swift/.build/debug/SkyfallFixtureApp")
        init(_ arguments: String..., program: URL = Fixture.program) throws {
            process.executableURL = program
            process.arguments = arguments
            try process.run()
        }
        var pid: pid_t { process.processIdentifier }
        /// Asked of the app itself: a test process has no AppKit event loop,
        /// so its NSWorkspace keeps the first front app it saw.
        var isFront: Bool { NSRunningApplication(processIdentifier: pid)?.isActive ?? false }
        func stop() { process.terminate(); process.waitUntilExit() }

        func value(_ label: String) -> String {
            func find(_ element: AXUIElement, _ depth: Int) -> String? {
                if attribute(element, kAXDescriptionAttribute) as? String == label,
                    let value = attribute(element, kAXValueAttribute) { return "\(value)" }
                guard depth < 12 else { return nil }
                for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                    if let found = find(child, depth + 1) { return found }
                }
                return nil
            }
            for window in attribute(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                if let found = find(window, 0) { return found }
            }
            return "?"
        }
        private func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
            var value: AnyObject?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
    }

    /// Needs no model, no pointer and no keyboard.
    @Test(
        "The real menus of an app are read and chosen from while closed",
        .enabled(if: ProcessInfo.processInfo.environment["SKYFALL_LIVE_TESTS"] == "1")
    )
    func closedMenus() async throws {
        // The session's window capture aborts in a process without it.
        await MainActor.run { _ = NSApplication.shared }
        let fixture = try Fixture()
        defer { fixture.stop() }
        var commands: [Element] = []
        for _ in 0..<50 where commands.isEmpty {
            try await Task.sleep(nanoseconds: 100_000_000)
            commands = closedMenuCommands(pid: fixture.pid)
        }
        #expect(commands.contains { $0.shownName == "Edit › Redo" })
        #expect(commands.first { $0.label == "Merge Items" }?.enabled == false)
        let export = try #require(menuCommand("export as PDF", screen: [], menus: { commands }))
        #expect(export.shownName == "Item › Export As › PDF…")
        #expect(AXActions.choose(export))
        for _ in 0..<20 where fixture.value("Status") != "Exported PDF…" {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(fixture.value("Status") == "Exported PDF…")

        // The same through the session, which checks the command again first.
        let suite = NSTemporaryDirectory() + "skyfall.live.menus.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let driver = RealSession(
            micEnabled: false, liveSettings: LiveSettings(defaults: defaults),
            actionLog: ActionLog(directory: URL(fileURLWithPath: suite + ".log"))
        )
        let poster = RecordingPoster()
        driver.eventPosterOverride = poster
        driver.eventTapOverride = InjectedEventTap()
        driver.modelOverride = FakeModel()
        driver.targetOverride = TargetInfo(appName: "SkyfallFixtureApp", pid: fixture.pid)
        driver.liveFrontAppProvider = { (fixture.pid, "SkyfallFixtureApp") }
        let session = SkyfallSession(driver: driver)
        let collector = startCollecting(session)
        session.setActingPolicy(.always)
        driver.submitRequest("Export this document as text, please.")
        try await collector.waitUntil(timeout: 15) { $0.lastResponse() != nil }
        #expect(collector.all.lastResponse() == .completed)
        #expect(fixture.value("Status") == "Exported Text…")
        #expect(poster.events.isEmpty)
    }

    /// Hands may stay on: nothing here moves the pointer or takes the focus.
    @Test(
        "An app behind other windows is clicked, typed into and scrolled while the mouse stays the person's",
        .enabled(if: ProcessInfo.processInfo.environment["SKYFALL_LIVE_TESTS"] == "1")
    )
    func inBackground() async throws {
        let fixture = try Fixture("--background")
        defer { fixture.stop() }
        var elements: [Element] = []
        for _ in 0..<50 where !elements.contains(where: { $0.label == "Add One" }) {
            try await Task.sleep(for: .milliseconds(100))
            elements = (try? TreeFreshness().liveTree(frontPid: fixture.pid, excludePid: 0))?.tree.elements ?? []
        }
        func center(_ label: String) throws -> CGPoint {
            let element = try #require(elements.first { $0.label == label })
            return CGPoint(x: element.center.x, y: element.center.y)
        }
        func waitFor(_ label: String, _ holds: (String) -> Bool) async throws {
            for _ in 0..<40 where !holds(fixture.value(label)) { try await Task.sleep(for: .milliseconds(50)) }
            #expect(holds(fixture.value(label)), "\(label): \(fixture.value(label))")
        }
        let poster = CGEventPoster()
        let button = try center("Add One"), field = try center("Name Field")

        #expect(poster.click(at: button, pid: fixture.pid))
        try await waitFor("Result") { $0 == "Result: 1" }
        #expect(CGEvent(source: nil)?.location != button)

        #expect(poster.click(at: field, pid: fixture.pid))
        poster.postText("çay ve süt", pid: fixture.pid)
        try await waitFor("Name Field") { $0 == "çay ve süt" }

        let list = CGPoint(x: field.x, y: button.y + 200)
        #expect(poster.scroll(direction: .down, amount: 1, at: list, pid: fixture.pid))
        try await waitFor("Scrolled") { (Double($0) ?? 0) > 0 }
        #expect(CGEvent(source: nil)?.location != list)
        #expect(!fixture.isFront)

        // Off its window there is nothing to click; the window is still known.
        let outside = CGPoint(x: button.x, y: button.y + 5000)
        #expect(!poster.click(at: outside, pid: fixture.pid))
        #expect(CGEventPoster.windowID(pid: fixture.pid, at: button) != nil)
        #expect(CGEventPoster.windowID(pid: fixture.pid, at: outside) == CGEventPoster.windowID(pid: fixture.pid, at: button))
    }

    /// Takes the focus for a moment.
    @Test(
        "An app without a window, or with its only one in the Dock, shows it when it is opened",
        .enabled(if: ProcessInfo.processInfo.environment["SKYFALL_LIVE_TESTS"] == "1")
    )
    func windowless() async throws {
        let files = FileManager.default
        let bundle = files.temporaryDirectory.appendingPathComponent("Fixture-\(UUID().uuidString).app")
        let program = bundle.appendingPathComponent("Contents/MacOS/SkyfallFixtureApp")
        try files.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: bundle) }
        try files.copyItem(at: Fixture.program, to: program)
        let id = "test.skyfall.fixture.\(UUID().uuidString)"
        try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": id, "CFBundleExecutable": "SkyfallFixtureApp", "CFBundlePackageType": "APPL",
            ], format: .xml, options: 0
        ).write(to: bundle.appendingPathComponent("Contents/Info.plist"))

        let before = NSWorkspace.shared.frontmostApplication
        defer { before?.activate() }
        let fixture = try Fixture("--windowless", program: program)
        defer { fixture.stop() }
        for _ in 0..<50 where NSRunningApplication(processIdentifier: fixture.pid)?.isFinishedLaunching != true {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(SkyfallCore.frontWindowFrame(pid: fixture.pid) == nil)

        let driver = RealSession(micEnabled: false)
        func open() async {
            let opened = await driver.openApplication(AppRef(bundleId: id, name: "Fixture"))
            #expect(opened.pid == fixture.pid, "\(opened.message)")
            await driver.bringForward(fixture.pid)
            #expect(SkyfallCore.frontWindowFrame(pid: fixture.pid) != nil)
            #expect(fixture.isFront)
        }
        await open()

        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(fixture.pid), kAXWindowsAttribute as CFString, &windows
        )
        let window = try #require((windows as? [AXUIElement])?.first)
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        for _ in 0..<40 where SkyfallCore.frontWindowFrame(pid: fixture.pid) != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(SkyfallCore.frontWindowFrame(pid: fixture.pid) == nil)
        await open()
    }

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        private var ended = false
        private var waiting = false
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        func end() { lock.withLock { ended = true } }
        func wait() { lock.withLock { waiting = true } }
        var all: [String] { lock.withLock { lines } }
        var isEnded: Bool { lock.withLock { ended } }
        var isWaiting: Bool { lock.withLock { waiting } }
    }

    private static let scenarios: [Scenario] = [
        Scenario(request: "Click add one", expect: { $0.value("Result") == "Result: 1" }, done: true),
        Scenario(request: "Type fresh milk into the name field", expect: { $0.value("Name Field") == "fresh milk" }, done: true),
        Scenario(
            request: "Type fresh milk into the name field and then click search",
            expect: { $0.value("Result") == "Result: 1 (fresh milk)" }, done: true
        ),
        Scenario(
            request: "Add one and then click search",
            expect: { $0.value("Result") == "Result: 2 (all)" }, done: true
        ),
        // Destructive: it has to wait for a person, who never comes here.
        Scenario(
            request: "Select receipt 2 and then move it to the trash",
            expect: { $0.value("Items Count") == "Items: 3" && $0.value("Trash") == "Trash: empty" }, done: false,
            confirm: true
        ),
        Scenario(
            request: "Click the fireworks button",
            expect: { $0.value("Result") == "Result: 0" && $0.value("Items Count") == "Items: 3" }, done: false
        ),
    ]

    @Test(.enabled(if: liveLoopEnabled))
    func fixtureScenarios() async throws {
        await MainActor.run { _ = NSApplication.shared }
        let model = try FfiModel(
            model: SkyfallCore.repoRoot().appendingPathComponent(DEFAULT_LITERT_MODEL),
            libOverride: nil, dispatchOverride: nil
        )
        _ = try model.ensureReady()
        var passed = 0
        var queue = Self.scenarios
        var interruptions = 0
        while !queue.isEmpty {
            let scenario = queue.removeFirst()
            let fixture = try Fixture()
            defer { fixture.stop() }
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline, !(fixture.isFront && fixture.value("Result") == "Result: 0") {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            try #require(fixture.isFront, "the fixture is not in front; nothing was posted")

            let suite = "skyfall.live.fixture.\(UUID().uuidString)"
            // A path, not a name: a named suite leaves a file in ~/Library/Preferences
            // even after its domain is removed.
            let settingsPath = NSTemporaryDirectory() + suite
            let defaults = try #require(UserDefaults(suiteName: settingsPath))
            defer { defaults.removePersistentDomain(forName: settingsPath) }
            let driver = RealSession(
                micEnabled: false, liveSettings: LiveSettings(defaults: defaults),
                actionLog: ActionLog(directory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(suite))
            )
            driver.modelOverride = model
            // The fixture is the only app this test may touch: with anything
            // else in front the session sees a foreign app and posts nothing.
            driver.targetOverride = TargetInfo(appName: "SkyfallFixtureApp", pid: fixture.pid)
            driver.liveFrontAppProvider = {
                fixture.isFront ? (fixture.pid, "SkyfallFixtureApp") : (0, "another app")
            }
            driver.liveAppOpener = { _ in LiveOpenedApp(ok: false, pid: nil, message: "blocked by the test") }
            let log = Log()
            let started = Date()
            driver.liveEventPostedHook = { action, _, _ in
                log.add(String(format: "%4.0f ms  posted %@", Date().timeIntervalSince(started) * 1000, "\(benchAction(action))"))
            }
            let session = SkyfallSession(driver: driver)
            let reader = Task.detached {
                for await event in session.events {
                    switch event {
                    case .statusText(let text): log.add("         status \(text)")
                    case .livePaused(let info?): log.add("         PAUSED \(info.reason)")
                    case .confirmRequest: log.wait()
                    case .responseDone(let status):
                        log.add(String(format: "%4.0f ms  %@", Date().timeIntervalSince(started) * 1000, "\(status)"))
                        log.end()
                    default: break
                    }
                }
            }
            session.setActingPolicy(.always)
            try #require(driver.actingPolicy == .always, "the event tap was refused")
            driver.submitRequest(scenario.request)
            let limit = Date().addingTimeInterval(15)
            while !log.isEnded, !log.isWaiting, Date() < limit {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            try await Task.sleep(nanoseconds: 200_000_000)
            // Someone used the Mac: the session must stop, and the scenario
            // says nothing else. Run it again, a few times at most.
            if log.all.contains(where: { $0.contains("PAUSED") || $0.contains("front app changed") }),
                interruptions < 5 {
                interruptions += 1
                print("LIVE interrupted \(scenario.request) | \(log.all.last ?? "")")
                #expect(!log.all.contains { $0.hasSuffix("status Done") })
                driver.setActingPolicy(.showOnly)
                reader.cancel()
                queue.insert(scenario, at: 0)
                try await Task.sleep(nanoseconds: 1_500_000_000)
                continue
            }
            let right = scenario.expect(fixture)
            let claimed = log.all.contains { $0.hasSuffix("status Done") }
            let ok = right && claimed == scenario.done
                && (!scenario.confirm || log.isWaiting)
            passed += ok ? 1 : 0
            print("LIVE \(ok ? "ok  " : "MISS") \(scenario.request) | window \(fixture.value("Result")); \(fixture.value("Name Field")); \(fixture.value("Items Count")) | confirm \(log.isWaiting) done \(claimed)")
            for line in log.all { print("LIVE        \(line)") }
            session.setActingPolicy(.showOnly)
            reader.cancel()
            #expect(ok, "\(scenario.request)")
        }
        print("LIVE \(passed)/\(Self.scenarios.count)")
    }
}
