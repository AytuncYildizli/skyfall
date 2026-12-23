import Foundation
import Testing
import SkyfallCore
@testable import SkyfallSession

/// Answering the questions Skyfall asks, by voice, typed or with the buttons.
@Suite struct QuestionTests {
    private static let names = ["Owala SmoothSip Travel Coffee Cup", "DOWAN Coffee Mugs, Black", "YETI Rambler Tumbler"]

    /// Three products side by side, each with its own "Add to cart".
    private func shop(_ label: String = "Add to cart") throws -> LiveHarness {
        let lines = Self.names.enumerated().flatMap { index, name in
            ["AXLink|\(name)|\(100 + index * 220)|300|190|40", "AXButton|\(label)|\(100 + index * 220)|400|190|24"]
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("skyfall-shop-\(UUID().uuidString).txt")
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        let model = FakeModel()
        model.picker = { elements, _ in elements.firstIndex { $0.label == label } }
        let harness = LiveHarness(tree: url, elements: try parseTreeFile(url), appName: "Shop", model: model)
        harness.driver.screenFollowUpProvider = { _, _ in .complete }
        return harness
    }

    private func done(_ harness: LiveHarness, _ count: Int) async throws {
        try await harness.collector.waitUntil { events in
            events.filter { if case .responseDone = $0 { true } else { false } }.count >= count
        }
    }

    private func ask(_ harness: LiveHarness, _ request: String = "Click the Add to cart button") async throws {
        harness.enableLive()
        harness.driver.submitRequest(request)
        try await done(harness, 1)
        #expect(harness.collector.all.lastProposedAction()?.kind == .ask)
        #expect(!harness.postedAnything())
    }

    private func requests(_ harness: LiveHarness) -> [String] {
        harness.collector.all.compactMap { if case let .requestStarted(_, text) = $0 { text } else { nil } }
    }

    @Test("Naming the item clicks its own button", arguments: [
        ("The Owala cup.", 195.0), ("the black one", 415), ("Um, the one from YETI", 635),
    ])
    func naming(answer: String, x: Double) async throws {
        let harness = try shop()
        try await ask(harness)
        harness.driver.routeFinal(answer)
        try await done(harness, 2)
        let action = harness.collector.all.lastProposedAction()
        #expect(action?.kind == .click)
        #expect(action?.point?.x == CGFloat(x))
        #expect(harness.postedAnything())
        #expect(harness.collector.all.lastResponse() == .completed)
    }

    @Test("The rest of the request goes on after the answer")
    func goesOn() async throws {
        let harness = try shop()
        let seen = Seen()
        harness.driver.screenFollowUpProvider = { goal, history in
            seen.add(goal, history)
            return .complete
        }
        try await ask(harness, "Click Add to cart and then open the cart")
        harness.driver.submitRequest("the Owala cup")
        try await done(harness, 2)
        #expect(seen.goal == "Click Add to cart and then open the cart")
        #expect(seen.history.count == 1)
    }

    @Test("An answer that fits none of them, or yes, keeps the question open")
    func staysOpen() async throws {
        let harness = try shop()
        try await ask(harness)
        harness.driver.submitRequest("the yellow one")
        try await done(harness, 2)
        #expect(harness.collector.all.lastProposedAction()?.kind == .ask)
        #expect(harness.driver.consumeAnswer("Yes."))
        #expect(!harness.postedAnything())
        harness.driver.submitRequest("the YETI tumbler")
        try await done(harness, 3)
        #expect(harness.collector.all.lastProposedAction()?.point?.x == 635)
    }

    @Test("No drops the question: a name said later is not an answer")
    func dropped() async throws {
        let harness = try shop()
        try await ask(harness)
        #expect(harness.session.answerQuestion(yes: false))
        #expect(harness.session.answerQuestion(yes: true) == false)
        try await harness.collector.waitUntil { $0.lastProposedAction()?.kind == .decline }
    }

    @Test("A choice to delete still waits for a click on Confirm")
    func irreversible() async throws {
        let harness = try shop("Delete")
        try await ask(harness, "Click the Delete button")
        harness.driver.submitRequest("the Owala cup")
        try await harness.collector.waitUntil { $0.contains { if case .confirmRequest = $0 { true } else { false } } }
        #expect(!harness.postedAnything())
    }

    @Test("The Yes and No buttons do what saying it does")
    func buttons() async throws {
        for yes in [true, false] {
            let model = FakeModel()
            model.decideResult = ModelDecision(index: 0, p: 0.97)
            model.shuffledResult = ModelDecision(index: 1, p: 0.97)
            let tree = SkyfallCore.repoRoot().appendingPathComponent("bench/everyday/safari_tree.txt")
            let harness = LiveHarness(tree: tree, elements: try parseTreeFile(tree), appName: "Safari", model: model)
            harness.session.setActingPolicy(.showOnly)
            harness.driver.submitRequest("Open the weather forecast")
            try await done(harness, 1)
            #expect(isYesNoQuestion(harness.collector.all.lastProposedAction()?.question ?? ""))
            #expect(harness.session.answerQuestion(yes: yes))
            if yes {
                try await harness.collector.waitUntil { _ in self.requests(harness).count == 2 }
                #expect(requests(harness)[1].hasPrefix("click "))
            } else {
                try await harness.collector.waitUntil { $0.lastProposedAction()?.kind == .decline }
                #expect(requests(harness).count == 1)
            }
        }
    }

    /// "Did you mean …?", waiting for its answer.
    private func askedYesOrNo() async throws -> LiveHarness {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 1, p: 0.97)
        let tree = SkyfallCore.repoRoot().appendingPathComponent("bench/everyday/safari_tree.txt")
        let harness = LiveHarness(tree: tree, elements: try parseTreeFile(tree), appName: "Safari", model: model)
        harness.session.setActingPolicy(.showOnly)
        harness.driver.submitRequest("Open the weather forecast")
        try await done(harness, 1)
        #expect(isYesNoQuestion(harness.collector.all.lastProposedAction()?.question ?? ""))
        return harness
    }

