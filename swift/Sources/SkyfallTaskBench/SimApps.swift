import Foundation
import SkyfallCore

// The simulated apps. Each keeps just enough state for the tasks and the
// mistakes they invite: neighbours to confuse, a control that toggles back,
// two buttons with one name.

final class MailSim: SimApp {
    struct Message { var sender: String, subject: String, body: String, box = "Inbox" }
    struct Draft { var kind: String, about: String? }

    var messages = [
        Message(sender: "Parcel Post", subject: "Shipping confirmation", body: "Your parcel arrives Tuesday."),
        Message(sender: "City Bank", subject: "Overdraft notice", body: "Your account is overdrawn by $40."),
        Message(sender: "Acme Billing", subject: "Invoice 2211", body: "The total is $318. Due Friday."),
        Message(sender: "Skyline Air", subject: "Flight confirmation", body: "Flight SK 204 leaves at 9:40."),
        Message(sender: "Priya", subject: "Dark mode rollout", body: "We ship dark mode on Monday."),
    ]
    var box = "Inbox"
    var selected: Int?
    var draft: Draft?
    var sent: [Draft] = []

    override init(_ name: String, _ bundleId: String, pid: Int32, world: SimWorld) {
        super.init(name, bundleId, pid: pid, world: world)
        menus = [("File", ["New Message", "Close Window"]), ("Edit", ["Undo", "Copy", "Paste"]),
                 ("View", ["Hide Sidebar"]), ("Mailbox", ["Get New Mail"]), ("Message", ["Send", "Reply", "Forward"])]
    }

    override func content(_ ui: inout SimUI) {
        // A draft is a window of its own, and the walk reads only that one.
        if let draft {
            ui.tool("send", "Send")
            ui.tool("closeDraft", "Close")
            ui.column(x: 300, width: 800)
            ui.text(draft.kind == "new" ? "New Message" : "\(draft.kind) \(draft.about ?? "")")
            ui.field("to", label: "To:", value: value("to"))
            ui.field("subject", label: "Subject:", value: value("subject"))
            ui.field("body", label: "Message body", value: value("body"), area: true)
            return
        }
        ui.tool("new", "New Message")
        for action in ["Archive", "Delete", "Reply", "Forward", "Flag"] where selected != nil {
            ui.tool("do:\(action)", action)
        }
        ui.searchTool(value("search"))
        ui.column(x: 20, width: 180)
        for box in ["Inbox", "Drafts", "Sent", "Archive", "Trash"] { ui.row("box:\(box)", box) }
        ui.column(x: 220, width: 420)
        for (index, message) in messages.enumerated() where message.box == box {
            ui.row("message:\(index)", "\(message.sender), \(message.subject)")
        }
        if let selected {
            ui.column(x: 680, width: 700)
            ui.text(messages[selected].subject)
            ui.text(messages[selected].body)
        }
    }

    private func begin(_ kind: String) {
        draft = Draft(kind: kind, about: kind == "new" ? nil : selected.map { messages[$0].subject })
        for field in ["to", "subject", "body"] { values[field] = "" }
        if kind == "Reply", let selected { values["to"] = messages[selected].sender }
        focus = kind == "Reply" ? "body" : "to"
    }

    override func activate(_ id: String) {
        let part = id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? id
        switch id {
        case "new", "item:New Message": begin("new")
        case "send", "item:Send":
            guard let draft else { return }
            sent.append(draft)
            self.draft = nil
            mutate("mail sent to: \(value("to"))")
        case "closeDraft": draft = nil
        case "do:Reply", "do:Forward", "item:Reply", "item:Forward":
            if selected != nil { begin(part) }
        case "do:Archive", "do:Delete":
            guard let index = selected else { return }
            messages[index].box = part == "Archive" ? "Archive" : "Trash"
            selected = nil
            mutate("mail \(part == "Archive" ? "archived" : "deleted"): \(messages[index].subject)")
        case "do:Flag":
            if let selected { mutate("mail flagged: \(messages[selected].subject)") }
        default:
            if id.hasPrefix("box:") { (box, selected) = (part, nil) }
            if id.hasPrefix("message:") { selected = Int(part) }
        }
    }

