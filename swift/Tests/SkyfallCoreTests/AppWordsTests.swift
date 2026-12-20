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
            frontApp: front("Finder")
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
            "Find the python packaging guide on read the docs.", frontApp: nil
        )
    )
    guard case .open(let app) = plan.steps[0] else {
        Issue.record("expected an open, got \(plan.steps[0])")
        return
    }
    #expect(app.name == "Safari")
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