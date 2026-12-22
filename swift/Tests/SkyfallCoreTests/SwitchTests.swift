import Foundation
import Testing
@testable import SkyfallCore

private func item(
    _ label: String, _ role: String = "AXRow", on: Bool? = nil, y: Double = 100, area: ScrollArea? = nil
) -> Element {
    var element = Element(id: "", role: role, label: label, x: 20, y: y, width: 200, height: 26, enabled: true)
    element.on = on
    element.area = area
    return element
}
private func toggle(_ label: String, _ on: Bool) -> Element { item(label, "AXCheckBox", on: on) }

private final class PickingModel: Model, @unchecked Sendable {
    var pick: String?
    var p = 1.0
    var name: String { "picking" }
    var loadMs: Double { 0 }
    func ensureReady() throws -> Double { 0 }
    func prepare(_ elements: [ModelElement]) throws -> Double { 0 }
    func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        ModelDecision(index: elements.firstIndex { $0.label == pick }, p: p)
    }
    func ground(image: URL, target: String) throws -> GroundPoint { GroundPoint(y: 0, x: 0) }
    func generate(_ prompt: String, maxTokens: Int) throws -> String { "none" }
}

private func next(
    _ goal: String, _ done: [String], _ elements: [Element], pick: String? = nil, p: Double = 1
) throws -> NextStep {
    let model = PickingModel()
    (model.pick, model.p) = (pick, p)
    return try planNextStep(goal: goal, done: done, elements: elements, appName: "System Settings", model: model).step
}
private func clicked(_ step: NextStep) -> String? {
    if case .click(let element) = step { return element.label }
    return nil
}
private func isComplete(_ step: NextStep) -> Bool { if case .complete = step { return true }; return false }
private func isStuck(_ step: NextStep) -> Bool { if case .stuck = step { return true }; return false }

@Suite struct SwitchTests {
    @Test("The wanted state is read from the request")
    func requests() {
        #expect(switchRequest("Turn off Bluetooth") == SwitchRequest(name: ["bluetooth"], on: false))
        #expect(switchRequest("turn the startup sound off") == SwitchRequest(name: ["startup", "sound"], on: false))
        #expect(switchRequest("Enable tap to click")?.on == true)
        #expect(switchRequest("Switch to Mail") == nil)
        #expect(switchRequest("Turn the page") == nil)
        #expect(withSharedSwitchVerb(["Turn off Wi-Fi", "Bluetooth"]) == ["Turn off Wi-Fi", "turn off Bluetooth"])
        #expect(withSharedSwitchVerb(["Turn off Wi-Fi", "open Mail"]) == ["Turn off Wi-Fi", "open Mail"])
    }

    @Test("A switch is clicked only when it is not yet as asked")
    func onlyWhenNeeded() throws {
        #expect(clicked(try next("Turn off Bluetooth", ["click Bluetooth"], [toggle("Bluetooth", true)])) == "Bluetooth")
        #expect(isComplete(try next("Turn off Bluetooth", ["click Bluetooth"], [toggle("Bluetooth", false)])))
        // It was clicked and did not move: clicking again is a guess.
        #expect(isStuck(try next("Turn off Bluetooth", ["click Bluetooth (was on)"], [toggle("Bluetooth", true)])))
    }

    @Test("A switch about the same thing is not the switch itself")
    func lookAlikes() {
        let wanted = SwitchRequest(name: ["bluetooth"], on: false)
        #expect(switchNamed(wanted, in: [toggle("Show Bluetooth in menu bar", true)], done: [], appName: nil) == nil)
        let messages = SwitchRequest(name: ["notifications", "messages"], on: false)
        let allow = [toggle("Allow notifications", true)]
        #expect(switchNamed(messages, in: allow, done: ["click Notifications"], appName: nil) == nil)
        #expect(switchNamed(messages, in: allow, done: ["click Notifications", "click Messages"], appName: nil) != nil)
        #expect(switchNamed(SwitchRequest(name: ["wifi"], on: true), in: [toggle("Wi\u{2011}Fi", false)], done: [], appName: nil) != nil)
    }

