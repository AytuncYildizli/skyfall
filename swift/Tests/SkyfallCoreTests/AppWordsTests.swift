import Foundation
import Testing

@testable import SkyfallCore

// ---------------------------------------------------------------------------
// Round 11: the app-word table, the browser implication, and the follow-up
// rule - the implied app opens instead of the front app's keyword, and a
// short request within the window resolves against the previous decision.
// No model is loaded anywhere in this file.
// ---------------------------------------------------------------------------

private func element(_ id: String, role: String, label: String, x: Double = 10, y: Double = 10) -> Element {
    Element(id: id, role: role, label: label, x: x, y: y, width: 40, height: 20, enabled: true)
}

private func front(_ name: String) -> FrontAppInfo {
    FrontAppInfo(name: name, bundleId: nil)
}

@Test func impliedAppNamesTheApp() {
    #expect(impliedApp("Find the latest email about the staging server and draft a reply to it.") == "Mail")
    #expect(impliedApp("Add a reminder to call the plumber about the kitchen tap.") == "Reminders")
    #expect(impliedApp("Open the calendar event for the standup on Monday.") == "Calendar")
    #expect(impliedApp("Open the note where I keep the wifi passwords.") == "Notes")
    #expect(impliedApp("Search my messages for the tracking number from the order.") == "Messages")
    #expect(impliedApp("find the file called draft") == "Finder")
    #expect(impliedApp("Open the song called midnight city.") == "Music")
}

@Test func impliedAppLeavesApplessRequestsAlone() {
    #expect(impliedApp("press 7") == nil)
    #expect(impliedApp("scroll down") == nil)
    #expect(impliedApp("what is on this page?") == nil)
    #expect(impliedApp("click the search button") == nil)
    #expect(impliedApp("open the third search result") == nil)
}

@Test func searchVerbsWithSiteIndicatorsImplyTheBrowser() {
    #expect(impliedApp("Search the web for pizza") == "Safari")
    #expect(impliedApp("Look up the recipe for sourdough on the web and save it to a new note.") == "Safari")
    #expect(impliedApp("Find the python packaging guide on read the docs.") == "Safari")
    #expect(browserSearchIntent("Find the python packaging guide on read the docs."))
    #expect(browserSearchIntent("Search the web for pizza"))
    #expect(!browserSearchIntent("Open the weather"))
    #expect(!browserSearchIntent("find the latest email about the staging server"))
}

@Test func followUpReferencesAreDetected() {
    #expect(isFollowUpReference("Give it a star."))
    #expect(isFollowUpReference("Reply to that one saying I'll cover it."))
    #expect(isFollowUpReference("Open that one in a separate window."))
    #expect(!isFollowUpReference("Open the issues tab."))
}

@Test func followUpPlanClicksTheElementTheTaskNames() throws {
    let elements = [
        element("1", role: "AXMenuBarItem", label: "Safari"),
        element("2", role: "AXButton", label: "Star"),
    ]
    let context = FollowUpContext(
        task: "Open the pull request that adds dark mode.",
        targetLabel: nil, targetApp: nil, ageMs: 4_000
    )
    let plan = try #require(
        followUpPlan(context, task: "Give it a star.", elements: elements, frontApp: front("Safari"))
    )
    guard case .click(let clicked, _, _) = plan[0] else {
        Issue.record("expected a click, got \(plan[0])")
        return
    }
    #expect(clicked.label == "Star")
}

@Test func followUpPlanFallsBackToThePreviousTask() throws {
    let elements = [element("1", role: "AXStaticText", label: "Interview questions")]
    let context = FollowUpContext(
        task: "Open the note called interview questions.",
        targetLabel: nil, targetApp: nil, ageMs: 2_000
    )
    let plan = try #require(
        followUpPlan(
            context, task: "Open that one in a separate window.",
            elements: elements, frontApp: front("Notes")
        )
    )
    guard case .click(let clicked, _, _) = plan[0] else {
        Issue.record("expected a click, got \(plan[0])")
        return
    }
    #expect(clicked.label == "Interview questions")
}

@Test func followUpPlanOpensThePreviousApp() throws {
    let elements = [element("1", role: "AXButton", label: "Compose")]
    let context = FollowUpContext(
        task: "Open the calendar app.", targetLabel: nil, targetApp: "Calendar", ageMs: 1_000
    )
    let plan = try #require(
        followUpPlan(context, task: "Give it a star.", elements: elements, frontApp: front("Finder"))
    )
    guard case .open(let app) = plan[0] else {
        Issue.record("expected an open, got \(plan[0])")
        return
    }
    #expect(app.name == "Calendar")
}

