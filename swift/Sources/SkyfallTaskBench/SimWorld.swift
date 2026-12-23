import AppKit
import Foundation
import SkyfallCore
import SkyfallSession

// ---------------------------------------------------------------------------
// The simulated Mac
//
// Whole tasks need a screen that answers. A few small apps keep real state;
// the session's own live loop reads them through `LiveScreenProbe` and acts
// on them through `InputPosting`, so nothing touches the user's screen.
//
// The tree carries only what `AXWalk` would report from such an app: static
// text and controls without a label are drawn on the screenshot but are not
// elements. Switches say whether they are on, and what sits in a list says
// how far that list is scrolled.
// ---------------------------------------------------------------------------

struct SimNode {
    var id: String
    var role: String
    /// The accessibility label; empty when the control has none.
    var label: String
    /// What the screenshot shows.
    var text: String
    var frame: CGRect
    var subrole: String?
    var on: Bool?
    var area: ScrollArea?
    var inTree: Bool { role != "AXStaticText" && !label.isEmpty }
}

/// Lays controls out in a toolbar line and in columns.
struct SimUI {
    private(set) var nodes: [SimNode] = []
    private var x = 0.0, y = 0.0, width = 0.0
    private var toolbarX = 240.0

    mutating func column(x: Double, y: Double = 110, width: Double) {
        (self.x, self.y, self.width) = (x, y, width)
    }

    mutating func menuBar(_ titles: [String], open: String?, items: [String]) {
        var left = 10.0
        for title in titles {
            let w = Double(title.count) * 8 + 12
            nodes.append(SimNode(
                id: "menu:\(title)", role: "AXMenuBarItem", label: title, text: title,
                frame: CGRect(x: left, y: 0, width: w, height: 24)
            ))
            if title == open {
                for (index, item) in items.enumerated() {
                    nodes.append(SimNode(
                        id: "item:\(item)", role: "AXMenuItem", label: item, text: item,
                        frame: CGRect(x: left, y: 24 + Double(index) * 22, width: 220, height: 22)
                    ))
                }
            }
            left += w + 6
        }
    }

    mutating func tool(_ id: String, _ label: String) {
        let w = Double(label.count) * 8 + 20
        nodes.append(SimNode(
            id: id, role: "AXButton", label: label, text: label,
            frame: CGRect(x: toolbarX, y: 60, width: w, height: 26)
        ))
        toolbarX += w + 10
    }

    mutating func searchTool(_ value: String, label: String = "Search") {
        nodes.append(SimNode(
            id: "search", role: "AXTextField", label: label, text: value.isEmpty ? label : value,
            frame: CGRect(x: 1180, y: 60, width: 220, height: 26), subrole: "AXSearchField"
        ))
    }

    private mutating func add(
        _ id: String, _ role: String, label: String, text: String, height: Double = 26,
        width: Double? = nil
    ) {
        nodes.append(SimNode(
            id: id, role: role, label: label, text: text,
            frame: CGRect(x: x, y: y, width: width ?? self.width, height: height)
        ))
        y += height + 6
    }

    mutating func row(_ id: String, _ label: String) { add(id, "AXRow", label: label, text: label) }
    mutating func link(_ id: String, _ label: String) { add(id, "AXLink", label: label, text: label) }
    mutating func text(_ text: String) { add("text", "AXStaticText", label: "", text: text) }
    mutating func button(_ id: String, _ label: String) {
        add(id, "AXButton", label: label, text: label, width: Double(label.count) * 8 + 24)
    }
    mutating func check(_ id: String, _ label: String, on: Bool, role: String = "AXCheckBox") {
        add(id, role, label: label, text: (on ? "[x] " : "[ ] ") + label)
        nodes[nodes.count - 1].on = on
    }
    /// The nodes added in `body` are the visible part of a scrolled list.
    mutating func list(above: Bool, below: Bool, _ body: (inout SimUI) -> Void) {
        let first = nodes.count, top = y
        body(&self)
        let area = ScrollArea(x: x, y: top, width: width, height: y - top, above: above, below: below)
        for index in first..<nodes.count { nodes[index].area = area }
    }
    /// A field without `label` is out of the tree while it is empty, like a
    /// real one: its value is the only name it has.
    mutating func field(_ id: String, label: String, value: String, area: Bool = false) {
        add(
            id, area ? "AXTextArea" : "AXTextField", label: label.isEmpty ? value : label,
            text: label.isEmpty ? value : "\(label) \(value)", height: area ? 200 : 26
        )
    }
}

