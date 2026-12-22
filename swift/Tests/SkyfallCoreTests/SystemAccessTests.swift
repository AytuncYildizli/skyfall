import CoreGraphics
import Foundation
import Testing

@testable import SkyfallCore

@Suite("Pages that must be asked for")
struct WebAccessibilityTests {
    @Test func browsersInEveryChannel() {
        #expect(WebAccessibility.flag(bundleId: "com.google.Chrome", bundleURL: nil) == "AXEnhancedUserInterface")
        #expect(WebAccessibility.flag(bundleId: "com.google.Chrome.beta", bundleURL: nil) != nil)
        #expect(WebAccessibility.flag(bundleId: "com.google.Chromecast", bundleURL: nil) == nil)
        #expect(WebAccessibility.flag(bundleId: "com.apple.Safari", bundleURL: nil) == nil)
    }

    @Test func electronInside() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: app) }
        #expect(WebAccessibility.flag(bundleId: "org.example.notes", bundleURL: app) == nil)
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("Contents/Frameworks/Electron Framework.framework"),
            withIntermediateDirectories: true
        )
        #expect(WebAccessibility.flag(bundleId: "org.example.notes", bundleURL: app) == "AXManualAccessibility")
    }

    @Test("The first walk waits until the page is there and complete")
    func waitsForPage() {
        var walks = [(3, false), (3, false), (10, true), (40, true), (40, true), (99, true)].makeIterator()
        let tree = WebAccessibility.waitForPage(until: WebAccessibility.nowMs() + 5000, pauseMs: 1, walk: { walks.next()! }, size: { (count: $0.0, hasPage: $0.1) })
        #expect(tree.0 == 40)
    }

    @Test("A page that never comes does not hold the request")
    func givesUp() {
        let tree = WebAccessibility.waitForPage(until: WebAccessibility.nowMs() + 30, pauseMs: 5, walk: { 3 }, size: { (count: $0, hasPage: false) })
        #expect(tree == 3)
    }
}

@Suite("Dialogs, Return and system prompts")
struct ProtectedStepTests {
    private func button(_ label: String, in dialog: String?, role: String = "AXButton") -> PlannedAction {
        var element = Element(id: "A", role: role, label: label, x: 100, y: 100, width: 80, height: 24, enabled: true)
        element.dialog = dialog
        return .click(element: element, x: 140, y: 112)
    }

    private func asks(_ action: PlannedAction, task: String = "click it", app: String = "Notes",
        focused: FocusedField? = nil, dialog: String? = nil) -> Bool {
        needsConfirmationAction(task: task, action: action, frontAppName: app, focused: focused,
            displays: [REFERENCE_DISPLAY], dialog: dialog)
    }

    @Test("OK under a dialog that deletes something asks")
    func riskyDialog() {
        let deletes = "Delete 12 files? You can\u{2019}t undo this action."
        #expect(asks(button("OK", in: deletes)))
        #expect(asks(button("Continue", in: "This will permanently erase the disk.")))
        #expect(asks(button("Replace", in: "\u{201C}a.txt\u{201D} already exists. Do you want to replace it?")))
        #expect(asks(button("Don\u{2019}t Save", in: "Your changes will be lost if you don\u{2019}t save them.")))
        #expect(!asks(button("Cancel", in: deletes)))
        #expect(!asks(button("Close", in: deletes)))
        #expect(!asks(button("OK", in: deletes, role: "AXCheckBox")))
        #expect(!asks(button("Save", in: "You can save your changes, or delete this document.")))
        #expect(!asks(button("OK", in: "The file was exported. Format: PDF")))
        #expect(!asks(button("OK", in: nil)))
    }

    @Test("Return that agrees to such a dialog asks, even when it was asked for")
    func returnInDialog() {
        let press = PlannedAction.press(KeyCombo(machine: "return")!)
        #expect(asks(press, task: "press return", dialog: "Delete this note?"))
        #expect(!asks(press, task: "press return", dialog: "Export finished"))
    }

    @Test("Return can send from a page in any app")
    func returnInPage() {
        let combos = ["return", "cmd+return"].map { PlannedAction.press(KeyCombo(machine: $0)!) }
        let message = FocusedField(role: "AXTextArea", label: "Message", inPage: true)
        let email = FocusedField(role: "AXTextField", label: "Email address", inPage: true)
        let search = FocusedField(role: "AXTextField", label: "Search products", inPage: true)
        let addressBar = FocusedField(role: "AXTextField", label: "Address and search bar")
        let note = FocusedField(role: "AXTextArea", label: "Note")
        for combo in combos {
            #expect(asks(combo, app: "Google Chrome", focused: message))
            #expect(asks(combo, app: "Some Chat", focused: email))
            #expect(!asks(combo, app: "Google Chrome", focused: search))
            #expect(!asks(combo, app: "Google Chrome", focused: addressBar))
            #expect(!asks(combo, focused: note))
        }
        #expect(!asks(combos[0], task: "press enter", app: "Google Chrome", focused: message))
    }

    @Test func promptsOfMacOS() {
        func prompt(_ id: String?, _ name: String?, _ width: Double = 260, _ alpha: Double = 1) -> Bool {
            SystemPrompts.isPrompt(bundleId: id, name: name, width: width, height: 300, alpha: alpha)
        }
        #expect(prompt("com.apple.SecurityAgent", nil))
        #expect(prompt(nil, "SecurityAgent"))
        #expect(prompt("com.apple.UserNotificationCenter", "UserNotificationCenter"))
        #expect(!prompt("com.apple.notificationcenterui", "Notification Center"))
        #expect(!prompt("com.apple.loginwindow", "loginwindow", 1))
        #expect(!prompt("com.apple.loginwindow", "loginwindow", 260, 0))
    }
}