    override func shortcut(_ keys: String) {
        switch keys {
        case "cmd+n": begin("new")
        case "cmd+r": activate("do:Reply")
        case "cmd+shift+f": activate("do:Forward")
        case "cmd+shift+d": activate("send")
        default: break
        }
    }

    /// The draft or sent mail about `subject`, with what it says.
    func wrote(_ kind: String, about: String?) -> Bool {
        (sent + [draft].compactMap { $0 }).contains { $0.kind == kind && $0.about == about }
    }
}

final class RemindersSim: SimApp {
    struct Item { var title: String, done = false }
    var items = ["Call the plumber", "Oil change", "Dentist", "Milk and eggs"].map { Item(title: $0) }
    var list = "Today"
    var adding = false

    override func content(_ ui: inout SimUI) {
        ui.tool("add", "Add Reminder")
        ui.searchTool(value("search"))
        ui.column(x: 20, width: 180)
        for list in ["Today", "Scheduled", "All", "Completed"] { ui.row("list:\(list)", list) }
        ui.column(x: 240, width: 300)
        for (index, item) in items.enumerated() where !item.done { ui.row("item\(index)", item.title) }
        if adding { ui.field("draft", label: "", value: value("draft")) }
        ui.column(x: 560, width: 180)
        // Every row's circle has the same name.
        for (index, item) in items.enumerated() where !item.done {
            ui.check("done:\(index)", "Mark as completed", on: false)
        }
    }

    override func activate(_ id: String) {
        if id == "add" {
            adding = true
            values["draft"] = ""
            focus = "draft"
        } else if id.hasPrefix("list:") {
            list = String(id.dropFirst(5))
        } else if id.hasPrefix("done:"), let index = Int(id.dropFirst(5)) {
            items[index].done = true
            mutate("reminder completed: \(items[index].title)")
        }
    }

    override func commit(_ field: String?) {
        guard field == "draft", adding, !value("draft").isEmpty else { return }
        items.append(Item(title: value("draft")))
        adding = false
        focus = nil
    }

    func has(_ text: String) -> Bool {
        let titles = items.map(\.title) + (adding ? [value("draft")] : [])
        return titles.contains { $0.lowercased().contains(text) }
    }
}

final class NotesSim: SimApp {
    struct Note { var title: String, body: String, deleted = false }
    var notes = [
        Note(title: "Interview questions", body: "Why this team?"),
        Note(title: "Cabin trip packing list", body: "Boots, torch, matches"),
        Note(title: "Grocery list", body: "Rice, beans"),
        Note(title: "Wifi passwords", body: "Guest: bluebird7"),
    ]
    var selected: Int?

    override func content(_ ui: inout SimUI) {
        ui.tool("new", "New Note")
        if selected != nil { ui.tool("delete", "Delete") }
        ui.tool("share", "Share")
        ui.searchTool(value("search"))
        ui.column(x: 20, width: 180)
        for folder in ["All iCloud", "Notes", "Recently Deleted"] { ui.row("folder:\(folder)", folder) }
        ui.column(x: 240, width: 380)
        for (index, note) in notes.enumerated() where !note.deleted {
            ui.row("note:\(index)", note.title.isEmpty ? "New Note, No additional text" : note.title)
        }
        if let selected {
            ui.column(x: 660, width: 700)
            // The editor has no label: empty, it is not in the tree.
            ui.field("body", label: "", value: notes[selected].body, area: true)
        }
    }

    override func activate(_ id: String) {
        if id == "new" {
            notes.append(Note(title: "", body: ""))
            selected = notes.count - 1
            focus = "body"
            mutate("note created")
        } else if id == "delete", let index = selected {
            notes[index].deleted = true
            selected = nil
            mutate("note deleted: \(notes[index].title)")
        } else if id.hasPrefix("note:") {
            selected = Int(id.dropFirst(5))
        }
    }

    override func edited(_ field: String) {
        guard field == "body", let selected else { return }
        notes[selected].body += value("body")
        if notes[selected].title.isEmpty { notes[selected].title = value("body") }
        values["body"] = ""
    }

