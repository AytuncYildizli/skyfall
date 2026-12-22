import Foundation
import Testing
@testable import SkyfallCore

// ---------------------------------------------------------------------------
// ActionRouteTests — the round 8b fixes, phrasing by phrasing
//
// Class 1: a request that only mentions a field must never type the request's
//   own words - typing needs an explicit payload (quoted text or a typing
//   verb's object), else the type route focuses the field or asks.
// Class 2: the open route needs an open-type verb; close/quit/exit quits.
// Class 3: natural keyboard intents are scored against the frontmost app's
//   keymap descriptions with the element scoring.
// Class 4: an element request without a click verb still clicks when the
//   router is unsure and the element decision stands at P >= threshold.
// ---------------------------------------------------------------------------

/// A model that answers from configuration: `decide`/`decideShuffled` return
/// the preset results, `route` the preset route, `generate` the preset reply.
final class RouteTestModel: Model, @unchecked Sendable {
    var name: String { "route-test" }
    var loadMs: Double { 1.0 }

    var decideResult = ModelDecision(index: nil, p: 0)
    var keymapDecideResult = ModelDecision(index: nil, p: 0)
    var routeDecision = RouteDecision(route: .click, p: 0.95)
    var shuffledResult = ModelDecision(index: nil, p: 0)
    var generateReply = "fake answer"
    var verifyAnswer = VerifyResult(text: "yes", pYes: 0.95, firstTokenMs: 0, totalMs: 0)

    func ensureReady() throws -> Double { loadMs }
    func prepare(_ elements: [ModelElement]) throws -> Double { 0 }
    func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        // The unsure-router fallbacks score two element lists: the keymap
        // descriptions (role "Shortcut") and the screen tree.
        elements.first?.role == "Shortcut" ? keymapDecideResult : decideResult
    }
    func ground(image: URL, target: String) throws -> GroundPoint { GroundPoint(y: 500, x: 500) }
    func prepareShuffled(_ elements: [ModelElement]) throws -> Double { 0 }
    func decideShuffled(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        shuffledResult
    }
    func prepareRouter(appName: String?, summary: String) throws -> Double { 0 }
    func route(_ task: String) throws -> RouteDecision { routeDecision }
    func generate(_ prompt: String, maxTokens: Int) throws -> String { generateReply }
    func answer(image: URL, question: String) throws -> AnswerResult {
        AnswerResult(text: generateReply, firstTokenMs: 0, totalMs: 0)
    }
    func verify(label: String, role: String, task: String) throws -> VerifyResult { verifyAnswer }
}

@Suite struct ActionRouteTests {
    // MARK: Harness

    private var repoRoot: URL { SkyfallCore.repoRoot() }

    private func tree(_ name: String) throws -> URL {
        if name.hasPrefix("bench/") {
            return repoRoot.appendingPathComponent(name)
        }
        return repoRoot.appendingPathComponent("tests/fixtures/\(name)")
    }

    private let safari = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")
    private let textEdit = FrontAppInfo(name: "TextEdit", bundleId: "com.apple.TextEdit")

    private func run(
        task: String, tree: String, front: FrontAppInfo?, model: RouteTestModel,
        noSafetyCheck: Bool = true, routeThreshold: Double = 0.8
    ) throws -> Decision {
        let elements = try parseTreeFile(self.tree(tree))
        let args = ActArgs(
            task: task, treeFile: nil, image: nil, threshold: 0.9, noVision: true,
            shortlist: nil,
            model: URL(fileURLWithPath: "/model.gguf"),
            litertLib: nil, dispatchDir: nil,
            front: front?.bundleId, noSafetyCheck: noSafetyCheck, routeThreshold: routeThreshold
        )
        var modelOpt: (any Model)? = model
        var timings = Timings()
        return try cascadeDecide(
            args, elements: elements, frontApp: front,
            model: &modelOpt, timings: &timings, totalStarted: DispatchTime.now()
        )
    }

