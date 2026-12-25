import AppKit
import SkyfallCore
import SkyfallOnboarding
import SkyfallSession
import SkyfallVoice
import SwiftUI

// MARK: - Settings

/// The tabs of the Settings window, in toolbar order.
enum SettingsTab: CaseIterable {
    case general, actions, pointing, cursor, voice, agents, privacy, models, about

    static let width: CGFloat = 540

    var title: String {
        switch self {
        case .general: return "General"
        case .actions: return "Actions"
        case .pointing: return "Pointing"
        case .cursor: return "Cursor"
        case .voice: return "Voice"
        case .agents: return "Agents"
        case .privacy: return "Privacy"
        case .models: return "Models"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .actions: return "cursorarrow.click.2"
        case .pointing: return "hand.point.up.left"
        case .cursor: return "cursorarrow.rays"
        case .voice: return "mic"
        case .agents: return "terminal"
        case .privacy: return "hand.raised"
        case .models: return "cpu"
        case .about: return "info.circle"
        }
    }

    var height: CGFloat {
        switch self {
        case .general: return 620
        case .actions: return 560
        case .pointing: return 500
        case .cursor: return 545
        case .voice: return 700
        case .agents: return 640
        case .privacy: return 270
        case .models: return 470
        case .about: return 410
        }
    }
}

/// Settings window preferences.
@MainActor
final class SettingsController {
    private var window: NSWindow?
    private let tabs = NSTabViewController()
    private var hosts: [SettingsTab: NSHostingController<SettingsPane>] = [:]

