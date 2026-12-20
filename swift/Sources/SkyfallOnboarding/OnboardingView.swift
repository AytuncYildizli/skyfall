import AppKit
import Foundation
import SwiftUI
import SkyfallCore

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
    @State private var progress: [String: DownloadProgress]
    @State private var phase: DownloadPhase?
    @State private var runningArtifact: String?
    @State private var downloadError: String?
    @State private var busy = false
    @State private var prepareStatus: String?
    @State private var prepareResult: ModelPreparer.Result?
    @State private var preparing = false
    @State private var tokenDraft = ""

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
        controller.artifacts(includeVoice: state.includeVoice)
    }

    private var downloadsVerified: Bool {
        !selectedArtifacts.isEmpty
            && selectedArtifacts.allSatisfy { state.downloadStatuses[$0.id] == .verified }
    }

    private var prepareReady: Bool {
        state.prepareDone || state.completed.contains(OnboardingStep.prepare.rawValue)
    }

    private var permissionsReady: Bool { permissions.isSatisfied }

    private var tryItReady: Bool { state.tryItCompleted }

    private func stepReady(_ step: OnboardingStep) -> Bool {
        switch step {
        case .welcome: return true
        case .download: return downloadsVerified
        case .prepare: return prepareReady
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

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Skyfall drives your Mac from a spoken request.")
                .font(.system(size: 20, weight: .semibold))
            Text("Speak a request; Skyfall reads the screen, proposes one action, previews it, and performs it after you confirm. The model runs entirely on this Mac.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label("Models and voice run on-device; nothing leaves the machine except the download.", systemImage: "lock.shield")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private var downloadStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Download the model")
                .font(.system(size: 20, weight: .semibold))
            Text("About \(controller.lock.model.first.map(\.sizeLabel) ?? "several GB") downloads from Hugging Face, verified with SHA-256 before it is used.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            ForEach(selectedArtifacts) { artifact in
                artifactCard(artifact)
            }

            Toggle("Also download the voice models (Parakeet + VAD)", isOn: Binding(
                get: { state.includeVoice },
                set: { state.setIncludeVoice($0) }
            ))
            .disabled(busy)
            .toggleStyle(.checkbox)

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

            Spacer()

            HStack(spacing: 10) {
                Button(busy ? "Pause" : (downloadsVerified ? "Re-download" : "Download")) {
                    if busy { controller.manager.pause() } else { runDownloads() }
                }
                .disabled(busy == false && downloadsVerified)
                if busy {
                    Button("Resume") { runDownloads() }
                        .disabled(runningArtifact == nil)
                }
            }
        }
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
            switch status {
            case .pending:
                EmptyView()
            case .running(let fraction):
                ProgressView(value: fraction ?? 0)
                    .accessibilityLabel("\(artifact.name) download \(Int((fraction ?? 0) * 100)) percent")
                if let progressValue {
                    Text(progressLine(progressValue))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            case .verified:
                Label("Verified", systemImage: "checkmark.circle.fill")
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
            Text("Loads the model once and runs a warm-up request, so the first real request starts fast. The compile cache is written next to the model.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if prepareReady {
                Label("Ready", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.green)
                if let prepareResult {
                    Text(String(format: "load %.1f s · warm-up %.0f ms", prepareResult.loadMs / 1000, prepareResult.decideMs))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            } else {
                Button(preparing ? "Preparing…" : "Run prepare") {
                    runPrepare()
                }
                .disabled(preparing)
                if let prepareStatus {
                    Text(prepareStatus)
                        .font(.system(size: 12))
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
            Text("Skyfall needs Accessibility and Screen Recording. The microphone is optional — voice requests work without it.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            permissionRow(
                title: "Accessibility",
                granted: permissions.accessibility,
                required: true,
                open: { controller.permissions.openAccessibilitySettings() },
                request: { controller.permissions.requestAccessibility() }
            )
            permissionRow(
                title: "Screen Recording",
                granted: permissions.screenRecording,
                required: true,
                open: { controller.permissions.openScreenRecordingSettings() },
                request: { controller.permissions.requestScreenRecording() },
                footnote: "Applies after a relaunch."
            )
            permissionRow(
                title: "Microphone",
                granted: permissions.microphone,
                required: false,
                open: { controller.permissions.openMicrophoneSettings() },
                request: { Task { _ = await controller.permissions.requestMicrophone() } }
            )

            if permissions.screenRecording {
                Button("Relaunch Skyfall now") { controller.permissions.relaunch() }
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
            Text("Skyfall proposes one action for a practice request and previews it above the Dock. Watch the bar, then continue.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(tryItReady ? "Done" : "Try it") {
                if !tryItReady { controller.beginPractice() }
            }
            .disabled(tryItReady)
            if tryItReady {
                Label("You saw it work", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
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

    private func runDownloads() {
        guard !busy else { return }
        busy = true
        downloadError = nil
        let selected = selectedArtifacts
        let token = selected.contains(where: \.gated)
            ? (tokenDraft.isEmpty ? HFTokenStore.read() : tokenDraft)
            : nil
        controller.manager.onProgress = { value in
            Task { @MainActor in progress[value.artifactID] = value }
        }
        controller.manager.onPhase = { value in
            Task { @MainActor in phase = value }
        }
        Task {
            for artifact in selected {
                if state.downloadStatuses[artifact.id] == .verified { continue }
                runningArtifact = artifact.id
                state.setDownloadStatus(.running(progress: progress[artifact.id]?.fraction), for: artifact.id)
                do {
                    try await controller.manager.fetch(
                        artifact, modelsRoot: controller.modelsRoot, token: token
                    )
                    try controller.manager.install(artifact, modelsRoot: controller.modelsRoot)
                    state.setDownloadStatus(.verified, for: artifact.id)
                } catch is CancellationError {
                    state.setDownloadStatus(
                        .running(progress: progress[artifact.id]?.fraction), for: artifact.id
                    )
                } catch {
                    state.setDownloadStatus(.failed(describe(error)), for: artifact.id)
                    downloadError = describe(error)
                }
            }
            runningArtifact = nil
            busy = false
            if downloadsVerified { state.markComplete(.download) }
        }
    }

    private func describe(_ error: Error) -> String {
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