    @Test("What the model picks is still checked for its state and its sense")
    func modelPicks() throws {
        let goal = "Turn off the startup sound", done = ["click Sound"]
        #expect(clicked(try next(goal, done, [toggle("Play sound on startup", true)], pick: "Play sound on startup"))
            == "Play sound on startup")
        #expect(isComplete(try next(goal, done, [toggle("Play sound on startup", false)], pick: "Play sound on startup")))
        #expect(clicked(try next(
            "Turn off alerts", ["click Focus"], [toggle("Hide alerts", true)], pick: "Hide alerts"
        )) == nil)
    }

    @Test("Without a model: one click, or the news that nothing is to be done")
    func cascade() throws {
        func decide(_ on: Bool, _ task: String = "Turn off mute") throws -> PlannedAction? {
            var model: (any Model)? = nil
            var timings = Timings()
            let args = ActArgs(
                task: task, treeFile: nil, image: nil, threshold: 0.9, noVision: true, shortlist: nil,
                model: URL(fileURLWithPath: "/model"), litertLib: nil, dispatchDir: nil
            )
            return try cascadeDecide(
                args, elements: [toggle("Mute", on)], frontApp: nil, model: &model, timings: &timings,
                totalStarted: DispatchTime.now()
            ).actions.first
        }
        guard case .click? = try decide(true) else { Issue.record("no click"); return }
        guard case .answer("Mute is already off.")? = try decide(false) else { Issue.record("no answer"); return }
    }

    @Test("A control without a label is named by the text on its line")
    func lineLabels() {
        let texts = [
            (text: "Secondary click", x: 1493.0, y: 718.0, height: 16.0),
            (text: "Tap to click", x: 1493.0, y: 757.0, height: 16.0),
            (text: "Tap with one finger", x: 1493.0, y: 775.0, height: 14.0),
        ]
        #expect(lineLabel(of: (1905, 757, 16), texts: texts) == "Tap to click")
        #expect(lineLabel(of: (1905, 840, 16), texts: texts) == nil)
        #expect(lineLabel(of: (1400, 757, 16), texts: texts) == nil)
    }
}

@Suite struct ExploringTests {
    private func list(_ labels: [String], above: Bool, below: Bool) -> [Element] {
        let area = ScrollArea(x: 20, y: 100, width: 200, height: 300, above: above, below: below)
        return labels.enumerated().map { item($1, y: 100 + Double($0) * 30, area: area) }
    }
    private func scrolled(_ step: NextStep) -> Direction? {
        if case .scroll(let direction, _) = step { return direction }
        return nil
    }

    @Test("What is not on screen is looked for: down, or up from the end")
    func directions() throws {
        let goal = "Open the Trackpad settings"
        #expect(scrolled(try next(goal, [], list(["Wi-Fi", "Sound"], above: false, below: true))) == .down)
        #expect(scrolled(try next(goal, ["scroll down 1"], list(["Mouse"], above: true, below: true))) == .down)
        #expect(isStuck(try next(goal, ["scroll down 1"], list(["Printers"], above: true, below: false))))
        #expect(scrolled(try next(goal, [], list(["Printers"], above: true, below: false))) == .up)
        #expect(scrolled(try next(goal, ["scroll up 1"], list(["Sound"], above: true, below: true))) == .up)
        #expect(isStuck(try next(goal, [], list(["Wi-Fi"], above: false, below: false))))
    }

    @Test("It gives up after a few pages, and never looks around for other requests")
    func limits() throws {
        let long = list(["A", "B"], above: true, below: true)
        #expect(isStuck(try next("Open the Trackpad settings", Array(repeating: "scroll down 1", count: 6), long)))
        #expect(isStuck(try next("Export this to a spreadsheet", [], long)))
        #expect(isStuck(try next("Open it", [], long)))
    }

    @Test("A pick after only looking around has to be as sure as a first one")
    func sureness() throws {
        let screen = list(["Mouse"], above: true, below: false)
        #expect(clicked(try next("Open the Trackpad settings", ["scroll down 1"], screen, pick: "Mouse", p: 0.7)) == nil)
        #expect(clicked(try next("Open the Mouse settings", ["scroll down 1"], screen, pick: "Mouse", p: 0.95)) == "Mouse")
    }

    @Test("Load more goes on with the list, and Close issue is not opening one")
    func loadMore() throws {
        let goal = "Open the issue about the crash on launch"
        let list = [item("Dark mode flickers", "AXLink"), item("Load more", "AXButton")]
        #expect(clicked(try next(goal, ["open Safari"], list)) == "Load more")
        #expect(clicked(try next(goal, ["open Safari", "click Load more"], list)) == "Load more")
        let page = [item("Close issue", "AXButton")]
        #expect(isComplete(try next(goal, ["open Safari", "click Crash on launch after update"], page, pick: "Close issue")))
        #expect(clicked(try next("Look at the draft", ["click Drafts"], [item("Discard draft", "AXButton")], pick: "Discard draft")) == nil)
    }
}
