import Foundation
import Testing
@testable import SkyfallCore

private func item(
    _ label: String, role: String = "AXButton", x: Double = 10, y: Double = 10, enabled: Bool = true
) -> Element {
    Element(id: "?", role: role, label: label, x: x, y: y, width: 40, height: 20, enabled: enabled)
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    @discardableResult func next() -> Int { lock.withLock { count += 1; return count } }
}

/// Scores by label: picks the element with `wanted`, else none.
private final class LabelModel: Model, @unchecked Sendable {
    let wanted: String
    var agrees = true
    private(set) var calls: [String] = []
    private(set) var tasks: [String] = []
    private(set) var generated = 0
    init(_ wanted: String) { self.wanted = wanted }

    var name: String { "label" }
    var loadMs: Double { 0 }
    func ensureReady() throws -> Double { calls.append("ready"); return 0 }
    func prepare(_ elements: [ModelElement]) throws -> Double { calls.append("prepare"); return 0 }
    func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        calls.append("decide")
        tasks.append(task)
        #expect(elements.count <= maxModelIds)
        return ModelDecision(index: elements.firstIndex { $0.label == wanted }, p: 0.97)
    }
    func decideShuffled(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        ModelDecision(index: agrees ? elements.firstIndex { $0.label == wanted } : nil, p: 0.97)
    }
    func ground(image: URL, target: String) throws -> GroundPoint { GroundPoint(y: 0, x: 0) }
    func prepareRouter(appName: String?, summary: String) throws -> Double { 0 }
    var routed: Route = .click
    func route(_ task: String) throws -> RouteDecision { RouteDecision(route: routed, p: 0.95) }
    func generate(_ prompt: String, maxTokens: Int) throws -> String { generated += 1; return "not on this screen" }
    func verify(label: String, role: String, task: String) throws -> VerifyResult {
        VerifyResult(text: "yes", pYes: 0.95, firstTokenMs: 0, totalMs: 0)
    }
}

@Suite struct TreeFreshnessTests {
    @Test("One app's cached tree is never served for another app")
    func cacheIsKeyedByApp() throws {
        let walks = Counter()
        let freshness = TreeFreshness { pid, _ in
            walks.next()
            return LiveTree(app: ("App \(pid)", pid), elements: [item("From \(pid)")], walkMs: 1)
        }
        #expect(try freshness.liveTree(frontPid: 900_001, excludePid: nil).tree.elements[0].label == "From 900001")
        #expect(try freshness.liveTree(frontPid: 900_001, excludePid: nil).cached)
        let other = try freshness.liveTree(frontPid: 900_002, excludePid: nil)
        #expect(!other.cached)
        #expect(other.tree.elements[0].label == "From 900002")
        #expect(walks.value == 2)
    }

    @Test("A change that arrives during the walk leaves the cache stale")
    func changeDuringWalkIsKept() throws {
        let box = Box()
        let walks = Counter()
        let freshness = TreeFreshness { pid, _ in
            if walks.next() == 1 { box.freshness?.noteChange() }
            return LiveTree(app: ("App", pid), elements: [], walkMs: 1)
        }
        box.freshness = freshness
        #expect(try !freshness.liveTree(frontPid: 900_001, excludePid: nil).cached)
        #expect(try !freshness.liveTree(frontPid: 900_001, excludePid: nil).cached)
        #expect(try freshness.liveTree(frontPid: 900_001, excludePid: nil).cached)
        #expect(walks.value == 2)
    }

    private final class Box: @unchecked Sendable { weak var freshness: TreeFreshness? }
}

@Suite struct ScreenCandidateTests {
    private var filler: [Element] { (0..<120).map { item("Row \($0)", y: 10 + Double($0)) } }

    @Test("A button that says the same in other words reaches the model")
    func synonymsRank() {
        let screen = screenCandidates(filler + [item("Log Off")], task: "sign out")
        #expect(screen.top[0].label == "Log Off")
        #expect(screen.top.count == maxModelIds)
        #expect(screen.top.count + screen.overflow.count == 121)
    }

    @Test("Shared filler words do not outrank a real match")
    func stopWordsDoNotCount() {
        let noise = (0..<60).map { item("the one in the \($0)") }
        let screen = screenCandidates(noise + [item("Archive")], task: "archive the thing in the middle")
        #expect(screen.top.contains { $0.label == "Archive" })
    }

    @Test("A text field on a large page stays in reach")
    func fieldsStay() {
        let screen = screenCandidates(filler + [item("Szukaj", role: "AXTextField")], task: "look up flights")
        #expect(screen.top.contains { $0.label == "Szukaj" })
    }

    private func click(_ task: String, _ elements: [Element], _ model: LabelModel) throws -> Decision {
        let screen = screenCandidates(elements, task: task)
        var args = ActArgs(
            task: task, treeFile: nil, image: nil, threshold: 0.5, noVision: true, shortlist: nil,
            model: URL(fileURLWithPath: "/none"), litertLib: nil, dispatchDir: nil
        )
        args.overflow = screen.overflow
        var any: (any Model)? = model
        var timings = Timings()
        return try cascadeDecide(
            args, elements: screen.top, frontApp: FrontAppInfo(name: "Test", bundleId: nil),
            model: &any, timings: &timings, totalStarted: DispatchTime.now()
        )
    }

