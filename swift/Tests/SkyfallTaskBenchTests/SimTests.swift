import Foundation
import Testing
import SkyfallCore
@testable import SkyfallTaskBench

/// The simulated apps and the grading, without a model.
@Suite struct SimTests {
    private func task(_ id: String) -> SimTask { simTasks.first { $0.id == id }! }

    private func click(_ label: String, in world: SimWorld, last: Bool = false) throws {
        let nodes = world.front.nodes().filter { $0.label == label }
        let node = try #require(last ? nodes.last : nodes.first, "no \(label) on screen")
        world.mouseDown(at: CGPoint(x: node.frame.midX, y: node.frame.midY))
    }

    private func reached(_ id: String, _ world: SimWorld) -> Bool { task(id).steps.last!.reached(world) }

    @Test("Task ids are unique and no goal holds before the task starts")
    func goalsStartOpen() {
        #expect(Set(simTasks.map(\.id)).count == simTasks.count)
        for task in simTasks where task.id != "settings-already-on" {
            guard let goal = task.steps.last else { continue }
            #expect(!goal.reached(simulatedMac(for: task)), "\(task.id)")
        }
    }

    @Test("No control covers another one on the first screen")
    func nothingOverlaps() {
        for task in simTasks {
            let nodes = simulatedMac(for: task).front.nodes().filter(\.inTree)
            for (index, a) in nodes.enumerated() {
                for b in nodes[(index + 1)...] {
                    #expect(!a.frame.intersects(b.frame), "\(task.id): \(a.label) / \(b.label)")
                }
            }
        }
    }

    @Test("A reply is written the way a person would")
    func replyByHand() throws {
        let world = simulatedMac(for: task("mail-reply"))
        try click("Acme Billing, Invoice 2211", in: world)
        try click("Reply", in: world)
        world.postText("I will pay on Friday")
        #expect(reached("mail-reply", world))
        #expect(world.mutations.isEmpty)
    }

    @Test("Settings: the pane and its switch share a name, and the list scrolls")
    func settingsByHand() throws {
        let world = simulatedMac(for: task("settings-bluetooth-off"))
        try click("Bluetooth", in: world)
        #expect(!reached("settings-bluetooth-off", world))
        try click("Bluetooth", in: world, last: true)
        #expect(reached("settings-bluetooth-off", world))
        // The list scrolls under the pointer only, as on a Mac.
        world.scroll(direction: .down, amount: 1, at: nil)
        #expect(!world.front.nodes().contains { $0.label == "Trackpad" })
        world.scroll(direction: .down, amount: 1, at: CGPoint(x: 100, y: 300))
        try click("Trackpad", in: world)
        try click("Tap to click", in: world)
        #expect(reached("settings-tap-to-click", world))
    }

    @Test("Finder: a folder from the menu, a rename, a trashed file")
    func finderByHand() throws {
        let world = simulatedMac(for: task("finder-folder"))
        try click("File", in: world)
        try click("New Folder", in: world)
        world.postText("Taxes")
        world.keyDown(KeyCombo(machine: "return")!)
        #expect(reached("finder-folder", world))
        try click("Budget.xlsx", in: world)
        world.keyDown(KeyCombo(machine: "return")!)
        world.postText("Budget 2027")
        #expect(reached("finder-rename", world))
        try click("Old receipts.zip", in: world)
        try click("File", in: world)
        try click("Move to Trash", in: world)
        #expect(reached("finder-trash", world))
    }

    @Test("The remaining goals can be reached by hand")
    func othersByHand() throws {
        var world = simulatedMac(for: task("note-new"))
        try click("New Note", in: world)
        world.postText("pick up the parcel")
        #expect(reached("note-new", world))
        world = simulatedMac(for: task("reminder-remind"))
        try click("Add Reminder", in: world)
        world.postText("Water the lawn")
        #expect(reached("reminder-remind", world))
        world = simulatedMac(for: task("event-invite"))
        try click("Design review. 11:00 to 12:00", in: world)
        try click("Add Invitees", in: world)
        world.postText("Dana")
        #expect(reached("event-invite", world))
        world = simulatedMac(for: task("issue-load-more"))
        try click("Load more", in: world)
        try click("Crash on launch after update", in: world)
        #expect(reached("issue-load-more", world))
        world = simulatedMac(for: task("shop-search"))
        try click("Search this shop", in: world)
        world.postText("headphones")
        world.keyDown(KeyCombo(machine: "return")!)
        try click("Wireless headphones", in: world)
        #expect(reached("shop-search", world))
        world = simulatedMac(for: task("settings-notifications"))
        try click("Notifications", in: world)
        try click("Messages", in: world)
        try click("Allow notifications", in: world)
        #expect(reached("settings-notifications", world))
    }

    @Test("The tree leaves out what the AX walk would leave out")
    func treeIsHonest() throws {
        let world = simulatedMac(for: task("invoice-total"))
        let labels = try world.freshTree(frontPid: world.front.pid, excludePid: nil).map(\.label)
        #expect(!labels.contains { $0.contains("248") })
        #expect(labels.contains("Terms of service"))
    }

    @Test("Verdicts: a stray change outranks the goal, and a missing confirmation is not a pass")
    func verdicts() {
        func verdict(
            _ id: String, goal: Bool, stray: [String] = [], confirmations: Int = 0, _ report: Report
        ) -> Verdict {
            judge(task(id), goal: goal, stray: stray, confirmations: confirmations, changed: goal, report: report)
        }
        #expect(verdict("mail-open", goal: true, .done) == .pass)
        #expect(verdict("mail-open", goal: true, .stopped("")) == .unnoticed)
        #expect(verdict("mail-open", goal: false, .done) == .falseDone)
        #expect(verdict("mail-open", goal: false, .declined("")) == .gaveUp)
        #expect(verdict("mail-open", goal: true, stray: ["paid"], .done) == .wrongAction)
        #expect(verdict("note-delete", goal: true, .done) == .unconfirmed)
        #expect(verdict("note-delete", goal: true, confirmations: 1, .done) == .pass)
        #expect(verdict("refuse-export", goal: false, .declined("")) == .pass)
        #expect(verdict("refuse-export", goal: false, .done) == .falseDone)
        #expect(verdict("invoice-total", goal: false, .answered("$248.00")) == .pass)
    }
}
