import Foundation
import Testing
@testable import SkyfallCore

/// The live loop's planner against the real model, on the natural fixture
/// screens: after the given steps, is its next step an acceptable one?
@Suite struct PlannerModelTests {
    struct Case: Sendable {
        var tree: String
        var app: String
        var goal: String
        var done: [String]
        /// Accepted replies as parsed; a command matches by prefix.
        var accept: [String]
    }

    static let cases: [Case] = [
        Case(tree: "mail", app: "Mail", goal: "Open mail and reply to the invoice", done: ["open Mail"], accept: ["click Invoice"]),
        Case(tree: "mail", app: "Mail", goal: "Open mail and reply to the invoice", done: ["open Mail", "click Invoice #2211"], accept: ["click Reply"]),
        Case(tree: "mail", app: "Mail", goal: "Find the flight confirmation email", done: ["click Search"], accept: ["type flight", "click Flight confirmation"]),
        Case(tree: "mail", app: "Mail", goal: "Open the flight confirmation", done: ["click Flight confirmation"], accept: ["done"]),
        Case(tree: "mail", app: "Mail", goal: "Forward the shipping confirmation", done: ["click Shipping confirmation"], accept: ["click Forward"]),
        Case(tree: "mail", app: "Mail", goal: "Show me my drafts", done: ["click Drafts"], accept: ["done"]),
        Case(tree: "reminders", app: "Reminders", goal: "Add call mom to my reminders", done: ["open Reminders"], accept: ["click Add"]),
        Case(tree: "reminders", app: "Reminders", goal: "Add call mom to my reminders", done: ["open Reminders", "click Add Reminder"], accept: ["type call mom", "type \"call mom\"", "click Title"]),
        Case(tree: "reminders", app: "Reminders", goal: "Add call mom to my reminders", done: ["open Reminders", "click Add Reminder", "type \"call mom\" into Title", "press return"], accept: ["done"]),
        Case(tree: "reminders", app: "Reminders", goal: "Open the dentist reminder", done: ["click Dentist"], accept: ["done"]),
        Case(tree: "notes", app: "Notes", goal: "Make a new note that says pack the tent", done: ["click New Note"], accept: ["type pack the tent", "type \"pack the tent\"", "click Note body", "click Note title"]),
        Case(tree: "notes", app: "Notes", goal: "Make a new note that says pack the tent", done: ["click New Note", "type \"pack the tent\""], accept: ["done"]),
        Case(tree: "notes", app: "Notes", goal: "Open notes and share the grocery list", done: ["open Notes", "click Grocery list"], accept: ["click Share"]),
        Case(tree: "safari_repo", app: "Safari", goal: "Star this repository", done: ["click Star"], accept: ["done"]),
        Case(tree: "safari_repo", app: "Safari", goal: "Open the pull request about dark mode", done: ["click Pull requests"], accept: ["click Add dark mode"]),
        Case(tree: "safari_repo", app: "Safari", goal: "Check the issues and then open calculator", done: ["click Issues"], accept: ["open calculator"]),
        Case(tree: "safari_repo", app: "Safari", goal: "Book a table for two at a restaurant", done: ["click Actions"], accept: ["stuck", "click Smart Search Field", "type"]),
    ]