    var threshold: Double = UserDefaults.standard.object(forKey: "skyfall.confidenceThreshold") as? Double ?? 0.5 {
        didSet { UserDefaults.standard.set(threshold, forKey: "skyfall.confidenceThreshold") }
    }
    var micEnabled: Bool = VoiceSettings().voiceInput
    var onSpeakRepliesChange: (() -> Void)?
    var speakReplies: Bool = VoiceSettings().speakReplies {
        didSet {
            let settings = VoiceSettings()
            settings.speakReplies = speakReplies
            if speakReplies != oldValue { onSpeakRepliesChange?() }
        }
    }
    var whistleTrigger: Bool = VoiceSettings().whistleTrigger {
        didSet {
            VoiceSettings().whistleTrigger = whistleTrigger
        }
    }
    var confirmAppLaunches = UserDefaults.standard.bool(forKey: "skyfall.confirmAppLaunches") {
        didSet { UserDefaults.standard.set(confirmAppLaunches, forKey: "skyfall.confirmAppLaunches") }
    }
    var confirmRoutineActions = UserDefaults.standard.bool(forKey: "skyfall.confirmRoutineActions") {
        didSet { UserDefaults.standard.set(confirmRoutineActions, forKey: "skyfall.confirmRoutineActions") }
    }
    var cursor = CursorLook.load() {
        didSet { cursor.save() }
    }
    var pointing = PointingSettings.load() {
        didSet { pointing.save() }
    }
    var agents = AgentSettings.load() {
        didSet { agents.save() }
    }
    let agentsModel = AgentsModel()
    var policy: ActingPolicy = LiveSettings().policy
    var demoMode = false
    var activation: VoiceActivation = VoiceSettings().activation {
        didSet { VoiceSettings().activation = activation }
    }
    var holdToTalk: Bool { activation == .holdToTalk }
    var typeShortcut = TypeShortcut.saved() {
        didSet { typeShortcut.save() }
    }
    var voiceEngine: VoiceEngineKind = VoiceSettings().engine {
        didSet {
            let settings = VoiceSettings()
            settings.engine = voiceEngine
        }
    }
    var lastActionMs: Double?
    var medianActionMs: Double?
    var onThresholdChange: ((Double) -> Void)?
    var onMicToggle: ((Bool) -> Void)?
    var onConfirmationPreferencesChange: ((Bool, Bool) -> Void)?
    var onPolicyChange: ((ActingPolicy) -> Void)?
    var onCursorChange: ((CursorLook) -> Void)?
    var onPointingChange: ((PointingSettings) -> Void)?
    var onAgentsChange: ((AgentSettings) -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onActivationChange: ((VoiceActivation) -> Void)?
    var onTypeShortcutChange: ((TypeShortcut) -> Void)?
    var onVoiceEngineChange: ((VoiceEngineKind) -> Void)?
    var onInputDeviceChange: (() -> Void)?
    var onSpeechLanguageChange: (() -> Void)?
    var onPreviewVoice: (() -> Void)?
    var onMicrophoneAllowed: (() -> Void)?
    var onOpenHistory: (() -> Void)?
    /// The model and speech engine that run now.
    var engines: (() -> EngineLabels?)?
    /// For the input level.
    var store = SnapshotStore()
    /// Setup and the downloaded models (nil when the app launched without
    /// onboarding, e.g. demo/focus-test).
    var models: OnboardingController?

    /// The window a one-time explanation sheet attaches to.
    var sheetWindow: NSWindow? {
        window
    }

    /// Every tab shows the current values, also the ones not on screen.
    func refresh() {
        for (tab, host) in hosts { host.rootView = makePane(tab) }
    }

    /// The tab the window shows, now or when it opens.
    func select(_ tab: SettingsTab) {
        makeWindowIfNeeded()
        tabs.selectedTabViewItemIndex = SettingsTab.allCases.firstIndex(of: tab) ?? 0
    }

    func show() {
        makeWindowIfNeeded()
        models?.reconcileStatuses()
        refresh()
        guard let window else { return }
        WindowPresence.track(window)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindowIfNeeded() {
        guard window == nil else { return }
        tabs.tabStyle = .toolbar
        for tab in SettingsTab.allCases {
            let host = NSHostingController(rootView: makePane(tab))
            // A fixed size for each tab: longer content scrolls.
            host.sizingOptions = []
            host.preferredContentSize = NSSize(width: SettingsTab.width, height: tab.height)
            host.title = tab.title
            hosts[tab] = host
            let item = NSTabViewItem(viewController: host)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
    }

    /// One tab as the window shows it, for the snapshots.
    func snapshotView(_ tab: SettingsTab) -> some View { makePane(tab) }

    private func makePane(_ tab: SettingsTab) -> SettingsPane {
        SettingsPane(
            tab: tab,
            threshold: Binding(get: { self.threshold }, set: {
                self.threshold = $0
                self.onThresholdChange?($0)
                self.refresh()
            }),
            micEnabled: Binding(get: { self.micEnabled }, set: {
                self.micEnabled = $0
                self.onMicToggle?($0)
                self.refresh()
            }),
            speakReplies: Binding(get: { self.speakReplies }, set: {
                self.speakReplies = $0
                // The controller is a plain class: without an explicit
                // refresh the switch would not repaint and would snap back.
                self.refresh()
            }),
            whistleTrigger: Binding(get: { self.whistleTrigger }, set: {
                self.whistleTrigger = $0
                self.refresh()
            }),
            confirmAppLaunches: Binding(get: { self.confirmAppLaunches }, set: {
                self.confirmAppLaunches = $0
                self.onConfirmationPreferencesChange?($0, self.confirmRoutineActions)
                self.refresh()
            }),
            confirmRoutineActions: Binding(get: { self.confirmRoutineActions }, set: {
                self.confirmRoutineActions = $0
                self.onConfirmationPreferencesChange?(self.confirmAppLaunches, $0)
                self.refresh()
            }),
            strictMouseTakeover: Binding(get: { LiveSettings().strictMouseTakeover }, set: {
                LiveSettings().strictMouseTakeover = $0
                self.refresh()
            }),
            policy: Binding(get: { self.policy }, set: { self.onPolicyChange?($0) }),
            cursor: Binding(get: { self.cursor }, set: {
                self.cursor = $0
                self.onCursorChange?($0)
                self.refresh()
            }),
            pointing: Binding(get: { self.pointing }, set: {
                self.pointing = $0
                self.onPointingChange?($0)
                self.refresh()
            }),
            agents: Binding(get: { self.agents }, set: {
                self.agents = $0
                self.onAgentsChange?($0)
                self.refresh()
            }),
            agentsModel: agentsModel,
            allowedApps: LiveSettings().allowedApps,
            onRemoveAllowedApp: { [weak self] bundleId in
                LiveSettings().removeAllowedApp(bundleId: bundleId)
                self?.refresh()
            },
            blockedApps: LiveSettings().blockedApps,
            onBlockApp: { [weak self] bundleId, name in
                LiveSettings().blockApp(bundleId: bundleId, name: name)
                self?.refresh()
            },
            onUnblockApp: { [weak self] bundleId in
                LiveSettings().unblockApp(bundleId: bundleId)
                self?.refresh()
            },
            checksForUpdates: Binding(get: { UpdateModel.checksAutomatically }, set: {
                UpdateModel.checksAutomatically = $0
                self.refresh()
            }),
            onCheckForUpdates: { [weak self] in self?.onCheckForUpdates?() },
            activation: Binding(get: { self.activation }, set: {
                self.activation = $0
                self.onActivationChange?($0)
                self.refresh()
            }),
            wakesOnNameAlone: Binding(get: { VoiceSettings().wakesOnNameAlone }, set: {
                VoiceSettings().wakesOnNameAlone = $0
                self.refresh()
            }),
            staysAwakeSeconds: Binding(get: { VoiceSettings().staysAwakeSeconds }, set: {
                VoiceSettings().staysAwakeSeconds = $0
                self.refresh()
            }),
            typeShortcut: Binding(get: { self.typeShortcut }, set: {
                self.typeShortcut = $0
                self.onTypeShortcutChange?($0)
                self.refresh()
            }),
            voiceEngine: Binding(get: { self.voiceEngine }, set: {
                self.voiceEngine = $0
                self.onVoiceEngineChange?($0)
                self.refresh()
            }),
            lastActionMs: lastActionMs,
            medianActionMs: medianActionMs,
            engines: engines?(),
            demoMode: demoMode,
            library: models,
            store: store,
            isOnScreen: { [weak self] in self?.window?.isVisible ?? false },
            onInputDeviceChange: { [weak self] in self?.onInputDeviceChange?() },
            onSpeechLanguageChange: { [weak self] in self?.onSpeechLanguageChange?() },
            onPreviewVoice: { [weak self] in self?.onPreviewVoice?() },
            onMicrophoneAllowed: { [weak self] in self?.onMicrophoneAllowed?() },
            onOpenHistory: { [weak self] in self?.onOpenHistory?() }
        )
    }
}

private struct DemoAppEntry: Identifiable {
    let name: String
    let bundleId: String
    var id: String { bundleId }
    var icon: NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

/// One tab of the Settings window.
private struct SettingsPane: View {
    let tab: SettingsTab
    @Binding var threshold: Double
    @Binding var micEnabled: Bool
    @Binding var speakReplies: Bool
    @Binding var whistleTrigger: Bool
    @Binding var confirmAppLaunches: Bool
    @Binding var confirmRoutineActions: Bool
    @Binding var strictMouseTakeover: Bool
    @Binding var policy: ActingPolicy
    @Binding var cursor: CursorLook
    @Binding var pointing: PointingSettings
    @Binding var agents: AgentSettings
    let agentsModel: AgentsModel
    let allowedApps: [String: String]
    let onRemoveAllowedApp: (String) -> Void
    let blockedApps: [String: String]
    let onBlockApp: (String, String) -> Void
    let onUnblockApp: (String) -> Void
    @Binding var checksForUpdates: Bool
    let onCheckForUpdates: () -> Void
    @Binding var activation: VoiceActivation
    @Binding var wakesOnNameAlone: Bool
    @Binding var staysAwakeSeconds: Double
    @Binding var typeShortcut: TypeShortcut
    @Binding var voiceEngine: VoiceEngineKind
    let lastActionMs: Double?
    let medianActionMs: Double?
    let engines: EngineLabels?
    let demoMode: Bool
    let library: OnboardingController?
    let store: SnapshotStore
    let isOnScreen: () -> Bool
    let onInputDeviceChange: () -> Void
    let onSpeechLanguageChange: () -> Void
    let onPreviewVoice: () -> Void
    let onMicrophoneAllowed: () -> Void
    let onOpenHistory: () -> Void

    @State private var advancedThreshold = false

    private let demoApps = [
        DemoAppEntry(name: "Finder", bundleId: "com.apple.finder"),
        DemoAppEntry(name: "Safari", bundleId: "com.apple.Safari"),
        DemoAppEntry(name: "Mail", bundleId: "com.apple.mail"),
        DemoAppEntry(name: "Calendar", bundleId: "com.apple.iCal"),
        DemoAppEntry(name: "Music", bundleId: "com.apple.Music"),
        DemoAppEntry(name: "Maps", bundleId: "com.apple.Maps"),
        DemoAppEntry(name: "Notes", bundleId: "com.apple.Notes"),
        DemoAppEntry(name: "Photos", bundleId: "com.apple.Photos"),
    ]

    private var preset: String {
        if threshold >= 0.65 { return "Cautious" }
        if threshold <= 0.35 { return "Faster" }
        return "Balanced"
    }

    var body: some View {
        Form {
            switch tab {
            case .general: general
            case .actions: actions
            case .pointing: PointingSections(pointing: $pointing)
            case .cursor: CursorSections(look: $cursor)
            case .voice: voice
            case .agents: AgentsSections(agents: $agents, model: agentsModel)
            case .privacy: HistorySections(log: .shared, openHistory: onOpenHistory)
            case .models: models
            case .about: about
            }
        }
        .formStyle(.grouped)
    }

    // MARK: General

    @ViewBuilder
    private var general: some View {
        if demoMode { demo }
        if let library {
            StartAtLoginSection(state: library.state)
            PermissionsSection(
                permissions: library.permissions, isOnScreen: isOnScreen, onMicrophoneAllowed: onMicrophoneAllowed
            )
        }
        Section("Suggestions") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Choose how readily Yondu accepts a model suggestion.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    presetButton("Cautious", value: 0.7, detail: "More fallbacks")
                    presetButton("Balanced", value: 0.5, detail: "Recommended")
                    presetButton("Faster", value: 0.3, detail: "Fewer fallbacks")
                }
            }
            DisclosureGroup("Advanced confidence setting", isExpanded: $advancedThreshold) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Slider(value: $threshold, in: 0.3...0.95, step: 0.05)
                            .labelsHidden()
                            .accessibilityLabel("Confidence")
                        Text(String(format: "%.2f", threshold))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)
                    }
                    Text("Higher values make Yondu ask or fall back more often.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        Section("Shortcuts") {
            Picker(selection: $typeShortcut) {
                ForEach(TypeShortcut.allCases, id: \.self) { Text($0.title).tag($0) }
            } label: {
                Text("Type a request…")
                Text("Works in every app. Other apps do not get this shortcut while Yondu runs.")
            }
            .pickerStyle(.menu)
            LabeledContent("Hold to talk", value: "⌥Space")
            LabeledContent("Cancel request", value: "Esc Esc (twice within 600 ms)")
            LabeledContent("Global stop", value: "⇧⌘Esc · Esc while acting")
            LabeledContent("History", value: "Menu: History…")
        }
    }