    @Test("A target outside the first 51 elements is still found")
    func overflowIsScored() throws {
        let decision = try click("tap the odd widget", filler + [item("Zebra")], LabelModel("Zebra"))
        #expect(decision.element?.label == "Zebra")
        guard case .click? = decision.actions.first else { Issue.record("no click"); return }
    }

    @Test("An overflow pick the shuffled check rejects is not clicked")
    func overflowKeepsSafety() throws {
        let model = LabelModel("Zebra")
        model.agrees = false
        let decision = try click("tap the odd widget", filler + [item("Zebra")], model)
        guard case .ask? = decision.actions.first else { Issue.record("expected an ask"); return }
    }

    @Test("Relocation follows a unique control and refuses look-alikes")
    func relocation() {
        let target = item("Send", x: 100)
        guard case .found(let moved) = relocate(target, in: [item("Send", x: 400), item("Cancel")])
        else { Issue.record("unique move not followed"); return }
        #expect(moved.x == 400)
        guard case .ambiguous = relocate(target, in: [item("Send", x: 400), item("Send", x: 700)])
        else { Issue.record("look-alikes accepted"); return }
        guard case .missing = relocate(target, in: [item("Sent", x: 100)])
        else { Issue.record("another label accepted"); return }
    }

    @Test("A decision is refreshed by the control's identity, not its position in the list")
    func refreshFollowsTheElement() throws {
        var send = item("Send", x: 100)
        send.id = "A"
        let decision = Decision(
            task: "send it", stage: .model, element: send,
            actions: [.click(element: send, x: 120, y: 20)]
        )
        // Something else is first now; "Send" moved down the list and across.
        let fresh = [item("Delete everything", x: 100), item("Send", x: 300)]
        var model: (any Model)? = LabelModel("Send")
        var timings = Timings()
        let args = ActArgs(
            task: "send it", treeFile: nil, image: nil, threshold: 0.5, noVision: true, shortlist: nil,
            model: URL(fileURLWithPath: "/none"), litertLib: nil, dispatchDir: nil
        )
        let refreshed = try #require(try refreshDecision(
            decision, freshElements: fresh, args: args, model: &model, timings: &timings
        ))
        #expect(refreshed.element?.label == "Send")
        #expect(refreshed.click?.x == 320)
        #expect(!refreshed.needsConfirmation)
        #expect(try refreshDecision(
            decision, freshElements: [item("Delete everything")], args: args,
            model: &model, timings: &timings
        ) == nil)
    }
}

@Suite struct DeclinedClickTests {
    private func decide(_ task: String, _ model: LabelModel, vision: Bool = true) throws -> Decision {
        model.routed = .decline
        var any: (any Model)? = model
        var timings = Timings()
        return try cascadeDecide(
            ActArgs(
                task: task, treeFile: nil,
                image: repoRoot().appendingPathComponent("tests/fixtures/bench-ui.png"),
                threshold: 0.5, noVision: !vision, shortlist: nil,
                model: URL(fileURLWithPath: "/none"), litertLib: nil, dispatchDir: nil
            ),
            elements: [item("Archive"), item("Zebra")], frontApp: nil, model: &any,
            timings: &timings, totalStarted: DispatchTime.now()
        )
    }

    @Test("A declined click still finds an element of the tree")
    func findsTheElement() throws {
        #expect(try decide("click the zebra picture there", LabelModel("Zebra")).element?.label == "Zebra")
    }

    @Test("A declined click looks at the screen, and the point must be confirmed")
    func confirmsThePoint() throws {
        let decision = try decide("click the cat photo", LabelModel("nothing here"))
        #expect(decision.stage == .vision)
        #expect(decision.needsConfirmation)
        #expect(try decide("click the cat photo", LabelModel("nothing here"), vision: false).visionSkipped)
    }

    @Test("Other declines stay declines")
    func othersDecline() throws {
        guard case .decline? = try decide("book me a flight to Rome", LabelModel("nothing here")).actions.first
        else { Issue.record("expected a decline"); return }
    }
}

@Suite struct InstantFirstTests {
    @Test("An instant command never touches a warm model")
    func instantSkipsTheModel() throws {
        let model = LabelModel("x")
        var any: (any Model)? = model
        var timings = Timings()
        let decision = try cascadeDecide(
            ActArgs(
                task: "scroll down", treeFile: nil, image: nil, threshold: 0.5, noVision: true,
                shortlist: nil, model: URL(fileURLWithPath: "/none"), litertLib: nil, dispatchDir: nil
            ),
            elements: [item("Search")], frontApp: nil, model: &any, timings: &timings,
            totalStarted: DispatchTime.now()
        )
        #expect(decision.stage == .rule)
        #expect(model.calls.isEmpty)
    }
}

