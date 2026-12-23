import Foundation
import Testing
@testable import SkyfallCore

@Suite struct ClosedMenusTests {
    private func command(_ path: String, enabled: Bool = true) -> Element {
        var titles = path.components(separatedBy: " > ")
        let label = titles.removeLast()
        var element = Element(id: "?", role: "AXMenuItem", label: label, x: 0, y: 0, width: 40, height: 24, enabled: enabled)
        element.menu = titles
        return element
    }

    private var menus: [Element] {
        [
            command("File > New"), command("File > Save"), command("File > Save As…"), command("File > Duplicate"),
            command("File > Print…"), command("File > Export As > PDF…"), command("File > Export As > Text…"),
            command("Edit > Find > Find…"), command("Edit > Delete"), command("View > Actual Size"),
            command("View > Merge All Windows", enabled: false), command("Format > Text > Bold"),
            command("Insert > Text"), command("Window > Zoom"), command("View > Zoom"),
        ]
    }

    private func match(_ request: String, screen: [Element] = []) -> String? {
        menuCommand(request, screen: screen, menus: { menus })?.shownName
    }

    @Test("A command is found by its exact name", arguments: [
        ("Actual size.", "View › Actual Size"),
        ("Please export as PDF", "File › Export As › PDF…"),
        ("file export as pdf", "File › Export As › PDF…"),
        ("Could you duplicate this file, please?", "File › Duplicate"),
        ("Export this document as PDF.", "File › Export As › PDF…"),
        ("print the page", "File › Print…"),
        ("choose Save As", "File › Save As…"),
        ("save", "File › Save"),
        ("view zoom", "View › Zoom"),
    ])
    func exactName(request: String, expected: String) {
        #expect(match(request) == expected)
    }

    @Test("Anything looser is left to the model", arguments: [
        "zoom", "merge all windows", "export", "delete the file", "open the file", "make the text bold",
        "save the date", "what is the actual size?", "type duplicate", "duplicate the budget file", "",
    ])
    func looser(request: String) {
        #expect(match(request) == nil)
    }

    @Test("What is on screen under that name comes first")
    func screenFirst() {
        let button = Element(id: "A", role: "AXButton", label: "Duplicate", x: 0, y: 0, width: 9, height: 9, enabled: true)
        #expect(match("duplicate", screen: [button]) == nil)
    }

    @Test("Menus are not read for a request that cannot be a name")
    func notReadForLongRequests() {
        var reads = 0
        _ = menuCommand("write a note to Dana about the lunch we had on Friday", screen: []) { reads += 1; return menus }
        #expect(reads == 0)
    }

    @Test("A risky command still asks")
    func riskyAsks() throws {
        let decide = { (request: String) in
            menuDecision(
                request, screen: [], frontApp: nil, timings: Timings(), totalStarted: .now(), menus: { menus }
            )
        }
        #expect(try #require(decide("delete")).needsConfirmation)
        #expect(try #require(decide("duplicate")).needsConfirmation == false)
    }

    @Test("A later part of a request can be a menu command")
    func plannedStep() throws {
        let planned = try planNextStep(
            goal: "open the budget and then export as pdf", done: ["click Budget"], elements: [], appName: "Test",
            model: SilentModel(), menus: { menus }
        )
        guard case .click(let element) = planned.step else { Issue.record("\(planned.step)"); return }
        #expect(element.shownName == "File › Export As › PDF…")
    }
}