@Test func impliedAppPlanOpensTheImpliedApp() throws {
    let plan = try #require(
        impliedAppPlan(
            "Find the latest email about the staging server and draft a reply to it.",
            elements: [], frontApp: front("Finder")
        )
    )
    guard case .open(let app) = plan.steps[0] else {
        Issue.record("expected an open, got \(plan.steps[0])")
        return
    }
    #expect(app.name == "Mail")
}

@Test func impliedAppPlanOpensTheBrowserForASiteSearch() throws {
    let plan = try #require(
        impliedAppPlan(
            "Find the python packaging guide on read the docs.",
            elements: [], frontApp: nil
        )
    )
    guard case .open(let app) = plan.steps[0] else {
        Issue.record("expected an open, got \(plan.steps[0])")
        return
    }
    #expect(app.name == "Safari")
}

@Test func impliedAppPlanFocusesTheFrontBrowserSearchField() throws {
        let elements = [element("1", role: "AXTextField", label: "Smart Search Field")]
        let plan = try #require(
            impliedAppPlan(
                "Find the python packaging guide on read the docs.",
                elements: elements, frontApp: front("Safari")
            )
        )
        guard case .click(let clicked, _, _) = plan.steps[0] else {
            Issue.record("expected a click, got \(plan.steps[0])")
            return
        }
        #expect(clicked.label == "Smart Search Field")
    }

    @Test func impliedAppPlanFallsBackToTheAddressBar() throws {
        let plan = try #require(
            impliedAppPlan(
                "Find the python packaging guide on read the docs.",
                elements: [], frontApp: front("Safari")
            )
        )
        guard case .press(let combo) = plan.steps[0] else {
            Issue.record("expected a press, got \(plan.steps[0])")
            return
        }
        #expect(combo.keys == "cmd+l")
    }

    @Test func followUpReferenceResolvesToTheRecordedTarget() throws {
        let elements = [
            element("1", role: "AXStaticText", label: "Oil change"),
            element("2", role: "AXStaticText", label: "Roof inspection"),
        ]
        let context = FollowUpContext(
            task: "Open the reminder for the roof inspection.",
            targetLabel: "Roof inspection", targetApp: "Reminders", ageMs: 2_000
        )
        let plan = try #require(
            followUpPlan(
                context, task: "Change that one to next Tuesday.",
                elements: elements, frontApp: front("Reminders")
            )
        )
        guard case .click(let clicked, _, _) = plan[0] else {
            Issue.record("expected a click, got \(plan[0])")
            return
        }
        #expect(clicked.label == "Roof inspection")
    }

    @Test func followUpReferenceSkipsTheAppHeading() throws {
        let elements = [
            element("1", role: "AXStaticText", label: "Reminders"),
            element("2", role: "AXStaticText", label: "Oil change"),
            element("3", role: "AXStaticText", label: "Roof inspection"),
        ]
        let context = FollowUpContext(
            task: "Open the reminder for the roof inspection.",
            targetLabel: nil, targetApp: "Reminders", ageMs: 2_000
        )
        let plan = try #require(
            followUpPlan(
                context, task: "Change that one to next Tuesday.",
                elements: elements, frontApp: front("Reminders")
            )
        )
        guard case .click(let clicked, _, _) = plan[0] else {
            Issue.record("expected a click, got \(plan[0])")
            return
        }
        #expect(clicked.label == "Roof inspection")
    }

    @Test func followUpReferenceAffordanceBeatsTheRecordedTarget() throws {
        let elements = [
            element("1", role: "AXStaticText", label: "Dentist: checking in about Friday"),
            element("2", role: "AXButton", label: "Reply"),
        ]
        let context = FollowUpContext(
            task: "Find the message from the dentist about Friday.",
            targetLabel: "Dentist: checking in about Friday",
            targetApp: "Messages", ageMs: 2_000
        )
        let plan = try #require(
            followUpPlan(
                context, task: "Reply that I can make Friday.",
                elements: elements, frontApp: front("Messages")
            )
        )
        guard case .click(let clicked, _, _) = plan[0] else {
            Issue.record("expected a click, got \(plan[0])")
            return
        }
        #expect(clicked.label == "Reply")
    }

    @Test func followUpReferenceNamesBeatTheRecordedTarget() throws {
        let elements = [
            element("1", role: "AXStaticText", label: "Pull requests"),
            element("2", role: "AXButton", label: "Star"),
        ]
        let context = FollowUpContext(
            task: "Open the pull requests tab.",
            targetLabel: "Pull requests", targetApp: "Safari", ageMs: 2_000
        )
        let plan = try #require(
            followUpPlan(
                context, task: "Give it a scar.",
                elements: elements, frontApp: front("Safari")
            )
        )
        guard case .click(let clicked, _, _) = plan[0] else {
            Issue.record("expected a click, got \(plan[0])")
            return
        }
        #expect(clicked.label == "Star")
    }