    @Test("A typed yes or no answers the question", arguments: ["yes", "No"])
    func typed(answer: String) async throws {
        let harness = try await askedYesOrNo()
        #expect(harness.driver.replaceRequest(answer))
        if answer == "yes" {
            try await harness.collector.waitUntil { _ in self.requests(harness).count == 2 }
            #expect(requests(harness)[1].hasPrefix("click "))
        } else {
            try await harness.collector.waitUntil { $0.lastProposedAction()?.kind == .decline }
            #expect(requests(harness).count == 1)
        }
    }

    @Test("Closing the question's card drops the question")
    func closedCard() async throws {
        let harness = try await askedYesOrNo()
        harness.driver.dismissQuestion()
        #expect(!harness.driver.consumeAnswer("Yes."))
        #expect(!harness.session.answerQuestion(yes: true))
        #expect(requests(harness).count == 1)
    }

    @Test("A request stopped before its question came up leaves none behind")
    func stoppedWhileDeciding() async throws {
        let model = FakeModel()
        model.decideResult = ModelDecision(index: 0, p: 0.97)
        model.shuffledResult = ModelDecision(index: 1, p: 0.97)
        let gate = DispatchSemaphore(value: 0)
        model.gate = gate
        let tree = SkyfallCore.repoRoot().appendingPathComponent("bench/everyday/safari_tree.txt")
        let harness = LiveHarness(tree: tree, elements: try parseTreeFile(tree), appName: "Safari", model: model)
        harness.session.setActingPolicy(.showOnly)
        harness.driver.submitRequest("Open the weather forecast")
        try await harness.collector.waitUntil(timeout: 15) { events in
            events.allSteps().contains { $0.contains { $0.status == .current && $0.detail == "model" } }
        }
        harness.session.globalStop()
        for _ in 0..<8 { gate.signal() }
        try await done(harness, 1)
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(!harness.driver.consumeAnswer("yes"))
        #expect(requests(harness).count == 1)
    }

    @Test("A plan stopped while its next step is decided leaves no question behind")
    func stoppedDuringFollowUp() async throws {
        let harness = try shop()
        try await ask(harness, "Click Add to cart and then open the cart")
        let gate = AsyncStream<Void>.makeStream()
        let asked = AsyncStream<Void>.makeStream()
        harness.driver.screenFollowUpProvider = { goal, _ in
            asked.continuation.finish()
            for await _ in gate.stream {}
            return .act(Decision(task: goal, stage: .rule, actions: [.ask(question: "Did you mean Cart?")]))
        }
        harness.driver.submitRequest("the Owala cup")
        for await _ in asked.stream {}
        harness.session.globalStop()
        gate.continuation.finish()
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(harness.collector.all.lastResponse() == .cancelled)
        #expect(harness.collector.all.lastProposedAction()?.kind != .ask)
        #expect(!harness.driver.consumeAnswer("yes"))
    }

    @Test("A request of its own is not taken for an answer")
    func newRequests() {
        for text in ["Open Safari", "scroll down", "Search for mugs", "What time is it", "Add milk to my list", "one", "the"] {
            #expect(!namesChoice(text), "\(text)")
        }
        for text in ["The Owala cup.", "Owala", "I meant the black one", "YETI Rambler"] { #expect(namesChoice(text), "\(text)") }
    }

    @Test("The name is read back from the question; only yes/no questions get buttons")
    func wording() async throws {
        let harness = try shop()
        try await ask(harness)
        let question = harness.collector.all.lastProposedAction()?.question ?? ""
        #expect(twinLabel(inQuestion: question) == "Add to cart")
        #expect(!isYesNoQuestion(question))
        #expect(!isYesNoQuestion("Which app did you mean?"))
        #expect(isYesNoQuestion("Did you mean Star? Reply yes or no."))
    }

    @Test("An unclear address is asked about and nothing is opened")
    func address() async throws {
        let harness = try shop()
        harness.enableLive()
        harness.driver.routeFinal("Openfoobar.com")
        try await done(harness, 1)
        #expect(harness.collector.all.lastProposedAction()?.kind == .ask)
        #expect(harness.collector.all.lastProposedAction()?.question?.contains("openfoobar.com") == true)
        #expect(!harness.postedAnything())
    }

    @Test("A question stays on the card long enough to answer it")
    func lingers() {
        var snapshot = SessionSnapshot()
        snapshot.apply(.requestStarted(id: "1", text: "Click Add to cart"))
        snapshot.apply(.proposedAction(ProposedAction(action: .ask(question: "Which app did you mean?"), p: nil, stage: .rule, needsConfirmation: false)))
        snapshot.apply(.responseDone(.completed))
        #expect(snapshot.isActive(now: Date().addingTimeInterval(20)))
        #expect(!snapshot.isActive(now: Date().addingTimeInterval(40)))
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (String, [String]) = ("", [])
    var goal: String { lock.withLock { value.0 } }
    var history: [String] { lock.withLock { value.1 } }
    func add(_ goal: String, _ history: [String]) { lock.withLock { value = (goal, history) } }
}