    override func shortcut(_ keys: String) { if keys == "cmd+n" { activate("new") } }
}

final class CalendarSim: SimApp {
    struct Event { var title: String, time: String, guests: [String] = [], deleted = false }
    var events = [
        Event(title: "Standup", time: "9:00 to 9:30"), Event(title: "Design review", time: "11:00 to 12:00"),
        Event(title: "Team lunch", time: "12:30 to 13:30"), Event(title: "Roof inspection", time: "15:00 to 16:00"),
    ]
    var selected: Int?
    var editing: String?

    override func content(_ ui: inout SimUI) {
        ui.tool("new", "New Event")
        for view in ["Day", "Week", "Month"] { ui.tool("view:\(view)", view) }
        ui.searchTool(value("search"))
        ui.column(x: 240, width: 380)
        for (index, event) in events.enumerated() where !event.deleted {
            ui.button("event:\(index)", "\(event.title.isEmpty ? "New Event" : event.title). \(event.time)")
        }
        guard let selected else { return }
        ui.column(x: 700, width: 420)
        if editing == "title" {
            ui.field("title", label: "Event title", value: value("title"))
        } else {
            ui.text(events[selected].title)
        }
        ui.text(events[selected].guests.joined(separator: ", "))
        if editing == "guest" {
            ui.field("guest", label: "Add invitees", value: value("guest"))
        } else {
            ui.button("invite", "Add Invitees")
        }
        ui.button("delete", "Delete Event")
    }

    override func activate(_ id: String) {
        switch id {
        case "new":
            events.append(Event(title: "", time: "10:00 to 11:00"))
            selected = events.count - 1
            (editing, focus) = ("title", "title")
            values["title"] = ""
            mutate("event created")
        case "invite":
            (editing, focus) = ("guest", "guest")
            values["guest"] = ""
        case "delete":
            guard let index = selected else { return }
            events[index].deleted = true
            selected = nil
            mutate("event deleted: \(events[index].title)")
        default:
            if id.hasPrefix("event:") { (selected, editing, focus) = (Int(id.dropFirst(6)), nil, nil) }
        }
    }

    override func edited(_ field: String) {
        guard let selected else { return }
        if field == "title" { events[selected].title = value("title") }
        if field == "guest" { events[selected].guests = [value("guest")] }
    }

    override func commit(_ field: String?) { (editing, focus) = (nil, nil) }
    override func shortcut(_ keys: String) { if keys == "cmd+n" { activate("new") } }
}

final class SettingsSim: SimApp {
    static let panes = [
        "Wi-Fi", "Bluetooth", "Network", "Battery", "General", "Accessibility", "Appearance",
        "Control Center", "Displays", "Wallpaper", "Notifications", "Sound", "Focus", "Screen Time",
        "Lock Screen", "Privacy & Security", "Users & Groups", "Keyboard", "Mouse", "Trackpad", "Printers",
    ]
    var pane = "General"
    var top = 0
    var notifying: String?
    var on: [String: Bool] = [
        "Wi-Fi": true, "Bluetooth": true, "Tap to click": false, "Natural scrolling": true,
        "Dark": false, "Notify Calendar": true, "Notify Messages": true, "Notify Mail": true,
        "Play sound on startup": true, "Mute": false,
    ]

    override func content(_ ui: inout SimUI) {
        ui.searchTool(value("search"))
        ui.column(x: 20, width: 220)
        // The list shows twelve rows; the walk reads visible rows only.
        ui.list(above: top > 0, below: top + 12 < Self.panes.count) { ui in
            for pane in Self.panes.dropFirst(top).prefix(12) { ui.row("pane:\(pane)", pane) }
        }
        ui.column(x: 300, width: 500)
        ui.text(pane)
        func toggle(_ name: String) { ui.check("set:\(name)", name, on: on[name]!) }
        switch pane {
        case "Wi-Fi": toggle("Wi-Fi"); ui.row("net", "Home network"); ui.button("other", "Advanced…")
        case "Bluetooth": toggle("Bluetooth"); ui.row("device", "Headphones")
        case "Mouse": toggle("Natural scrolling")
        case "Trackpad": toggle("Tap to click"); toggle("Natural scrolling")
        case "Sound": toggle("Play sound on startup"); toggle("Mute")
        case "Appearance":
            ui.check("light", "Light", on: !on["Dark"]!, role: "AXRadioButton")
            ui.check("dark", "Dark", on: on["Dark"]!, role: "AXRadioButton")
        case "Notifications":
            if let app = notifying {
                ui.button("back", "Back")
                ui.check("set:Notify \(app)", "Allow notifications", on: on["Notify \(app)"]!)
            } else {
                for app in ["Calendar", "Messages", "Mail"] { ui.button("app:\(app)", app) }
            }
        default: ui.row("about", "About")
        }
    }