@Test func cascadeResolvesAFollowUpWithoutTheModel() throws {
    let elements = [
        element("1", role: "AXMenuBarItem", label: "Safari"),
        element("2", role: "AXButton", label: "Star"),
    ]
    var model: (any Model)? = nil
    var timings = Timings()
    let args = ActArgs(
        task: "Give it a star.", treeFile: nil, image: nil, threshold: 0.9, noVision: false,
        shortlist: nil, model: URL(fileURLWithPath: "/nonexistent"), litertLib: nil,
        dispatchDir: nil,
        followUp: FollowUpContext(
            task: "Open the pull request that adds dark mode.",
            targetLabel: nil, targetApp: nil, ageMs: 3_000
        )
    )
    let decision = try cascadeDecide(
        args, elements: elements, frontApp: front("Safari"),
        model: &model, timings: &timings, totalStarted: DispatchTime.now()
    )
    #expect(decision.stage == .rule)
    #expect(decision.element?.label == "Star")
}

@Test func cascadeOpensTheImpliedAppWithoutTheModel() throws {
    let elements = [
        element("1", role: "AXMenuBarItem", label: "Finder"),
        element("2", role: "AXStaticText", label: "Downloads"),
    ]
    var model: (any Model)? = nil
    var timings = Timings()
    let args = ActArgs(
        task: "Add a reminder to call the plumber.", treeFile: nil, image: nil,
        threshold: 0.9, noVision: false, shortlist: nil,
        model: URL(fileURLWithPath: "/nonexistent"), litertLib: nil, dispatchDir: nil
    )
    let decision = try cascadeDecide(
        args, elements: elements, frontApp: front("Finder"),
        model: &model, timings: &timings, totalStarted: DispatchTime.now()
    )
    #expect(decision.stage == .rule)
    guard case .open(let app)? = decision.actions.first else {
        Issue.record("expected an open, got \(decision.actions)")
        return
    }
    #expect(app.name == "Reminders")
}
@Test func impliedAppCoversRemindMeetingAndPut() {
    #expect(impliedApp("Remind me to water the plants every Sunday evening.") == "Reminders")
    #expect(impliedApp("Put renewing the passport in my reminders for next month.") == "Reminders")
    #expect(impliedApp("Find my meeting with Dana tomorrow and open it.") == "Calendar")
}

// MARK: Round 11b - the app implication stops at the current page

/// The Safari page portion of the fixture tree: the search field and the
/// three links, with the address bar.
private var safariPage: [Element] {
    [
        element("1", role: "AXTextField", label: "Search Google or enter address"),
        element("2", role: "AXTextField", label: "Search the web"),
        element("3", role: "AXLink", label: "News"),
        element("4", role: "AXLink", label: "Weather"),
        element("5", role: "AXLink", label: "Maps"),
    ]
}

/// The reviewer's first case: the named app is already in front and the
/// screen carries the target - Safari with a Weather link. The request is
/// about the page, so the rule steps aside and the cascade decides.
@Test func impliedAppPlanStopsWhenTheNamedAppIsAlreadyFront() {
    #expect(
        impliedAppPlan(
            "Open the weather forecast in Safari",
            elements: safariPage, frontApp: front("Safari")
        ) == nil
    )
}

/// The reviewer's second case: an in-page find. "find the word weather on
/// this page" must stay cmd+f, not focus the address bar.
@Test func impliedAppPlanStopsAtAFindInThePage() {
    #expect(
        impliedAppPlan(
            "find the word weather on this page",
            elements: safariPage, frontApp: front("Safari")
        ) == nil
    )
}

