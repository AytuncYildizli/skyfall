import Foundation
import Testing

@testable import SkyfallCore

struct PrivacyTests {
    @Test func secureRolesAreDetected() {
        #expect(isSecureField(role: "AXSecureTextField", subrole: nil))
        #expect(isSecureField(role: "AXTextField", subrole: "AXSecureTextField"))
        #expect(!isSecureField(role: "AXTextField", subrole: nil))
    }

    @Test func typedRequestsAreNotRedacted() {
        #expect(redactIfSecureSpeech("hunter2", spoken: false) == "hunter2")
    }
}

struct URLParseTests {
    @Test func rejectsNonHTTP() {
        #expect(validateHTTPURL("javascript:alert(1)") == nil)
        #expect(validateHTTPURL("file:///etc/passwd") == nil)
        #expect(validateHTTPURL("https://example.com") == "https://example.com")
    }

    @Test func searchOnSiteBuildsAQueryURL() {
        let parsed = parseOpenURL("search for attention on arxiv")
        #expect(parsed?.url.contains("arxiv.org") == true)
        #expect(parsed?.url.contains("attention") == true)
    }
}

struct CustomWordsTests {
    @Test func parseAndApplyCorrections() {
        let table = CustomWords.parse("open male = open mail\n# comment\n")
        #expect(table["open male"] == "open mail")
        #expect(CustomWords.apply("open male", user: table) == "open mail")
        #expect(CustomWords.apply("type archive.org", user: [:]) == "type archive.org")
        #expect(CustomWords.apply("open archive.org", user: [:]).contains("arxiv.org"))
    }
}

struct PageWordsTests {
    @Test func lettersIgnorePunctuation() {
        #expect(PageWords.letters(of: "Invoice-Total!") == "invoicetotal")
        let element = Element(
            id: "a", role: "AXStaticText", label: "The invoice total is 12",
            x: 0, y: 0, width: 10, height: 10, enabled: true
        )
        #expect(PageWords.hits(of: "invoice total", in: [element]).count == 1)
    }
}

struct DisplayTests {
    @Test func containsUsesHalfOpenBounds() {
        let display = DisplayGeometry(id: 1, x: 100, y: 50, width: 200, height: 100, captureIndex: 2)
        #expect(display.contains(x: 100, y: 50))
        #expect(!display.contains(x: 300, y: 50))
        let mapped = gridToGlobalPoints(y: 0, x: 0, display: display)
        #expect(mapped.x == 100 && mapped.y == 50)
    }
}

struct SafetyGateTests {
    @Test func clickPointConfirmsDockAndMenuBar() {
        let dock = PlannedAction.clickPoint(x: 100, y: 850, target: "Finder")
        #expect(needsConfirmationAction(task: "click there", action: dock, frontAppName: "Finder"))
        let menu = PlannedAction.clickPoint(x: 1200, y: 10, target: "Wi-Fi")
        #expect(needsConfirmationAction(task: "click there", action: menu, frontAppName: "Finder"))
    }

    @Test func returnAsksInChatUnlessSpoken() {
        let combo = KeyCombo(machine: "return")!
        #expect(needsConfirmationPress(combo: combo, frontAppName: "Messages", task: "send it"))
        #expect(!needsConfirmationPress(combo: combo, frontAppName: "Messages", task: "press enter"))
        let search = FocusedField(role: "AXTextField", subrole: "AXSearchField", label: "Search")
        #expect(!needsConfirmationPress(combo: combo, frontAppName: "Safari", focused: search, task: "go"))
    }

    @Test func terminalTypingAndDeniedShell() {
        let typed = PlannedAction.type(text: "ls", into: nil)
        #expect(needsConfirmationAction(task: "type ls", action: typed, frontAppName: "Terminal"))
        #expect(isDeniedTypedText("sudo rm -rf /"))
        #expect(!isDeniedTypedText("hello world"))
    }

    @Test func harmlessLabelsSkipConfirmation() {
        #expect(!needsConfirmation(task: "click OK", label: "OK"))
        #expect(needsConfirmation(task: "Delete this", label: "OK"))
        #expect(needsConfirmation(task: "click Submit", label: "Submit"))
    }

    @Test func pointAndHighlightNeverConfirm() {
        let point = PlannedAction.point(element: nil, x: 1, y: 1, target: "Save")
        #expect(!needsConfirmationAction(task: "point at Save", action: point, frontAppName: "Finder"))
    }
}

struct InstantGuidanceTests {
    @Test func copyUsesTheStarKeymap() throws {
        let keymap = try Keymap.load(url: repoRoot().appendingPathComponent("keymap.json"))
        let textEdit = FrontAppInfo(name: "TextEdit", bundleId: "com.apple.TextEdit")
        let steps = instantStep(.copy, elements: [], keymap: keymap, frontApp: textEdit)
        if case .press(let combo)? = steps.first {
            #expect(combo.keys == "cmd+c")
        } else {
            Issue.record("copy did not press cmd+c")
        }
    }

    @Test func moreRepeatsTheLastScroll() {
        var args = ActArgs(
            task: "more", treeFile: nil, image: nil, threshold: 0.9, noVision: true,
            shortlist: nil, model: URL(fileURLWithPath: "/usr/bin/true"),
            litertLib: nil, dispatchDir: nil, lastScroll: (.down, 3)
        )
        let plan = instantPlan(args, elements: [], keymap: nil, frontApp: nil)
        if case .scroll(let direction, let amount, _)? = plan?.steps.first {
            #expect(direction == .down && amount == 3)
        } else {
            Issue.record("more did not repeat the last scroll")
        }
        args.lastScroll = nil
        #expect(instantPlan(args, elements: [], keymap: nil, frontApp: nil) == nil)
    }
}

private func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}