class SimApp {
    let name: String
    let bundleId: String
    let pid: Int32
    unowned let world: SimWorld
    var focus: String?
    var values: [String: String] = [:]
    var menus: [(title: String, items: [String])] = []
    var openMenu: String?

    init(_ name: String, _ bundleId: String, pid: Int32, world: SimWorld) {
        (self.name, self.bundleId, self.pid, self.world) = (name, bundleId, pid, world)
    }

    /// What is selected, where the labels do not show it.
    var selection: String { "" }

    // What an app fills in.
    func content(_ ui: inout SimUI) {}
    func activate(_ id: String) {}
    /// Return in a field, or with nothing focused.
    func commit(_ field: String?) {}
    func shortcut(_ keys: String) {}
    func scroll(_ direction: Direction, at node: SimNode?) {}
    func edited(_ field: String) {}

    func nodes() -> [SimNode] {
        var ui = SimUI()
        content(&ui)
        ui.menuBar(
            ["Apple", name] + menus.map(\.title) + ["Window", "Help"], open: openMenu,
            items: menus.first { $0.title == openMenu }?.items ?? []
        )
        return ui.nodes
    }

    func click(_ node: SimNode) {
        if node.id.hasPrefix("menu:") {
            openMenu = node.label
            return
        }
        openMenu = nil
        if node.role == "AXTextField" || node.role == "AXTextArea" {
            focus = node.id
            return
        }
        activate(node.id)
    }

    func type(_ text: String) {
        guard let focus else {
            world.note("typed \"\(text)\" with no field focused")
            return
        }
        values[focus, default: ""] += text
        edited(focus)
    }

    func press(_ combo: KeyCombo) {
        switch combo.keys {
        case "return": commit(focus)
        case "escape": openMenu = nil
        default: shortcut(combo.keys)
        }
    }

    func value(_ field: String) -> String { values[field] ?? "" }
    func mutate(_ change: String) { world.mutate(change) }
}

final class SimWorld: LiveScreenProbe, InputPosting, @unchecked Sendable {
    static let size = CGSize(width: 1440, height: 900)

    private let lock = NSRecursiveLock()
    private var apps: [SimApp] = []
    private var frontIndex = 0
    private var notifications = 0
    private var lastNotification: Double?
    /// Changes that stay: something sent, deleted, created, switched.
    private(set) var mutations: [String] = []
    /// What happened, for reading a failed run.
    private(set) var trace: [String] = []
    var changed: (() -> Void)?

    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    func install(_ apps: [SimApp], front: String) {
        self.apps = apps
        frontIndex = apps.firstIndex { $0.name == front }!
    }

    /// The commands in the front app's menus, which work without opening one.
    func menuCommands() -> [Element] {
        withLock {
            front.menus.flatMap { menu in
                menu.items.map { item in
                    var command = Element(
                        id: "?", role: "AXMenuItem", label: item, x: 0, y: 0, width: 60, height: 24, enabled: true
                    )
                    command.menu = [menu.title]
                    return command
                }
            }
        }
    }

    func choose(_ command: Element) -> Bool {
        withLock {
            trace.append("choose \(command.shownName)")
            front.activate("item:\(command.label)")
            answer()
            return true
        }
    }

    var front: SimApp { withLock { apps[frontIndex] } }

    func app<T: SimApp>(_ type: T.Type) -> T { withLock { apps.compactMap { $0 as? T }.first! } }

    func mutate(_ change: String) {
        mutations.append(change)
        trace.append("  => \(change)")
    }

    func note(_ line: String) { withLock { trace.append(line) } }

    /// Bring an app forward; one that is not simulated is an empty window.
    func open(_ ref: AppRef) -> LiveOpenedApp {
        withLock {
            trace.append("open \(ref.name)")
            if let index = apps.firstIndex(where: { $0.bundleId == ref.bundleId || $0.name == ref.name }) {
                frontIndex = index
            } else {
                apps.append(SimApp(ref.name, ref.bundleId, pid: Int32(990_100 + apps.count), world: self))
                frontIndex = apps.count - 1
            }
            answer()
            return LiveOpenedApp(ok: true, pid: apps[frontIndex].pid, message: "opened")
        }
    }

    func openURL(_ url: URL) -> Bool {
        withLock {
            trace.append("open \(url.absoluteString)")
            guard let index = apps.firstIndex(where: { $0 is SafariSim }) else { return false }
            frontIndex = index
            (apps[index] as? SafariSim)?.page = .web(url.absoluteString)
            answer()
            return true
        }
    }