/// The reviewer's third case: a non-browser front app. In Finder the same
/// request implies Finder itself ("folder"), and cmd+l there is Make Alias.
@Test func impliedAppPlanStopsAtAFrontNonBrowser() {
    #expect(
        impliedAppPlan(
            "find the quarterly report and copy it into a folder on the desktop",
            elements: [element("1", role: "AXStaticText", label: "Q3 report")],
            frontApp: front("Finder")
        ) == nil
    )
}

/// A tree element carrying the request's object means in-page even when the
/// request reads as a web search: Safari in front, "Search the web for
/// weather" with a Weather link on the page.
@Test func impliedAppPlanStopsWhenTheTreeCarriesTheObject() {
    #expect(
        impliedAppPlan(
            "Search the web for weather",
            elements: safariPage, frontApp: front("Safari")
        ) == nil
    )
}

/// The positive control for the case above: the same search with no matching
/// element is a real web search - the browser's search field gets focused.
@Test func impliedAppPlanFocusesTheFieldForARealWebSearch() {
    let plan = try? #require(
        impliedAppPlan(
            "Search the web for pizza", elements: safariPage, frontApp: front("Safari")
        )
    )
    guard case .click(let clicked, _, _)? = plan?.steps.first else {
        Issue.record("expected a click, got \(plan?.steps.first as Any)")
        return
    }
    #expect(clicked.label == "Search Google or enter address")
}

/// "look up ... on the web" in front of Safari with nothing on the page
/// carrying the object is a web search too.
@Test func impliedAppPlanFocusesTheFieldForALookup() {
    let plan = try? #require(
        impliedAppPlan(
            "look up the recipe for sourdough on the web",
            elements: [element("1", role: "AXTextField", label: "Search the web")],
            frontApp: front("Safari")
        )
    )
    guard case .click(let clicked, _, _)? = plan?.steps.first else {
        Issue.record("expected a click, got \(plan?.steps.first as Any)")
        return
    }
    #expect(clicked.label == "Search the web")
}

/// "find the word X on this page" is in-page by its phrase even without the
/// "this page" run: the find-the-word run alone marks it.
@Test func inPageRequestReadsFindTheWord() {
    #expect(inPageRequest("find the word weather", elements: safariPage))
    #expect(!inPageRequest("find the python packaging guide on the web", elements: safariPage))
}

/// A front app that is the implied app but not a browser never sees a browser
/// shortcut: Notes, Mail and Finder requests about their own app.
@Test func impliedAppPlanStopsAtFrontMailNotesAndFinder() {
    #expect(
        impliedAppPlan(
            "Open the note where I keep the wifi passwords",
            elements: [element("1", role: "AXStaticText", label: "wifi passwords")],
            frontApp: front("Notes")
        ) == nil
    )
    #expect(
        impliedAppPlan(
            "Find the latest email about the staging server",
            elements: [element("1", role: "AXStaticText", label: "staging server")],
            frontApp: front("Mail")
        ) == nil
    )
    #expect(
        impliedAppPlan(
            "find the file called draft",
            elements: [element("1", role: "AXStaticText", label: "draft")],
            frontApp: front("Finder")
        ) == nil
    )
}

/// The object ends at a site indicator: the words after it name the
/// destination, not the page's object.
@Test func requestObjectWordsStopsAtASiteIndicator() {
    #expect(
        requestObjectWords("find the python packaging guide on red the docs")
            == ["python", "packaging", "guide"]
    )
}

/// A site name inside a longer label is not the object: "Redirect" carries
/// "red", the destination's name, and must not read the request in-page.
@Test func inPageRequestIgnoresASiteNameInsideALabel() {
    #expect(
        !inPageRequest(
            "find the python packaging guide on red the docs",
            elements: [element("1", role: "AXLink", label: "Redirect")]
        )
    )
}

/// "this page" without "on" is still the current page.
@Test func inPageRequestReadsThisPage() {
    #expect(inPageRequest("find the word python on this page", elements: []))
    #expect(inPageRequest("highlight this page's title", elements: []))
    // "find the word X" marks in-page even with "on the web" trailing; the
    // negative keeps the word run out of the request.
    #expect(inPageRequest("find the word python on the web", elements: []))
    #expect(!inPageRequest("find the python packaging guide on the web", elements: []))
}

