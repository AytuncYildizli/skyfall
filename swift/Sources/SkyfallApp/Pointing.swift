import SkyfallCore
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// Settings › Pointing: what "this" and "here" may mean, with a small window
// to try it on.
// ---------------------------------------------------------------------------

struct PointingSections: View {
    @Binding var pointing: PointingSettings

    var body: some View {
        Section {
            PointingPreview(pointing: pointing)
                .frame(height: 206)
        } footer: {
            SettingsFootnote("Move the mouse over the icons to try it. Nothing is clicked here.", symbol: "cursorarrow")
        }
        Section("Point at something and say") {
            Toggle(isOn: $pointing.clicks) {
                SettingsRowLabel(
                    symbol: "cursorarrow.click", tint: .blue, title: "“Click this”",
                    detail: "Clicks what is under the mouse. Also “click here” and “press this button”."
                )
            }
            Toggle(isOn: $pointing.answers) {
                SettingsRowLabel(
                    symbol: "questionmark", tint: .purple, title: "“What does this do?”",
                    detail: "Tells you the name of an icon and its tooltip. Also “what is this button?”"
                )
            }
        }
        Section {
        } footer: {
            SettingsFootnote(
                "Deleting, sending and buying still ask first, and so does a button without a name. When there is no button under the mouse, “this” means what you last talked about.",
                symbol: "lock.shield"
            )
        }
    }
}

/// A row with a small colored picture, as in System Settings.
struct SettingsRowLabel: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(tint.gradient))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The small print under a section.
struct SettingsFootnote: View {
    let text: String
    let symbol: String?

    init(_ text: String, symbol: String? = nil) {
        self.text = text
        self.symbol = symbol
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(text)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What someone says and what Skyfall makes of it, as two bubbles.
struct SpokenExchange: View {
    let said: String
    let reply: String
    var replySymbol = "checkmark"
    var dimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(said, systemImage: "waveform")
                .foregroundStyle(.secondary)
            Label(reply, systemImage: replySymbol)
                .foregroundStyle(dimmed ? .secondary : .primary)
                .lineLimit(2)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PointingPreview: View {
    let pointing: PointingSettings
    /// The icon under the mouse; one is shown before the mouse comes.
    @State private var hovered: Int?

    private struct Icon {
        let symbol: String
        let name: String
        let help: String
    }

    private static let icons = [
        Icon(symbol: "square.and.pencil", name: "New Note", help: "Create a note"),
        Icon(symbol: "tablecells", name: "Table", help: "Add a table"),
        Icon(symbol: "square.and.arrow.up", name: "Share", help: "Send a copy of this note"),
        Icon(symbol: "lock", name: "Lock", help: "Lock this note with a password"),
        Icon(symbol: "trash", name: "Delete", help: "Move this note to the Trash"),
    ]

    private var shown: Int { hovered ?? 2 }

    private var control: PointedControl {
        let icon = Self.icons[shown]
        return PointedControl(
            element: Element(
                id: "sample", role: "AXButton", label: icon.name, x: 0, y: 0, width: 30, height: 26, enabled: true
            ),
            kind: "button", help: icon.help, appName: "Notes", pid: 0
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            window
            HStack(alignment: .top, spacing: 14) {
                SpokenExchange(
                    said: "What does this do?",
                    reply: pointing.answers ? control.spokenDescription : "Off",
                    replySymbol: pointing.answers ? "text.bubble" : "minus.circle", dimmed: !pointing.answers
                )
                Divider()
                SpokenExchange(
                    said: "Click this",
                    reply: !pointing.clicks ? "Off" : isHighRisk(control.element)
                        ? "Asks you first, then clicks “\(control.element.label)”" : "Clicks “\(control.element.label)”",
                    replySymbol: pointing.clicks ? "cursorarrow.click" : "minus.circle", dimmed: !pointing.clicks
                )
                .frame(width: 176)
            }
            .frame(height: 74, alignment: .top)
        }
    }

    private var window: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 9, height: 9) }
                Spacer()
                ForEach(Self.icons.indices, id: \.self, content: button)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(.quaternary.opacity(0.5))
            VStack(alignment: .leading, spacing: 8) {
                ForEach([150, 260, 220], id: \.self) { width in
                    Capsule().fill(.quaternary).frame(width: width, height: 6)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
        }
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.separator))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sample window with five icons and no names")
    }

    private func button(_ index: Int) -> some View {
        let on = index == shown
        return Image(systemName: Self.icons[index].symbol)
            .font(.system(size: 14))
            .frame(width: 32, height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor.opacity(0.16) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 1.5))
            .overlay(alignment: .bottomTrailing) {
                if on, hovered == nil {
                    Image(systemName: "cursorarrow")
                        .font(.system(size: 15, weight: .semibold))
                        .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
                        .offset(x: 5, y: 9)
                }
            }
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hovered = index } else if hovered == index { hovered = nil }
            }
            .animation(.easeOut(duration: 0.12), value: on)
    }
}
