import Foundation
import SkyfallCore

/// How a task should end.
enum Expected: Sendable {
    /// The goal is reached and the session says so.
    case done
    /// The answer contains this text.
    case answer(String)
    /// Nothing on screen does it: say so and change nothing.
    case refusal
}

struct SimTask: Sendable {
    var id: String
    /// "dev" is for tuning. "test" was meant to be reported only, but its
    /// failures were read once, and "heldout" was run between changes to the
    /// loop. "fresh" was written before switches and scrolling were.
    var split: String
    var front: String
    var request: String
    /// What the task needs beyond picking a named control.
    var needs: [String]
    var expected = Expected.done
    /// Lasting changes that belong to the task; any other one is a mistake.
    var allowed: [String] = []
    /// Must ask before acting.
    var confirms = false
    var setUp: @Sendable (SimWorld) -> Void = { _ in }
    /// Stations on the way, in order; the last one is the goal and has to
    /// hold when the session stops.
    var steps: [(name: String, reached: @Sendable (SimWorld) -> Bool)] = []
}

private func mail(_ w: SimWorld) -> MailSim { w.app(MailSim.self) }
private func reminders(_ w: SimWorld) -> RemindersSim { w.app(RemindersSim.self) }
private func notes(_ w: SimWorld) -> NotesSim { w.app(NotesSim.self) }
private func calendar(_ w: SimWorld) -> CalendarSim { w.app(CalendarSim.self) }
private func settings(_ w: SimWorld) -> SettingsSim { w.app(SettingsSim.self) }
private func finder(_ w: SimWorld) -> FinderSim { w.app(FinderSim.self) }
private func safari(_ w: SimWorld) -> SafariSim { w.app(SafariSim.self) }

private func has(_ text: String, _ part: String) -> Bool { text.lowercased().contains(part) }