/// The implied app opens when it is not the front app, whatever the tree
/// carries: the in-page signals only guard the frontmost branch.
@Test func impliedAppPlanOpensAcrossApps() {
    // Finder in front, a web search implied: Safari opens.
    guard case .open(let opened)? = impliedAppPlan(
        "Search the web for pizza", elements: [], frontApp: front("Finder")
    )?.steps.first else {
        Issue.record("expected an open for Finder in front")
        return
    }
    #expect(opened.name == "Safari")
    // Notes in front, Messages implied: Messages opens.
    guard case .open(let openedMessages)? = impliedAppPlan(
        "Search my messages for the tracking number",
        elements: [element("1", role: "AXStaticText", label: "tracking number")],
        frontApp: front("Notes")
    )?.steps.first else {
        Issue.record("expected an open for Notes in front")
        return
    }
    #expect(openedMessages.name == "Messages")
    // Safari in front, Notes implied: Notes opens.
    guard case .open(let openedNotes)? = impliedAppPlan(
        "Open the weather forecast in Notes",
        elements: safariPage, frontApp: front("Safari")
    )?.steps.first else {
        Issue.record("expected an open for Safari in front")
        return
    }
    #expect(openedNotes.name == "Notes")
}

/// A web search in front of Safari whose object nothing on the page carries:
/// the field gets focused, not a page element.
@Test func impliedAppPlanFocusesTheFieldWhenNothingMatches() {
    let plan = try? #require(
        impliedAppPlan(
            "search the web for sourdough bread",
            elements: safariPage, frontApp: front("Safari")
        )
    )
    guard case .click(let clicked, _, _)? = plan?.steps.first else {
        Issue.record("expected a click, got \(plan?.steps.first as Any)")
        return
    }
    // The search field comes first in the tree and carries no object word.
    #expect(clicked.label == "Search Google or enter address")
}

@Test func followUpPlanMatchesASCarToAStar() throws {
    let elements = [
        element("1", role: "AXButton", label: "Star"),
        element("2", role: "AXLink", label: "Pull requests"),
        element("3", role: "AXStaticText", label: "Skyfall"),
    ]
    let context = FollowUpContext(
        task: "Open the pull request that adds dark mode.",
        targetLabel: nil, targetApp: nil, ageMs: 2_000
    )
    // The transcript heard "scar" for "star": one letter off, same length.
    let plan = try #require(
        followUpPlan(context, task: "Give it a scar.", elements: elements, frontApp: front("Safari"))
    )
    guard case .click(let clicked, _, _) = plan[0] else {
        Issue.record("expected a click, got \(plan[0])")
        return
    }
    #expect(clicked.label == "Star")
}

// MARK: Round 11b - follow-ups resolve by edit distance, not by tuning

/// The edit-distance rule itself: one edit for words of four letters, two
/// for six or more; transpositions are one edit; exact matches and short
/// words never count.
@Test func heardAsMatchesMishearingsWithinTheThreshold() {
    #expect(heardAs("scar", "star"))
    #expect(heardAs("sart", "start"))
    #expect(heardAs("satrt", "start"))
    #expect(heardAs("renaim", "rename"))
    #expect(!heardAs("start", "start"))
    #expect(!heardAs("star", "stop"))
    #expect(!heardAs("cat", "cot"))
}

/// The reviewer's case: "start" heard as "sart". The action word is one edit
/// off, the address bar sits in the tree, and the follow-up must click the
/// Start button - a follow-up whose verb is not typing or searching never
/// lands on a text field.
@Test func followUpReferenceHeardsAMisheardActionWord() throws {
    let elements = [
        element("1", role: "AXTextField", label: "Search Google or enter address"),
        element("2", role: "AXButton", label: "Start"),
    ]
    let context = FollowUpContext(
        task: "Open the timer for the pasta.", targetLabel: nil, targetApp: nil, ageMs: 2_000
    )
    let plan = try #require(
        followUpPlan(context, task: "Sart it.", elements: elements, frontApp: front("Safari"))
    )
    guard case .click(let clicked, _, _) = plan[0] else {
        Issue.record("expected a click, got \(plan[0])")
        return
    }
    #expect(clicked.label == "Start")
}