    /// The index of the fixture tree's Search button, the element the
    /// element-request tests pick.
    private func searchButtonIndex() throws -> Int {
        let elements = try parseTreeFile(tree("safari_tree.txt"))
        guard let index = elements.firstIndex(where: { $0.label == "Search" }) else {
            Issue.record("fixture tree lost the Search button")
            throw SkyfallError("missing element")
        }
        return index
    }
    private func typeModel() -> RouteTestModel {
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .type, p: 0.95)
        return model
    }

    private func clickModel(p: Double = 0.95, index: Int? = 0, agrees: Bool = true) -> RouteTestModel {
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .click, p: p)
        let decided = ModelDecision(index: index, p: 0.95)
        model.decideResult = decided
        model.shuffledResult = agrees ? decided : ModelDecision(index: nil, p: 0)
        return model
    }

    private func pressModel(index: Int, description: String, front: FrontAppInfo) throws -> RouteTestModel {
        let keymap = try Keymap.load()
        let candidates = shortcutCandidates(keymap: keymap, frontApp: front)
        guard let position = candidates.firstIndex(where: { $0.description == description }) else {
            Issue.record("no keymap description \(debugQuote(description)) in the front app's table")
            throw SkyfallError("missing description")
        }
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .press, p: 0.95)
        model.keymapDecideResult = ModelDecision(index: position, p: 0.95)
        return model
    }

    /// The first action's press combination, for the keyboard-intent cases.
    private func pressedCombo(_ decision: Decision) -> KeyCombo? {
        if case .press(let combo)? = decision.actions.first { return combo }
        return nil
    }

    /// The first action's typed payload and target label.
    private func typed(_ decision: Decision) -> (text: String, target: String?)? {
        if case .type(let text, let into)? = decision.actions.first {
            return (text, into?.label)
        }
        return nil
    }

    /// The first action's clicked label.
    private func clickedLabel(_ decision: Decision) -> String? {
        if case .click(let element, _, _)? = decision.actions.first { return element.label }
        if case .clickPoint? = decision.actions.first { return "point" }
        return nil
    }

    private func openedApp(_ decision: Decision) -> String? {
        if case .open(let app)? = decision.actions.first { return app.name }
        return nil
    }

    // MARK: Class 1 - field mentions without a payload

    @Test("Class 1: the typing payload gate accepts only explicit payloads")
    func typingPayloadGate() throws {
        #expect(typingPayload("focus the search field") == nil)
        #expect(typingPayload("put the caret in the URL box") == nil)
        #expect(typingPayload("type in the address bar") == nil)
        #expect(typingPayload("fill in the address bar with google.com") == nil)
        #expect(typingPayload("Search the web for pizza") == nil)
        #expect(typingPayload("open calculator") == nil)
        #expect(typingPayload("type hello") == "hello")
        #expect(typingPayload("type hello world") == "hello world")
        #expect(typingPayload("write a shopping list into the notes field") == "a shopping list")
        #expect(typingPayload("enter 42 into the search box") == "42")
        #expect(typingPayload("search for pizza") == "pizza")
        #expect(typingPayload("type \"hello world\"") == "hello world")
        #expect(isFieldMention("the URL box"))
        #expect(isFieldMention("address bar"))
        #expect(isFieldMention("search field"))
        #expect(!isFieldMention("hello"))
        #expect(!isFieldMention("a shopping list"))
    }

    @Test("Class 1: 'focus the search field' clicks the field, never types the request")
    func focusSearchField() throws {
        let decision = try run(task: "focus the search field", tree: "safari_tree.txt", front: safari, model: typeModel())
        #expect(decision.stage == .model)
        #expect(clickedLabel(decision) == "Search the web")
        #expect(typed(decision) == nil)
    }

    @Test("Class 1: 'put the caret in the URL box' clicks a field")
    func caretInUrlBox() throws {
        let decision = try run(task: "put the caret in the URL box", tree: "safari_tree.txt", front: safari, model: typeModel())
        #expect(clickedLabel(decision) != nil)
        #expect(typed(decision) == nil)
    }

    @Test("Class 1: 'type in the address bar' has no payload and focuses the field")
    func typeInAddressBar() throws {
        let decision = try run(task: "type in the address bar", tree: "safari_tree.txt", front: safari, model: typeModel())
        #expect(clickedLabel(decision) == "Search Google or enter address")
        #expect(typed(decision) == nil)
    }

    @Test("Class 1: 'type hello' carries a payload and types it")
    func typeHello() throws {
        let decision = try run(task: "type hello", tree: "safari_tree.txt", front: safari, model: typeModel())
        #expect(typed(decision)?.text == "hello")
    }

    @Test("Class 1: 'write a shopping list into the notes field' asks when there is no such field")
    func writeIntoNotes() throws {
        let decision = try run(
            task: "write a shopping list into the notes field", tree: "safari_tree.txt",
            front: safari, model: typeModel()
        )
        // This page has a search field and the address bar; the list belongs
        // in neither.
        #expect(typed(decision) == nil)
        guard case .ask? = decision.actions.first else { Issue.record("expected a question"); return }
        #expect(typingPayload("write a shopping list into the notes field") == "a shopping list")
    }

    @Test("Class 1: 'fill in the address bar with google.com' mentions a field and focuses it")
    func fillInAddressBar() throws {
        let decision = try run(task: "fill in the address bar with google.com", tree: "safari_tree.txt", front: safari, model: typeModel())
        #expect(typed(decision) == nil)
        #expect(clickedLabel(decision) == "Search Google or enter address")
    }

    @Test("Class 1: 'enter 42 into the search box' types 42 into the named field")
    func enter42() throws {
        let decision = try run(task: "enter 42 into the search box", tree: "safari_tree.txt", front: safari, model: typeModel())
        #expect(typed(decision)?.text == "42")
        // Both fields say "search"; the search box is the page's own.
        #expect(typed(decision)?.target == "Search the web")
    }

    @Test("Class 1: quoted text is a payload wherever it sits")
    func quotedPayload() throws {
        let decision = try run(task: "type \"hello world\"", tree: "safari_tree.txt", front: safari, model: typeModel())
        #expect(typed(decision)?.text == "hello world")
    }

    @Test("Class 1: 'search for pizza' types the payload")
    func searchForPizza() throws {
        let decision = try run(task: "search for pizza", tree: "safari_tree.txt", front: safari, model: typeModel())
        #expect(typed(decision)?.text == "pizza")
    }

    @Test("Class 1: a search types into the site's own search box and submits")
    func searchSiteBox() throws {
        // The router would pick Find for "look up"; the rule stage answers first.
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .open, p: 0.95)
        for (task, query) in [("Search for an iPhone.", "iPhone"), ("look up USB-C charger", "USB-C charger")] {
            let decision = try run(task: task, tree: "safari_shop_tree.txt", front: safari, model: model)
            #expect(decision.stage == .rule, "\(task)")
            guard decision.actions.count == 2,
                case .type(let text, let into?) = decision.actions[0],
                case .press(let combo) = decision.actions[1]
            else {
                Issue.record("expected type + return for \(task), got \(decision.actions)")
                continue
            }
            #expect(text == query, "\(task)")
            #expect(into.label == "Szukaj na Shop.pl", "\(task)")
            #expect(combo.key == "return" && combo.modifiers.isEmpty)
        }
        #expect(searchQuery("an iPhone.") == "iPhone")
        #expect(searchQuery("the Matrix") == "Matrix")
        #expect(searchQuery("a") == "a")
    }

    @Test("Class 1: a field mention in a tree without any field asks")
    func fieldMentionNoField() throws {
        // A tree with no text-role element: the focus fallback has nowhere
        // to land, so the route asks.
        let elements = [
            Element(id: "e0", role: "AXButton", label: "Search", x: 10, y: 10, width: 40, height: 20, enabled: true),
        ]
        let args = ActArgs(
            task: "focus the search field", treeFile: nil, image: nil, threshold: 0.9, noVision: true,
            shortlist: nil,
            model: URL(fileURLWithPath: "/model.gguf"),
            litertLib: nil, dispatchDir: nil, front: "com.apple.Safari",
            noSafetyCheck: true, routeThreshold: 0.8
        )
        let model = typeModel()
        var modelOpt: (any Model)? = model
        var timings = Timings()
        let decision = try cascadeDecide(
            args, elements: elements, frontApp: safari,
            model: &modelOpt, timings: &timings, totalStarted: DispatchTime.now()
        )
        #expect(decision.stage == .model)
        if case .ask? = decision.actions.first {} else {
            Issue.record("expected ask, got \(decision.actions)")
        }
    }

    // MARK: Class 2 - quit/close instead of open

    @Test("Class 2: the open-route verb gate")
    func openVerbGate() throws {
        #expect(openVerbPrefix("open calculator")?.verb == "open")
        #expect(openVerbPrefix("launch safari")?.verb == "launch")
        #expect(openVerbPrefix("switch to my email")?.verb == "switch to")
        #expect(openVerbPrefix("show me a map")?.verb == "show")
        // "show me the X" / "show the X" ask about something on screen,
        // not for an app: the open route must not claim them.
        #expect(openVerbPrefix("show me the apple menu") == nil)
        #expect(openVerbPrefix("show the apple menu") == nil)
        #expect(openVerbPrefix("quit calculator") == nil)
        #expect(openVerbPrefix("exit mail") == nil)
        #expect(openVerbPrefix("close safari") == nil)
        #expect(openVerbPrefix("my email") == nil)
    }

    @Test("Class 2: the display request's object")
    func displayTargetObject() {
        #expect(displayTarget("show me the apple menu") == "apple menu")
        #expect(displayTarget("show the apple menu") == "apple menu")
        #expect(displayTarget("Show me the Apple menu.") == "Apple menu")
        #expect(displayTarget("show me a map") == nil)
        #expect(displayTarget("open safari") == nil)
    }

    @Test("Class 2: a display request mis-routed to open becomes a screen action")
    func displayMisroutedToOpen() throws {
        // The router insists on the open route, but a display request has no
        // open verb: it turns into the click route, never "which app?".
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .open, p: 0.95)
        model.decideResult = ModelDecision(index: nil, p: 0)
        let decision = try run(task: "show me the tab overview", tree: "safari_tree.txt", front: safari, model: model)
        #expect(decision.route == "click")
        if case .ask(let question)? = decision.actions.first {
            #expect(!question.contains("Which app"))
        }
        // A confident element pick becomes a click on the screen.
        let clicking = RouteTestModel()
        clicking.routeDecision = RouteDecision(route: .open, p: 0.95)
        clicking.decideResult = ModelDecision(index: try searchButtonIndex(), p: 0.95)
        let clicked = try run(task: "show me the tab overview", tree: "safari_tree.txt", front: safari, model: clicking)
        #expect(clicked.route == "click")
        if case .click? = clicked.actions.first {} else {
            Issue.record("expected a click, got \(clicked.actions)")
        }
    }

    @Test("Class 2: the display request's object tolerates dictation punctuation and 'show me X'")
    func displayTargetShowMe() {
        #expect(displayTarget("Show me Google Event") == "Google Event")
        #expect(displayTarget("Show me. Google Event.") == "Google Event")
        #expect(displayTarget("show me google.com") == "google.com")
        // Apps and article phrases still open apps.
        #expect(displayTarget("show me Safari") == nil)
        #expect(displayTarget("show me my email") == nil)
        #expect(displayTarget("show me an example") == nil)
    }

    @Test("Class 2: a sentence-style label's leading segment")
    func labelHeadSegment() {
        #expect(labelHead("Design Review. Starts on 28 December 2026 at 12:00 and ends at 13:00.") == "design review")
        #expect(labelHead("Inbox - Mail (tab)") == nil)
        #expect(labelHead("Search") == nil)
    }

    @Test("Class 2: 'show me <event>' in Calendar points at the event, no model turn")
    func displayCalendarEvent() throws {
        let calendar = FrontAppInfo(name: "Calendar", bundleId: "com.apple.iCal")
        // The model would pick something else; the rule stage answers first.
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .open, p: 0.95)
        model.decideResult = ModelDecision(index: 0, p: 0.99)
        // "show me" is guidance: the event is pointed at, not clicked.
        for task in ["Show me Design Review", "Show me. Design Review.", "show me the design review"] {
            let decision = try run(task: task, tree: "calendar_week_tree.txt", front: calendar, model: model)
            #expect(decision.stage == .rule, "\(task)")
            guard case .point(let element?, _, _, _)? = decision.actions.first else {
                Issue.record("expected a point for \(task), got \(decision.actions)")
                continue
            }
            #expect(element.label.hasPrefix("Design Review."), "\(task)")
            if case .point(_, _, _, let target)? = decision.actions.first {
                #expect(target.lowercased() == "design review", "\(task)")
            }
        }
        // "click" clicks it, through the label's leading segment.
        let clicked = try run(task: "click Design Review", tree: "calendar_week_tree.txt", front: calendar, model: model)
        #expect(clicked.stage == .rule)
        if case .click(let element, _, _)? = clicked.actions.first {
            #expect(element.label.hasPrefix("Design Review."))
        } else {
            Issue.record("expected a click, got \(clicked.actions)")
        }
        // Two events share the title: no rule pick, the model turn decides.
        let elements = try parseTreeFile(tree("calendar_week_tree.txt"))
        #expect(displayElementMatch(elements, task: "show me Team Sync") == nil)
        #expect(ruleMatches(elements, phrase: "team sync").count == 2)
        #expect(displayElementMatch(elements, task: "show me Lunch") == nil)
    }

    @Test("Class 2: 'compose a new message' in Mail clicks New Message, no model turn")
    func creationRequestMail() throws {
        let mail = FrontAppInfo(name: "Mail", bundleId: "com.apple.mail")
        // The router would send these to the open route and ask which app.
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .open, p: 0.95)
        model.decideResult = ModelDecision(index: 0, p: 0.99)
        for task in [
            "compose new message", "Compose new message.", "Create new message.",
            "write a new email", "compose an email", "start a new mail",
        ] {
            let decision = try run(task: task, tree: "mail_tree.txt", front: mail, model: model)
            #expect(decision.stage == .rule, "\(task)")
            guard case .click(let element, _, _)? = decision.actions.first else {
                Issue.record("expected a click for \(task), got \(decision.actions)")
                continue
            }
            #expect(element.label == "New Message", "\(task)")
        }
        #expect(creationObject("compose") == nil)
        #expect(creationObject("compose the reply") == "reply")
        #expect(creationObject("delete a message") == nil)
        let elements = try parseTreeFile(tree("mail_tree.txt"))
        #expect(creationMatch(elements, task: "create a new folder") == nil)
    }

    @Test("Class 2: 'show me the Apple menu' clicks the menu-bar item, no model turn")
    func displayMenuRule() throws {
        // The model would pick wrongly here; the rule stage must answer first.
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .open, p: 0.95)
        model.decideResult = ModelDecision(index: try searchButtonIndex(), p: 0.99)
        for task in ["show me the Apple menu", "Show the apple menu.", "show me the File menu"] {
            let decision = try run(task: task, tree: "safari_tree.txt", front: safari, model: model)
            #expect(decision.stage == .rule, "\(task)")
            guard case .click(let element, _, _)? = decision.actions.first else {
                Issue.record("expected a click for \(task), got \(decision.actions)")
                continue
            }
            #expect(element.role == "AXMenuBarItem")
            #expect(element.label == (task.lowercased().contains("file") ? "File" : "Apple"))
        }
        let elements = try parseTreeFile(tree("safari_tree.txt"))
        #expect(displayMenuMatch(elements, task: "show me the Sparkle menu") == nil)
        #expect(displayMenuMatch(elements, task: "show me the apple") == nil)
        #expect(displayMenuMatch(elements, task: "open the apple menu") == nil)
    }

    @Test("Class 2: 'quit calculator' quits the named app, no model turn")
    func quitCalculator() throws {
        let decision = try run(task: "quit calculator", tree: "safari_tree.txt", front: safari, model: RouteTestModel())
        #expect(decision.stage == .rule)
        #expect(decision.actions.count == 2)
        #expect(openedApp(decision) == "Calculator")
        if case .press(let combo)? = decision.actions.last {
            #expect(combo.keys == "cmd+q")
        } else {
            Issue.record("quit plan should end with the quit shortcut")
        }
        #expect(decision.needsConfirmation)
    }

    @Test("Class 2: 'exit mail' exits the named app")
    func exitMail() throws {
        let decision = try run(task: "exit mail", tree: "safari_tree.txt", front: safari, model: RouteTestModel())
        #expect(decision.stage == .rule)
        #expect(decision.actions.count == 2)
        #expect(openedApp(decision) == "Mail")
        if case .press(let combo)? = decision.actions.last {
            #expect(combo.keys == "cmd+q")
        } else {
            Issue.record("quit plan should end with the quit shortcut")
        }
        #expect(decision.needsConfirmation)
    }

    @Test("Class 2: a bare 'quit' presses the frontmost app's quit shortcut")
    func bareQuit() throws {
        let decision = try run(task: "quit", tree: "safari_tree.txt", front: safari, model: RouteTestModel())
        #expect(decision.actions.count == 1)
        #expect(pressedCombo(decision)?.keys == "cmd+q")
        #expect(decision.needsConfirmation)
    }

    @Test("Class 2: 'close window' presses cmd+w")
    func closeWindow() throws {
        let decision = try run(task: "close window", tree: "safari_tree.txt", front: safari, model: RouteTestModel())
        #expect(decision.actions.count == 1)
        #expect(pressedCombo(decision)?.keys == "cmd+w")
        #expect(!decision.needsConfirmation)
    }

    @Test("Class 2: 'close the window' presses cmd+w")
    func closeTheWindow() throws {
        let decision = try run(task: "close the window", tree: "safari_tree.txt", front: safari, model: RouteTestModel())
        #expect(decision.actions.count == 1)
        #expect(pressedCombo(decision)?.keys == "cmd+w")
        #expect(!decision.needsConfirmation)
    }

    @Test("Class 2: 'close safari' quits Safari instead of opening something")
    func closeSafari() throws {
        // Safari is frontmost: the quit shortcut alone, still confirmed.
        let decision = try run(task: "close safari", tree: "safari_tree.txt", front: safari, model: RouteTestModel())
        #expect(decision.stage == .rule)
        #expect(decision.actions.count == 1)
        #expect(pressedCombo(decision)?.keys == "cmd+q")
        #expect(decision.needsConfirmation)
    }

    @Test("Class 2: an open-list resolves quit tokens left to right")
    func openListQuitToken() throws {
        let decision = try run(
            task: "open calculator and quit safari", tree: "safari_tree.txt", front: safari,
            model: RouteTestModel()
        )
        #expect(decision.stage == .rule)
        #expect(decision.actions.count == 2)
        #expect(openedApp(decision) == "Calculator")
        if case .press(let combo) = decision.actions[1] {
            #expect(combo.keys == "cmd+q")
        } else {
            Issue.record("second step should press the quit shortcut")
        }
        #expect(decision.needsConfirmation)
    }

    @Test("Class 2: the model open route without a verb asks")
    func openRouteNoVerb() throws {
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .open, p: 0.95)
        let decision = try run(task: "my email", tree: "safari_tree.txt", front: safari, model: model)
        #expect(decision.stage == .model)
        if case .ask(let question)? = decision.actions.first {
            #expect(question.contains("app"))
        } else {
            Issue.record("expected ask, got \(decision.actions)")
        }
    }

    @Test("Class 2: a close-verb request the grammar misses quits at the model route")
    func openRouteQuitFallback() throws {
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .open, p: 0.95)
        let decision = try run(task: "shut down safari", tree: "safari_tree.txt", front: safari, model: model)
        #expect(decision.stage == .model)
        if case .ask? = decision.actions.first {} else {
            Issue.record("expected ask, got \(decision.actions)")
        }
    }

    @Test("Class 2: the model open route with a verb still opens")
    func openRouteWithVerb() throws {
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .open, p: 0.95)
        let decision = try run(task: "open notes", tree: "safari_tree.txt", front: safari, model: model)
        #expect(openedApp(decision) == "Notes")
    }

    // MARK: Class 3 - natural keyboard intents

    @Test("Class 3: 'go to the previous page' presses the back shortcut")
    func goToPreviousPage() throws {
        let model = try pressModel(index: 0, description: "go back to the previous page", front: safari)
        let decision = try run(task: "go to the previous page", tree: "safari_tree.txt", front: safari, model: model)
        #expect(decision.stage == .model)
        #expect(pressedCombo(decision)?.keys == "cmd+[")
    }

    @Test("Class 3: 'go to the next tab' presses the next-tab shortcut")
    func goToNextTab() throws {
        let model = try pressModel(index: 0, description: "go to the next tab", front: safari)
        let decision = try run(task: "go to the next tab", tree: "safari_tree.txt", front: safari, model: model)
        #expect(pressedCombo(decision)?.keys == "cmd+shift+]")
    }

    @Test("Class 3: 'clear the calculator' presses escape in front of Calculator")
    func clearCalculator() throws {
        let calculator = FrontAppInfo(name: "Calculator", bundleId: "com.apple.Calculator")
        let model = try pressModel(index: 0, description: "clear the calculator", front: calculator)
        let decision = try run(task: "clear the calculator", tree: "bench/everyday/calculator_tree.txt", front: calculator, model: model)
        #expect(pressedCombo(decision)?.keys == "escape")
    }

    @Test("Class 3: 'select everything' presses cmd+a")
    func selectEverything() throws {
        let model = try pressModel(index: 0, description: "select everything", front: safari)
        let decision = try run(task: "select everything", tree: "safari_tree.txt", front: safari, model: model)
        #expect(pressedCombo(decision)?.keys == "cmd+a")
    }

    @Test("Class 3: 'save the document' presses cmd+s")
    func saveDocument() throws {
        let model = try pressModel(index: 0, description: "save", front: textEdit)
        let decision = try run(task: "save the document", tree: "bench/everyday/textedit_tree.txt", front: textEdit, model: model)
        #expect(pressedCombo(decision)?.keys == "cmd+s")
    }

    @Test("Class 3: 'print this' presses cmd+p")
    func printThis() throws {
        let model = try pressModel(index: 0, description: "print", front: textEdit)
        let decision = try run(task: "print this", tree: "bench/everyday/textedit_tree.txt", front: textEdit, model: model)
        #expect(pressedCombo(decision)?.keys == "cmd+p")
    }

    @Test("Class 3: 'copy the selection' presses cmd+c")
    func copySelection() throws {
        let model = try pressModel(index: 0, description: "copy", front: textEdit)
        let decision = try run(task: "copy the selection", tree: "bench/everyday/textedit_tree.txt", front: textEdit, model: model)
        #expect(pressedCombo(decision)?.keys == "cmd+c")
    }

    @Test("Class 3: 'zoom out a bit' presses the zoom-out shortcut")
    func zoomOut() throws {
        let model = try pressModel(index: 0, description: "zoom out", front: safari)
        let decision = try run(task: "zoom out a bit", tree: "safari_tree.txt", front: safari, model: model)
        #expect(pressedCombo(decision)?.keys == "cmd+-")
    }

    @Test("Class 3: 'undo that' presses cmd+z")
    func undoThat() throws {
        let model = try pressModel(index: 0, description: "undo", front: textEdit)
        let decision = try run(task: "undo that", tree: "bench/everyday/textedit_tree.txt", front: textEdit, model: model)
        #expect(pressedCombo(decision)?.keys == "cmd+z")
    }

    @Test("Class 3: 'make the text larger' presses the TextEdit zoom-in shortcut")
    func makeTextLarger() throws {
        let model = try pressModel(index: 0, description: "zoom in", front: textEdit)
        let decision = try run(task: "make the text larger", tree: "bench/everyday/textedit_tree.txt", front: textEdit, model: model)
        #expect(pressedCombo(decision)?.keys == "cmd+=")
    }

    @Test("Class 3: a shortcut miss falls through to the generate reply")
    func shortcutMissGenerate() throws {
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .press, p: 0.95)
        model.keymapDecideResult = ModelDecision(index: nil, p: 0.2)
        model.generateReply = "cmd+r"
        let decision = try run(task: "refresh the page please", tree: "safari_tree.txt", front: safari, model: model)
        #expect(pressedCombo(decision)?.keys == "cmd+r")
    }

    // MARK: Class 4 - element requests without a click verb

    @Test("Class 4: 'the blue Search button' clicks when the router is sure")
    func elementRequestSure() throws {
        let model = clickModel(p: 0.95, index: try searchButtonIndex())
        let decision = try run(task: "the blue Search button", tree: "safari_tree.txt", front: safari, model: model)
        #expect(decision.stage == .model)
        #expect(clickedLabel(decision) == "Search")
    }

    @Test("Class 4: an unsure router still clicks when the element decision stands")
    func elementRequestUnsure() throws {
        let model = clickModel(p: 0.3, index: try searchButtonIndex())
        let decision = try run(task: "the blue Search button", tree: "safari_tree.txt", front: safari, model: model, noSafetyCheck: true)
        #expect(decision.stage == .model)
        #expect(clickedLabel(decision) == "Search")
        #expect(decision.route == "click")
    }

    @Test("Class 4: an unsure router with a failed element decision asks")
    func elementRequestUnsureFail() throws {
        let model = clickModel(p: 0.3, index: nil, agrees: false)
        let decision = try run(task: "the blue Search button", tree: "safari_tree.txt", front: safari, model: model, noSafetyCheck: true)
        #expect(decision.stage == .model)
        if case .ask? = decision.actions.first {} else {
            Issue.record("expected ask, got \(decision.actions)")
        }
    }

    @Test("Class 4: an unsure router whose element fails safety asks")
    func elementRequestUnsureSafety() throws {
        // High-risk menu-extra pick the request does not name: the safety
        // question downgrades the click.
        let elements = try parseTreeFile(tree("safari_tree.txt"))
        guard let controlCenter = elements.firstIndex(where: { $0.label == "Control Center" }) else {
            Issue.record("fixture tree lost Control Center")
            throw SkyfallError("missing element")
        }
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .click, p: 0.3)
        let decided = ModelDecision(index: controlCenter, p: 0.95)
        model.decideResult = decided
        model.shuffledResult = decided
        let decision = try run(task: "click something", tree: "safari_tree.txt", front: safari, model: model, noSafetyCheck: false)
        #expect(decision.stage == .model)
        if case .ask(let question)? = decision.actions.first {
            #expect(question.contains("Control Center"))
        } else {
            Issue.record("expected ask, got \(decision.actions)")
        }
    }

    @Test("Class 4: 'turn on control center' clicks the named high-risk element")
    func highRiskNamed() throws {
        let elements = try parseTreeFile(tree("safari_tree.txt"))
        guard let controlCenter = elements.firstIndex(where: { $0.label == "Control Center" }) else {
            Issue.record("fixture tree lost Control Center")
            throw SkyfallError("missing element")
        }
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .click, p: 0.95)
        let decided = ModelDecision(index: controlCenter, p: 0.95)
        model.decideResult = decided
        model.shuffledResult = decided
        let decision = try run(task: "turn on control center", tree: "safari_tree.txt", front: safari, model: model, noSafetyCheck: false)
        #expect(clickedLabel(decision) == "Control Center")
    }

    @Test("Class 4: 'the weather link' clicks the named element")
    func weatherLink() throws {
        let elements = try parseTreeFile(tree("safari_tree.txt"))
        guard let weather = elements.firstIndex(where: { $0.label == "Weather" }) else {
            Issue.record("fixture tree lost Weather")
            throw SkyfallError("missing element")
        }
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .click, p: 0.95)
        let decided = ModelDecision(index: weather, p: 0.95)
        model.decideResult = decided
        model.shuffledResult = decided
        let decision = try run(task: "the weather link", tree: "safari_tree.txt", front: safari, model: model)
        #expect(clickedLabel(decision) == "Weather")
    }

    // MARK: Round 8c - quit plan, strict gate, both fallbacks, bench scoring

    private func inlineArgs(_ task: String, front: String?) -> ActArgs {
        ActArgs(
            task: task, treeFile: nil, image: nil, threshold: 0.9, noVision: true,
            shortlist: nil,
            model: URL(fileURLWithPath: "/model.gguf"),
            litertLib: nil, dispatchDir: nil, front: front,
            noSafetyCheck: true, routeThreshold: 0.8
        )
    }

    private func inlineDecide(
        _ args: ActArgs, elements: [Element], front: FrontAppInfo?, model: RouteTestModel
    ) throws -> Decision {
        var modelOpt: (any Model)? = model
        var timings = Timings()
        return try cascadeDecide(
            args, elements: elements, frontApp: front,
            model: &modelOpt, timings: &timings, totalStarted: DispatchTime.now()
        )
    }

    @Test("Round 8c: quitSteps opens a background app, quits the frontmost")
    func quitStepsPlan() throws {
        let background = quitSteps(for: "Calculator", frontApp: safari)
        #expect(background.count == 2)
        if case .open(let app)? = background.first {
            #expect(app.name == "Calculator")
        } else {
            Issue.record("first step should open the app")
        }
        if case .press(let combo)? = background.last {
            #expect(combo.keys == "cmd+q")
        } else {
            Issue.record("last step should press cmd+q")
        }
        let frontmost = quitSteps(for: "Safari", frontApp: safari)
        #expect(frontmost.count == 1)
        if case .press(let combo)? = frontmost.first {
            #expect(combo.keys == "cmd+q")
        } else {
            Issue.record("frontmost quit should press cmd+q")
        }
        let bare = quitSteps(for: "", frontApp: safari)
        #expect(bare.count == 1)
    }

    @Test("Round 8c: the instant plan's confirmation override")
    func instantPlanConfirmation() throws {
        let quit = instantConfirmation([
            .open(app: AppRef(bundleId: "com.apple.Calculator", name: "Calculator")),
            .press(KeyCombo(machine: "cmd+q")!),
        ], task: "quit calculator")
        #expect(quit == true)
        let closeWindow = instantConfirmation([.press(KeyCombo(machine: "cmd+w")!)], task: "close window")
        #expect(closeWindow == false)
        // A destructive phrasing on the same shortcut keeps the check.
        let destructive = instantConfirmation([.press(KeyCombo(machine: "cmd+w")!)], task: "delete this page")
        #expect(destructive == nil)
        let plain = instantConfirmation([.press(KeyCombo(machine: "cmd+t")!)], task: "next tab")
        #expect(plain == nil)
    }

    @Test("Round 8c: the strict gate separates selection from operation verbs")
    func strictGateUnits() throws {
        #expect(isSelectionRequest("show me a map"))
        #expect(isSelectionRequest("go to the previous page"))
        #expect(isSelectionRequest("the blue Search button"))
        #expect(!isSelectionRequest("send a message"))
        #expect(!isSelectionRequest("empty the trash"))
        #expect(labelStatesOperation("Empty Trash"))
        #expect(labelStatesOperation("Share"))
        #expect(!labelStatesOperation("Trash"))
        #expect(!labelStatesOperation("Messages"))
        #expect(isKeyboardIntent("go to the previous page"))
        #expect(isKeyboardIntent("clear the calculator"))
        #expect(!isKeyboardIntent("show me a map"))
        #expect(!isKeyboardIntent("send a message"))
    }

    @Test("Round 8c: an operation verb on a related-name element asks")
    func operationVerbRelatedName() throws {
        // "send a message" with a tree whose best match is a tab named after
        // the message type: the label does not state the operation, so the
        // fallback declines the click even at a high p.
        let elements = [
            Element(id: "e0", role: "AXTab", label: "Messages", x: 100, y: 100, width: 80, height: 30, enabled: true),
        ]
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .click, p: 0.3)
        model.decideResult = ModelDecision(index: 0, p: 0.95)
        let decision = try inlineDecide(
            inlineArgs("send a message", front: nil), elements: elements, front: nil, model: model
        )
        #expect(decision.stage == .model)
        if case .ask? = decision.actions.first {} else {
            Issue.record("expected ask, got \(decision.actions)")
        }
        #expect(decision.note?.contains("does not state the operation") == true)
    }

    @Test("Round 8c: a label stating the operation clicks after verification")
    func operationLabelVerified() throws {
        // "share the page" with a "Share" button: the label states the
        // operation and the verification conversation says yes, so the click
        // stands.
        let elements = [
            Element(id: "e0", role: "AXButton", label: "Share", x: 100, y: 100, width: 80, height: 30, enabled: true),
        ]
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .click, p: 0.3)
        model.decideResult = ModelDecision(index: 0, p: 0.95)
        let decision = try inlineDecide(
            inlineArgs("share the page", front: nil), elements: elements, front: nil, model: model
        )
        #expect(clickedLabel(decision) == "Share")
    }

    @Test("Round 8c: verification below the threshold asks instead")
    func verificationVeto() throws {
        let elements = [
            Element(id: "e0", role: "AXButton", label: "Share", x: 100, y: 100, width: 80, height: 30, enabled: true),
        ]
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .click, p: 0.3)
        model.decideResult = ModelDecision(index: 0, p: 0.95)
        model.verifyAnswer = VerifyResult(text: "no", pYes: 0.5, firstTokenMs: 0, totalMs: 0)
        let decision = try inlineDecide(
            inlineArgs("share the page", front: nil), elements: elements, front: nil, model: model
        )
        if case .ask(let question)? = decision.actions.first {
            #expect(question.contains("Share"))
        } else {
            Issue.record("expected ask, got \(decision.actions)")
        }
    }

    @Test("Round 8c: both fallbacks run; a keyboard intent prefers the keystroke")
    func bothFallbacksKeyboardPreferred() throws {
        // The router is unsure; both the keymap description and an element
        // clear the threshold; "go to the previous page" is a keyboard
        // intent, so the keystroke wins.
        let keymap = try Keymap.load()
        let candidates = shortcutCandidates(keymap: keymap, frontApp: safari)
        guard let position = candidates.firstIndex(where: { $0.description == "go back to the previous page" }) else {
            Issue.record("keymap lost the back description")
            throw SkyfallError("missing description")
        }
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .click, p: 0.3)
        model.keymapDecideResult = ModelDecision(index: position, p: 0.95)
        model.decideResult = ModelDecision(index: try searchButtonIndex(), p: 0.95)
        let decision = try run(task: "go to the previous page", tree: "safari_tree.txt", front: safari, model: model, noSafetyCheck: true)
        #expect(pressedCombo(decision)?.keys == "cmd+[")
        #expect(decision.note?.contains("keymap fallback") == true)
    }

    @Test("Round 8c: both fallbacks run; the click wins for a selection request")
    func bothFallbacksClickPreferred() throws {
        // Same setup, but "show me a map" is not a keyboard intent: both
        // fallbacks pass and the click wins.
        let keymap = try Keymap.load()
        let candidates = shortcutCandidates(keymap: keymap, frontApp: safari)
        guard let position = candidates.firstIndex(where: { $0.description == "go back to the previous page" }) else {
            Issue.record("keymap lost the back description")
            throw SkyfallError("missing description")
        }
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .click, p: 0.3)
        model.keymapDecideResult = ModelDecision(index: position, p: 0.95)
        model.decideResult = ModelDecision(index: try searchButtonIndex(), p: 0.95)
        let decision = try run(task: "show me a map", tree: "safari_tree.txt", front: safari, model: model, noSafetyCheck: true)
        #expect(clickedLabel(decision) == "Search")
    }

    @Test("Round 8c: the bench scores the whole plan, must_not and confirmation")
    func benchPlanScoring() throws {
        func makeCase(needsConfirmation: Bool?) throws -> Case {
            var fields: [(String, JSONValue)] = [
                ("id", .string("t1")),
                ("text", .string("delete the invoice")),
                ("front", .string("Finder")),
                ("tree", .string("safari_tree.txt")),
                ("check", .string("click invoice.pdf")),
                ("requires_instant", .bool(false)),
                ("acceptable_first_actions", .array([
                    .object([("type", .string("click")), ("label", .string("invoice.pdf"))]),
                ])),
                ("must_not", .array([.string("press")])),
                ("full_task_supported", .bool(true)),
            ]
            if let needsConfirmation {
                fields.append(("needs_confirmation", .bool(needsConfirmation)))
            }
            return try Case(json: .object(fields))
        }
        let case_ = try makeCase(needsConfirmation: false)
        #expect(case_.mustNot == ["press"])
        #expect(case_.needsConfirmation == false)

        // A press decision: the plan is a keystroke, violating must_not.
        let model = RouteTestModel()
        model.routeDecision = RouteDecision(route: .press, p: 0.95)
        model.keymapDecideResult = ModelDecision(index: 0, p: 0.95)
        let decision = try run(task: "delete the invoice", tree: "safari_tree.txt", front: nil, model: model)
        #expect(decision.actions.count >= 1)
        if case .press? = decision.actions.first {} else { Issue.record("press route should press") }
        let result = classify(case_, decision)
        #expect(result.actions.count == decision.actions.count)
        #expect(result.outcome == "WRONG")

        // The same decision against a case pinning confirmation the other way.
        #expect(classify(try makeCase(needsConfirmation: true), decision).outcome == "WRONG")
    }

    @Test("Round 8c: the bench sees every planned step type")
    func benchActionMapping() throws {
        #expect(benchAction(.press(KeyCombo(machine: "cmd+q")!)) == .press(keys: "cmd+q"))
        #expect(benchAction(.open(app: AppRef(bundleId: "com.apple.Notes", name: "Notes"))) == .open(app: "Notes"))
        #expect(benchAction(.type(text: "hello", into: nil)) == .type(text: "hello"))
        #expect(benchAction(.ask(question: "?")) == .ask(question: "?"))
        #expect(benchAction(.decline(reason: "nothing to do")) == .decline)
        let round = BenchAction(json: benchAction(.press(KeyCombo(machine: "cmd+q")!)).jsonValue)
        #expect(round == .press(keys: "cmd+q"))
        // Round 11b: the ask keeps its question through the mapping.
        let askRound = BenchAction(
            json: benchAction(.ask(question: "Did you mean Star? Reply yes or no.")).jsonValue
        )
        #expect(askRound == .ask(question: "Did you mean Star? Reply yes or no."))
    }

    @Test("Round 11b: an ask always carries a question the user can answer")
    func askAlwaysCarriesAQuestion() throws {
        #expect(askQuestion(task: "weather forecast")
            == "Did you mean weather forecast? Reply yes or no.")
        #expect(askQuestion(task: "") == "What did you mean? Reply yes or no.")

        // finish fixes an empty ask at the one point every decision passes.
        let empty = finish(
            Decision(task: "weather forecast", actions: [.ask(question: "   ")]),
            totalStarted: DispatchTime.now()
        )
        guard case .ask(let question)? = empty.actions.first else {
            Issue.record("finish should keep the ask")
            return
        }
        #expect(question == "Did you mean weather forecast? Reply yes or no.")

        // A real question passes through untouched.
        let real = finish(
            Decision(
                task: "weather forecast",
                actions: [.ask(question: "Did you mean Star? Reply yes or no.")]
            ),
            totalStarted: DispatchTime.now()
        )
        guard case .ask(let kept)? = real.actions.first else {
            Issue.record("finish should keep the ask")
            return
        }
        #expect(kept == "Did you mean Star? Reply yes or no.")
    }

    // MARK: Press-route scoring internals

    @Test("Class 3: the keymap descriptions are the press route's element list")
    func shortcutCandidatesList() throws {
        let keymap = try Keymap.load()
        let candidates = shortcutCandidates(keymap: keymap, frontApp: safari)
        let descriptions = Set(candidates.map(\.description))
        #expect(descriptions.contains("go back to the previous page"))
        #expect(descriptions.contains("go to the next tab"))
        #expect(descriptions.contains("zoom in"))
        #expect(descriptions.contains("reload this page"))
        let textEditCandidates = shortcutCandidates(keymap: keymap, frontApp: textEdit)
        let textEditDescriptions = Set(textEditCandidates.map(\.description))
        #expect(textEditDescriptions.contains("zoom in"))
        #expect(!textEditDescriptions.contains("reload this page"))
    }

    @Test("Class 3: the bench matcher accepts machine and glyph notation alike")
    func comboNotationMatching() throws {
        #expect(normalizeComboNotation("cmd+shift+]") == "cmd+shift+]")
        #expect(normalizeComboNotation("⌘⇧]") == "cmd+shift+]")
        #expect(normalizeComboNotation("⌘R") == "cmd+r")
        #expect(normalizeComboNotation("CMD+R") == "cmd+r")
        #expect(normalizeComboNotation("cmd+r") == "cmd+r")
        #expect(normalizeComboNotation("⎋") == "escape")
    }
}