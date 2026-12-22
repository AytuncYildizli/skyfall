import AppKit
import Foundation
import SwiftUI
import SkyfallCore
import SkyfallSession

// ---------------------------------------------------------------------------
// The onboarding window: a six-step rail on the left, the step's content on
// the right, one Continue button under it. Same visual language as the
// overlay (panel surface, semantic colors, caption callouts); the progress
// bar never animates past the system default (Reduce Motion friendly).
//
// SkyfallApp --snapshots renders every step light and dark from here.
// ---------------------------------------------------------------------------

@MainActor
public struct OnboardingRootView: View {
    @ObservedObject var state: OnboardingState
    let controller: OnboardingController
    let startingStep: OnboardingStep
    let initialPermissions: PermissionSnapshot?
    let seedProgress: [String: DownloadProgress]

    @State private var current: OnboardingStep
    @State private var permissions: PermissionSnapshot
    @State private var screenRecordingRequested = false
    @State private var progress: [String: DownloadProgress]
    @State private var phase: DownloadPhase?
    @State private var runningArtifact: String?
    @State private var downloadError: String?
    @State private var busy = false
    /// Per-artifact installed-scan progress (0...1), present while the
    /// background SHA-256 check runs.
    @State private var checking: [String: Double] = [:]
    @State private var prepareStatus: String?
    @State private var prepareResult: ModelPreparer.Result?
    @State private var preparing = false
    @State private var tokenDraft = ""
    /// Overall download progress across all selected artifacts.
    @State private var overallProgress: Double?

    public init(
        state: OnboardingState, controller: OnboardingController,
        startingStep: OnboardingStep = .welcome,
        initialPermissions: PermissionSnapshot? = nil,
        seedProgress: [String: DownloadProgress] = [:]
    ) {
        self.state = state
        self.controller = controller
        self.startingStep = startingStep
        self.initialPermissions = initialPermissions
        self.seedProgress = seedProgress
        _current = State(initialValue: startingStep)
        _permissions = State(initialValue: initialPermissions ?? controller.permissions.snapshot())
        _progress = State(initialValue: seedProgress)
    }

    // MARK: Step gating

    private var selectedArtifacts: [ModelArtifact] {
        controller.artifacts(includeVoice: state.includeVoice, engine: state.voiceEngine)
    }

    private var downloadsVerified: Bool {
        !selectedArtifacts.isEmpty
            && selectedArtifacts.allSatisfy { state.downloadStatuses[$0.id] == .verified }
    }

    /// Overall download progress: weighted average across all selected
    /// artifacts by their byte size.
    private var overallDownloadProgress: Double? {
        let artifacts = selectedArtifacts
        guard !artifacts.isEmpty else { return nil }
        let totalBytes = artifacts.reduce(Int64(0)) { $0 + $1.bytes }
        guard totalBytes > 0 else { return nil }
        var downloadedBytes: Int64 = 0
        for artifact in artifacts {
            if state.downloadStatuses[artifact.id] == .verified {
                downloadedBytes += artifact.bytes
            } else if let p = progress[artifact.id], let fraction = p.fraction {
                downloadedBytes += Int64(fraction * Double(artifact.bytes))
            }
        }
        return Double(downloadedBytes) / Double(totalBytes)
    }

    /// The model license is accepted whenever a model artifact is selected
    /// (voice artifacts need no terms box — their licenses and attribution
    /// are listed on the card).
    private var termsSatisfied: Bool {
        !selectedArtifacts.contains(where: { $0.group == "model" }) || state.acceptedTerms
    }

    private var prepareReady: Bool { state.prepareDone }

    /// A download was paused, or the app quit during one.
    private var downloadPaused: Bool {
        !busy && selectedArtifacts.contains {
            if case .running = state.downloadStatuses[$0.id] { return true }
            return false
        }
    }

    private var permissionsReady: Bool { permissions.isSatisfied }

    private var tryItReady: Bool { state.tryItCompleted }

    private func stepReady(_ step: OnboardingStep) -> Bool {
        switch step {
        case .welcome: return true
        // Verified downloads alone are not enough: the terms acceptance is
        // recorded once, before Continue, even when the model was already
        // installed and the scan verified it without downloading.
        case .download: return downloadsVerified && termsSatisfied
        // Optional: the model also prepares on first use.
        case .prepare: return !preparing
        case .permissions: return permissionsReady
        case .tryIt: return tryItReady
        case .done: return true
        }
    }

    private var canContinue: Bool { stepReady(current) }

    // MARK: Body