/// The same rule at edit distance two: "rename" heard as "renaim".
@Test func followUpReferenceHeardsAMisheardActionWordAtTwoEdits() throws {
    let elements = [
        element("1", role: "AXTextField", label: "Search Google or enter address"),
        element("2", role: "AXButton", label: "Rename"),
    ]
    let context = FollowUpContext(
        task: "Open the file called draft.", targetLabel: nil, targetApp: nil, ageMs: 2_000
    )
    let plan = try #require(
        followUpPlan(context, task: "Renaim it.", elements: elements, frontApp: front("Finder"))
    )
    guard case .click(let clicked, _, _) = plan[0] else {
        Issue.record("expected a click, got \(plan[0])")
        return
    }
    #expect(clicked.label == "Rename")
}

/// Nothing on the tree matches the request or the referent: the follow-up
/// rule proposes nothing and falls to the model, which asks - with a real
/// question naming the request.
@Test func followUpReferenceWithNothingToMatchAsksARealQuestion() throws {
    let elements = [
        element("1", role: "AXButton", label: "Star"),
        element("2", role: "AXTextField", label: "Search Google or enter address"),
    ]
    let context = FollowUpContext(
        task: "Open the reminder I set for the dentist.",
        targetLabel: "Dentist appointment", targetApp: "Safari", ageMs: 2_000
    )
    #expect(
        followUpPlan(
            context, task: "Share that one with Dana.", elements: elements,
            frontApp: front("Safari")
        ) == nil
    )

    // The model stage asks, and the ask carries a real question.
    var model: (any Model)? = RouteTestModel()
    (model as? RouteTestModel)?.routeDecision = RouteDecision(route: .ask, p: 0.95)
    var timings = Timings()
    let args = ActArgs(
        task: "Share that one with Dana.", treeFile: nil, image: nil, threshold: 0.9,
        noVision: false, shortlist: nil,
        model: URL(fileURLWithPath: "/nonexistent"), litertLib: nil, dispatchDir: nil,
        followUp: context
    )
    let decision = try cascadeDecide(
        args, elements: elements, frontApp: front("Safari"),
        model: &model, timings: &timings, totalStarted: DispatchTime.now()
    )
    guard case .ask(let question)? = decision.actions.first else {
        Issue.record("expected an ask, got \(decision.actions)")
        return
    }
    #expect(!question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    #expect(question.contains("Share that one with Dana") && question.hasSuffix("say it another way?"))
    #expect(!isYesNoQuestion(question))
}

@Test func weakFinderWordsYieldToTheScreenInFront() {
    let receipts = [
        Element(id: "r1", role: "AXRow", label: "Receipt 1", x: 0, y: 0, width: 100, height: 20, enabled: true),
        Element(id: "cp", role: "AXButton", label: "Copy", x: 0, y: 30, width: 40, height: 20, enabled: true),
    ]
    let front = FrontAppInfo(name: "Skyfall Fixture", bundleId: nil)
    // The receipts are on screen: "folder" alone does not send it to Finder.
    #expect(impliedAppPlan("Copy the newest receipts into a folder", elements: receipts, frontApp: front) == nil)
    // A "Copy" button is not the request's object: Finder still opens.
    let onlyCopy = [receipts[1]]
    #expect(impliedAppPlan("Copy the newest invoices into a folder", elements: onlyCopy, frontApp: front) != nil)
    // Naming Finder is never weak.
    #expect(impliedAppPlan("Open the receipts folder in Finder", elements: receipts, frontApp: front) != nil)
}


// ---------------------------------------------------------------------------
// A second request within the follow-up window
// ---------------------------------------------------------------------------

struct SecondRequestTests {
    private func placed(_ id: String, _ role: String, _ label: String, x: Double, y: Double) -> Element {
        Element(id: id, role: role, label: label, x: x, y: y, width: 100, height: 20, enabled: true)
    }

    private var shop: [Element] {
        [
            placed("1", "AXStaticText", "Red sneakers", x: 0, y: 0),
            placed("2", "AXButton", "Add to Cart", x: 200, y: 0),
            placed("3", "AXStaticText", "Blue sandals", x: 0, y: 60),
            placed("4", "AXButton", "Add to Cart", x: 200, y: 60),
        ]
    }

    private func context(_ task: String) -> FollowUpContext {
        FollowUpContext(task: task, targetLabel: nil, targetApp: "Safari", ageMs: 5_000)
    }