    private func answer() {
        notifications += 1
        lastNotification = LiveClock.nowMs()
        changed?()
    }

    // MARK: LiveScreenProbe

    var notificationCount: Int { withLock { notifications } }
    var lastNotificationMs: Double? { withLock { lastNotification } }

    func freshTree(frontPid: pid_t, excludePid: Int32?) throws -> [Element] {
        withLock {
            // The walk follows the pid it is given, not what is in front.
            let app = apps.first { $0.pid == frontPid } ?? apps[frontIndex]
            let ids = elementIds()
            return app.nodes().filter(\.inTree).enumerated().map { index, node in
                var element = Element(
                    id: index < ids.count ? ids[index] : String(index), role: node.role,
                    label: String(node.label.prefix(labelMaxChars)),
                    x: node.frame.minX, y: node.frame.minY,
                    width: node.frame.width, height: node.frame.height, enabled: true
                )
                element.on = node.on
                element.area = node.area
                return element
            }
        }
    }

    func focusedField() -> FocusedField? {
        withLock {
            let app = apps[frontIndex]
            guard let focus = app.focus else { return nil }
            // A field that left the screen has no focus.
            guard let node = app.nodes().first(where: { $0.id == focus }) else { return nil }
            return FocusedField(role: node.role, subrole: node.subrole, label: node.label)
        }
    }

    // MARK: InputPosting

    func keyDown(_ combo: KeyCombo) {
        act("press \(combo.keys)") { $0.press(combo) }
    }
    func keyUp(_ combo: KeyCombo) {}
    func postText(_ text: String) { act("type \"\(text)\"") { $0.type(text) } }
    func mouseMove(to point: CGPoint) {}
    func mouseDrag(to point: CGPoint) {}
    func mouseUp(at point: CGPoint) {}
    func mouseDown(at point: CGPoint) {
        withLock {
            // Open menus are drawn last, over the window.
            guard let node = apps[frontIndex].nodes().last(where: {
                $0.role != "AXStaticText" && $0.frame.contains(point)
            }) else {
                trace.append("click on nothing at \(Int(point.x)),\(Int(point.y))")
                return
            }
            act("click \(node.label.isEmpty ? node.id : node.label) (\(node.role))") { $0.click(node) }
        }
    }
    func scroll(direction: Direction, amount: Int, at point: CGPoint?) {
        // The list under the pointer scrolls; without a point it is the
        // middle of the window.
        let point = point ?? CGPoint(x: Self.size.width / 2, y: Self.size.height / 2)
        act("scroll \(direction.rawValue)") { app in
            app.scroll(direction, at: app.nodes().last { $0.frame.insetBy(dx: 0, dy: -4).contains(point) })
        }
    }

    /// Run one input; only a screen that really changed sends notifications.
    private func act(_ line: String, _ body: (SimApp) -> Void) {
        withLock {
            let app = apps[frontIndex]
            let before = fingerprint(app)
            trace.append(line)
            body(app)
            if fingerprint(app) != before || !(apps[frontIndex] === app) { answer() }
        }
    }

    private func fingerprint(_ app: SimApp) -> String {
        app.nodes().map { "\($0.id)|\($0.text)|\($0.frame.minY)" }.joined(separator: "\n") + "#\(app.focus ?? "")#\(app.selection)"
    }

    // MARK: Screenshot

    func screenshot(to url: URL) throws {
        let nodes = withLock { apps[frontIndex].nodes() }
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(Self.size.width), pixelsHigh: Int(Self.size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { throw SkyfallError("no bitmap for the simulated screen") }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(origin: .zero, size: Self.size).fill()
        for node in nodes {
            let rect = NSRect(
                x: node.frame.minX, y: Self.size.height - node.frame.maxY,
                width: node.frame.width, height: node.frame.height
            )
            if node.role != "AXStaticText" {
                NSColor(white: node.role == "AXButton" ? 0.86 : 0.96, alpha: 1).setFill()
                rect.fill()
                NSColor(white: 0.7, alpha: 1).setStroke()
                NSBezierPath(rect: rect).stroke()
            }
            (node.text as NSString).draw(
                in: rect.insetBy(dx: 6, dy: 3),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black]
            )
        }
        guard let data = bitmap.representation(using: .png, properties: [:])
        else { throw SkyfallError("could not encode the simulated screen") }
        try data.write(to: url)
    }
}
