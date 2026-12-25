import AppKit
import AVFoundation
import SkyfallCore
import SkyfallOnboarding
import SkyfallSession
import SkyfallVoice
import SwiftUI
import UniformTypeIdentifiers

// ---------------------------------------------------------------------------
// Sections of the Settings window that look after their own values. Where
// macOS holds the truth (login item, permissions, microphones) they read it
// again whenever it may have changed.
// ---------------------------------------------------------------------------

private struct Footnote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - General

struct StartAtLoginSection: View {
    /// Setup shows the same choice.
    let state: OnboardingState
    @State private var status = LoginItem.status
    @State private var problem: String?

    var body: some View {
        Section("Startup") {
            Toggle(isOn: Binding(get: { status == .on }, set: change)) {
                Text("Start at login")
                if status == .needsApproval {
                    Text("Turned off in System Settings › General › Login Items.")
                }
            }
            if status == .needsApproval {
                Button("Open Login Items…") { LoginItem.openSystemSettings() }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .onAppear { status = LoginItem.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = LoginItem.status
        }
    }

    private func change(_ on: Bool) {
        problem = nil
        do {
            try LoginItem.set(on)
        } catch {
            problem = "macOS did not change it: \(error.localizedDescription)"
        }
        status = LoginItem.status
        state.setStartAtLogin(status == .on)
        if on, status == .needsApproval { LoginItem.openSystemSettings() }
    }
}

struct PermissionsSection: View {
    let permissions: Permissions
    /// False once the window is closed, which SwiftUI does not notice.
    let isOnScreen: () -> Bool
    let onMicrophoneAllowed: () -> Void
    @State private var granted: PermissionSnapshot
    @State private var askedForScreen = false

    init(
        permissions: Permissions, isOnScreen: @escaping () -> Bool, onMicrophoneAllowed: @escaping () -> Void
    ) {
        self.permissions = permissions
        self.isOnScreen = isOnScreen
        self.onMicrophoneAllowed = onMicrophoneAllowed
        _granted = State(initialValue: permissions.snapshot())
    }

    var body: some View {
        Section("Permissions") {
            row("Accessibility", "Lets Yondu read windows, click and type.", granted.accessibility) {
                Task { await permissions.requestAccessibility() }
            }
            row("Screen Recording", screenDetail, granted.screenRecording) {
                if askedForScreen {
                    permissions.openScreenRecordingSettings()
                } else {
                    // Puts Skyfall in the list, and may show the dialog of macOS.
                    askedForScreen = true
                    permissions.requestScreenRecording()
                }
            }
            if askedForScreen, !granted.screenRecording {
                LabeledContent("Allowed it already?") {
                    Button("Relaunch Yondu") { permissions.relaunch() }
                }
            }
            row("Microphone", "Only for voice requests.", granted.microphone) {
                Task {
                    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                        if await permissions.requestMicrophone() { onMicrophoneAllowed() }
                    } else {
                        permissions.openMicrophoneSettings()
                    }
                }
            }
        }
        .task {
            // macOS sends no message when a permission changes.
            while !Task.isCancelled {
                if isOnScreen() { granted = permissions.snapshot() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var screenDetail: String {
        askedForScreen && !granted.screenRecording
            ? "Takes effect when Yondu starts again." : "Lets Yondu see what is on the screen."
    }

    private func row(
        _ title: String, _ detail: String, _ isGranted: Bool, allow: @escaping () -> Void
    ) -> some View {
        LabeledContent {
            if isGranted {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Allow…", action: allow).accessibilityLabel("Allow \(title)")
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }
}

// MARK: - Actions

extension LiveSettings {
    /// How the person takes over from Yondu or stops it.
    var stopHint: String {
        strictMouseTakeover
            ? "Move the mouse or press a key to pause Yondu. Esc stops it."
            : "You can keep using your mouse while Yondu works. Esc stops it."
    }
}

struct TakeoverSection: View {
    @Binding var strict: Bool

    var body: some View {
        Section("Your mouse and keyboard") {
            Toggle(isOn: $strict) {
                Text("Pause when I use the mouse or keyboard")
                Text("When this is off, Yondu keeps working while you move the mouse. If an app needs the real pointer, Yondu borrows it for that step and puts it back.")
            }
        }
    }
}

struct BlockedAppsSection: View {
    let apps: [String: String]
    let block: (_ bundleId: String, _ name: String) -> Void
    let unblock: (_ bundleId: String) -> Void

    var body: some View {
        Section {
            ForEach(apps.sorted { $0.value < $1.value }, id: \.key) { bundleId, name in
                LabeledContent(name) {
                    Button("Remove") { unblock(bundleId) }
                        .controlSize(.small)
                        .accessibilityLabel("Stop blocking \(name)")
                }
            }
            AddAppMenu(chosen: apps, prompt: "Never Act In", add: block)
        } header: {
            Text("Never act in")
        } footer: {
            Footnote("Yondu never opens these apps, clicks or types in them, whatever is chosen above. It can still read them to answer a question.")
        }
    }
}

/// Picks an app that runs, or any from the disk.
struct AddAppMenu: View {
    /// Not offered again, by bundle id.
    let chosen: [String: String]
    /// The button of the open panel.
    let prompt: String
    let add: (_ bundleId: String, _ name: String) -> Void

    var body: some View {
        Menu("Add App…") {
            ForEach(running, id: \.bundleId) { app in
                Button(app.name) { add(app.bundleId, app.name) }
            }
            Divider()
            Button("Choose from Applications…") { choose() }
        }
        .fixedSize()
    }

    private var running: [(bundleId: String, name: String)] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0 != .current }
            .compactMap { app in
                guard let id = app.bundleIdentifier, chosen[id] == nil, let name = app.localizedName else { return nil }
                return (id, name)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = prompt
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier else { continue }
            add(id, FileManager.default.displayName(atPath: url.path).replacing(/\.app$/, with: ""))
        }
    }
}

// MARK: - Voice

struct MicrophoneRows: View {
    @ObservedObject var store: SnapshotStore
    let onChange: () -> Void
    @State private var chosen = VoiceSettings().inputDevice
    @State private var inputs = AudioInputs.available()

    var body: some View {
        Picker(selection: Binding(get: { chosen }, set: change)) {
            Text("System default").tag(String?.none)
            Divider()
            ForEach(inputs) { Text($0.name).tag(Optional($0.id)) }
            if let chosen, isMissing { Text("Not connected").tag(Optional(chosen)) }
        } label: {
            Text("Microphone")
            if isMissing { Text("Not connected. Yondu uses the system default until it is back.") }
        }
        .pickerStyle(.menu)
        .task {
            while !Task.isCancelled {
                inputs = AudioInputs.available()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        LabeledContent("Input level") {
            if store.snapshot.micEnabled {
                ProgressView(value: MicLevel.display(rms: store.snapshot.inputLevel))
                    .frame(width: 180)
                    .accessibilityLabel("Input level")
            } else {
                Text("Not listening").foregroundStyle(.secondary)
            }
        }
    }

    private var isMissing: Bool {
        chosen.map { id in !inputs.contains { $0.id == id } } ?? false
    }

    private func change(_ id: String?) {
        guard id != chosen else { return }
        chosen = id
        VoiceSettings().inputDevice = id
        onChange()
    }
}

struct SpeechLanguageRow: View {
    let engine: VoiceEngineKind
    let onChange: () -> Void
    @State private var chosen = VoiceSettings().speechLanguage
    @State private var languages: [String] = []

    var body: some View {
        Picker(selection: Binding(get: { chosen }, set: change)) {
            ForEach(choices, id: \.self) { Text(Self.name($0)).tag($0) }
        } label: {
            Text("Language")
            Text(engine == .appleSpeechAnalyzer
                 ? "macOS downloads a language the first time. Supports English (en-US) and Turkish (tr-TR) commands and replies."
                 : "Only for Apple SpeechAnalyzer.")
        }
        .pickerStyle(.menu)
        .disabled(engine != .appleSpeechAnalyzer)
        .task { languages = await AppleSpeechEngine.supportedLanguages() }
    }

    /// English, Turkish (tr-TR), and the chosen locale are always available immediately.
    private var choices: [String] {
        Set(languages + [chosen, "en-US", "tr-TR"]).sorted {
            Self.name($0).localizedStandardCompare(Self.name($1)) == .orderedAscending
        }
    }

    static func name(_ language: String) -> String {
        Locale.current.localizedString(forIdentifier: language) ?? language
    }

    private func change(_ language: String) {
        guard language != chosen else { return }
        chosen = language
        VoiceSettings().speechLanguage = language
        onChange()
    }
}

/// One row of the speech corrections, also while it is half filled in.
struct SpeechCorrection: Identifiable, Equatable {
    let id = UUID()
    var heard = ""
    var meant = ""

    static func rows(_ words: [String: String]) -> [SpeechCorrection] {
        words.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { SpeechCorrection(heard: $0.key, meant: $0.value) }
    }

    /// Only complete rows; of two for the same words the later one counts.
    static func words(_ rows: [SpeechCorrection]) -> [String: String] {
        var words: [String: String] = [:]
        for row in rows {
            let heard = row.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            let meant = row.meant.trimmingCharacters(in: .whitespacesAndNewlines)
            if !heard.isEmpty, !meant.isEmpty { words[heard] = meant }
        }
        return words
    }
}

struct SpeechCorrectionsSection: View {
    @State private var rows: [SpeechCorrection]
    @FocusState private var focused: UUID?

    init(words: [String: String] = CustomWords.load()) {
        _rows = State(initialValue: SpeechCorrection.rows(words))
    }

    var body: some View {
        Section {
            if !rows.isEmpty {
                HStack(spacing: 8) {
                    Text("When Yondu hears").frame(maxWidth: .infinity, alignment: .leading)
                    arrow.hidden()
                    Text("You mean").frame(maxWidth: .infinity, alignment: .leading)
                    removeButton {}.hidden()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
            ForEach($rows) { $row in
                HStack(spacing: 8) {
                    TextField("When Yondu hears", text: $row.heard, prompt: Text("get hub"))
                        .focused($focused, equals: row.id)
                    arrow
                    TextField("You mean", text: $row.meant, prompt: Text("GitHub"))
                    removeButton { rows.removeAll { $0.id == row.id } }
                        .accessibilityLabel("Remove the correction for \(row.heard)")
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
            }
            Button("Add Correction") {
                let row = SpeechCorrection()
                rows.append(row)
                // The field is there after this update.
                Task { focused = row.id }
            }
            .disabled(rows.count >= CustomWords.maxEntries)
        } header: {
            Text("Speech corrections")
            Text("Does Yondu keep mishearing a name? Add what it writes and what you really said. For example, “get hub” becomes “GitHub”.")
        } footer: {
            Footnote("Matches whole words, in every request from now on. Text you ask Yondu to type stays as you said it.")
        }
        .onChange(of: rows) { try? CustomWords.save(SpeechCorrection.words(rows)) }
    }

    private var arrow: some View {
        Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
            .buttonStyle(.plain)
    }
}

/// The voices offered for replies.
enum ReplyVoices {
    struct Choice: Identifiable, Equatable {
        let id: String
        let title: String
    }

    /// English, which Skyfall answers in, and the person's own languages.
    /// Joke voices are left out.
    static func choices(
        voices: [AVSpeechSynthesisVoice] = AVSpeechSynthesisVoice.speechVoices(),
        languages: [String] = Locale.preferredLanguages
    ) -> [Choice] {
        let wanted = Set((["en", "tr"] + languages).compactMap { Locale(identifier: $0).language.languageCode })
        return voices
            .filter { voice in
                !voice.voiceTraits.contains(.isNoveltyVoice)
                    && Locale(identifier: voice.language).language.languageCode.map(wanted.contains) == true
            }
            .map { Choice(id: $0.identifier, title: title($0)) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func title(_ voice: AVSpeechSynthesisVoice) -> String {
        let language = Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
        // Some names carry their quality already.
        let quality = switch voice.quality {
        case .enhanced where !voice.name.contains("("): " (Enhanced)"
        case .premium where !voice.name.contains("("): " (Premium)"
        default: ""
        }
        return "\(voice.name)\(quality) · \(language)"
    }
}

struct ReplyVoiceRows: View {
    let speaks: Bool
    let preview: () -> Void
    @State private var voice = VoiceSettings().replyVoice
    @State private var speed = VoiceSettings().replySpeed
    @State private var choices = ReplyVoices.choices()

    var body: some View {
        Group {
            Picker(selection: Binding(get: { voice }, set: { voice = $0; VoiceSettings().replyVoice = $0 })) {
                Text("System default").tag(String?.none)
                Divider()
                ForEach(choices) { Text($0.title).tag(Optional($0.id)) }
                if let voice, !choices.contains(where: { $0.id == voice }) {
                    Text("Not installed").tag(Optional(voice))
                }
            } label: {
                Text("Voice")
                Text("More voices: System Settings › Accessibility › Read & Speak.")
            }
            .pickerStyle(.menu)
            LabeledContent("Speed") {
                Slider(
                    value: Binding(get: { speed }, set: { speed = $0; VoiceSettings().replySpeed = $0 }),
                    in: VoiceSettings.replySpeeds
                ) {
                    Text("Speed")
                } minimumValueLabel: {
                    Text("Slow").font(.caption)
                } maximumValueLabel: {
                    Text("Fast").font(.caption)
                }
                .labelsHidden()
                .foregroundStyle(.secondary)
                .frame(width: 240)
            }
            LabeledContent("Try it") { Button("Preview", action: preview) }
        }
        .disabled(!speaks)
        .onReceive(NotificationCenter.default.publisher(
            for: AVSpeechSynthesizer.availableVoicesDidChangeNotification
        ).receive(on: DispatchQueue.main)) { _ in choices = ReplyVoices.choices() }
    }
}

// MARK: - Models

struct EnginesSection: View {
    let engines: EngineLabels

    var body: some View {
        Section("In use now") {
            LabeledContent("Model", value: engines.model)
            LabeledContent("Voice", value: engines.voice)
        }
    }
}

// MARK: - Privacy

struct HistorySections: View {
    let log: ActionLog
    let openHistory: () -> Void
    private let settings = HistorySettings()
    @State private var saves = HistorySettings().saves
    @State private var days = HistorySettings().days
    @State private var count = 0
    @State private var asked: Question?

    private enum Question {
        case clear
        case keep(days: Int, deletes: Int)
    }

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { saves }, set: { saves = $0; settings.saves = $0 })) {
                Text("Save history")
                Text("Your requests and what Yondu did. Turning it off keeps what is there.")
            }
            Picker("Keep history", selection: Binding(get: { days }, set: keep)) {
                Text("Forever").tag(Int?.none)
                Text("90 days").tag(Optional(90))
                Text("30 days").tag(Optional(30))
                Text("7 days").tag(Optional(7))
                Text("1 day").tag(Optional(1))
            }
            .pickerStyle(.menu)
        } header: {
            Text("History")
        } footer: {
            Footnote("History stays on this Mac. What you say into a password field is never saved.")
        }
        Section {
            LabeledContent(count == 1 ? "1 entry" : "\(count) entries") {
                Button("Open History…", action: openHistory)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([log.logURL]) }
                    .disabled(!FileManager.default.fileExists(atPath: log.logURL.path))
                Button("Clear…") { asked = .clear }.disabled(count == 0)
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in reload() }
        .alert(title, isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }), presenting: asked) {
            question in
            Button("Delete", role: .destructive) {
                switch question {
                case .clear: log.clear()
                case .keep(let days, _): apply(days)
                }
                reload()
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("You can't undo this.")
        }
    }

    private var title: String {
        switch asked {
        case .keep(let days, let deletes):
            "Delete \(deletes == 1 ? "1 entry" : "\(deletes) entries") older than \(days == 1 ? "1 day" : "\(days) days")?"
        default: "Delete all history?"
        }
    }

    private func reload() {
        count = log.entries().count
    }

    private func keep(_ new: Int?) {
        let deletes = new.map { log.countOlder(thanDays: $0) } ?? 0
        if let new, deletes > 0 {
            asked = .keep(days: new, deletes: deletes)
        } else {
            apply(new)
        }
    }

    private func apply(_ new: Int?) {
        days = new
        settings.days = new
        log.expire()
        reload()
    }
}
