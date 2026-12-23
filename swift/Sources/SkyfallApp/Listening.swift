import SkyfallCore
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// Settings › Voice: when Skyfall takes what it hears as a request.
// ---------------------------------------------------------------------------

struct ListeningSections: View {
    @Binding var activation: VoiceActivation
    @Binding var nameAlone: Bool
    @Binding var staysAwakeSeconds: Double

    /// In the order of the cards.
    static let modes: [VoiceActivation] = [.handsFree, .wakePhrase, .holdToTalk]

    var body: some View {
        Section {
            HStack(spacing: 10) {
                ForEach(Self.modes, id: \.self, content: card)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(Array(examples.enumerated()), id: \.offset) { index, example in
                    if index > 0 { Divider().padding(.leading, 26) }
                    exampleRow(example)
                }
            }
            if activation == .wakePhrase {
                Toggle(isOn: $nameAlone) {
                    Text("“Skyfall” alone is enough")
                    Text("“Skyfall, open Safari” works without “hey”. It may also react when you talk about Skyfall.")
                }
                Picker(selection: $staysAwakeSeconds) {
                    ForEach(VoiceSettings.staysAwakeChoices, id: \.self) { seconds in
                        Text(seconds == 0 ? "Always say it" : "\(Int(seconds)) seconds").tag(seconds)
                    }
                } label: {
                    Text("Skip the phrase after a request")
                    Text("For a follow-up right away, such as “now click it”.")
                }
                .pickerStyle(.menu)
            }
        } header: {
            Text("When to listen")
        } footer: {
            if activation == .wakePhrase {
                SettingsFootnote(
                    "“Stop”, and yes or no to a question, need no phrase. The microphone stays on to hear it; what is said stays on this Mac and is not kept.",
                    symbol: "lock.shield"
                )
            }
        }
    }

    // MARK: Cards

    private func title(_ mode: VoiceActivation) -> String {
        switch mode {
        case .handsFree: "Always"
        case .wakePhrase: "“Hey Skyfall”"
        case .holdToTalk: "Hold ⌥Space"
        }
    }

    private func detail(_ mode: VoiceActivation) -> String {
        switch mode {
        case .handsFree: "Just say what you want."
        case .wakePhrase: "Say it first. Other talk is ignored."
        case .holdToTalk: "Hears you while you hold it."
        }
    }

    private func card(_ mode: VoiceActivation) -> some View {
        let selected = activation == mode
        return Button {
            activation = mode
        } label: {
            VStack(spacing: 8) {
                ListeningPicture(mode: mode, selected: selected).frame(height: 44)
                VStack(spacing: 2) {
                    Text(title(mode)).fontWeight(.semibold)
                    Text(detail(mode))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.center)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Color.accentColor.opacity(0.12) : .clear))
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.25), lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Examples

    private struct Example {
        let said: String
        /// Nil: ignored.
        let does: String?
    }

    private var examples: [Example] {
        switch activation {
        case .handsFree:
            [Example(said: "Open Safari", does: "Opens Safari"),
             Example(said: "Can you open the window?", does: "Taken as a request, too")]
        case .wakePhrase:
            [Example(said: nameAlone ? "Skyfall, open Safari" : "Hey Skyfall, open Safari", does: "Opens Safari"),
             Example(said: "Can you open the window?", does: nil)]
        case .holdToTalk:
            [Example(said: "⌥Space + “Open Safari”", does: "Opens Safari"),
             Example(said: "Can you open the window?", does: nil)]
        }
    }

    private func exampleRow(_ example: Example) -> some View {
        HStack(spacing: 10) {
            Image(systemName: example.does == nil ? "speaker.slash" : "waveform")
                .foregroundStyle(example.does == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.accentColor))
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(example.said).foregroundStyle(example.does == nil ? .secondary : .primary)
            Spacer()
            Text(example.does ?? "Ignored").foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private struct ListeningPicture: View {
    let mode: VoiceActivation
    let selected: Bool

    var body: some View {
        let tint = selected ? Color.accentColor : .secondary
        Group {
            switch mode {
            case .handsFree:
                HStack(spacing: 4) {
                    ForEach(Array([14, 26, 38, 22, 34, 18, 10].enumerated()), id: \.offset) { _, height in
                        Capsule().fill(tint).frame(width: 4, height: CGFloat(height))
                    }
                }
            case .wakePhrase:
                HStack(spacing: 7) {
                    Text("Hey")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(tint.opacity(0.16)))
                    HStack(spacing: 4) {
                        ForEach(Array([16, 30, 22].enumerated()), id: \.offset) { _, height in
                            Capsule().fill(tint).frame(width: 4, height: CGFloat(height))
                        }
                    }
                }
            case .holdToTalk:
                HStack(spacing: 5) {
                    key("⌥", width: 26, tint: tint)
                    key("space", width: 62, tint: tint)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func key(_ text: String, width: CGFloat, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: width, height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(tint.opacity(0.5)))
    }
}
