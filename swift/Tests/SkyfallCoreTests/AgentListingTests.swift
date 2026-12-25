import Foundation
import Testing
@testable import SkyfallCore

@Suite struct AgentListingTests {
    private func control(_ role: String, _ label: String, enabled: Bool = true) -> WindowItem {
        .control(Element(id: "A", role: role, label: label, x: 0, y: 0, width: 9, height: 9, enabled: enabled))
    }

    @Test("Text stays with the control it belongs to, and names are not repeated")
    func order() {
        let lines = listingLines([
            control("AXWebArea", "Shop"), control("AXHeading", "Results"),
            control("AXHeading", "Blue mug"), control("AXLink", "Blue mug"), .text("Blue mug"), .text("$12"),
            control("AXLink", "Red mug"), control("AXHeading", "Red mug"), .text("$14"),
            control("AXRow", "Row"), control("AXCell", "Row"),
        ])
        #expect(lines == [
            "# Results", "- link \u{201C}Blue mug\u{201D}", "$12", "- link \u{201C}Red mug\u{201D}", "$14",
            "- row \u{201C}Row\u{201D}",
        ])
    }

    @Test("Two controls with one name are two controls")
    func twins() {
        #expect(listingLines([control("AXButton", "Submit"), control("AXButton", "Submit")]).count == 2)
    }

    @Test("A field says what is in it, a switch how it is set")
    func values() {
        var element = Element(id: "A", role: "AXCheckBox", label: "Wi-Fi", x: 0, y: 0, width: 9, height: 9, enabled: false)
        element.on = true
        let field = Element(id: "B", role: "AXTextField", label: "Search", x: 0, y: 0, width: 9, height: 9, enabled: true)
        #expect(listingLines([.control(element), .control(field, value: "mugs")]) == [
            "- check box \u{201C}Wi-Fi\u{201D} (on) (unavailable)", "- text field \u{201C}Search\u{201D}: \u{201C}mugs\u{201D}",
        ])
    }

    @Test("Find gives the lines around each hit, once")
    func find() {
        let all = (0..<20).map { "line \($0)" } + ["Caf\u{E9} price 5"]
        #expect(lines(all, about: "LINE 5") == ["line 3", "line 4", "line 5", "line 6", "line 7", "\u{2026}", "line 13",
            "line 14", "line 15", "line 16", "line 17"])
        #expect(lines(all, about: "price cafe") == ["line 18", "line 19", "Caf\u{E9} price 5"])
        #expect(lines(all, about: "  ").isEmpty)
        let reading = WindowReading(items: all.map { .text($0) })
        #expect(agentListing(app: "A", window: nil, reading: reading, find: "tea").contains("Nothing in this window"))
    }

    @Test("What is left out is said")
    func cut() {
        let reading = WindowReading(items: (0..<3000).map { .text("line number \($0)") }, isPartial: true)
        let listing = agentListing(app: "A", window: "W", reading: reading, isLoading: true)
        #expect(listing.count < 13_000)
        #expect(listing.contains("more lines. Call look with `find`"))
        #expect(listing.contains("more than Skyfall read"))
        #expect(listing.contains("still loading"))
        let endless = agentListing(
            app: "A", window: nil, reading: WindowReading(items: [.text(String(repeating: "x", count: 15_000))])
        )
        #expect(endless.contains("xxx") && endless.contains("left out"))
    }

    @Test("The reload button's name is compared with the one at rest, in any language")
    func reloadNames() {
        var names = ReloadNames()
        #expect(names.isLoading("Stop loading this page", pid: 1))
        #expect(!names.isLoading("Odśwież", pid: 1))
        names.note("Odśwież", pid: 1)
        #expect(names.isLoading("Zatrzymaj", pid: 1))
        #expect(!names.isLoading("Odśwież", pid: 1))
        // Learned while a page was loading: corrected after one wait in vain.
        names.note("Zatrzymaj", pid: 2)
        #expect(names.isLoading("Odśwież", pid: 2))
        names.gaveUp("Odśwież", pid: 2)
        #expect(!names.isLoading("Odśwież", pid: 2))
    }
}

@Suite struct AgentStepTests {
    private func element(_ role: String, _ label: String, x: Double = 0) -> Element {
        Element(id: "A", role: role, label: label, x: x, y: 0, width: 9, height: 9, enabled: true)
    }

    private func asks(_ action: PlannedAction, app: String = "Safari", focused: FocusedField? = nil) -> Bool {
        agentStepNeedsConfirmation(action, frontAppName: app, focused: focused)
    }

    @Test("What gives a permission waits for a click", arguments: [
        ("AXButton", "Allow", true), ("AXButton", "Accept all", true), ("AXLink", "Allow cookies", true),
        ("AXButton", "Authorize App", true), ("AXButton", "Buy now", true), ("AXButton", "Don\u{2019}t Allow", false),
        ("AXButton", "Deny", false), ("AXLink", "How to grant access", false), ("AXButton", "Search", false),
        ("AXButton", "Next", false),
    ])
    func permissions(role: String, label: String, expected: Bool) {
        #expect(asks(.click(element: element(role, label), x: 0, y: 0)) == expected)
    }