    private func rules(_ task: String, after previous: String, on elements: [Element]) -> Decision? {
        var timings = Timings()
        let args = ActArgs(
            task: task, treeFile: nil, image: nil, threshold: 0.9, noVision: false, shortlist: nil,
            model: URL(fileURLWithPath: "/nonexistent"), litertLib: nil, dispatchDir: nil,
            followUp: context(previous)
        )
        return cascadeRules(
            args, elements: elements, frontApp: front("Safari"), timings: &timings, totalStarted: DispatchTime.now()
        )
    }

    @Test(arguments: [
        "Click Add to Cart", "Add the blue sandals to the cart", "Go to Appearance and choose Dark",
        "Create a note that says pick it up", "What is the total on this invoice?",
        "Reply to the email from Priya and say I'll do it", "Open the pull request that adds dark mode",
        "Open the invoice and forward it",
    ])
    func aRequestOfItsOwnIsNotAFollowUp(task: String) {
        let elements = shop + ["Appearance", "Note", "Total invoice", "Reply", "Dark mode", "Invoice"].enumerated().map {
            placed("9\($0.offset)", "AXButton", $0.element, x: 400, y: Double($0.offset) * 40)
        }
        // Opening the app the request implies is fine; that is no follow-up.
        let decision = rules(task, after: "Open the red sneakers", on: elements)
        #expect(decision?.element == nil)
        #expect(decision?.note?.contains("follow-up") != true)
    }

    @Test(arguments: ["Star it", "Star that", "Star this", "Open that one", "Reply to that email", "Share this with Sam"])
    func requestsThatPointBackStillDo(task: String) {
        #expect(isFollowUpReference(task))
    }

    @Test func thePreviousRequestSaysWhichRow() throws {
        let decision = try #require(rules("Add it to the cart", after: "Show the blue sandals", on: shop))
        #expect(decision.element?.id == "4")
    }

    private var chatPage: [Element] {
        [
            placed("1", "AXButton", "Chat with assistant", x: 1434, y: 136),
            placed("2", "AXLink", "Issues", x: 100, y: 190),
        ]
    }

    // "What" is one letter from "Chat": a question about the page, asked soon
    // after another request, clicked a page's chat button.
    @Test(arguments: [
        "what this page is about?", "What is this page about?", "what is on this page?",
        "what is this?", "what's it for?", "and what does that do?", "who made it?",
        "how does this work?", "is it free?", "can you explain this?", "tell me about it",
        "summarize it", "close this tab", "print this page",
    ])
    func aQuestionOrThisPageIsNotAFollowUp(task: String) {
        let elements = chatPage
        #expect(!isFollowUpReference(task))
        for previous in ["go to Safari", "open the issues"] {
            #expect(
                followUpPlan(
                    context(previous), task: task, elements: elements,
                    frontApp: front("Safari")
                ) == nil
            )
        }
    }

    @Test func aQuestionWordIsNotAMisheardButton() {
        let elements = chatPage
        // It does refer back, and to the issues.
        let steps = followUpPlan(
            context("open the issues"), task: "what about that one?", elements: elements,
            frontApp: front("Safari")
        )
        guard case .click(let element, _, _)? = steps?.first else {
            Issue.record("expected a click, got \(String(describing: steps))")
            return
        }
        #expect(element.label == "Issues")
    }

    @Test(arguments: ["can you star it?", "do that one", "close this one", "open this", "how about this one?"])
    func aRequestInTheFormOfAQuestionStillRefersBack(task: String) {
        #expect(isFollowUpReference(task))
    }

    @Test func aFollowUpAsksWhenNothingSaysWhichOne() throws {
        let decision = try #require(rules("Add it to the cart", after: "Go back", on: shop))
        guard case .ask? = decision.actions.first else {
            Issue.record("expected a question, got \(decision.actions)")
            return
        }
    }

    @Test func aFollowUpWithASecondPartGoesOn() throws {
        let elements = [placed("1", "AXButton", "Star", x: 0, y: 0), placed("2", "AXButton", "Issues", x: 0, y: 40)]
        let two = try #require(rules("Give it a star and open the issues", after: "Open the repository", on: elements))
        #expect(two.element?.label == "Star")
        #expect(two.isFirstPart)
        let one = try #require(rules("Give it a star", after: "Open the repository", on: elements))
        #expect(!one.isFirstPart)
    }
}