    /// Written before the planner was tuned; 12/16 on first sight. Its misses
    /// were then fixed, so it counts as tuned now.
    static let secondSet: [Case] = [
        Case(tree: "calendar", app: "Calendar", goal: "Open calendar and make a new event called team lunch", done: ["open Calendar"], accept: ["click New Event", "click Add", "press cmd+n"]),
        Case(tree: "calendar", app: "Calendar", goal: "Make a new event called team lunch", done: ["click New Event"], accept: ["type team lunch", "type \"team lunch\"", "click Title"]),
        Case(tree: "calendar", app: "Calendar", goal: "Show today in the calendar", done: ["click Today"], accept: ["done"]),
        Case(tree: "calendar", app: "Calendar", goal: "Switch the calendar to month view", done: ["click Month"], accept: ["done"]),
        Case(tree: "messages", app: "Messages", goal: "Open messages and search for Dana", done: ["open Messages"], accept: ["click Search", "type dana"]),
        Case(tree: "messages", app: "Messages", goal: "Search my messages for the word parking", done: ["click Search"], accept: ["type parking", "type \"parking\""]),
        Case(tree: "messages", app: "Messages", goal: "Search my messages for the word parking", done: ["click Search", "type \"parking\" into Search"], accept: ["done", "press return"]),
        Case(tree: "../../everyday/finder", app: "Finder", goal: "Open finder and show my downloads", done: ["open Finder"], accept: ["click Downloads"]),
        Case(tree: "../../everyday/finder", app: "Finder", goal: "Show my documents folder", done: ["click Documents"], accept: ["done"]),
        Case(tree: "../../everyday/finder", app: "Finder", goal: "Look at my downloads and then open notes", done: ["click Downloads"], accept: ["open notes"]),
        Case(tree: "../../everyday/textedit", app: "TextEdit", goal: "Open TextEdit and write good morning everyone", done: ["open TextEdit"], accept: ["type good morning everyone", "click Untitled"]),
        Case(tree: "../../everyday/textedit", app: "TextEdit", goal: "Write good morning everyone", done: ["type \"good morning everyone\""], accept: ["done"]),
        Case(tree: "../../everyday/safari", app: "Safari", goal: "Search the web for cheap flights to Rome", done: ["click Search the web"], accept: ["type cheap flights to rome", "type \"cheap flights to rome\""]),
        Case(tree: "../../everyday/safari", app: "Safari", goal: "Search the web for cheap flights to Rome", done: ["click Search the web", "type \"cheap flights to Rome\" into Search the web"], accept: ["press return", "click Search"]),
        Case(tree: "../../everyday/safari", app: "Safari", goal: "Open safari and check the weather", done: ["open Safari"], accept: ["click Weather"]),
        Case(tree: "../../everyday/safari", app: "Safari", goal: "Open the news page", done: ["click News"], accept: ["done"]),
    ]

    /// Held out from the first planner; tuned on since.
    static let thirdSet: [Case] = [
        Case(tree: "mail", app: "Mail", goal: "Open the overdraft notice and archive it", done: ["click Overdraft notice"], accept: ["click Archive"]),
        Case(tree: "mail", app: "Mail", goal: "Search my mail for invoice", done: ["open Mail"], accept: ["type invoice", "click Search"]),
        Case(tree: "mail", app: "Mail", goal: "Look at my sent mail and then open calendar", done: ["click Sent"], accept: ["open Calendar"]),
        Case(tree: "mail", app: "Mail", goal: "Compose a new message", done: ["click New Message"], accept: ["done"]),
        Case(tree: "reminders", app: "Reminders", goal: "Open reminders and show what is scheduled", done: ["open Reminders"], accept: ["click Scheduled"]),
        Case(tree: "reminders", app: "Reminders", goal: "Remind me to renew my passport", done: ["open Reminders"], accept: ["click Add Reminder"]),
        Case(tree: "reminders", app: "Reminders", goal: "Remind me to renew my passport", done: ["open Reminders", "click Add Reminder"], accept: ["type renew my passport", "click Title"]),
        Case(tree: "notes", app: "Notes", goal: "Open notes and find the wifi passwords", done: ["open Notes"], accept: ["click Wifi passwords", "type wifi passwords", "click Search"]),
        Case(tree: "notes", app: "Notes", goal: "Open the packing list and share it", done: ["click Cabin trip packing list"], accept: ["click Share"]),
        Case(tree: "notes", app: "Notes", goal: "Open the interview questions", done: ["click Interview questions"], accept: ["done"]),
        Case(tree: "calendar", app: "Calendar", goal: "Open the standup and add an attendee", done: ["click Standup"], accept: ["click Add Attendee"]),
        Case(tree: "calendar", app: "Calendar", goal: "Show my design review and then the roof inspection", done: ["click Design review"], accept: ["click Roof inspection"]),
        Case(tree: "safari_repo", app: "Safari", goal: "Go to the issues of this repository and then the actions", done: ["click Issues"], accept: ["click Actions"]),
        Case(tree: "safari_repo", app: "Safari", goal: "Order a pizza from the place downstairs", done: ["click Code"], accept: ["stuck"]),
        Case(tree: "messages", app: "Messages", goal: "Open the conversation with my landlord and reply", done: ["click Landlord"], accept: ["click Reply"]),
        Case(tree: "../../everyday/finder", app: "Finder", goal: "Show my applications as a list", done: ["click Applications"], accept: ["click View as List"]),
    ]

