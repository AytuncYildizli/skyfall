import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// Settings › Agents: the limits of each agent
// ---------------------------------------------------------------------------

extension AgentLimits {
    /// In a few words, for the list.
    func summary(at now: Date = Date()) -> String {
        guard !isEmpty else { return "No limits of its own" }
        var parts: [String] = []
        if let until {
            let time = Calendar.current.isDate(until, inSameDayAs: now)
                ? until.formatted(date: .omitted, time: .shortened) : until.formatted(date: .abbreviated, time: .shortened)
            parts.append(hasEnded(at: now) ? "Ended \(time)" : "Until \(time)")
        }
        if readsOnly { parts.append("Reads only") }
        if apps != nil { parts.append(appNames.isEmpty ? "No apps" : appNames.joined(separator: ", ")) }
        return parts.joined(separator: " \u{00B7} ")
    }
}

struct AgentLimitsSection: View {
    @Binding var agents: AgentSettings
    /// Agents that are there now, by the name they are shown with.
    let connected: [String]

    private struct Edited: Identifiable { let id: String }
    @State private var edited: Edited?

    static func names(connected: [String], limited: some Sequence<String>) -> [String] {
        Set(connected).union(limited).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        let names = Self.names(connected: connected, limited: agents.limits.keys)
        if !names.isEmpty {
            Section {
                ForEach(names, id: \.self) { name in
                    LabeledContent {
                        Button("Limits\u{2026}") { edited = Edited(id: name) }
                            .controlSize(.small)
                            .accessibilityLabel("Limits of \(name)")
                    } label: {
                        Text(name).lineLimit(1)
                        TimelineView(.everyMinute) { context in
                            Text(agents.limits(for: name).summary(at: context.date)).lineLimit(2)
                        }
                    }
                }
            } header: {
                Text("Limits for each agent")
            } footer: {
                SettingsFootnote(
                    "Limits go by the name an agent gives itself, so all its sessions share them. An agent that uses another name does not have them.",
                    symbol: "person.badge.shield.checkmark"
                )
            }
            .sheet(item: $edited) { agent in
                AgentLimitsSheet(name: agent.id, limits: Binding(
                    get: { agents.limits(for: agent.id) }, set: { agents.setLimits($0, for: agent.id) }
                ))
            }
        }
    }
}

struct AgentLimitsSheet: View {
    let name: String
    @Binding var limits: AgentLimits
    @Environment(\.dismiss) private var dismiss

    private static let hours: [(title: String, count: Double)] = [
        ("In 1 hour", 1), ("In 8 hours", 8), ("In 1 day", 24), ("In 7 days", 168),
    ]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Toggle(isOn: $limits.readsOnly) {
                        Text("Read only")
                        Text("It can look at windows, but not click, type or open anything.")
                    }
                    LabeledContent {
                        Menu(limits.until?.formatted(date: .abbreviated, time: .shortened) ?? "Never") {
                            Button("Never") { limits.until = nil }
                            Divider()
                            ForEach(Self.hours, id: \.count) { choice in
                                Button(choice.title) { limits.until = Date().addingTimeInterval(choice.count * 3600) }
                            }
                        }
                        .fixedSize()
                        .accessibilityLabel("Access ends")
                    } label: {
                        Text("Access ends")
                        Text("After that it can do nothing until you change this.")
                    }
                } header: {
                    Text("Limits for \(name)")
                }
                Section {
                    Picker("Apps", selection: Binding(
                        get: { limits.apps != nil }, set: { limits.apps = $0 ? limits.apps ?? [:] : nil }
                    )) {
                        Text("All apps").tag(false)
                        Text("Only these").tag(true)
                    }
                    if let apps = limits.apps {
                        ForEach(apps.sorted { $0.value < $1.value }, id: \.key) { bundleId, app in
                            LabeledContent(app) {
                                Button("Remove") { limits.apps?[bundleId] = nil }
                                    .controlSize(.small)
                                    .accessibilityLabel("Remove \(app)")
                            }
                        }
                        AddAppMenu(chosen: apps, prompt: "Add") { limits.apps?[$0] = $1 }
                    }
                } footer: {
                    SettingsFootnote(
                        limits.apps?.isEmpty == true
                            ? "Without an app on the list it can use none."
                            : "The list approves nothing: questions come as before. Web addresses open only if your browser is allowed.",
                        symbol: "macwindow"
                    )
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Remove Limits") { limits = AgentLimits() }.disabled(limits.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 440, height: 440)
    }
}