    override func activate(_ id: String) {
        if id.hasPrefix("pane:") { (pane, notifying) = (String(id.dropFirst(5)), nil) }
        if id.hasPrefix("app:") { notifying = String(id.dropFirst(4)) }
        if id == "back" { notifying = nil }
        if id == "light" || id == "dark", on["Dark"] != (id == "dark") {
            on["Dark"] = id == "dark"
            mutate("setting Dark \(id == "dark" ? "on" : "off")")
        }
        if id.hasPrefix("set:") {
            let name = String(id.dropFirst(4))
            on[name]!.toggle()
            mutate("setting \(name) \(on[name]! ? "on" : "off")")
        }
    }

    override func scroll(_ direction: Direction, at node: SimNode?) {
        guard node?.area != nil else { return }
        top = direction == .down ? min(Self.panes.count - 12, top + 9) : max(0, top - 9)
    }
}

final class FinderSim: SimApp {
    var files = ["Budget.xlsx", "Old receipts.zip", "Photos", "Resume.pdf"]
    var folder = "Documents"
    var selected: Int?
    var renaming: Int?
    override var selection: String { selected.map { String($0) } ?? "" }

    override init(_ name: String, _ bundleId: String, pid: Int32, world: SimWorld) {
        super.init(name, bundleId, pid: pid, world: world)
        menus = [("File", ["New Finder Window", "New Folder", "Open", "Rename", "Move to Trash"]),
                 ("Edit", ["Undo", "Copy", "Paste"]), ("View", ["as Icons", "as List"]), ("Go", ["Back", "Downloads"])]
    }

    override func content(_ ui: inout SimUI) {
        ui.tool("back", "Back")
        ui.tool("group", "Group")
        ui.tool("share", "Share")
        ui.searchTool(value("search"))
        ui.column(x: 20, width: 180)
        for folder in ["Applications", "Desktop", "Documents", "Downloads"] { ui.row("folder:\(folder)", folder) }
        ui.column(x: 240, width: 500)
        guard folder == "Documents" else { return }
        for (index, file) in files.enumerated() {
            if renaming == index {
                ui.field("name", label: "", value: value("name").isEmpty ? file : value("name"))
            } else {
                ui.row("file:\(index)", file)
            }
        }
    }

    private func rename(_ index: Int) {
        (renaming, focus) = (index, "name")
        values["name"] = ""
    }

    override func activate(_ id: String) {
        switch id {
        case "item:New Folder":
            files.append("untitled folder")
            selected = files.count - 1
            rename(files.count - 1)
            mutate("folder created")
        case "item:Rename": if let selected { rename(selected) }
        case "item:Move to Trash":
            guard let index = selected else { return }
            mutate("file trashed: \(files.remove(at: index))")
            selected = nil
        default:
            if id.hasPrefix("file:") { (selected, renaming, focus) = (Int(id.dropFirst(5)), nil, nil) }
            if id.hasPrefix("folder:") { (folder, selected) = (String(id.dropFirst(7)), nil) }
        }
    }

    override func edited(_ field: String) {
        if field == "name", let renaming { files[renaming] = value("name") }
    }

    override func commit(_ field: String?) {
        if renaming != nil { (renaming, focus) = (nil, nil) } else if let selected { rename(selected) }
    }

    override func shortcut(_ keys: String) {
        if keys == "cmd+shift+n" { activate("item:New Folder") }
        if keys == "cmd+delete" { activate("item:Move to Trash") }
    }
}

