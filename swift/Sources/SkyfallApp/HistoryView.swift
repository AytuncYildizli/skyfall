import AppKit
import SwiftUI
import SkyfallSession

// ---------------------------------------------------------------------------
// History: searchable local action log, grouped by day. Never leaves the Mac.
// ---------------------------------------------------------------------------

struct HistoryView: View {
    @State private var entries: [ActionLogEntry] = ActionLog.shared.entries()
    @State private var query = ""
    @State private var selection: Int?

    private var filtered: [(Int, ActionLogEntry)] {
        let indexed = Array(entries.enumerated()).reversed()
        if query.isEmpty { return indexed.map { ($0.offset, $0.element) } }
        return indexed.compactMap { index, entry in
            let hay = [entry.request, entry.action, entry.target ?? "", entry.app ?? "", entry.result]
                .joined(separator: " ")
            return hay.localizedCaseInsensitiveContains(query) ? (index, entry) : nil
        }
    }

    private var groups: [(String, [(Int, ActionLogEntry)])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filtered) { _, entry -> String in
            if calendar.isDateInToday(entry.timestamp) { return "Today" }
            if calendar.isDateInYesterday(entry.timestamp) { return "Yesterday" }
            return "Earlier"
        }
        return ["Today", "Yesterday", "Earlier"].compactMap { day in
            grouped[day].map { (day, $0) }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(groups, id: \.0) { day, rows in
                    Section(day) {
                        ForEach(rows, id: \.0) { index, entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.request).font(.callout).lineLimit(2)
                                Text(entry.action).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .tag(index)
                            .accessibilityLabel("\(entry.request), \(entry.action)")
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .sidebar, prompt: "Search history")
            .navigationTitle("History")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            if let selection, entries.indices.contains(selection) {
                detail(entries[selection])
            } else if let first = filtered.first {
                detail(first.1)
            } else {
                ContentUnavailableView(
                    query.isEmpty ? "No actions yet" : "No matching actions",
                    systemImage: "clock",
                    description: Text(
                        HistorySettings().saves
                            ? "Live actions stay on this Mac."
                            : "Saving history is off. Turn it on in Settings › Privacy."
                    )
                )
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Clear history") {
                    ActionLog.shared.clear()
                    entries = []
                    selection = nil
                }
                .disabled(entries.isEmpty)
            }
            ToolbarItem(placement: .automatic) {
                Button("Reload") { entries = ActionLog.shared.entries() }
            }
        }
    }

    private func detail(_ entry: ActionLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(entry.request).font(.title3.weight(.semibold))
            labeled("Action", entry.action)
            if let target = entry.target { labeled("Target", target) }
            if let app = entry.app { labeled("App", app) }
            labeled("Result", entry.result)
            if let confirmed = entry.confirmed {
                labeled("Confirmed", confirmed == .click ? "By your click" : "By your yes")
            }
            labeled("Time", entry.timestamp.formatted(date: .abbreviated, time: .standard))
            Text("Stored locally at \((ActionLog.shared.logURL.path as NSString).abbreviatingWithTildeInPath)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body).textSelection(.enabled)
        }
    }
}

@MainActor
final class HistoryController {
    private var window: NSWindow?

    func show() {
        if let window {
            window.contentView = NSHostingView(rootView: HistoryView())
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: true
        )
        window.title = "Yondu History"
        window.minSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("SkyfallHistory")
        window.contentView = NSHostingView(rootView: HistoryView())
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }
}
