import Foundation
import Testing
@testable import SkyfallCore

private func item(
    _ label: String, _ role: String = "AXButton", x: Double = 0, y: Double = 0, width: Double = 100
) -> Element {
    Element(id: "", role: role, label: label, x: x, y: y, width: width, height: 26, enabled: true)
}

/// Answers "none" to every pick and `reply` to every question.
private final class SilentModel: Model, @unchecked Sendable {
    var reply = "none"
    var pick: String?
    var name: String { "silent" }
    var loadMs: Double { 0 }
    func ensureReady() throws -> Double { 0 }
    func prepare(_ elements: [ModelElement]) throws -> Double { 0 }
    func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        ModelDecision(index: elements.firstIndex { $0.label == pick }, p: 0.8)
    }
    func ground(image: URL, target: String) throws -> GroundPoint { GroundPoint(y: 0, x: 0) }
    func generate(_ prompt: String, maxTokens: Int) throws -> String { reply }
}

@Suite struct FieldTextTests {
    @Test("A request that names the field gives its text and the field")
    func namedFields() {
        #expect(namedFieldText("Type 12 Oak Road in the street field") == FieldText(text: "12 Oak Road", field: "street"))
        #expect(namedFieldText("Berlin in the city field") == FieldText(text: "Berlin", field: "city"))
        #expect(namedFieldText("fill in the first name field with Marta") == FieldText(text: "Marta", field: "first name"))
        #expect(namedFieldText("write \"now, then\" into the title box") == FieldText(text: "now, then", field: "title"))
        #expect(namedFieldText("type hello") == nil)
        #expect(namedFieldText("write a note about the garden in spring") == nil)
        #expect(namedFieldText("click the search field") == nil)
        #expect(namedFieldText("put the cursor in the address box") == nil)
    }

    @Test("Recipient and subject come from the words around them")
    func mail() {
        #expect(mailFieldTexts("Write a new email to Dana with the subject Lunch")
            == [FieldText(text: "Dana", field: "to"), FieldText(text: "Lunch", field: "subject")])
        #expect(mailFieldTexts("Forward the shipping confirmation to Sam") == [FieldText(text: "Sam", field: "to")])
        #expect(mailFieldTexts("Reply to the invoice email").isEmpty)
        #expect(mailFieldTexts("Add call mom to my reminders").isEmpty)
    }

    @Test("Text with a connector stays whole when its field follows")
    func connector() {
        #expect(fieldAwareParts("Type salt and pepper in the title field and click Save", payload: nil)
            == ["Type salt and pepper in the title field", "click Save"])
        #expect(fieldAwareParts("Type Oak Road in the street field and Berlin in the city field", payload: nil).count == 2)
    }

    @Test("The word field does not name one, and look-alikes are not guessed")
    func finding() {
        let bar = item("smart search field", "AXTextField"), city = item("City", "AXTextField")
        #expect(fieldNamed("city", in: [bar, city])?.label == "City")
        #expect(fieldNamed("country", in: [bar, city]) == nil)
        #expect(fieldNamed("name", in: [item("First name", "AXTextField"), item("Last name", "AXTextField")]) == nil)
        #expect(fieldTarget([bar, city], task: "enter Berlin in the city field")?.label == "City")
        #expect(fieldTarget([bar, city], task: "type hello")?.label == "City")
        #expect(fieldTarget([bar, city], task: "focus the smart search field")?.label == "smart search field")
    }

    @Test("Two fields are filled in turn, and an unknown one is asked about")
    func twoFields() throws {
        let goal = "Type Oak Road in the street field and Berlin in the city field"
        let fields = [item("Street", "AXTextField"), item("City", "AXTextField")]
        func step(_ done: [String], _ elements: [Element]) throws -> NextStep {
            try planNextStep(goal: goal, done: done, elements: elements, appName: "Safari", model: SilentModel()).step
        }
        let first = "type \"Oak Road\" into Street"
        guard case .type("Berlin", let field) = try step([first], fields) else { Issue.record("no typing"); return }
        #expect(field?.label == "City")
        guard case .complete = try step([first, "type \"Berlin\" into City"], fields)
        else { Issue.record("not finished"); return }
        guard case .ask = try step([first], [fields[0]]) else { Issue.record("typed without the field"); return }
    }

    @Test("A new folder comes from the File menu, and a menu without it is closed")
    func fileMenu() throws {
        let model = SilentModel()
        model.reply = "Taxes"
        func step(_ done: [String], _ elements: [Element]) throws -> NextStep {
            try planNextStep(
                goal: "Create a new folder called Taxes", done: done, elements: elements, appName: "Finder", model: model
            ).step
        }
        let file = item("File", "AXMenuBarItem")
        guard case .click(let menu) = try step([], [file]) else { Issue.record("no menu"); return }
        #expect(menu.label == "File")
        guard case .click(let new) = try step(["click File"], [file, item("New Folder", "AXMenuItem"), item("New Window", "AXMenuItem")])
        else { Issue.record("no command"); return }
        #expect(new.label == "New Folder")
        guard case .press(let key) = try step(["click File"], [file, item("New Window", "AXMenuItem")])
        else { Issue.record("menu left open"); return }
        #expect(key.key == "escape")
        guard case .press(let commit) = try step(["click File", "click New Folder", "type \"Taxes\""], [file])
        else { Issue.record("name not committed"); return }
        #expect(commit.key == "return")
    }

    @Test("Nothing new is made, and nothing sent, that was not asked for")
    func unasked() throws {
        let model = SilentModel()
        model.pick = "New issue"
        guard case .stuck = try planNextStep(
            goal: "Open the issue about the crash", done: ["open Safari"], elements: [item("New issue")],
            appName: "Safari", model: model
        ).step else { Issue.record("made a new issue"); return }
        model.pick = "Add dark mode"
        guard case .click = try planNextStep(
            goal: "Open the pull request about dark mode", done: ["click Pull requests"],
            elements: [item("Add dark mode", "AXLink")], appName: "Safari", model: model
        ).step else { Issue.record("a title is not a command"); return }
        model.pick = "Send"
        guard case .stuck = try planNextStep(
            goal: "Look at the draft for Dana", done: ["click Drafts"], elements: [item("Send")],
            appName: "Mail", model: model
        ).step else { Issue.record("sent it"); return }
    }
}

