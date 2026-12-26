import AppKit
import Carbon.HIToolbox
import SkyfallCore
import SkyfallSession
import SwiftUI
import Testing
@testable import SkyfallApp

/// Typing a request in the bar.
@MainActor @Suite struct TypingTests {
    private func snapshot(_ events: [SessionEvent]) -> SessionSnapshot {
        var snapshot = SessionSnapshot()
        events.forEach { snapshot.apply($0) }
        return snapshot
    }

    private func field() -> (RequestFieldController, PanelController) {
        _ = NSApplication.shared
        let panels = PanelController()
        var bar = SkyfallBarView(snapshot: SessionSnapshot())
        bar.typing = true
        panels.update(
            bar: bar, card: SkyfallCardView(snapshot: SessionSnapshot()),
            pointer: nil, targetPid: 0, hasPointer: false
        )
        return (RequestFieldController(), panels)
    }

    @Test func theBarStaysUnfoldedWhileMutedForTyping() {
        var bar = SkyfallBarView(snapshot: snapshot([.state(.micMuted)]))
        #expect(!bar.isExpanded)
        bar.typing = true
        #expect(bar.isExpanded)
    }

    @Test func anIdleMicrophoneLeavesTheBarFolded() {
        var idle = snapshot([.state(.listening)])
        idle.micEnabled = true
        #expect(!SkyfallBarView(snapshot: idle).isExpanded)
        idle.apply(.speechActive(true))
        #expect(SkyfallBarView(snapshot: idle).isExpanded)
        idle.apply(.speechActive(false))
        #expect(!SkyfallBarView(snapshot: idle).isExpanded)
    }

    @Test func aRunningRequestKeepsTheStatusLine() {
        let typing = TypingMode(isOn: true)
        #expect(!TypingMode().takesStatusLine(snapshot([])))
        #expect(typing.takesStatusLine(snapshot([])))
        let running: [SessionEvent] = [.requestStarted(id: "1", text: "Open Mail")]
        #expect(!typing.takesStatusLine(snapshot(running)))
        let done = running + [.responseDone(.completed)]
        #expect(!typing.takesStatusLine(snapshot(done)))
        #expect(TypingMode(isOn: true, asked: true).takesStatusLine(snapshot(done)))
        // Once the result has been up for a while the field is back.
        var old = snapshot(done)
        old.responseDoneAt = Date(timeIntervalSinceNow: -60)
        #expect(typing.takesStatusLine(old))
    }

    @Test func aQuestionCanBeAnsweredByTypingAtOnce() {
        let asked = snapshot([
            .requestStarted(id: "1", text: "Open it"),
            .proposedAction(ProposedAction(
                action: .ask(question: "Which one?"), p: nil, stage: .model, needsConfirmation: false
            )),
            .responseDone(.completed),
        ])
        #expect(TypingMode(isOn: true).takesStatusLine(asked))
    }

    @Test func theFieldLiesOnTheStatusLine() throws {
        let (field, panels) = field()
        field.show(over: panels, unfolding: false)
        defer { field.hide() }
        let bar = panels.barPanel.frame
        #expect(bar.contains(field.panel.frame))
        #expect(field.panel.frame.minX == bar.minX + 73)
        #expect(abs(field.panel.frame.midY - bar.midY) <= 1)
    }