    private var demo: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 4), spacing: 16) {
                ForEach(demoApps) { app in
                    VStack(spacing: 6) {
                        if let icon = app.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 44, height: 44)
                        }
                        Text(app.name)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        } header: {
            Text("Demo")
            Text("Sample apps Yondu can open and control while you try it out.")
        }
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        Section {
            Picker("When Yondu finds an action", selection: $policy) {
                ForEach(ActingPolicy.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if policy == .neverAsk {
                Label(
                    "Yondu sends, deletes and buys without asking, also when it misheard you or picked the wrong button.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.red)
            }
        } header: {
            Text("When Yondu finds an action")
        } footer: {
            footnote(LiveSettings().stopHint, symbol: "hand.raised")
        }
        TakeoverSection(strict: $strictMouseTakeover)
        if policy == .ask, !allowedApps.isEmpty {
            Section("Always allowed") {
                ForEach(allowedApps.sorted { $0.value < $1.value }, id: \.key) { bundleId, name in
                    LabeledContent(name) {
                        Button("Remove") { onRemoveAllowedApp(bundleId) }
                            .controlSize(.small)
                            .accessibilityLabel("Stop allowing \(name)")
                    }
                }
            }
        }
        BlockedAppsSection(apps: blockedApps, block: onBlockApp, unblock: onUnblockApp)
        Section {
            Group {
                Toggle("Opening or switching apps", isOn: $confirmAppLaunches)
                Toggle("Routine clicks, typing, and scrolling", isOn: $confirmRoutineActions)
            }
            .disabled(policy == .neverAsk)
        } header: {
            Text("Also ask before")
        } footer: {
            if policy == .neverAsk {
                footnote("Off, because Yondu is set to never ask.", symbol: "lock.open")
            } else {
                footnote("Potentially irreversible actions always require confirmation, including deleting, sending, buying, or publishing. So do changing a default, giving a permission, or installing something you did not ask for.", symbol: "lock.shield")
            }
        }
    }

    // MARK: Voice

    @ViewBuilder
    private var voice: some View {
        Section {
            Toggle("Voice input", isOn: $micEnabled)
            Toggle(isOn: $whistleTrigger) {
                Text("Islıkla Tetikle / Whistle Trigger")
                Text("Whistle (1–3.2 kHz). Each pitch band can do something different.")
            }
            .disabled(!micEnabled)
            if whistleTrigger && micEnabled {
                WhistleBandRows()
            }
            MicrophoneRows(store: store, onChange: onInputDeviceChange)
        }
        ListeningSections(
            activation: $activation, nameAlone: $wakesOnNameAlone, staysAwakeSeconds: $staysAwakeSeconds
        )
        .disabled(!micEnabled)
        Section("Speech") {
            Picker(selection: $voiceEngine) {
                ForEach(VoiceEngineKind.allCases, id: \.self) { kind in
                    Text(kind.displayName).tag(kind)
                }
            } label: {
                Text("Speech engine")
                Text(voiceEngine.detail)
            }
            .pickerStyle(.menu)
            SpeechLanguageRow(engine: voiceEngine, onChange: onSpeechLanguageChange)
            if voiceEngine == .cloudSTT {
                CloudSTTRows(voiceEngine: $voiceEngine, onChange: onSpeechLanguageChange)
            }
        }
        Section("Replies") {
            Toggle(isOn: $speakReplies) {
                Text("Speak replies")
                Text("Yondu reads its answers out loud.")
            }
            ReplyVoiceRows(speaks: speakReplies, preview: onPreviewVoice)
        }
        SpeechCorrectionsSection()
    }

    // MARK: Models

    @ViewBuilder
    private var models: some View {
        if let engines { EnginesSection(engines: engines) }
        OpenAICompatEndpointSection()
        if let library {
            ModelsSections(controller: library, state: library.state)
        } else {
            Section("Downloads") {
                Text("Models are not used in the demo.").foregroundStyle(.secondary)
            }
        }
        Section {
            if let lastActionMs, let medianActionMs {
                LabeledContent("Last response", value: duration(lastActionMs))
                LabeledContent("Recent median", value: duration(medianActionMs))
            } else {
                Text("Response times will appear after Yondu handles a request.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Performance")
        } footer: {
            if lastActionMs != nil {
                footnote("Measured from request start to proposed action. Recent median uses up to 10 requests this session.")
            }
        }
    }

    // MARK: About

    @ViewBuilder
    private var about: some View {
        Section {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Yondu").font(.title2.weight(.semibold))
                    if let version = UpdateModel.installedVersion {
                        Text("Version \(version)").foregroundStyle(.secondary)
                    }
                }
            }
        }
        Section("Updates") {
            Toggle(isOn: $checksForUpdates) {
                Text("Check for updates automatically")
                Text("When it starts and once a day, Yondu asks GitHub for a newer version. It installs one only when you say so.")
            }
            LabeledContent("Check for a new version") {
                Button("Check Now") { onCheckForUpdates() }
            }
        }
        if let library {
            Section("Setup") {
                LabeledContent {
                    Button("Run Again…") { library.rerun() }
                        .accessibilityLabel("Run onboarding again")
                } label: {
                    Text("Onboarding")
                    Text("Go through the first steps again: models, permissions and a practice request.")
                }
            }
        }
    }

    // MARK: Pieces

    private func presetButton(_ title: String, value: Double, detail: String) -> some View {
        Button {
            threshold = value
        } label: {
            VStack(spacing: 4) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(preset == title ? Color.accentColor.opacity(0.14) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(preset == title ? Color.accentColor : Color.secondary.opacity(0.25)))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(preset == title ? .isSelected : [])
    }

    private func footnote(_ text: String, symbol: String? = nil) -> some View {
        SettingsFootnote(text, symbol: symbol)
    }

    private func duration(_ milliseconds: Double) -> String {
        milliseconds >= 1_000
            ? String(format: "%.1f s", milliseconds / 1_000)
            : String(format: "%.0f ms", milliseconds)
    }
}

/// The download rows of the Models tab, one section per package.
private struct ModelsSections: View {
    let controller: OnboardingController
    /// Downloads publish here, from Settings and from setup alike.
    @ObservedObject var state: OnboardingState
    @State private var removing: ModelPackage?

    var body: some View {
        ForEach(controller.packages) { package in
            Section(package.kind == .language ? "Language model" : "Voice model") {
                row(package, status: controller.status(of: package))
            }
        }
        .alert(
            "Remove \(removing.map(title) ?? "")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { package in
            Button("Remove", role: .destructive) { controller.remove(package) }
            Button("Cancel", role: .cancel) {}
        } message: { package in
            Text(package.kind == .language
                 ? "Yondu cannot understand most requests without it. Getting it back is a \(size(package.bytes)) download."
                 : "Parakeet speech recognition stops working. Getting it back is a \(size(package.bytes)) download.")
        }
    }

    @ViewBuilder
    private func row(_ package: ModelPackage, status: ModelPackageStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(package))
                    Text(package.kind == .language
                         ? "Understands your requests. Yondu needs it."
                         : "For the Parakeet speech engine. Apple SpeechAnalyzer needs no download.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                actions(package, status: status)
            }
            switch status {
            case .downloading(let received):
                ProgressView(value: Double(received), total: Double(max(package.bytes, 1)))
                    .accessibilityLabel("\(title(package)) download")
            case .finishing:
                ProgressView().progressViewStyle(.linear)
                    .accessibilityLabel("Checking \(title(package))")
            default:
                EmptyView()
            }
            HStack(spacing: 8) {
                statusLine(package, status: status)
                Spacer()
                licenses(package)
            }
            .font(.caption)
        }
        if needsTerms(package), status != .installed {
            Toggle("I accept the \(package.artifacts.first?.license ?? "") license", isOn: Binding(
                get: { state.acceptedTerms }, set: { state.setAcceptedTerms($0) }
            ))
            .toggleStyle(.checkbox)
        }
    }

    @ViewBuilder
    private func actions(_ package: ModelPackage, status: ModelPackageStatus) -> some View {
        let name = title(package)
        let blocked = needsTerms(package) && !state.acceptedTerms
        switch status {
        case .notInstalled:
            Button("Download") { controller.startDownload(package) }
                .disabled(blocked)
                .accessibilityLabel("Download \(name)")
        case .queued:
            Button("Cancel") { controller.cancelQueued(package) }
                .accessibilityLabel("Cancel the \(name) download")
        case .partial, .failed:
            Button("Discard") { controller.remove(package) }
                .disabled(state.isDownloading)
                .accessibilityLabel("Discard the \(name) download")
            Button(isFailed(status) ? "Try Again" : "Resume") { controller.startDownload(package) }
                .disabled(blocked)
                .accessibilityLabel("Resume the \(name) download")
        case .downloading, .finishing:
            Button("Pause") { controller.manager.pause() }
                .disabled(status == .finishing)
                .accessibilityLabel("Pause the \(name) download")
        case .installed:
            Button("Remove…") { removing = package }
                .disabled(state.isDownloading)
                .accessibilityLabel("Remove \(name)")
        }
    }

    @ViewBuilder
    private func statusLine(_ package: ModelPackage, status: ModelPackageStatus) -> some View {
        switch status {
        case .notInstalled:
            Text("Not downloaded · \(size(package.bytes))").foregroundStyle(.secondary)
        case .queued:
            Text("Waiting for the other download · \(size(package.bytes))").foregroundStyle(.secondary)
        case .downloading(let received):
            Text(progressText(package, received: received)).foregroundStyle(.secondary).monospacedDigit()
        case .finishing:
            Text("Checking and installing…").foregroundStyle(.secondary)
        case .partial(let received):
            Text("Paused · \(size(received)) of \(size(package.bytes))").foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .installed:
            Label("Installed · \(size(package.bytes))", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        }
    }

    @ViewBuilder
    private func licenses(_ package: ModelPackage) -> some View {
        if package.artifacts.count == 1, let only = package.artifacts.first, let url = URL(string: only.licenseURL) {
            Link("License", destination: url)
        } else {
            Menu("Licenses") {
                ForEach(package.artifacts) { artifact in
                    if let url = URL(string: artifact.licenseURL) {
                        Link("\(artifact.name): \(artifact.license)", destination: url)
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    private func progressText(_ package: ModelPackage, received: Int64) -> String {
        var parts = ["\(size(received)) of \(size(package.bytes))"]
        let live = package.artifacts.compactMap { state.downloadProgress[$0.id] }.first {
            $0.received < ($0.total ?? 0)
        }
        if let live, live.bytesPerSecond > 0 {
            parts.append(String(format: "%.0f MB/s", live.bytesPerSecond / 1_000_000))
            let left = Double(package.bytes - received) / live.bytesPerSecond
            parts.append(left < 60 ? "less than a minute left" : "about \(Int((left / 60).rounded(.up))) min left")
        }
        return parts.joined(separator: " · ")
    }

    private func needsTerms(_ package: ModelPackage) -> Bool { package.kind == .language }

    private func isFailed(_ status: ModelPackageStatus) -> Bool {
        if case .failed = status { return true }
        return false
    }

    private func title(_ package: ModelPackage) -> String {
        package.kind == .language ? "Gemma 4 E2B Yondu" : "Parakeet"
    }

    private func size(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000
            ? String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
            : String(format: "%.0f MB", Double(bytes) / 1_000_000)
    }
}


private struct OpenAICompatEndpointSection: View {
    @AppStorage(OpenAICompatConfig.apiBaseKey) private var apiBase = OpenAICompatConfig.defaultAPIBase
    @AppStorage(OpenAICompatConfig.apiModelKey) private var apiModel = ""
    @AppStorage(OpenAICompatConfig.allowRemoteKey) private var allowRemote = false
    @State private var apiKey = ""
    @State private var keyStatus: String?

    private var activePreset: OpenAICompatPreset {
        OpenAICompatPreset.matching(apiBase: apiBase, model: apiModel)
    }

    var body: some View {
        Section {
            HStack(spacing: 6) {
                ForEach(OpenAICompatPreset.allCases) { preset in
                    Button(preset.title) {
                        applyPreset(preset)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(activePreset == preset ? .accentColor : .secondary)
                }
            }
            TextField("API Base URL", text: $apiBase, prompt: Text(OpenAICompatConfig.defaultAPIBase))
            TextField("Model ID", text: $apiModel, prompt: Text("Auto-detect from /v1/models"))
            HStack {
                SecureField("API Key (stored in macOS Keychain)", text: $apiKey)
                    .onSubmit { saveKeychainKey() }
                Button("Save Key") { saveKeychainKey() }
                    .controlSize(.small)
                if !apiKey.isEmpty {
                    Button("Clear") { clearKeychainKey() }
                        .controlSize(.small)
                }
            }
            if let keyStatus {
                Text(keyStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Toggle("Allow remote (non-LAN) endpoints", isOn: $allowRemote)
        } header: {
            Text("Local Model / OpenAI-Compatible Endpoint")
        } footer: {
            Text("Presets switch instantly between Spark DeepSeek, OpenAI, xAI, or a custom endpoint. API keys are stored in macOS Keychain (com.aytunc.yondu.api-key), never in UserDefaults. SKYFALL_API_BASE, SKYFALL_MODEL, and SKYFALL_API_KEY env vars override these values.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            // Drop any legacy plain-text key from UserDefaults.
            UserDefaults.standard.removeObject(forKey: "skyfall.apiKey")
            apiKey = APIKeyStore.read() ?? ""
        }
    }

    private func applyPreset(_ preset: OpenAICompatPreset) {
        if preset != .custom {
            apiBase = preset.apiBase
            apiModel = preset.model
        }
        allowRemote = preset.allowRemote
    }

    private func saveKeychainKey() {
        UserDefaults.standard.removeObject(forKey: "skyfall.apiKey")
        do {
            try APIKeyStore.save(apiKey)
            keyStatus = apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Key removed from Keychain."
                : "Saved to macOS Keychain."
        } catch {
            keyStatus = "Keychain save failed: \(error.localizedDescription)"
        }
    }

    private func clearKeychainKey() {
        apiKey = ""
        APIKeyStore.delete()
        UserDefaults.standard.removeObject(forKey: "skyfall.apiKey")
        keyStatus = "Key removed from Keychain."
    }
}

/// Per-band whistle actions: Pes < 1.55 kHz, Orta 1.55–2.15 kHz, Tiz > 2.15 kHz.
private struct WhistleBandRows: View {
    @State private var actions: [WhistleBand: WhistleAction] = Dictionary(
        uniqueKeysWithValues: WhistleBand.allCases.map { ($0, VoiceSettings().whistleAction(for: $0)) }
    )
    @State private var commands: [WhistleBand: String] = Dictionary(
        uniqueKeysWithValues: WhistleBand.allCases.map { ($0, VoiceSettings().whistleCommand(for: $0)) }
    )

    private func label(_ band: WhistleBand) -> String {
        switch band {
        case .low: return "Pes · Low < 1.55 kHz"
        case .mid: return "Orta · Mid 1.55–2.15 kHz"
        case .high: return "Tiz · High > 2.15 kHz"
        }
    }

    var body: some View {
        ForEach(WhistleBand.allCases, id: \.self) { band in
            Picker(label(band), selection: Binding(
                get: { actions[band] ?? .none },
                set: { actions[band] = $0; VoiceSettings().setWhistleAction($0, for: band) }
            )) {
                ForEach(WhistleAction.allCases, id: \.self) { action in
                    Text(action.title).tag(action)
                }
            }
            .pickerStyle(.menu)
            if actions[band] == .command {
                TextField("Command, e.g. Safari'yi aç", text: Binding(
                    get: { commands[band] ?? "" },
                    set: { commands[band] = $0; VoiceSettings().setWhistleCommand($0, for: band) }
                ))
            }
        }
    }
}

/// Settings › Voice › Cloud STT: preset, endpoint, model, language and the
/// Keychain key. Shown while Cloud STT is the speech engine.
struct CloudSTTRows: View {
    @Binding var voiceEngine: VoiceEngineKind
    let onChange: () -> Void

    @State private var endpoint = VoiceSettings().cloudEndpoint
    @State private var model = VoiceSettings().cloudModel
    @State private var language = VoiceSettings().cloudLanguage
    @State private var apiKey = ""
    @State private var savedKey = false
    @State private var keyStatus: String?

    private var preset: CloudSTTPreset? { CloudSTTPreset.matching(endpoint: endpoint, model: model) }

    var body: some View {
        HStack(spacing: 6) {
            Text("Preset")
            ForEach(CloudSTTPreset.allCases, id: \.self) { choice in
                Button(choice.title) { apply(choice) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(preset == choice ? .accentColor : .secondary)
            }
            if preset == nil {
                Text("Custom").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        TextField("Endpoint", text: $endpoint, prompt: Text(CloudSTTPreset.openai.endpoint))
            .onSubmit { commit() }
        TextField("Model", text: $model, prompt: Text(CloudSTTPreset.openai.model))
            .onSubmit { commit() }
        Picker(selection: Binding(get: { language }, set: { language = $0; commit() })) {
            Text("Auto (Türkçe + English)").tag("auto")
            Text("Türkçe").tag("tr")
            Text("English").tag("en")
        } label: {
            Text("Language")
        }
        .pickerStyle(.menu)
        HStack {
            SecureField("Cloud STT API key (stored in macOS Keychain)", text: $apiKey)
                .onSubmit { saveKey() }
            Button("Save Key") { saveKey() }
                .controlSize(.small)
            if savedKey {
                Button("Clear") { clearKey() }
                    .controlSize(.small)
            }
        }
        Text(keyStatus ?? statusLine)
            .font(.caption)
            .foregroundStyle(.secondary)
            .onAppear {
                savedKey = APIKeyStore.read(service: APIKeyStore.sttService) != nil
                apiKey = ""
            }
            .onDisappear { commit() }
    }

    private var statusLine: String {
        if savedKey { return "Key saved in macOS Keychain (com.aytunc.yondu.stt-api-key)." }
        if CloudSTTKey.resolve(endpoint: endpoint) != nil {
            return "Using an OpenAI key from the environment or the model key in Keychain."
        }
        return "No key yet: Apple SpeechAnalyzer listens until you save one. Audio of each finished sentence is sent to the endpoint."
    }

    private func apply(_ choice: CloudSTTPreset) {
        endpoint = choice.endpoint
        model = choice.model
        commit()
    }

    private func commit() {
        let settings = VoiceSettings()
        let changed = settings.cloudEndpoint != endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            || settings.cloudModel != model.trimmingCharacters(in: .whitespacesAndNewlines)
            || settings.cloudLanguage != language
        settings.cloudEndpoint = endpoint
        settings.cloudModel = model
        settings.cloudLanguage = language
        endpoint = settings.cloudEndpoint
        model = settings.cloudModel
        if changed, voiceEngine == .cloudSTT { onChange() }
    }

    private func saveKey() {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try APIKeyStore.save(trimmed, service: APIKeyStore.sttService)
            apiKey = ""
            savedKey = true
            keyStatus = "Saved to macOS Keychain."
            if voiceEngine != .cloudSTT {
                voiceEngine = .cloudSTT
            } else {
                onChange()
            }
        } catch {
            keyStatus = "Keychain save failed: \(error.localizedDescription)"
        }
    }

    private func clearKey() {
        APIKeyStore.delete(service: APIKeyStore.sttService)
        apiKey = ""
        savedKey = false
        keyStatus = "Key removed from Keychain."
        if voiceEngine == .cloudSTT { onChange() }
    }
}