@Suite struct TwinTests {
    private let shop = ["Red shoes", "Blue sandals", "Green boots"].enumerated().flatMap { index, name in
        [item(name, "AXLink", x: 60, y: 160 + Double(index) * 32, width: 500),
         item("Add to Cart", x: 620, y: 160 + Double(index) * 32)]
    }

    private func settled(_ task: String, _ elements: [Element], _ picked: Element) -> Element? {
        if case .settled(let element) = settleTwin(picked, in: elements, task: task) { return element }
        return nil
    }

    @Test("The row the request names decides between controls of one name")
    func row() {
        let choice = settled("Add the blue sandals to the cart", shop, shop[1])
        #expect(choice?.y == 192)
        #expect(choice?.context == "Blue sandals")
    }

    /// A results page of cards: the name on top, the button further down,
    /// closer to the name of the next card than to its own.
    @Test("In a list of cards the button below the name is meant, not the closer one above")
    func cards() {
        let page = [("Over-Ear Headphones, Black", 318.0, 474.0), ("Over-Ear Headphones - White", 576, 709), ("Travel Headphones, Blue", 804, 960)]
            .flatMap { name, title, button in
                [Element(id: name, role: "AXLink", label: name, x: 834, y: title - 12, width: 466, height: 24, enabled: true),
                 Element(id: "add " + name, role: "AXLink", label: "Add to cart", x: 834, y: button - 16, width: 266, height: 32, enabled: true)]
            }
        #expect(settled("Add the white headphones to the cart", page, page[1])?.id == "add Over-Ear Headphones - White")
        #expect(settled("Add the black headphones to the cart", page, page[1])?.id == "add Over-Ear Headphones, Black")
        #expect(settled("Add the blue headphones to the cart", page, page[1])?.id == "add Travel Headphones, Blue")
        #expect(settled("Add the headphones to the cart", page, page[1]) == nil)
    }

    /// A grid like a shop's results: the next card's button is a few points
    /// further from a name than its own.
    @Test("In a grid of cards the button in the name's column is meant")
    func grid() {
        let page = (0..<3).flatMap { row in
            ["Red", "Blue", "Green"].enumerated().flatMap { index, color in
                [Element(id: "\(color) \(row)", role: "AXLink", label: "\(color) mug \(row)", x: 100 + Double(index) * 213, y: 100 + Double(row) * 520, width: 195, height: 50, enabled: true),
                 Element(id: "add \(color) \(row)", role: "AXButton", label: "Add to cart", x: 100 + Double(index) * 213, y: 320 + Double(row) * 520, width: 195, height: 24, enabled: true)]
            }
        }
        for color in ["Red", "Blue", "Green"] {
            for row in 0..<3 {
                #expect(settled("Add the \(color) mug \(row) to the cart", page, page[1])?.id == "add \(color) \(row)")
            }
        }
        #expect(settled("Add the blue mug to the cart", page, page[1]) == nil)
    }

    @Test("A caption right under its button keeps that button")
    func captions() {
        let page = ["Red", "Blue", "Green"].enumerated().flatMap { index, name in
            [item("Add to Cart", x: 60, y: 100 + Double(index) * 200), item(name, "AXStaticText", x: 60, y: 126 + Double(index) * 200)]
        }
        #expect(settled("Add the blue one to the cart", page, page[0])?.y == 300)
    }

    @Test("Without a row to go by it is ambiguous, not the first one")
    func ambiguous() {
        #expect(settled("Click Add to Cart", shop, shop[1]) == nil)
        #expect(settled("Add the yellow hat to the cart", shop, shop[1]) == nil)
        let two = shop + [item("Blue sandals, wide", "AXLink", x: 60, y: 256, width: 500), item("Add to Cart", x: 620, y: 256)]
        #expect(settled("Add the blue sandals to the cart", two, shop[1]) == nil)
    }

    @Test("A single control is left alone, and a command beats a place of that name")
    func others() {
        #expect(settled("Click Save", [item("Save")], item("Save"))?.context == nil)
        let place = item("Archive", "AXRow", y: 100), command = item("Archive", y: 60)
        #expect(settled("Archive the invoice", [place, command], place)?.role == "AXButton")
        #expect(settled("Open the archive", [place, command], place)?.role == "AXRow")
    }

    @Test("The chosen row is remembered when the control is found again")
    func remembered() {
        var target = shop[3]
        target.context = "Blue sandals"
        guard case .found(let current) = relocate(target, in: shop) else { Issue.record("lost"); return }
        #expect(current.context == "Blue sandals")
    }
}