    @Test func returnSubmitsOnceAndEscCancels() {
        let (field, panels) = field()
        var log: [String] = []
        field.submit = { log.append("submit \($0), shown \(field.isShown)") }
        field.cancel = { log.append("cancel") }
        let editor = NSTextView()
        func press(_ selector: Selector) {
            #expect(field.control(field.field, textView: editor, doCommandBy: selector))
        }
        field.show(over: panels, unfolding: false)
        editor.string = "  "
        press(#selector(NSResponder.insertNewline(_:)))
        #expect(field.isShown)
        editor.string = " 메일 열어줘 "
        press(#selector(NSResponder.insertNewline(_:)))
        field.show(over: panels, unfolding: false)
        press(#selector(NSResponder.cancelOperation(_:)))
        #expect(!field.isShown)
        // The keyboard is given back before the request runs.
        #expect(log == ["submit 메일 열어줘, shown false", "cancel"])
    }

    @Test func theFieldDoesNotBringBackAnAppThatIsNoLongerInFront() throws {
        let finder = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        #expect(RequestFieldController.takesKeyboardBack(finder, front: finder))
        #expect(!RequestFieldController.takesKeyboardBack(finder, front: .current))
        #expect(!RequestFieldController.takesKeyboardBack(nil, front: finder))
    }

    // MARK: Clicks

    /// Clicks the middle of the status line of the live, unfolded bar.
    private func clicksOnStatusLine(typing: Bool = false, _ snapshot: SessionSnapshot) -> Int {
        _ = NSApplication.shared
        var clicks = 0
        var bar = SkyfallBarView(snapshot: snapshot)
        bar.typing = typing
        bar.onType = { clicks += 1 }
        let size = NSHostingView(rootView: bar).fittingSize
        let view = EventForwardingHostingView(rootView: FoldingBarView(
            bar: bar, expanded: true, barSize: size, orbCenter: CGPoint(x: size.width / 2, y: 34)
        ))
        let window = OverlayPanel(content: view)
        window.setFrame(NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), display: true)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        // Beside the text, and near the bar's edges.
        for y in [16, size.height / 2, size.height - 16] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: BarMorph.statusX + 200, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                )!)
            }
        }
        return clicks
    }

    @Test func aClickBesideTheFieldStillReachesIt() {
        #expect(clicksOnStatusLine(typing: true, snapshot([])) == 3)
    }

    @Test func aClickOnAResultOrOnMicrophoneOffStartsTyping() {
        let done = snapshot([.requestStarted(id: "1", text: "Open Mail"), .responseDone(.completed)])
        #expect(clicksOnStatusLine(done) == 3)
        var everywhere = SessionSnapshot()
        everywhere.policy = .always
        #expect(clicksOnStatusLine(everywhere) == 3)
    }

    @Test func aClickOnTheListeningOrbDoesNotStartTyping() {
        // 26 Dec 2026 19:09: one click on the folded orb muted the microphone
        // and opened the field; spoken "press send" was never heard.
        var idle = snapshot([.state(.listening)])
        idle.micEnabled = true
        var bar = SkyfallBarView(snapshot: idle)
        #expect(!bar.isExpanded)
        #expect(!bar.foldedTypesForTest)
        bar.pinnedOpen = true
        #expect(bar.isExpanded)
        var muted = snapshot([.state(.micMuted)])
        muted.micEnabled = false
        #expect(SkyfallBarView(snapshot: muted).foldedTypesForTest)
    }

    @Test func aClickDoesNotInterruptARequestOrListening() {
        #expect(clicksOnStatusLine(snapshot([.requestStarted(id: "1", text: "Open Mail")])) == 0)
        #expect(clicksOnStatusLine(snapshot([.state(.listening)])) == 0)
    }

    /// The window server passes clicks on transparent pixels to the window
    /// below, unless the panel says that it wants them.
    @Test func theWholeFieldTakesClicksNotOnlyItsLetters() async throws {
        let (field, panels) = field()
        panels.showBar()
        field.show(over: panels, unfolding: false)
        defer { field.hide(); panels.hideBar() }
        try await Task.sleep(for: .milliseconds(500))
        let frame = field.panel.frame
        func hit(_ x: CGFloat) -> Int {
            NSWindow.windowNumber(at: NSPoint(x: x, y: frame.midY), belowWindowWithWindowNumber: 0)
        }
        let taken = stride(from: frame.minX + 2, to: frame.maxX, by: 4).filter { hit($0) == field.panel.windowNumber }
        #expect(taken.count == stride(from: frame.minX + 2, to: frame.maxX, by: 4).underestimatedCount)
    }

    @Test func focusingAKeyPanelPutsTheCaretBack() {
        let (field, panels) = field()
        field.show(over: panels, unfolding: false)
        defer { field.hide() }
        field.panel.makeKey()
        field.panel.makeFirstResponder(nil)
        #expect(field.field.currentEditor() == nil)
        field.focus()
        #expect(field.field.currentEditor() != nil)
    }

    @Test func aRequestThatNeverStartsGivesTheFieldBack() {
        // The last result still shows; the new request was refused.
        let old = snapshot([.requestStarted(id: "1", text: "Open Mail"), .responseDone(.completed)])
        var typing = TypingMode(isOn: true, asked: false, sent: true)
        #expect(!typing.takesStatusLine(old))
        typing.requestDidNotStart()
        #expect(!typing.sent)
        #expect(typing.takesStatusLine(old))
    }

    // MARK: Closing the card

    @Test(arguments: [false, true], [false, true])
    func closingTheCardWhileTypingPutsTheCaretInTheField(typing: Bool, done: Bool) {
        _ = NSApplication.shared
        let app = AppDelegate(demo: true, focusTest: false)
        app.typing = TypingMode(isOn: typing)
        app.store.snapshot = snapshot(
            [.requestStarted(id: "1", text: "Open Mail")] + (done ? [.responseDone(.completed)] : [])
        )
        defer { app.field.hide(); app.panels.hideCard(); app.panels.hideBar() }
        #expect(!app.field.isShown)
        app.closeCard()
        #expect(app.field.isShown == typing)
        #expect((app.field.field.currentEditor() != nil) == typing)
        #expect(!app.panels.cardShown)
    }

    // MARK: ⌃Space

    @Test func theShortcutOpensTheFieldOverAnything() {
        let typing = TypingMode(isOn: true, asked: true, overRequest: true)
        let started: [SessionEvent] = [.requestStarted(id: "1", text: "Open Mail")]
        let situations: [[SessionEvent]] = [
            [], [.state(.micMuted)], [.state(.listening)],
            started, started + [.state(.acting)], started + [.state(.stopping)],
            started + [.confirmRequest],
            started + [.livePaused(LivePauseInfo(reason: "you took over", releasedInputs: 0, latencyMs: 0))],
            started + [.responseDone(.completed)], started + [.error("No")],
        ]
        for events in situations {
            #expect(typing.takesStatusLine(snapshot(events)), "\(events)")
        }
    }

    @Test func controlSpaceIsAHotKeyAndCallsBackOnlyForItself() throws {
        _ = NSApplication.shared
        var count = 0
        let key = try #require(TypeShortcut.controlSpace.hotKey { count += 1 })
        func press(_ id: EventHotKeyID) {
            var event: EventRef?
            var id = id
            CreateEvent(
                nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0,
                EventAttributes(kEventAttributeNone), &event
            )
            SetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                MemoryLayout<EventHotKeyID>.size, &id
            )
            SendEventToEventTarget(event, GetApplicationEventTarget())
            ReleaseEvent(event)
        }
        press(key.id)
        #expect(count == 1)
        press(EventHotKeyID(signature: key.id.signature, id: key.id.id + 1000))
        #expect(count == 1)
    }

    @Test func theShortcutCanBeChangedOrTurnedOff() {
        let suite = NSTemporaryDirectory() + "skyfall.shortcut.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(TypeShortcut.saved(in: defaults) == .controlSpace)
        for shortcut in TypeShortcut.allCases {
            shortcut.save(in: defaults)
            #expect(TypeShortcut.saved(in: defaults) == shortcut)
        }
        #expect(TypeShortcut.off.hotKey {} == nil)
        #expect(TypeShortcut.commandShiftSpace.hotKey {} != nil)
    }

    // MARK: What the field covers

    @Test func anErrorUnderTheFieldShowsInItAndOnTheCard() {
        let (field, _) = field()
        field.showError("No permission")
        #expect(field.field.placeholderAttributedString?.string == "No permission")
        field.showError(nil)
        #expect(field.field.placeholderAttributedString?.string == "Type a request…")

        var card = SkyfallCardView(snapshot: snapshot([
            .requestStarted(id: "1", text: "Open Mail"), .error("No permission"), .responseDone(.failed),
        ]))
        #expect(card.coveredStatus == nil)
        let height = NSHostingView(rootView: card).fittingSize.height
        card.typing = true
        #expect(card.coveredStatus == "No permission")
        #expect(NSHostingView(rootView: card).fittingSize.height > height)
    }

    @Test func givingTheKeyboardBackIsReportedOnce() {
        let (field, panels) = field()
        var count = 0
        field.keyboardReturns = { count += 1 }
        field.show(over: panels, unfolding: false)
        field.hide()
        #expect(count == 0)
        field.show(over: panels, unfolding: false)
        field.focus()
        #expect(field.isKey)
        field.hide()
        field.hide()
        #expect(count == 1)
    }

    @Test func theFieldTakesKeysWhileAnAlertIsOpen() {
        #expect(field().0.panel.worksWhenModal)
    }
}
