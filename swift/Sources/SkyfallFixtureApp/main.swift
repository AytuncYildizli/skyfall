import AppKit

// ---------------------------------------------------------------------------
// SkyfallFixtureApp — the live-control fixture, a small standalone AppKit app.
//
// It offers the controls live control is tested against: buttons, an editable
// text field, a list, a delete action that asks for confirmation, and an undo
// stack (⌘Z / Edit menu) for the delete and text edits. It has no network or
// model code and is only a target, never a real user app.
//
// With --background it opens behind every other window, with a list to scroll,
// and never comes to the front. With --windowless it runs without a window
// until it is opened again.
// ---------------------------------------------------------------------------

@MainActor
final class FixtureAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate,
    NSTableViewDataSource, NSTableViewDelegate
{
    private var window: NSWindow!
    private var nameField: NSTextField!
    private var statusLabel: NSTextField!
    private var resultLabel: NSTextField!
    private var countLabel: NSTextField!
    private var trashLabel: NSTextField!
    private var tableView: NSTableView!
    private let undoManagerForWindow = UndoManager()

    private let inBackground = CommandLine.arguments.contains("--background")
    private lazy var items = (1...(inBackground ? 60 : 3)).map { "Receipt \($0)" }
    private var trash: [String] = []
    private var resultCount = 0

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        guard !inBackground else { return window.orderBack(nil) }
        NSApp.setActivationPolicy(.regular)
        guard !CommandLine.arguments.contains("--windowless") else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nameField)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { window.makeKeyAndOrderFront(nil) }
        return true
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        undoManagerForWindow
    }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Skyfall Fixture", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: #selector(undoPressed), keyEquivalent: "z").target = self
        let redo = editMenu.addItem(withTitle: "Redo", action: #selector(redoPressed), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        redo.target = self
        editItem.submenu = editMenu

        let itemItem = NSMenuItem()
        main.addItem(itemItem)
        let itemMenu = NSMenu(title: "Item")
        let exportItem = itemMenu.addItem(withTitle: "Export As", action: nil, keyEquivalent: "")
        exportItem.submenu = NSMenu(title: "Export As")
        for format in ["PDF…", "Text…"] {
            exportItem.submenu?.addItem(withTitle: format, action: #selector(exportPressed), keyEquivalent: "").target = self
        }
        // Without an action it is never enabled.
        itemMenu.addItem(withTitle: "Merge Items", action: nil, keyEquivalent: "")
        itemItem.submenu = itemMenu
        NSApp.mainMenu = main
    }

    private func buildWindow() {
        let frame = NSRect(x: 0, y: 0, width: 620, height: 440)
        window = NSWindow(
            contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Skyfall Fixture"
        window.delegate = self
        window.center()

        let content = NSView(frame: frame)
        window.contentView = content

        func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: size, weight: weight)
            field.translatesAutoresizingMaskIntoConstraints = false
            return field
        }

        let heading = label("Skyfall Fixture", size: 18, weight: .semibold)
        heading.setAccessibilityLabel("Fixture Heading")
        statusLabel = label("Ready", size: 12)
        statusLabel.setAccessibilityLabel("Status")
        nameField = NSTextField()
        nameField.placeholderString = "Type a value"
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.setAccessibilityLabel("Name Field")

        let searchButton = NSButton(title: "Search", target: self, action: #selector(searchPressed))
        searchButton.bezelStyle = .rounded
        searchButton.setAccessibilityLabel("Search")
        let countButton = NSButton(title: "Add One", target: self, action: #selector(countPressed))
        countButton.bezelStyle = .rounded
        countButton.setAccessibilityLabel("Add One")
        let deleteButton = NSButton(title: "Move to Trash", target: self, action: #selector(deletePressed))
        deleteButton.bezelStyle = .rounded
        deleteButton.setAccessibilityLabel("Move to Trash")
        let restoreButton = NSButton(title: "Put Back", target: self, action: #selector(putBackPressed))
        restoreButton.bezelStyle = .rounded
        restoreButton.setAccessibilityLabel("Put Back")

        let buttons = NSStackView(views: [searchButton, countButton, deleteButton, restoreButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false

        resultLabel = label("Result: 0", size: 12)
        resultLabel.setAccessibilityLabel("Result")
        countLabel = label("Items: \(items.count)", size: 12)
        countLabel.setAccessibilityLabel("Items Count")
        trashLabel = label("Trash: empty", size: 12)
        trashLabel.setAccessibilityLabel("Trash")

        tableView = NSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        column.title = "Items"
        column.width = 520
        tableView.addTableColumn(column)
        tableView.headerView = NSTableHeaderView()
        tableView.rowHeight = 24
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityLabel("Items")
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.verticalScroller?.setAccessibilityLabel("Scrolled")
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [
            heading, statusLabel, nameField, buttons, resultLabel, countLabel, trashLabel, scroll,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            nameField.widthAnchor.constraint(equalToConstant: 360),
            scroll.widthAnchor.constraint(equalToConstant: 560),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            buttons.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
        ])
    }

    // MARK: Actions

    @objc private func searchPressed() {
        let query = nameField.stringValue
        resultCount += 1
        resultLabel.stringValue = "Result: \(resultCount) (\(query.isEmpty ? "all" : query))"
        statusLabel.stringValue = "Searched \(query.isEmpty ? "everything" : query)"
    }

    @objc private func exportPressed(_ sender: NSMenuItem) {
        statusLabel.stringValue = "Exported \(sender.title)"
    }

    @objc private func countPressed() {
        resultCount += 1
        resultLabel.stringValue = "Result: \(resultCount)"
        statusLabel.stringValue = "Added one"
    }

    @objc private func deletePressed() {
        let row = tableView.selectedRow >= 0 ? tableView.selectedRow : max(0, items.count - 1)
        guard items.indices.contains(row) else { return }
        let item = items[row]
        let alert = NSAlert()
        alert.messageText = "Move \"\(item)\" to Trash?"
        alert.informativeText = "The fixture asks before deleting. Undo can put it back."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.moveToTrash(row: row)
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }

    private func moveToTrash(row: Int) {
        guard items.indices.contains(row) else { return }
        let item = items.remove(at: row)
        let trashIndex = trash.count
        trash.append(item)
        registerUndo("Put Back") { [weak self] target in
            guard let self else { return }
            self.restoreFromTrash(item: item, trashIndex: trashIndex, row: row)
            if target === self { self.undoManagerForWindow.setActionName("Put Back") }
        }
        statusLabel.stringValue = "Moved \(item) to Trash"
        refresh()
    }

    private func restoreFromTrash(item: String, trashIndex: Int, row: Int) {
        if trash.indices.contains(trashIndex), trash[trashIndex] == item {
            trash.remove(at: trashIndex)
        } else if let index = trash.firstIndex(of: item) {
            trash.remove(at: index)
        }
        let safeRow = min(max(0, row), items.count)
        items.insert(item, at: safeRow)
        statusLabel.stringValue = "Put back \(item)"
        registerUndo("Move to Trash") { [weak self] target in
            guard let self else { return }
            if self.items.indices.contains(safeRow), self.items[safeRow] == item {
                self.moveToTrash(row: safeRow)
                if target === self { self.undoManagerForWindow.setActionName("Move to Trash") }
            }
        }
        refresh()
    }

    @objc private func putBackPressed() {
        guard !trash.isEmpty else { return }
        let index = trash.count - 1
        let item = trash[index]
        trash.remove(at: index)
        items.append(item)
        statusLabel.stringValue = "Put back \(item)"
        refresh()
    }

    private func refresh() {
        tableView.reloadData()
        countLabel.stringValue = "Items: \(items.count)"
        trashLabel.stringValue = "Trash: \(trash.isEmpty ? "empty" : trash.joined(separator: ", "))"
    }

    // MARK: Undo

    private func registerUndo(_ name: String, _ body: @escaping (FixtureAppDelegate) -> Void) {
        undoManagerForWindow.registerUndo(withTarget: self) { target in
            body(target)
        }
        undoManagerForWindow.setActionName(name)
    }

    @objc private func undoPressed() {
        if undoManagerForWindow.canUndo {
            undoManagerForWindow.undo()
            statusLabel.stringValue = "Undo: \(undoManagerForWindow.undoActionName)"
        }
    }

    @objc private func redoPressed() {
        if undoManagerForWindow.canRedo {
            undoManagerForWindow.redo()
            statusLabel.stringValue = "Redo: \(undoManagerForWindow.redoActionName)"
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("FixtureItemCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            let newCell = NSTableCellView()
            newCell.identifier = id
            let text = NSTextField(labelWithString: "")
            text.translatesAutoresizingMaskIntoConstraints = false
            newCell.addSubview(text)
            newCell.textField = text
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: newCell.leadingAnchor, constant: 4),
                text.centerYAnchor.constraint(equalTo: newCell.centerYAnchor),
                text.trailingAnchor.constraint(lessThanOrEqualTo: newCell.trailingAnchor, constant: -4),
            ])
            cell = newCell
        }
        cell.textField?.stringValue = items[row]
        return cell
    }
}

let app = NSApplication.shared
let delegate = FixtureAppDelegate()
app.delegate = delegate
app.run()