    public var body: some View {
        HStack(spacing: 0) {
            rail
            Divider()
            VStack(spacing: 0) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(24)
                Divider()
                footer
            }
        }
        .frame(minWidth: 620, minHeight: 500)
        .task { await pollPermissions() }
        .onChange(of: current) { _, step in
            if step == .download { scanInstalled() }
        }
        // The scan runs once per controller: onAppear fires again on every
        // render pass, ImageRenderer's warm-up pass included.
        .onAppear {
            if current == .download { scanInstalled() }
        }
    }

    // MARK: Rail

    private var rail: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Skyfall")
                .font(.system(size: 17, weight: .semibold))
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 10)
            ForEach(OnboardingStep.allCases) { step in
                railRow(step)
            }
            Spacer()
        }
        .frame(width: 190)
    }

    private func railRow(_ step: OnboardingStep) -> some View {
        let isCurrent = step == current
        let isDone = state.completed.contains(step.rawValue)
        let reachable = isDone || !state.completed.contains(step.rawValue)
            || OnboardingStep.allCases.firstIndex(where: { $0.rawValue == current.rawValue })!
                >= OnboardingStep.allCases.firstIndex(of: step)!
        return Button {
            if reachable || isCurrent { current = step }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isDone ? "checkmark.circle.fill" : (isCurrent ? "circle.lefthalf.filled" : "circle"))
                    .font(.system(size: 13))
                    .foregroundStyle(isDone ? Color.accentColor : (isCurrent ? Color.primary : Color.secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text(step.title)
                        .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                    Text(step.caption)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .background(isCurrent ? Color.primary.opacity(0.06) : .clear)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(step.title), \(step.caption)" + (isDone ? ", done" : (isCurrent ? ", current" : "")))
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch current {
        case .welcome: welcomeStep
        case .download: downloadStep
        case .prepare: prepareStep
        case .permissions: permissionsStep
        case .tryIt: tryItStep
        case .done: doneStep
        }
    }

    /// The app icon mark (orb, ribbons, star) without the tile background,
    /// rasterized from assets/app_icon_mark.svg into the module resources.
    /// Falls back to the sparkles symbol if the resource is missing.
    private var appIconMark: Image {
        if let url = Bundle.module.url(forResource: "app_icon_mark", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return Image(nsImage: image)
        }
        return Image(systemName: "sparkles")
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                appIconMark
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 40, height: 40)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to Skyfall")
                        .font(.system(size: 24, weight: .bold))
                    Text("Your local-first computer-use agent")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
            }
            Text("Skyfall reads your screen from a spoken or typed request. It walks the accessibility tree, understands what you want with models installed on this Mac, and shows you the action it would take — all before you confirm.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            
            VStack(alignment: .leading, spacing: 8) {
                Label("Private by default — everything stays on your Mac", systemImage: "lock.shield")
                    .font(.system(size: 12))
                Label("Review before action — preview mode is the default", systemImage: "eye")
                    .font(.system(size: 12))
                Label("Voice or text — choose how you ask", systemImage: "mic")
                    .font(.system(size: 12))
            }
            .foregroundStyle(.secondary)
            
            Spacer()
        }
    }

    private var downloadStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Choose your models")
                    .font(.system(size: 20, weight: .semibold))
                Text("About \(controller.lock.model.first.map(\.sizeLabel) ?? "several GB") downloads from Hugging Face, verified with SHA-256 before it is used.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)

                // Overall progress bar (shown while downloading)
                if busy || overallDownloadProgress != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Overall progress")
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            if let overall = overallDownloadProgress {
                                Text(String(format: "%.0f%%", overall * 100))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        ProgressView(value: overallDownloadProgress ?? 0)
                    }
                    .padding(.vertical, 4)
                }

                ForEach(controller.lock.model) { artifact in
                    artifactCard(artifact)
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text("Voice recognition")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Choose one voice option. You can change this later in Settings.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    voiceChoice(
                        title: "Parakeet TDT 0.6B int8",
                        detail: "Recommended · best result in Skyfall’s voice benchmark · about \(voiceDownloadSize)",
                        selected: state.includeVoice && state.voiceEngine == .parakeet
                    ) {
                        state.setIncludeVoice(true)
                        state.setVoiceEngine(.parakeet)
                    }
                    voiceChoice(
                        title: "Apple SpeechAnalyzer",
                        detail: "On-device Apple speech recognition · no model download needed",
                        selected: state.includeVoice && state.voiceEngine == .appleSpeechAnalyzer
                    ) {
                        state.setIncludeVoice(true)
                        state.setVoiceEngine(.appleSpeechAnalyzer)
                    }
                    voiceChoice(
                        title: "Skip voice for now",
                        detail: "Use typed requests. Add voice recognition later from Settings.",
                        selected: !state.includeVoice
                    ) { state.setIncludeVoice(false) }
                }

                if state.includeVoice && state.voiceEngine == .parakeet {
                    ForEach(controller.lock.voice) { artifact in
                        artifactCard(artifact)
                    }
                }

                if selectedArtifacts.contains(where: \.gated) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("These files are gated: paste a Hugging Face access token (stored in the Keychain).")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        SecureField("hf_…", text: $tokenDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 380)
                    }
                }

                if let downloadError {
                    Text(downloadError)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Success message with next-step suggestion
                if downloadsVerified && !busy {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("All models downloaded and verified!")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Button("Continue to Prepare →") {
                            if canContinue {
                                state.markComplete(current)
                                if let next = OnboardingStep(rawValue: current.rawValue + 1) {
                                    current = next
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.green.opacity(0.1))
                    )
                }

                HStack(spacing: 10) {
                    Button(
                        busy ? "Pause"
                            : (downloadsVerified ? "Downloaded" : (downloadPaused ? "Resume" : "Download"))
                    ) {
                        if busy { controller.manager.pause() } else { runDownloads() }
                    }
                    .disabled(busy == false && (downloadsVerified || !termsSatisfied))
                }
            }
        }
        .scrollIndicators(.automatic)
    }

    private var voiceDownloadSize: String {
        let bytes = controller.lock.voice.reduce(Int64(0)) { $0 + $1.bytes }
        let mb = Double(bytes) / 1_000_000
        return String(format: "%.0f MB download", mb)
    }

    private func voiceChoice(
        title: String, detail: String, selected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(selected ? 0.07 : 0.035))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func artifactCard(_ artifact: ModelArtifact) -> some View {
        let status = state.downloadStatuses[artifact.id] ?? .pending
        let progressValue = progress[artifact.id]
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(artifact.name)
                        .font(.system(size: 13, weight: .semibold))
                    Text("\(artifact.sizeLabel) · \(artifact.license)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Link(destination: URL(string: artifact.licenseURL) ?? URL(string: "https://example.com")!) {
                    Text("License")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
            }
            if artifact.group == "model" {
                Toggle("I accept the \(artifact.license)", isOn: Binding(
                    get: { state.acceptedTerms },
                    set: { state.setAcceptedTerms($0) }
                ))
                .disabled(busy)
                .toggleStyle(.checkbox)
            }
            if let fraction = checking[artifact.id] {
                HStack(spacing: 8) {
                    ProgressView(value: fraction)
                        .frame(maxWidth: 180)
                    Text(String(format: "Checking existing model… %.0f%%", fraction * 100))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            switch status {
            case .pending:
                EmptyView()
            case .running(let recorded):
                let fraction = Self.barFraction(live: progressValue, recorded: recorded)
                ProgressView(value: fraction)
                    .accessibilityLabel("\(artifact.name) download \(Int(fraction * 100)) percent")
                if let progressValue {
                    Text(progressLine(progressValue))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            case .verified:
                Label("Installed", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    /// What a card's bar shows: the live download, the same source as the text
    /// under it. The recorded status carries no fraction while downloading.
    static func barFraction(live: DownloadProgress?, recorded: Double?) -> Double {
        min(max(live?.fraction ?? recorded ?? 0, 0), 1)
    }

    private func progressLine(_ value: DownloadProgress) -> String {
        var parts: [String] = []
        if let fraction = value.fraction {
            parts.append(String(format: "%.0f%%", fraction * 100))
        }
        let mbPerSec = value.bytesPerSecond / 1_000_000
        parts.append(String(format: "%.1f MB/s", mbPerSec))
        if let remaining = value.timeRemaining, remaining.isFinite {
            parts.append(String(format: "eta %dm %02ds", Int(remaining) / 60, Int(remaining) % 60))
        }
        return parts.joined(separator: " · ")
    }

    private var prepareStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Prepare the model")
                .font(.system(size: 20, weight: .semibold))
            Text("Loads the model once and runs a warm-up request, so the first real request starts fast. The compile cache is written next to the model. This takes about 25 seconds the first time.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if prepareReady {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("Model is ready!")
                        .font(.system(size: 13, weight: .medium))
                }
                if let prepareResult {
                    Text(String(format: "load %.1f s · warm-up %.0f ms", prepareResult.loadMs / 1000, prepareResult.decideMs))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                // Suggest continuing
                Button("Continue to Permissions →") {
                    if canContinue {
                        state.markComplete(current)
                        if let next = OnboardingStep(rawValue: current.rawValue + 1) {
                            current = next
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Button(preparing ? "Preparing…" : "Run prepare now") {
                        runPrepare()
                    }
                    .disabled(preparing)
                    .buttonStyle(.borderedProminent)
                    if let prepareStatus {
                        HStack(spacing: 6) {
                            if preparing {
                                ProgressView()
                                    .scaleEffect(0.7)
                            }
                            Text(prepareStatus)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("You can skip this step — the model will prepare on first use.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Grant access")
                .font(.system(size: 20, weight: .semibold))
            Text("Skyfall needs Accessibility and Screen Recording to read your screen. The microphone is optional — you can use typed requests instead.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // Progress indicator
            let grantedCount = [permissions.accessibility, permissions.screenRecording].filter { $0 }.count
            HStack(spacing: 8) {
                Text("Required permissions: \(grantedCount)/2 granted")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                if grantedCount == 2 {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }

            permissionRow(
                title: "Accessibility",
                granted: permissions.accessibility,
                required: true,
                open: { controller.permissions.openAccessibilitySettings() },
                request: { Task { await controller.permissions.requestAccessibility() } },
                footnote: "macOS 27 lists this as Device Control and Data Access. Turn on Skyfall there. If it is missing, click + and add Skyfall.app; if it is on but not detected, remove it with − and add it again."
            )
            permissionRow(
                title: "Screen Recording",
                granted: permissions.screenRecording,
                required: true,
                open: { controller.permissions.openScreenRecordingSettings() },
                request: {
                    screenRecordingRequested = true
                    controller.permissions.requestScreenRecording()
                },
                footnote: "Turn on Skyfall in Screen & System Audio Recording (if it is missing, click + and add Skyfall.app), then relaunch."
            )
            permissionRow(
                title: "Microphone",
                granted: permissions.microphone,
                required: false,
                open: { controller.permissions.openMicrophoneSettings() },
                request: { Task { _ = await controller.permissions.requestMicrophone() } }
            )

            // macOS applies a Screen Recording grant only to a new process:
            // offer the relaunch once it has been requested and is still not
            // visible to this one.
            if screenRecordingRequested && !permissions.screenRecording {
                HStack {
                    Image(systemName: "arrow.clockwise")
                        .foregroundStyle(.orange)
                    Text("Screen Recording requires a relaunch to take effect.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Relaunch now") { controller.permissions.relaunch() }
                        .buttonStyle(.bordered)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.orange.opacity(0.1))
                )
            }

            // Success state
            if permissions.isSatisfied {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("All required permissions granted!")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Button("Continue →") {
                        if canContinue {
                            state.markComplete(current)
                            if let next = OnboardingStep(rawValue: current.rawValue + 1) {
                                current = next
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.green.opacity(0.1))
                )
            }
            Spacer()
        }
    }

    private func permissionRow(
        title: String, granted: Bool, required: Bool,
        open: @escaping () -> Void, request: @escaping () -> Void,
        footnote: String? = nil
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15))
                .foregroundStyle(granted ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title + (required ? "" : " (optional)"))
                    .font(.system(size: 13, weight: .medium))
                if let footnote, !granted {
                    Text(footnote)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Button(granted ? "Open Settings" : "Grant…", action: granted ? open : request)
                .controlSize(.small)
                .fixedSize()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(granted ? "granted" : (required ? "required" : "optional, not granted"))")
    }

    private var tryItStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Try it")
                .font(.system(size: 20, weight: .semibold))
            Text("Let's try one practice request. Skyfall will propose an action and show it in a preview above the Dock — nothing will be executed.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            
            if !tryItReady {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Practice request:")
                        .font(.system(size: 12, weight: .medium))
                    Text("\"show me the Apple menu\"")
                        .font(.system(size: 13, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                }
                
                Button("Run practice request") {
                    controller.beginPractice()
                }
                .buttonStyle(.borderedProminent)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("You saw it work!")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Button("Finish →") {
                            if canContinue {
                                state.markComplete(current)
                                if let next = OnboardingStep(rawValue: current.rawValue + 1) {
                                    current = next
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.green.opacity(0.1))
                    )
                    Button("Run practice request again") {
                        controller.beginPractice()
                    }
                    .buttonStyle(.bordered)
                }
            }
            Spacer()
        }
    }

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("You're set")
                .font(.system(size: 20, weight: .semibold))
            Text("Skyfall lives in the menu bar: click the sparkle to ask by text, or un-mute the microphone and speak.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Skyfall starts in preview")
                    .font(.system(size: 12, weight: .semibold))
                Text("It shows what it would do but does not do it. To let it act, turn on Live mode in the menu bar menu or in Settings. Irreversible actions still ask first.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Shortcuts")
                    .font(.system(size: 12, weight: .semibold))
                shortcutRow("Type a request…", "Menu bar → Type a request…")
                shortcutRow("Cancel a request", "Esc Esc (twice within 600 ms)")
            }
            Toggle("Start at login", isOn: Binding(
                get: { state.startAtLogin },
                set: { state.setStartAtLogin($0); state.applyStartAtLogin() }
            ))
            .toggleStyle(.checkbox)
            Button("Open Settings…") { controller.openSettings?() }
            Spacer()
        }
    }

    private func shortcutRow(_ action: String, _ keys: String) -> some View {
        HStack {
            Text(action).font(.system(size: 12))
            Spacer()
            Text(keys).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Text(current.title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                if canContinue {
                    state.markComplete(current)
                    if let next = OnboardingStep(rawValue: current.rawValue + 1) {
                        current = next
                    } else {
                        controller.close()
                    }
                }
            } label: {
                Text(current == .done ? "Finish" : "Continue")
                    .keyboardShortcut(.defaultAction)
            }
            .disabled(!canContinue)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    // MARK: Actions

    /// Kick the background installed-model scan for the step (an artifact
    /// already verified, or already being checked, is skipped).
    private func scanInstalled() {
        guard controller.shouldRunInstalledScan(),
              !busy, runningArtifact == nil else { return }
        // A recorded "verified" whose files are gone (removed by hand, or
        // marked by the old shared-folder check) goes back to pending and
        // through the scan again.
        for artifact in selectedArtifacts where state.downloadStatuses[artifact.id] == .verified {
            if !controller.manager.isPresent(artifact, modelsRoot: controller.modelsRoot) {
                state.setDownloadStatus(.pending, for: artifact.id)
            }
        }
        let pending = selectedArtifacts.filter {
            state.downloadStatuses[$0.id] != .verified && checking[$0.id] == nil
        }
        guard !pending.isEmpty else { return }
        for artifact in pending { checking[artifact.id] = 0 }
        Task {
            let installed = await controller.checkInstalled(pending) { id, fraction in
                Task { @MainActor in checking[id] = fraction }
            }
            for artifact in pending {
                checking[artifact.id] = nil
                if installed[artifact.id] == true {
                    state.setDownloadStatus(.verified, for: artifact.id)
                }
            }
        }
    }

    private func runDownloads() {
        guard !busy else { return }
        busy = true
        downloadError = nil
        runningArtifact = selectedArtifacts.first?.id
        overallProgress = 0
        let selected = selectedArtifacts
        let token = selected.contains(where: \.gated)
            ? (tokenDraft.isEmpty ? HFTokenStore.read() : tokenDraft)
            : nil
        controller.manager.onProgress = { value in
            Task { @MainActor in
                progress[value.artifactID] = value
                // Update overall progress
                overallProgress = overallDownloadProgress
            }
        }
        controller.manager.onPhase = { value in
            Task { @MainActor in phase = value }
        }
        Task {
            // The controller owns the loop (and the terms gate); the view
            // only renders the statuses it records.
            let result = await controller.runDownloads(artifacts: selected, token: token)
            if let error = result.error { downloadError = describe(error) }
            runningArtifact = nil
            busy = false
            overallProgress = nil
            if downloadsVerified {
                state.markComplete(.download)
            }
        }
    }

    private func describe(_ error: Error) -> String {
        if let error = error as? DownloadStartError {
            switch error {
            case .termsNotAccepted:
                return "Accept the model license first."
            }
        }
        if let error = error as? DownloadManager.ManagerError {
            switch error {
            case .insufficientSpace(let free, let required):
                return "Not enough disk space: \(freeLabel(free)) free, \(freeLabel(required)) needed."
            case .checksumMismatch:
                return "The downloaded file didn't match its checksum; it was removed. Press Download to try again."
            case .unexpectedStatus(let code):
                return "The server responded with status \(code)."
            case .extractionFailed(let code):
                return "Extracting the archive failed (tar exit \(code))."
            }
        }
        return (error as any CustomStringConvertible).description
    }

    private func freeLabel(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }

    private func runPrepare() {
        guard !preparing else { return }
        preparing = true
        prepareStatus = "Starting…"
        Task {
            do {
                prepareResult = try await controller.prepare { message in
                    Task { @MainActor in prepareStatus = message }
                }
                state.setPrepareDone(true)
                prepareStatus = nil
            } catch {
                prepareStatus = "Prepare failed: \(describe(error))"
            }
            preparing = false
        }
    }

    private func pollPermissions() async {
        while !Task.isCancelled {
            permissions = controller.permissions.snapshot()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }
}