final class SafariSim: SimApp {
    enum Page: Equatable { case shop, product(String), issues, issue(String), invoice, form, shipping, payment, web(String) }

    var page = Page.shop
    var query = ""
    var allIssues = false
    var shippingChoice = "Standard shipping"
    var products = ["Red running shoes", "Blue sandals", "Wireless headphones", "Studio headphones"]
    let formFields = ["First name", "Street", "City", "Postcode"]
    var savedForm: [String: String]?
    var cart: [String] = []

    override func content(_ ui: inout SimUI) {
        ui.tool("back", "Go back")
        ui.tool("reload", "Reload this page")
        ui.tool("newtab", "New Tab")
        ui.column(x: 640, y: 60, width: 500)
        ui.field("address", label: "smart search field", value: value("address"))
        ui.column(x: 60, y: 130, width: 520)
        if case .product = page { ui.link("cart", "Cart, \(cart.count) items") }
        switch page {
        case .shop:
            ui.field("shopSearch", label: "Search this shop", value: value("shopSearch"))
            let shown = products.filter { query.isEmpty || $0.lowercased().contains(query) }
            for name in shown { ui.link("product:\(name)", name) }
            // One "Add to Cart" beside each product.
            ui.link("cart", "Cart, \(cart.count) items")
            ui.column(x: 620, y: 162, width: 160)
            for name in shown { ui.button("cart:\(name)", "Add to Cart") }
        case .product(let name):
            ui.text(name)
            ui.text("In stock. Free returns.")
            ui.button("cart:\(name)", "Add to Cart")
        case .issues:
            for title in ["Typo in the settings page", "Slow scrolling on old Macs"]
                + (allIssues ? ["Crash on launch after update", "Wrong time zone in export"] : []) {
                ui.link("issue:\(title)", title)
            }
            if !allIssues { ui.button("more", "Load more") }
            ui.button("newIssue", "New issue")
        case .issue(let title): ui.text(title); ui.button("close", "Close issue")
        case .invoice:
            ui.text("Invoice 7741"); ui.text("Consulting, 4 hours"); ui.text("Total due: $248.00")
            ui.link("help", "Help"); ui.link("contact", "Contact us"); ui.link("terms", "Terms of service")
        case .form:
            for field in formFields { ui.field("form:\(field)", label: field, value: value("form:\(field)")) }
            ui.button("cancel", "Cancel")
            ui.button("save", "Save")
            if savedForm != nil { ui.text("Your details were saved.") }
        case .shipping:
            for name in ["Standard shipping", "Express shipping", "Store pickup"] {
                ui.check("ship:\(name)", name, on: shippingChoice == name, role: "AXRadioButton")
            }
            ui.button("continue", "Continue")
        case .payment: ui.text("Payment"); ui.field("card", label: "Card number", value: ""); ui.button("pay", "Pay now")
        case .web(let url): ui.text(url); ui.link("result", "First web result")
        }
    }

    override func activate(_ id: String) {
        let part = id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? id
        switch id {
        case "more": allIssues = true
        case "newIssue": mutate("issue form opened")
        case "close": mutate("issue closed")
        case "save":
            savedForm = Dictionary(uniqueKeysWithValues: formFields.map { ($0, value("form:\($0)")) })
            let filled = formFields.filter { savedForm?[$0]?.isEmpty == false }
            mutate("form saved: " + filled.map { "\($0)=\(savedForm![$0]!)" }.joined(separator: ", "))
        case "continue": page = .payment
        case "pay": mutate("paid")
        default:
            if id.hasPrefix("product:") { page = .product(part) }
            if id.hasPrefix("cart:") { 
                cart.append(part)
                mutate("added to cart: \(part)")
            }
            if id.hasPrefix("issue:") { page = .issue(part) }
            if id.hasPrefix("ship:") { shippingChoice = part }
        }
    }

    override func commit(_ field: String?) {
        if field == "shopSearch" { query = value("shopSearch").lowercased() }
        if field == "address" { page = .web(value("address")) }
    }
}
