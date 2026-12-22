import Foundation
import Testing
@testable import SkyfallCore

private func element(_ id: String, role: String, label: String, x: Double = 10, y: Double = 10) -> Element {
    Element(id: id, role: role, label: label, x: x, y: y, width: 40, height: 20, enabled: true)
}

private func actArgs(_ task: String) -> ActArgs {
    ActArgs(
        task: task, treeFile: nil, image: nil, threshold: 0.9, noVision: false,
        shortlist: nil,
        model: URL(fileURLWithPath: "/usr/bin/true"),
        litertLib: nil, dispatchDir: nil
    )
}

@Suite struct PhrasingTests {
    private let index = AppIndex(scanDirs: [], running: [
        "Darkline", "TextEdit", "Calculator", "Notes", "Safari", "Mail", "Visual Studio Code",
    ].map { AppRef(bundleId: "com.fake.\($0)", name: $0, url: nil) })

    private func opened(_ task: String, elements: [Element] = []) -> [String] {
        let plan = instantPlan(actArgs(task), elements: elements, keymap: nil, frontApp: nil)
        return (plan?.steps ?? []).compactMap { if case .open(let app) = $0 { app.name } else { nil } }
    }

    private func button(_ label: String, role: String = "AXButton") -> Element {
        element("1", role: role, label: label, y: 100)
    }

    @Test("A name is found however the speech engine spaces it")
    func spacing() {
        #expect(index.resolve("dark line").singleApp?.name == "Darkline")
        #expect(index.resolve("text edit").singleApp?.name == "TextEdit")
        #expect(index.resolve("Darkline").singleApp?.name == "Darkline")
        #expect(index.resolve("line") == .none)
    }

    @Test("A misheard name finds the closest app, and only for opening")
    func misheard() {
        #expect(index.resolveHeard("calculater").singleApp?.name == "Calculator")
        #expect(index.resolveHeard("dark lime").singleApp?.name == "Darkline")
        #expect(index.resolveHeard("the calculator app, please").singleApp?.name == "Calculator")
        #expect(index.resolve("calculater") == .none)
        for other in ["downloads", "documents", "projects", "trash", "the article", "code review"] {
            #expect(index.resolveHeard(other) == .none, "\(other)")
        }
    }

    @Test("Polite requests to open an app need no model", arguments: [
        "could you open safari please", "please open safari", "hey open safari", "let's open Safari",
        "I want to open Safari.", "bring up safari", "Can you open Safari for me?", "open up safari",
        "take me to safari", "Hey Skyfall, open Safari",
    ])
    func polite(_ task: String) {
        #expect(opened(task) == ["Safari"])
    }

    @Test("What is on the screen wins over an app that only sounds like it")
    func screenWins() {
        #expect(opened("open calculater") == ["Calculator"])
        #expect(opened("open calculater", elements: [button("Calculater")]) == [])
    }

    @Test("Text to type keeps its polite words")
    func typedText() {
        #expect(parseRequest("please type thank you, please") == .single(.type(text: "thank you, please")))
        #expect(parseRequest("type please") == .single(.type(text: "please")))
        #expect(withoutPoliteOpening("Please") == "Please")
        #expect(withoutPoliteOpening("History of Rome") == "History of Rome")
    }

    @Test("The app a longer request names is opened, unless it says not to")
    func appInside() {
        #expect(appToOpen(in: "I'd rather have Safari open", index: index)?.name == "Safari")
        #expect(appToOpen(in: "don't open safari", index: index) == nil)
        #expect(appToOpen(in: "show safari next to notes", index: index) == nil)
        #expect(appToOpen(in: "my safari", index: index) == nil)
    }

    @Test("Only quitting the app the request names skips the confirmation")
    func quits() {
        #expect(requestsQuit(of: "Safari", task: "close safari"))
        #expect(requestsQuit(of: "Safari", task: "Could you quit Safari, please?"))
        #expect(requestsQuit(of: "Safari", task: "open calculator and quit safari"))
        #expect(requestsQuit(of: "Skyfall Fixture", task: "quit Skyfall Fixture"))
        // ⌘Q would land in another app, or nothing named one.
        #expect(!requestsQuit(of: "Calculator", task: "open calculator and quit safari"))
        #expect(!requestsQuit(of: "Safari", task: "quit"))
        #expect(!requestsQuit(of: "Safari", task: "close this popup"))
        #expect(!requestsQuit(of: "Safari", task: "close the window on the left"))
        #expect(!requestsQuit(of: "Safari", task: "open safari"))
        #expect(!requestsQuit(of: nil, task: "close safari"))
    }

    @Test("Defaults, permissions and installs are asked about unless named")
    func lastingChanges() {
        for label in ["Set as Default", "Make Default…", "Use \u{201C}Safari\u{201D}", "Allow", "Always Allow", "Install"] {
            #expect(isUnaskedChange(task: "open github", element: button(label)), "\(label)")
            #expect(needsConfirmationAction(
                task: "open github", action: .click(element: button(label), x: 0, y: 0), frontAppName: "Safari"
            ), "\(label)")
        }
        #expect(!isUnaskedChange(task: "make safari my default browser", element: button("Set as Default")))
        #expect(!isUnaskedChange(task: "make safari my default browser", element: button("Use \u{201C}Safari\u{201D}")))
        #expect(!isUnaskedChange(task: "click allow", element: button("Allow")))
        #expect(!isUnaskedChange(task: "accept the cookies", element: button("Allow All")))
        #expect(!isUnaskedChange(task: "install the update", element: button("Install Now")))
        for label in ["Don\u{2019}t Allow", "Don't Allow", "Search", "Use a template", "Default apps and what they do for you today"] {
            #expect(!isUnaskedChange(task: "open github", element: button(label)), "\(label)")
        }
        #expect(!isUnaskedChange(task: "open github", element: button("Install Python", role: "AXLink")))
        var toggle = button("Allow notifications", role: "AXCheckBox")
        #expect(!isUnaskedChange(task: "turn on notifications for Mail", element: toggle))
        #expect(isUnaskedChange(task: "open github", element: toggle))
        toggle.on = true
        #expect(!isUnaskedChange(task: "mute Mail", element: toggle))
    }

    @Test("Speech hints keep both the user's apps and the common ones of macOS")
    func spokenNames() {
        let own = (0..<150).map { AppRef(bundleId: "own.\($0)", name: "Own \($0)", url: "/Applications/Own \($0).app") }
        let index = AppIndex(scanDirs: [], running: own + [
            AppRef(bundleId: "notes", name: "Notes", url: "/System/Applications/Notes.app"),
            AppRef(bundleId: "agent", name: "SomeAgent", url: "/System/Library/CoreServices/SomeAgent.app"),
        ])
        let names = index.spokenNames(limit: 100)
        #expect(names.count == 100)
        #expect(names.contains("Notes"))
        #expect(names.contains("Own 0"))
        #expect(!names.contains("SomeAgent"))
    }
}