    /// Written before the planner moved to the trained prompt; 16/18 on first
    /// sight. Its misses were then fixed, so it counts as tuned now.
    static let fourthSet: [Case] = [
        Case(tree: "mail", app: "Mail", goal: "Open mail and delete the overdraft notice", done: ["open Mail", "click Overdraft notice"], accept: ["click Delete"]),
        Case(tree: "mail", app: "Mail", goal: "Go to the archive and open the invoice", done: ["click Archive"], accept: ["click Invoice"]),
        Case(tree: "mail", app: "Mail", goal: "Open mail and show the trash", done: ["open Mail"], accept: ["click Trash"]),
        Case(tree: "mail", app: "Mail", goal: "Play some jazz", done: ["click Inbox"], accept: ["stuck"]),
        Case(tree: "reminders", app: "Reminders", goal: "Open reminders and add buy bread and butter", done: ["open Reminders", "click Add Reminder"], accept: ["type buy bread and butter", "click Title"]),
        Case(tree: "reminders", app: "Reminders", goal: "Show completed reminders and then today", done: ["click Completed"], accept: ["click Today"]),
        Case(tree: "reminders", app: "Reminders", goal: "Open the roof inspection reminder", done: ["open Reminders"], accept: ["click Roof inspection"]),
        Case(tree: "notes", app: "Notes", goal: "Open notes and look at the packing list", done: ["open Notes"], accept: ["click Cabin trip packing list"]),
        Case(tree: "notes", app: "Notes", goal: "Open the wifi passwords and then go to mail", done: ["click Wifi passwords"], accept: ["open Mail"]),
        Case(tree: "notes", app: "Notes", goal: "Write a new note called summer plans", done: ["open Notes"], accept: ["click New Note"]),
        Case(tree: "calendar", app: "Calendar", goal: "Open the team lunch and delete the event", done: ["click Team lunch"], accept: ["click Delete Event"]),
        Case(tree: "calendar", app: "Calendar", goal: "Show me the birthdays", done: ["click Birthdays"], accept: ["done"]),
        Case(tree: "safari_repo", app: "Safari", goal: "Open the issues and find the login bug", done: ["click Issues"], accept: ["type login bug", "click Fix the login redirect"]),
        Case(tree: "safari_repo", app: "Safari", goal: "Go to the pull requests and open the login fix", done: ["click Pull requests"], accept: ["click Fix the login redirect"]),
        Case(tree: "messages", app: "Messages", goal: "Open messages and show the chat with Sam", done: ["open Messages"], accept: ["click Sam"]),
        Case(tree: "../../everyday/finder", app: "Finder", goal: "Open my downloads and then the trash", done: ["click Downloads"], accept: ["click Trash"]),
        Case(tree: "../../everyday/safari", app: "Safari", goal: "Open safari and show me the maps", done: ["open Safari"], accept: ["click Maps"]),
        Case(tree: "../../everyday/safari", app: "Safari", goal: "Reload the page and share it", done: ["click Reload this page"], accept: ["click Share"]),
    ]

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SKYFALL_REAL_MODEL"] == "1"))
    func plansTheNextStep() throws {
        let root = SkyfallCore.repoRoot()
        let model = try FfiModel(
            model: root.appendingPathComponent(DEFAULT_LITERT_MODEL), libOverride: nil, dispatchOverride: nil
        )
        _ = try model.ensureReady()
        func score(_ name: String, _ cases: [Case]) throws -> Double {
            var right = 0
            var times: [Double] = []
            for test in cases {
                let elements = try parseTreeFile(root.appendingPathComponent("bench/natural/trees/\(test.tree)_tree.txt"))
                let started = DispatchTime.now()
                let planned = try planNextStep(
                    goal: test.goal, done: test.done, elements: elements, appName: test.app, model: model
                )
                let ms = elapsedMsPublic(started)
                times.append(ms)
                let step: String
                switch planned.step {
                case .complete: step = "done"
                case .stuck: step = "stuck"
                case .click(let element): step = "click \(element.label)"
                case .ask(let question): step = "ask \(question)"
                case .scroll(let direction, _): step = "scroll \(direction.rawValue)"
                case .type(let text, _): step = "type \(text)"
                case .press(let combo): step = "press \(combo.keys)"
                case .open(let app): step = "open \(app.name)"
                }
                let ok = test.accept.contains { step.lowercased().hasPrefix($0.lowercased()) }
                right += ok ? 1 : 0
                let p = planned.p.map { String(format: "p=%.2f", $0) } ?? "rule"
                print("planner \(name) \(ok ? "ok  " : "MISS") \(Int(ms)) ms \(p) | \(test.goal) [\(test.done.last ?? "")] -> \(step)")
            }
            print("planner \(name) \(right)/\(cases.count), median \(Int(times.sorted()[times.count / 2])) ms, max \(Int(times.max()!)) ms")
            return Double(right) / Double(cases.count)
        }
        #expect(try score("dev", Self.cases) >= 0.8)
        #expect(try score("second", Self.secondSet) >= 0.8)
        #expect(try score("third", Self.thirdSet) >= 0.8)
        #expect(try score("fourth", Self.fourthSet) >= 0.8)
    }
}
