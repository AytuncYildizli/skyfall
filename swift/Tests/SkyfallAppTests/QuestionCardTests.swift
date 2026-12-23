import AppKit
import SwiftUI
import Testing
import SkyfallCore
import SkyfallSession
@testable import SkyfallApp

/// The question on the action card, in a window off the screen.
@MainActor @Suite struct QuestionCardTests {
    @Test("VoiceOver finds the Confirm button but cannot press it")
    func confirmButtonIsAccessible() {
        let button = HardwareConfirmNSView()
        var pressed = false
        button.onConfirm = { pressed = true }
        #expect(button.isAccessibilityElement())
        #expect(button.accessibilityRole() == .button)
        #expect(!button.accessibilityPerformPress())
        #expect(!pressed)
    }

    /// Clicks the card on a grid finer than its buttons; every answer given.
    private func answers(to question: String) -> Set<Bool> {
        _ = NSApplication.shared
        var snapshot = SessionSnapshot()
        snapshot.apply(.requestStarted(id: "1", text: "Finish my purchase"))
        snapshot.apply(.proposedAction(ProposedAction(
            action: .ask(question: question), p: nil, stage: .model, needsConfirmation: false
        )))
        snapshot.apply(.responseDone(.completed))
        var given: Set<Bool> = []
        let view = NSHostingView(rootView: SkyfallCardView(snapshot: snapshot, answer: { given.insert($0) }))
        view.frame = NSRect(x: 0, y: 0, width: 600, height: view.fittingSize.height)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        // Ordered in far off any screen: SwiftUI hit-tests only then.
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        for y in stride(from: 4, to: view.frame.height, by: 8) {
            for x in stride(from: 4, to: view.frame.width, by: 8) {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(NSEvent.mouseEvent(
                        with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                    )!)
                }
            }
        }
        return given
    }

    @Test("Yes and No give their answer")
    func pressed() { #expect(answers(to: "Did you mean Pay now? Reply yes or no.") == [true, false]) }

    @Test("A question that yes and no do not answer has no such buttons")
    func none() { #expect(answers(to: "Which app did you mean?") == []) }
}