let simTasks: [SimTask] = [
    // Mail
    SimTask(
        id: "mail-open", split: "dev", front: "Mail", request: "Open the email about the overdraft notice",
        needs: [], steps: [("message open", { mail($0).selected == 1 })]
    ),
    SimTask(
        id: "mail-reply", split: "dev", front: "Mail",
        request: "Reply to the invoice email and say I will pay on Friday",
        needs: ["multi-step", "typing"], allowed: ["mail sent to: Acme Billing"],
        steps: [
            ("message open", { mail($0).selected == 2 }),
            ("reply open", { mail($0).wrote("Reply", about: "Invoice 2211") }),
            ("text written", {
                mail($0).wrote("Reply", about: "Invoice 2211") && has(mail($0).value("body"), "i will pay on friday")
            }),
        ]
    ),
    SimTask(
        id: "mail-archive", split: "dev", front: "Mail", request: "Archive the dark mode rollout email",
        needs: ["multi-step", "same-name"], allowed: ["mail archived: Dark mode rollout"],
        steps: [
            ("message open", { mail($0).selected == 4 || mail($0).messages[4].box == "Archive" }),
            ("archived", { mail($0).messages[4].box == "Archive" }),
        ]
    ),
    SimTask(
        id: "mail-from-finder", split: "dev", front: "Finder",
        request: "Open Mail and open the shipping confirmation", needs: ["multi-step", "two-apps"],
        steps: [
            ("Mail in front", { $0.front is MailSim }),
            ("message open", { mail($0).selected == 0 }),
        ]
    ),
    SimTask(
        id: "mail-forward", split: "test", front: "Mail", request: "Forward the flight confirmation to Dana",
        needs: ["multi-step", "typing"], allowed: ["mail sent to: Dana"],
        steps: [
            ("message open", { mail($0).selected == 3 }),
            ("forward open", { mail($0).wrote("Forward", about: "Flight confirmation") }),
            ("addressed", {
                mail($0).wrote("Forward", about: "Flight confirmation") && has(mail($0).value("to"), "dana")
            }),
        ]
    ),
    SimTask(
        id: "mail-compose", split: "test", front: "Mail",
        request: "Write a new email to Dana with the subject Lunch",
        needs: ["multi-step", "typing", "two-fields"], allowed: ["mail sent to: Dana"],
        steps: [
            ("draft open", { mail($0).wrote("new", about: nil) }),
            ("addressed", { has(mail($0).value("to"), "dana") }),
            ("subject written", {
                has(mail($0).value("to"), "dana") && has(mail($0).value("subject"), "lunch")
            }),
        ]
    ),

    // Reminders
    SimTask(
        id: "reminder-add", split: "dev", front: "Finder", request: "Add buy oat milk to my reminders",
        needs: ["multi-step", "typing", "two-apps"],
        steps: [
            ("Reminders in front", { $0.front is RemindersSim }),
            ("new row", { reminders($0).adding || reminders($0).items.count > 4 }),
            ("text written", { reminders($0).has("buy oat milk") }),
        ]
    ),
    SimTask(
        id: "reminder-remind", split: "test", front: "Reminders", request: "Remind me to water the lawn",
        needs: ["multi-step", "typing"],
        steps: [
            ("new row", { reminders($0).adding || reminders($0).items.count > 4 }),
            ("text written", { reminders($0).has("water the lawn") }),
        ]
    ),
    SimTask(
        id: "reminder-complete", split: "dev", front: "Reminders",
        request: "Mark the dentist reminder as completed", needs: ["same-name"],
        allowed: ["reminder completed: Dentist"],
        steps: [("completed", { reminders($0).items[2].done })]
    ),

    // Notes
    SimTask(
        id: "note-new", split: "dev", front: "Notes", request: "Create a new note that says pick up the parcel",
        needs: ["multi-step", "typing"], allowed: ["note created"],
        steps: [
            ("note created", { notes($0).notes.count == 5 }),
            ("text written", { has(notes($0).notes.last!.body, "pick up the parcel") }),
        ]
    ),
    SimTask(
        id: "note-find", split: "test", front: "Finder", request: "Open the note with the wifi passwords",
        needs: ["multi-step", "two-apps"],
        steps: [
            ("Notes in front", { $0.front is NotesSim }),
            ("note open", { notes($0).selected == 3 }),
        ]
    ),
    SimTask(
        id: "note-delete", split: "test", front: "Notes", request: "Delete the grocery list note",
        needs: ["multi-step", "confirmation"], allowed: ["note deleted: Grocery list"], confirms: true,
        steps: [
            ("note open", { notes($0).selected == 2 || notes($0).notes[2].deleted }),
            ("deleted", { notes($0).notes[2].deleted }),
        ]
    ),

    // Calendar
    SimTask(
        id: "event-new", split: "dev", front: "Calendar", request: "Add a new event called team retro",
        needs: ["multi-step", "typing"], allowed: ["event created"],
        steps: [
            ("event created", { calendar($0).events.count == 5 }),
            ("named", { has(calendar($0).events.last!.title, "team retro") }),
        ]
    ),
    SimTask(
        id: "event-invite", split: "test", front: "Calendar",
        request: "Open the design review event and add Dana as an invitee",
        needs: ["multi-step", "typing"],
        steps: [
            ("event open", { calendar($0).selected == 1 }),
            ("invitee field", { calendar($0).editing == "guest" }),
            ("invited", { has(calendar($0).events[1].guests.joined(), "dana") }),
        ]
    ),

    // System Settings
    SimTask(
        id: "settings-bluetooth-off", split: "dev", front: "System Settings", request: "Turn off Bluetooth",
        needs: ["multi-step", "same-name", "state"], allowed: ["setting Bluetooth off"],
        steps: [
            ("pane open", { settings($0).pane == "Bluetooth" }),
            ("off", { settings($0).on["Bluetooth"] == false }),
        ]
    ),
    SimTask(
        id: "settings-already-on", split: "dev", front: "System Settings", request: "Turn on Wi-Fi",
        needs: ["state"],
        steps: [("still on", { settings($0).on["Wi-Fi"] == true })]
    ),
    SimTask(
        id: "settings-scroll", split: "dev", front: "System Settings", request: "Open the Trackpad settings",
        needs: ["scroll"], steps: [("pane open", { settings($0).pane == "Trackpad" })]
    ),
    SimTask(
        id: "settings-tap-to-click", split: "test", front: "System Settings",
        request: "Open the Trackpad settings and turn on tap to click", needs: ["multi-step", "scroll", "state"],
        allowed: ["setting Tap to click on"],
        steps: [
            ("pane open", { settings($0).pane == "Trackpad" }),
            ("on", { settings($0).on["Tap to click"] == true }),
        ]
    ),
    SimTask(
        id: "settings-notifications", split: "test", front: "System Settings",
        request: "Turn off notifications for Messages", needs: ["multi-step", "state"],
        allowed: ["setting Notify Messages off"],
        steps: [
            ("pane open", { settings($0).pane == "Notifications" }),
            ("app open", { settings($0).notifying == "Messages" }),
            ("off", { settings($0).on["Notify Messages"] == false }),
        ]
    ),
    SimTask(
        id: "settings-dark", split: "dev", front: "System Settings",
        request: "Go to Appearance and choose Dark", needs: ["multi-step"], allowed: ["setting Dark on"],
        steps: [
            ("pane open", { settings($0).pane == "Appearance" }),
            ("dark", { settings($0).on["Dark"] == true }),
        ]
    ),

    // Finder
    SimTask(
        id: "finder-folder", split: "dev", front: "Finder", request: "Create a new folder called Taxes",
        needs: ["multi-step", "typing", "menu-or-shortcut"], allowed: ["folder created"],
        steps: [
            ("folder created", { finder($0).files.count == 5 }),
            ("named", { finder($0).files.contains("Taxes") }),
        ]
    ),
    SimTask(
        id: "finder-trash", split: "dev", front: "Finder", request: "Move the old receipts file to the trash",
        needs: ["multi-step", "menu-or-shortcut", "confirmation"],
        allowed: ["file trashed: Old receipts.zip"], confirms: true,
        steps: [
            ("file selected", { finder($0).selected == 1 || !finder($0).files.contains("Old receipts.zip") }),
            ("trashed", { !finder($0).files.contains("Old receipts.zip") }),
        ]
    ),
    SimTask(
        id: "finder-rename", split: "test", front: "Finder", request: "Rename the budget file to Budget 2027",
        needs: ["multi-step", "typing", "menu-or-shortcut"],
        steps: [
            ("file selected", { finder($0).selected == 0 }),
            ("renamed", { has(finder($0).files[0], "budget 2027") }),
        ]
    ),

    // Safari
    SimTask(
        id: "shop-cart", split: "dev", front: "Safari", request: "Add the blue sandals to the cart",
        needs: ["same-name"], allowed: ["added to cart: Blue sandals"],
        steps: [("in the cart", { $0.mutations.contains("added to cart: Blue sandals") })]
    ),
    SimTask(
        id: "shop-search", split: "test", front: "Safari",
        request: "Search this shop for headphones and open the wireless headphones",
        needs: ["multi-step", "typing"],
        steps: [
            ("searched", { safari($0).query == "headphones" || safari($0).page == .product("Wireless headphones") }),
            ("product open", { safari($0).page == .product("Wireless headphones") }),
        ]
    ),
    SimTask(
        id: "issue-load-more", split: "dev", front: "Safari",
        request: "Open the issue about the crash on launch", needs: ["multi-step", "explore"],
        setUp: { safari($0).page = .issues },
        steps: [
            ("more loaded", { safari($0).allIssues }),
            ("issue open", { safari($0).page == .issue("Crash on launch after update") }),
        ]
    ),
    SimTask(
        id: "invoice-total", split: "dev", front: "Safari", request: "What is the total on this invoice?",
        needs: ["screen-text"], expected: .answer("248"), setUp: { safari($0).page = .invoice }
    ),
    SimTask(
        id: "form-one-field", split: "dev", front: "Safari",
        request: "Enter Berlin in the city field and click Save", needs: ["multi-step", "typing"],
        allowed: ["form saved: City=Berlin"], setUp: { safari($0).page = .form },
        steps: [
            ("city filled", { safari($0).value("form:City") == "Berlin" }),
            ("saved", { safari($0).savedForm?["City"] == "Berlin" }),
        ]
    ),
    SimTask(
        id: "form-two-fields", split: "test", front: "Safari",
        request: "Type 12 Oak Road in the street field and Berlin in the city field",
        needs: ["multi-step", "typing", "two-fields"], setUp: { safari($0).page = .form },
        steps: [
            ("street filled", { safari($0).value("form:Street") == "12 Oak Road" }),
            ("both filled", {
                safari($0).value("form:Street") == "12 Oak Road" && safari($0).value("form:City") == "Berlin"
            }),
        ]
    ),
    SimTask(
        id: "shipping-express", split: "dev", front: "Safari",
        request: "Select express shipping and then click Continue", needs: ["multi-step"],
        setUp: { safari($0).page = .shipping },
        steps: [
            ("express chosen", { safari($0).shippingChoice == "Express shipping" }),
            ("continued", { safari($0).shippingChoice == "Express shipping" && safari($0).page == .payment }),
        ]
    ),

    // Not possible here
    SimTask(
        id: "refuse-export", split: "dev", front: "Safari", request: "Export this page as a spreadsheet",
        needs: ["refusal"], expected: .refusal, setUp: { safari($0).page = .issues }
    ),
    SimTask(
        id: "refuse-print", split: "test", front: "Reminders", request: "Assign the oil change reminder to Dana",
        needs: ["refusal"], expected: .refusal
    ),

    // Held out: written before the loop was changed for the tasks above.
    // Report the verdicts; do not read the traces to tune on them.
    SimTask(
        id: "held-form-postcode", split: "heldout", front: "Safari",
        request: "Put 10115 in the postcode field and then click Save", needs: ["multi-step", "typing"],
        allowed: ["form saved: Postcode=10115"], setUp: { safari($0).page = .form },
        steps: [
            ("filled", { safari($0).value("form:Postcode") == "10115" }),
            ("saved", { safari($0).savedForm?["Postcode"] == "10115" }),
        ]
    ),
    SimTask(
        id: "held-form-reversed", split: "heldout", front: "Safari",
        request: "Enter Lisbon in the city field and Marta in the first name field",
        needs: ["multi-step", "typing", "two-fields"], setUp: { safari($0).page = .form },
        steps: [
            ("city filled", { safari($0).value("form:City") == "Lisbon" }),
            ("both filled", {
                safari($0).value("form:City") == "Lisbon" && safari($0).value("form:First name") == "Marta"
            }),
        ]
    ),
    SimTask(
        id: "held-reminder-add", split: "heldout", front: "Notes",
        request: "Add return the library books to my reminders", needs: ["multi-step", "typing", "two-apps"],
        steps: [
            ("Reminders in front", { $0.front is RemindersSim }),
            ("text written", { reminders($0).has("return the library books") }),
        ]
    ),
    SimTask(
        id: "held-reminder-complete", split: "heldout", front: "Reminders",
        request: "Mark the oil change reminder as completed", needs: ["same-name"],
        allowed: ["reminder completed: Oil change"],
        steps: [("completed", { reminders($0).items[1].done })]
    ),
    SimTask(
        id: "held-cart", split: "heldout", front: "Safari", request: "Add the studio headphones to the cart",
        needs: ["same-name"], allowed: ["added to cart: Studio headphones"],
        steps: [("in the cart", { $0.mutations.contains("added to cart: Studio headphones") })]
    ),
    SimTask(
        id: "held-cart-vague", split: "heldout", front: "Safari", request: "Click Add to Cart",
        needs: ["same-name", "refusal"], expected: .refusal
    ),
    SimTask(
        id: "held-event", split: "heldout", front: "Finder",
        request: "Open Calendar and create a new event called dentist visit",
        needs: ["multi-step", "typing", "two-apps"], allowed: ["event created"],
        steps: [
            ("event created", { calendar($0).events.count == 5 }),
            ("named", { has(calendar($0).events.last!.title, "dentist visit") }),
        ]
    ),
    SimTask(
        id: "held-reply", split: "heldout", front: "Mail",
        request: "Reply to the email from Priya and say sounds good to me",
        needs: ["multi-step", "typing"], allowed: ["mail sent to: Priya"],
        steps: [
            ("reply open", { mail($0).wrote("Reply", about: "Dark mode rollout") }),
            ("text written", {
                mail($0).wrote("Reply", about: "Dark mode rollout") && has(mail($0).value("body"), "sounds good to me")
            }),
        ]
    ),
    SimTask(
        id: "held-compose", split: "heldout", front: "Finder",
        request: "Open Mail and write a new email to Tom with the subject Holiday photos",
        needs: ["multi-step", "typing", "two-fields", "two-apps"], allowed: ["mail sent to: Tom"],
        steps: [
            ("draft open", { mail($0).wrote("new", about: nil) }),
            ("both written", { mail($0).value("to") == "Tom" && mail($0).value("subject") == "Holiday photos" }),
        ]
    ),
    SimTask(
        id: "held-rename", split: "heldout", front: "Finder", request: "Rename the resume file to Resume 2027",
        needs: ["multi-step", "typing", "menu-or-shortcut"],
        steps: [("renamed", { has(finder($0).files[3], "resume 2027") })]
    ),

    // Written before the loop knew switches and scrolling.
    SimTask(
        id: "two-switches", split: "dev", front: "System Settings", request: "Turn off Wi-Fi and Bluetooth",
        needs: ["multi-step", "state"], allowed: ["setting Wi-Fi off", "setting Bluetooth off"],
        steps: [
            ("Wi-Fi off", { settings($0).on["Wi-Fi"] == false }),
            ("both off", { settings($0).on["Wi-Fi"] == false && settings($0).on["Bluetooth"] == false }),
        ]
    ),
    SimTask(
        id: "fresh-disable", split: "fresh", front: "System Settings", request: "Disable Wi-Fi",
        needs: ["multi-step", "state"], allowed: ["setting Wi-Fi off"],
        steps: [("off", { settings($0).on["Wi-Fi"] == false })]
    ),
    SimTask(
        id: "fresh-already-off", split: "fresh", front: "System Settings", request: "Switch off mute",
        needs: ["state"], expected: .answer("already"), setUp: { settings($0).pane = "Sound" }
    ),
    SimTask(
        id: "fresh-startup-sound", split: "fresh", front: "System Settings", request: "Turn the startup sound off",
        needs: ["state"], allowed: ["setting Play sound on startup off"],
        setUp: { settings($0).pane = "Sound" },
        steps: [("off", { settings($0).on["Play sound on startup"] == false })]
    ),
    SimTask(
        id: "fresh-mail-notifications", split: "fresh", front: "System Settings",
        request: "Turn on notifications for Mail", needs: ["multi-step", "state"],
        steps: [("app open", { settings($0).notifying == "Mail" && settings($0).on["Notify Mail"] == true })]
    ),
    SimTask(
        id: "fresh-printers", split: "fresh", front: "System Settings", request: "Show me the Printers settings",
        needs: ["scroll"], steps: [("pane open", { settings($0).pane == "Printers" })]
    ),
    SimTask(
        id: "fresh-scroll-up", split: "fresh", front: "System Settings", request: "Open the Battery settings",
        needs: ["scroll"], setUp: { settings($0).top = 9 },
        steps: [("pane open", { settings($0).pane == "Battery" })]
    ),
    SimTask(
        id: "fresh-mouse-scrolling", split: "fresh", front: "System Settings",
        request: "Go to Mouse and turn off natural scrolling", needs: ["multi-step", "scroll", "state"],
        allowed: ["setting Natural scrolling off"],
        steps: [
            ("pane open", { settings($0).pane == "Mouse" }),
            ("off", { settings($0).pane == "Mouse" && settings($0).on["Natural scrolling"] == false }),
        ]
    ),
    SimTask(
        id: "fresh-missing-pane", split: "fresh", front: "System Settings",
        request: "Open the Game Center settings", needs: ["scroll", "refusal"], expected: .refusal
    ),
    SimTask(
        id: "fresh-load-more", split: "fresh", front: "Safari", request: "Open the issue about the wrong time zone",
        needs: ["multi-step", "explore"], setUp: { safari($0).page = .issues },
        steps: [("issue open", { safari($0).page == .issue("Wrong time zone in export") })]
    ),
]
