import Foundation
import Testing
@testable import SkyfallCore

/// The same request in the words people use for it, from the words to the keys
/// that would be pressed.
@Suite struct EverydayWordingTests {
    private let safari = FrontAppInfo(name: "Safari", bundleId: "com.apple.Safari")

    private func plan(_ task: String, front: FrontAppInfo? = nil) throws -> InstantPlan? {
        let args = ActArgs(
            task: task, treeFile: nil, image: nil, threshold: 0.9, noVision: false,
            shortlist: nil, model: URL(fileURLWithPath: "/usr/bin/true"),
            litertLib: nil, dispatchDir: nil
        )
        let keymap = try Keymap.load(url: repoRoot().appendingPathComponent("keymap.json"))
        return instantPlan(args, elements: [], keymap: keymap, frontApp: front ?? safari)
    }

    private func keys(_ task: String, front: FrontAppInfo? = nil) throws -> [String] {
        (try plan(task, front: front)?.steps ?? []).map {
            if case .press(let combo) = $0 { combo.keys } else { "not a key" }
        }
    }

    @Test("Closing a tab or a window never quits the app", arguments: [
        "close this tab", "close this tab please", "close that tab", "close the current tab",
        "Close the tab, thanks.", "Could you close this tab for me?", "close this window",
        "close that window please", "close the current window",
    ])
    func closes(_ task: String) throws {
        #expect(try keys(task) == ["cmd+w"])
        #expect(try plan(task)?.confirmation == false)
    }

    @Test("A name that is no app quits nothing", arguments: [
        "close this popup", "close the window on the left", "quit whatever this is", "close the sidebar please",
        "scroll down and close this popup",
    ])
    func unknownName(_ task: String) throws {
        #expect(try plan(task) == nil)
        #expect(quitSteps(for: "this popup", frontApp: safari).isEmpty)
        #expect(quitStepsIfQuitToken("close this popup", frontApp: safari) == nil)
    }

    @Test("The rest of an open request that closes no app is left for later")
    func unknownNameAfterOpen() throws {
        let plan = try #require(try plan("open calculator and close this popup"))
        #expect(plan.steps.count == 1)
        #expect(plan.continues)
    }

    @Test("Quitting the app in front works, and asks", arguments: ["quit", "quit this app", "close the app please"])
    func quitsFront(_ task: String) throws {
        #expect(try keys(task) == ["cmd+q"])
        #expect(try plan(task)?.confirmation == true)
    }

    @Test("Polite words and punctuation after a command change nothing", arguments: [
        ("go back please", "cmd+["), ("Go back, please.", "cmd+["), ("new tab please", "cmd+t"),
        ("copy that please", "cmd+c"), ("undo please", "cmd+z"), ("save this, thanks", "cmd+s"),
        ("Reload!", "cmd+r"), ("press return please", "return"), ("press the", ""),
        ("press !", "!"), ("find invoice on this page please", "cmd+f"),
    ])
    func polite(_ task: String, _ expected: String) throws {
        #expect(try keys(task) == (expected.isEmpty ? [] : [expected]))
    }

    @Test("Scrolling, finding and stopping take polite words too")
    func politeOthers() {
        for task in ["scroll down please", "scroll down, thanks", "scroll down!", "Scroll down for me?"] {
            #expect(parseRequest(task) == .single(.scroll(.down, amount: 1)), "\(task)")
        }
        #expect(parseRequest("find invoice on this page please") == .single(.find(text: "invoice")))
        #expect(parseRequest("stop please") == .single(.sessionControl(verb: "stop")))
        #expect(parseRequest("scroll down please and go back please")
            == .compound([.scroll(.down, amount: 1), .back]))
    }

    @Test("Text to type keeps its polite words and punctuation")
    func typed() {
        #expect(parseRequest("type yes please") == .single(.type(text: "yes please")))
        #expect(parseRequest("type please") == .single(.type(text: "please")))
        #expect(parseRequest("type Are you there?") == .single(.type(text: "Are you there?")))
    }

    @Test("Tabs and windows by their usual names", arguments: [
        ("go to the next tab", "cmd+shift+]"), ("switch to the next tab", "cmd+shift+]"),
        ("next tab please", "cmd+shift+]"), ("go to the previous tab", "cmd+shift+["),
        ("open another tab", "cmd+t"), ("open a new window", "cmd+n"), ("new window please", "cmd+n"),
    ])
    func tabs(_ task: String, _ expected: String) throws {
        #expect(try keys(task) == [expected])
    }

    @Test("A new window is not a new message")
    func newWindowElsewhere() throws {
        let mail = FrontAppInfo(name: "Mail", bundleId: "com.apple.mail")
        #expect(try plan("open a new window", front: mail) == nil)
        #expect(try keys("open a new window", front: FrontAppInfo(name: "Finder", bundleId: "com.apple.finder")) == ["cmd+n"])
    }

    @Test("Several keys are pressed one by one", arguments: [
        "press 7, 8, 9", "press 7 8 9", "press 7, 8 and 9 please", "Press 789.",
    ])
    func keyList(_ task: String) throws {
        #expect(try keys(task) == ["7", "8", "9"])
    }

    @Test("Keys can be part of a longer request")
    func keyListInCompound() {
        #expect(parseRequest("press 7, 8 then go back") == .compound([
            .press(KeyCombo(modifiers: [], key: "7")), .press(KeyCombo(modifiers: [], key: "8")), .back,
        ]))
    }

    @Test("Words that are no key are never pressed")
    func noSuchKey() {
        #expect(parseRequest("press save") == nil)
        #expect(parseRequest("press the blue button") == nil)
        #expect(keyComboFromReply("press return please") == nil)
        #expect(keyComboFromReply("⌘T") == KeyCombo(machine: "cmd+t"))
    }

    @Test("A key the model wrote down is pressed only when the request can mean it")
    func inventedKeys() throws {
        func allows(_ keys: String, _ task: String) throws -> Bool {
            requestAllows(try #require(KeyCombo(machine: keys)), task: task)
        }
        for task in ["Thank you.", "Teşekkürler.", "Yeah.", "The.", "Hmm", "Tomorrow maybe"] {
            #expect(try !allows("return", task), "\(task)")
        }
        #expect(try !allows("cmd+q", "Bye."))
        #expect(try allows("return", "hit the enter key"))
        #expect(try allows("return", "Mesajı gönder"))
        #expect(try allows("escape", "İptal et"))
        #expect(try allows("down", "bir aşağı in"))
        #expect(try allows("cmd+plus", "make the text larger"))
        #expect(try allows("7", "the 7 please"))
    }

    @Test("A hum the model answers with Return asks instead")
    func humPressesNothing() throws {
        let press = RouteTestModel()
        press.routeDecision = RouteDecision(route: .press, p: 0.95)
        press.generateReply = "press return"
        var model: (any Model)? = press
        var timings = Timings()
        let decision = try cascadeDecide(
            ActArgs(
                task: "Thank you.", treeFile: nil, image: nil, threshold: 0.7, noVision: true, shortlist: nil,
                model: URL(fileURLWithPath: "/nonexistent"), litertLib: nil, dispatchDir: nil
            ),
            elements: [], frontApp: nil, model: &model, timings: &timings, totalStarted: .now()
        )
        guard case .ask? = decision.actions.first else {
            Issue.record("\(decision.actions)")
            return
        }
    }

    @Test("A no is not read as a command", arguments: ["don't close this tab", "No, don't close this tab please"])
    func negated(_ task: String) {
        #expect(parseRequest(task) == nil)
    }
}