    @Test("A key that presses such a button waits too")
    func keysOnButtons() {
        let space = PlannedAction.press(KeyCombo(modifiers: [], key: "space"))
        #expect(asks(space, focused: FocusedField(role: "AXButton", label: "Send")))
        #expect(asks(space, focused: FocusedField(role: "AXButton", label: "Allow")))
        #expect(asks(space, focused: FocusedField(role: "AXButton")))
        #expect(!asks(space, focused: FocusedField(role: "AXButton", label: "Next")))
        #expect(!asks(space, focused: FocusedField(role: "AXTextField", label: "Name")))
    }

    @Test("A line break in a chat can send, a line in a document cannot")
    func lineBreaks() {
        let field = element("AXTextArea", "Message")
        #expect(asks(.type(text: "hi\n", into: field), app: "Slack"))
        #expect(!asks(.type(text: "hi", into: field), app: "Slack"))
        #expect(!asks(.type(text: "one\ntwo", into: field), app: "TextEdit"))
    }

    @Test("Text has no keys hidden in it")
    func text() {
        #expect(agentText("a\r\nb\tc \u{F8FF}") == "a\nb\tc \u{F8FF}")
        for hidden in ["a\r", "\u{3}", "\u{1B}", "\u{F700}"] { #expect(agentText(hidden) == nil) }
    }

    @Test("Lines stay in the area")
    func drawnLines() {
        #expect(agentLines([[[0, 1], [0.5, 0.5]]])?.first?.count == 2)
        for bad in [[], [[]], [[[0, 1.1]]], [[[-0.1, 0]]], [[[0.5]]], [[[.nan, 0]]],
            Array(repeating: [[0, 0]], count: 201)] as [[[[Double]]]] {
            #expect(agentLines(bad) == nil)
        }
    }

    @Test("Only the part that shows is drawn on, and its size is said")
    func visiblePart() {
        var canvas = Element(id: "A", role: "AXTextArea", label: "Note", x: 100, y: 0, width: 600, height: 5000, enabled: true)
        canvas.area = ScrollArea(x: 100, y: 50, width: 600, height: 500, above: false, below: true)
        let window = CGRect(x: 0, y: 0, width: 650, height: 900)
        #expect(visibleFrame(of: canvas, window: window) == CGRect(x: 100, y: 50, width: 550, height: 500))
        #expect(visibleFrame(of: canvas, window: CGRect(x: 0, y: 800, width: 10, height: 10)) == nil)
        #expect(listingLines([.control(canvas)], frame: window)[0].hasSuffix("(550 \u{D7} 500 points)"))
    }

    @Test("Keys that leave the app are refused")
    func keys() throws {
        for name in ["cmd+space", "ctrl+space", "cmd+tab", "cmd+shift+tab"] {
            #expect(agentKeyRefusal(try #require(agentKeys(name))) != nil)
        }
        for name in ["space", "tab", "Return", "\u{2318}T", "cmd+shift+z", "ctrl+tab"] {
            #expect(agentKeyRefusal(try #require(agentKeys(name))) == nil)
        }
        for name in ["return please", "\r", "\n", "\u{7F}", "shift+\r"] {
            #expect(agentKeys(name) == nil)
        }
    }

    @Test("Only the very control is found again")
    func exact() {
        let row = element("AXButton", "Delete")
        if case .found = relocateExactly(row, in: [element("AXButton", "Delete", x: 5)]) {} else { Issue.record("not found") }
        if case .missing = relocateExactly(row, in: [element("AXButton", "Delete", x: 90)]) {} else { Issue.record("found") }
    }

    @Test("Controls, menus and menu commands carry their ids")
    func ids() {
        var command = element("AXMenuItem", "Export")
        command.menu = ["File"]
        let reading = WindowReading(items: [.control(element("AXMenuBarItem", "File")), .control(element("AXButton", "Go"))])
        let all = agentListing(app: "A", window: nil, reading: reading, id: { "id-\($0.label)" })
        #expect(all.contains("Menus: [id-File] File") && all.contains("- [id-Go] button \u{201C}Go\u{201D}"))
        let found = agentListing(
            app: "A", window: nil, reading: reading, find: "export", menuCommands: [command], id: { "id-\($0.label)" }
        )
        #expect(found.contains("- [id-Export] menu command \u{201C}File \u{203A} Export\u{201D}"), "\(found)")
    }
}

@Suite struct KeyStepTests {
    private func next(_ goal: String, _ done: [String]) throws -> NextStep {
        try planNextStep(goal: goal, done: done, elements: [], appName: "Safari", model: SilentModel()).step
    }

    @Test("A key asked for after another step is pressed without the model")
    func key() throws {
        let goal = "type amazon.com in the smart search field and press Return"
        let typed = "type \"amazon.com\" into smart search field"
        guard case .press(let combo) = try next(goal, [typed]) else { Issue.record("no key"); return }
        #expect(combo.key == "return")
        guard case .complete = try next(goal, [typed, "press ↩"]) else { Issue.record("not finished"); return }
    }

    @Test("The same key twice is pressed twice")
    func twice() throws {
        let goal = "click Name, press tab, click City and press tab"
        guard case .press = try next(goal, ["click Name", "press ⇥", "click City"]) else { Issue.record("no key"); return }
        guard case .complete = try next(goal, ["click Name", "press ⇥", "click City", "press ⇥"])
        else { Issue.record("not finished"); return }
    }

    @Test("Only keys that exist", arguments: [
        ("press Return", "return"), ("hit the enter key", "return"), ("press cmd+t please", "cmd+t"),
        ("press Save", nil), ("open Return", nil),
    ] as [(String, String?)])
    func names(part: String, keys: String?) {
        #expect(keyRequest(part)?.keys == keys)
    }
}