/// The planner's rules: what it decides without asking the model.
@Suite struct NextStepRuleTests {
    private func covered(_ goal: String, _ done: [String], _ app: String) -> Bool {
        isCovered(goal: goal, done: done, appName: app)
    }

    @Test("A request is finished only when its own words are accounted for")
    func coverage() {
        #expect(covered("Show me my drafts", ["click Drafts"], "Mail"))
        #expect(covered("Show my documents folder", ["click Documents"], "Finder"))
        #expect(covered("Star this repository", ["click Star"], "Safari"))
        #expect(!covered("Forward the shipping confirmation", ["click Shipping confirmation"], "Mail"))
        #expect(!covered("Copy the newest receipts into a folder", ["click Receipt 1"], "Finder"))
        // Another app still to open.
        #expect(!covered("Look at my downloads and then open notes", ["click Downloads"], "Finder"))
        // A step that has nothing to do with the request finishes nothing.
        #expect(!covered("Book a table", ["click Actions"], "Safari"))
        #expect(!covered("Open it", [], "Safari"))
    }

    @Test("A request splits into parts, but not inside the text to type")
    func parts() {
        #expect(goalParts("Open mail and reply to the invoice", payload: nil)
            == ["Open mail", "reply to the invoice"])
        #expect(goalParts("Open notes, then add milk and eggs", payload: "milk and eggs")
            == ["Open notes", "add milk and eggs"])
    }

    @Test("The model is asked for the open part in the trained form, never with history")
    func asksThePart() throws {
        let model = LabelModel("Reply")
        let step = try planNextStep(
            goal: "Open mail and reply to the invoice", done: ["open Mail", "click Invoice"],
            elements: [item("Invoice"), item("Reply")], appName: "Mail", model: model
        ).step
        guard case .click(let element) = step else { Issue.record("no click"); return }
        #expect(element.label == "Reply")
        #expect(model.tasks == ["reply to the invoice"])
    }

    @Test("A named button is not finished by typing or by another click")
    func namedButton() throws {
        let goal = "Type red shoes into the name field and then click search"
        let model = LabelModel("Search")
        func step(_ done: [String]) throws -> NextStep {
            try planNextStep(goal: goal, done: done, elements: [item("Search")], appName: "Test", model: model).step
        }
        // Found live: this pressed Return and reported success.
        guard case .click(let element) = try step(["type \"red shoes\" into Name Field"])
        else { Issue.record("search was not clicked"); return }
        #expect(element.label == "Search")
        guard case .complete = try step(["type \"red shoes\" into Name Field", "click Search"])
        else { Issue.record("not finished"); return }
    }

    @Test("A button already clicked is not read as text to type")
    func clickedIsNotText() throws {
        // LabelModel's `generate` answer would be no payload; asking at all
        // is the mistake, so count on the click that has to come instead.
        let model = LabelModel("Search")
        let step = try planNextStep(
            goal: "Add one and then click search", done: ["click Add One"],
            elements: [item("Add One"), item("Search")], appName: "Test", model: model
        ).step
        guard case .click(let element) = step else { Issue.record("no click"); return }
        #expect(element.label == "Search")
        #expect(model.generated == 0)
    }

    @Test("Only an explicit then splits off the first part")
    func leading() {
        #expect(leadingPart("Select receipt 2 and then move it to the trash") == "Select receipt 2")
        #expect(leadingPart("Add milk and eggs") == nil)
        #expect(leadingPart("Type \"now and then\"") == nil)
    }

    @Test("A typed search is submitted, a typed note is not")
    func submits() throws {
        let model = LabelModel("none of them")
        func step(_ goal: String, _ done: [String]) throws -> NextStep {
            try planNextStep(goal: goal, done: done, elements: [item("Search")], appName: "Test", model: model).step
        }
        guard case .press(let combo) = try step("Search for red shoes", ["type \"red shoes\""])
        else { Issue.record("search not submitted"); return }
        #expect(combo.key == "return")
        guard case .complete = try step("Write red shoes", ["type \"red shoes\""])
        else { Issue.record("note not finished"); return }
    }

    @Test("A typed message that was asked to be sent is submitted with Return")
    func sendsMessage() throws {
        // 26 Dec 2026 19:09: "Send a message say where are you" typed the text
        // into WhatsApp and finished without sending it.
        let model = LabelModel("none of them")
        func step(_ goal: String, _ done: [String]) throws -> NextStep {
            try planNextStep(goal: goal, done: done, elements: [item("Send")], appName: "WhatsApp", model: model).step
        }
        for goal in ["Send a message say where are you", "Send a message saying where are you"] {
            guard case .press(let combo) = try step(goal, ["type \"where are you\""])
            else { Issue.record("\(goal): message not sent"); continue }
            #expect(combo.key == "return")
            guard case .complete = try step(goal, ["type \"where are you\"", "press Return"])
            else { Issue.record("\(goal): not finished after Return"); continue }
        }
    }
}
