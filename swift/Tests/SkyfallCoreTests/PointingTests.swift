import Foundation
import Testing
@testable import SkyfallCore

@Suite struct PointingTests {
    private func control(
        _ label: String, kind: String = "button", help: String? = nil, enabled: Bool = true, pid: Int32 = 1
    ) -> PointedControl {
        PointedControl(
            element: Element(
                id: "p", role: "AXButton", label: label, x: 10, y: 10, width: 20, height: 20, enabled: enabled
            ),
            kind: kind, help: help, appName: "Notes", pid: pid
        )
    }

    private func decide(_ request: PointerRequest, _ control: PointedControl, screen: [Element] = []) -> Decision {
        pointerDecision(
            request, task: request == .click ? "click this" : "what is this", control: control, elements: screen,
            front: FrontAppInfo(name: "Notes", bundleId: nil), frontPid: 1, timings: Timings(), totalStarted: .now()
        )
    }

    @Test("Requests to click what is under the mouse", arguments: [
        "Click this.", "click here", "Click right here!", "press this button", "Could you click on this, please?",
        "click this one", "Hey Skyfall, click this icon", "click what's under the mouse",
        "click the button under my cursor", "tap this", "select this row",
    ])
    func clicks(text: String) {
        #expect(pointerRequest(text) == .click)
    }

    @Test("Questions about what is under the mouse", arguments: [
        "What does this do?", "what is this", "What's this?", "What's this button for?", "What does this icon do?",
        "what is this button called", "What am I pointing at?", "what am I hovering over", "explain this button",
        "What is under the mouse?", "What's under my cursor?",
    ])
    func questions(text: String) {
        #expect(pointerRequest(text) == .describe)
    }

    @Test("Everything that names something else is left alone", arguments: [
        "click this email", "click that", "click it", "click Share", "click", "what is this page about",
        "What is this about?", "what does this error mean", "What does this do to my files?", "press this key",
        "type hello here", "what is the time", "open this", "what's here", "what do you do", "select all",
        "what does it do", "explain this page", "delete this", "here", "this", "what is this email",
    ])
    func others(text: String) {
        #expect(pointerRequest(text) == nil)
    }

    @Test("The answer says what the app says, and nothing more")
    func description() {
        #expect(control("Share", help: "Send a copy").spokenDescription
            == "This is \u{201C}Share\u{201D}, a button in Notes. Send a copy.")
        #expect(control("", kind: "image").spokenDescription.contains("no name"))
        #expect(control("Undo", enabled: false).spokenDescription.hasSuffix("It can\u{2019}t be used right now."))
        #expect(control("Name", kind: "image").spokenDescription.contains(", an image in"))
    }

    @Test("A click lands on the control; a risky or nameless one asks first")
    func clickDecision() {
        let share = decide(.click, control("Share"))
        #expect(share.actions.first?.targetElement?.label == "Share")
        #expect(!share.needsConfirmation)
        #expect(decide(.click, control("Delete")).needsConfirmation)
        let nameless = decide(.click, control(""))
        #expect(nameless.needsConfirmation)
        #expect(nameless.element?.label == "the button under the mouse")
    }

    @Test("Nothing is clicked in an app behind, nor on a disabled control")
    func refusals() {
        for refused in [decide(.click, control("Share", pid: 2)), decide(.click, control("Share", enabled: false))] {
            guard case .decline? = refused.actions.first else {
                Issue.record("expected a refusal, got \(refused.actions)")
                continue
            }
        }
        guard case .answer? = decide(.describe, control("Share", pid: 2)).actions.first else {
            Issue.record("a question may be about any app")
            return
        }
    }

    @Test("What the walk of the screen knows about the control is kept")
    func walkedControl() {
        var walked = control("Wi-Fi").element
        walked.on = true
        #expect(decide(.click, control("Wi-Fi"), screen: [walked]).element?.on == true)
        #expect(decide(.click, control("Wi-Fi"), screen: [walked]).element?.isPointed == false)
        #expect(decide(.click, control("Wi-Fi")).element?.isPointed == true)
    }
}
