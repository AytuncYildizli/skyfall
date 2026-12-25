import AppKit
import Foundation
import SkyfallCore
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// OnboardingController — owns the onboarding window and the first-run
// orchestration the views call into: downloads (fetch + install, with the
// progress/phase callbacks the step renders), the installed-model scan, the
// prepare warm-up, and the practice request the Try-it step submits through
// the live session.
//
// The download loop lives here (not in the view) so the step's button, the
// autopilot and the tests all run the same path — including the terms gate:
// a model artifact may not start without accepted terms.
// ---------------------------------------------------------------------------

/// The outcome of one `runDownloads` pass.
public struct DownloadRunResult: Sendable {
    /// Every selected artifact ended `.verified`.
    public var verified: Bool
    /// The last failure, if any (cancelled/paused runs report none).
    public var error: (any Error)?
}

/// Refusals raised before a download starts.
public enum DownloadStartError: Error, Equatable {
    /// A model artifact was selected but the model's license was never
    /// accepted (the checkbox in state is the record; the controller is the
    /// gate, so no path — button, keyboard or autopilot — slips past it).
    case termsNotAccepted
    /// One download at a time: setup and Settings share the manager.
    case alreadyRunning
}

@MainActor
public final class OnboardingController {
    public let state: OnboardingState
    public let permissions = Permissions()
    public let manager: DownloadManager
    private let preparer = ModelPreparer()

    /// The committed download manifest (bundle copy, else repo config).
    public let lock: ModelsLock

    private var window: NSWindow?
    /// The practice request is in flight (set by the Try-it step, cleared by
    /// the first responseDone while onboarding is open).
    private var practiceInFlight = false

    /// Installed-scan results keyed by artifact id, invalidated by the
    /// destination's size or mtime: re-entering the step never re-hashes a
    /// 3.2 GB file whose stat has not moved.
    private struct InstalledCacheEntry {
        var size: Int64
        var mtime: Int64
        var installed: Bool
    }
    private var installedCache: [String: InstalledCacheEntry] = [:]

    /// Submits a request through the live session (wired by AppDelegate).
    public var practiceSubmit: ((String) -> Void)?

    /// Opens the app's Settings window (wired by AppDelegate; the Done
    /// step links to it).
    public var openSettings: (() -> Void)?

    /// Files were installed (wired by AppDelegate: voice looked for its
    /// models at launch, before a new user had any).
    public var modelsInstalled: (() -> Void)?

    /// Files were removed (wired by AppDelegate: the session may still hold
    /// the model in memory).
    public var modelsRemoved: (() -> Void)?

    public init(
        state: OnboardingState = OnboardingState(),
        lock: ModelsLock? = nil,
        manager: DownloadManager? = nil
    ) throws {
        self.state = state
        self.lock = try lock ?? ModelsLock.bundledOrRepo()
        self.manager = manager ?? DownloadManager()
        let (onProgress, onPhase) = (self.manager.onProgress, self.manager.onPhase)
        self.manager.onProgress = { [weak self] value in
            onProgress?(value)
            Task { @MainActor in
                guard let state = self?.state, state.isDownloading else { return }
                state.downloadProgress[value.artifactID] = value
            }
        }
        self.manager.onPhase = { [weak self] value in
            onPhase?(value)
            Task { @MainActor in
                guard let state = self?.state, state.isDownloading else { return }
                state.downloadPhase = value
            }
        }
    }

    public var modelsRoot: URL { SkyfallCore.modelRoot() }

    /// The artifacts the user selected: the model always, voice optionally.
    /// Apple SpeechAnalyzer needs no downloads; Parakeet needs the voice artifacts.
    public func artifacts(includeVoice: Bool, engine: VoiceEngineKind = .parakeet) -> [ModelArtifact] {
        var result = lock.model
        if includeVoice && engine == .parakeet {
            result += lock.voice
        }
        return result
    }

    /// The step to open at launch, nil when setup is complete. A finished
    /// setup reopens at the download when the model the app loads is not
    /// there: an update can move to a new model file.
    public func launchStep(requireModelArtifacts: Bool = OpenAICompatConfig.usesLiteRT) -> OnboardingStep? {
        guard state.isComplete else {
            return OnboardingStep.allCases.first { step in
                if !requireModelArtifacts && step == .download { return false }
                return !state.completed.contains(step.rawValue)
            }
        }
        guard requireModelArtifacts else { return nil }
        let missing = lock.model.contains { !manager.isPresent($0, modelsRoot: modelsRoot) }
        return missing ? .download : nil
    }

    // MARK: Window

    /// Show onboarding at a requested step, or at the first incomplete step.
    public func show(startingAt requestedStep: OnboardingStep? = nil) {
        reconcileStatuses()
        if requestedStep != nil, let window {
            window.close()
            self.window = nil
        }
        let starting = requestedStep
            ?? OnboardingStep.allCases.first { !state.completed.contains($0.rawValue) }
            ?? .welcome
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered, defer: false
            )
            window.title = "Set up Skyfall"
            window.titlebarAppearsTransparent = false
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 640, height: 500)
            window.maxSize = NSSize(width: 820, height: 760)
            window.contentView = NSHostingView(
                rootView: OnboardingRootView(state: state, controller: self, startingStep: starting)
            )
            window.center()
            self.window = window
        }
        // A real app while setup is open: Dock icon, ⌘Tab, focus returns
        // here from the privacy prompts and System Settings.
        if let window { WindowPresence.track(window) }
        window?.makeKeyAndOrderFront(nil)
    }

    public var isWindowVisible: Bool { window?.isVisible == true }

    /// From Settings: setup from the start, or where it was left.
    public func rerun() {
        show(startingAt: state.isComplete && !isWindowVisible ? .welcome : nil)
    }

    public func close() {
        window?.close()
    }

    // MARK: Try it

    public func beginPractice() {
        practiceInFlight = true
        practiceSubmit?("show me the Apple menu")
    }

    /// Called by the app's event loop on every responseDone: only the
    /// practice request counts while onboarding is open.
    public func noteResponseDone() {
        guard practiceInFlight else { return }
        practiceInFlight = false
        state.markTryItDone()
    }

    // MARK: Downloads

    /// The download loop the step's button and the autopilot share: fetch +
    /// install each selected artifact (skipping verified ones), recording the
    /// per-artifact status in state. A model artifact without accepted terms
    /// is refused before anything starts.
    @discardableResult
    public func runDownloads(
        artifacts: [ModelArtifact],
        token: String? = nil
    ) async -> DownloadRunResult {
        if artifacts.contains(where: { $0.group == "model" }), !state.acceptedTerms {
            return DownloadRunResult(verified: false, error: DownloadStartError.termsNotAccepted)
        }
        guard !state.isDownloading else {
            return DownloadRunResult(verified: false, error: DownloadStartError.alreadyRunning)
        }
        state.downloadProgress = [:]
        state.downloadPhase = nil
        state.downloading = Set(artifacts.map(\.id))
        defer {
            state.downloading = []
            startNextQueued()
        }
        var lastError: (any Error)?
        var installed = false
        // Also after a pause: what did arrive can be used.
        defer { if installed { modelsInstalled?() } }
        for artifact in artifacts {
            // A recorded "verified" only skips the download while the files
            // are still there (they may have been removed, or the record may
            // predate the extracted-directory check).
            if state.downloadStatuses[artifact.id] == .verified,
               manager.isPresent(artifact, modelsRoot: modelsRoot) { continue }
            // Paused while the one before it was installed.
            if installed, manager.isPauseRequested { return DownloadRunResult(verified: false, error: nil) }
            state.setDownloadStatus(.running(progress: nil), for: artifact.id)
            do {
                try await manager.fetch(artifact, modelsRoot: modelsRoot, token: token)
                // Extracting the voice archive takes seconds: off the main actor.
                let (manager, root) = (manager, modelsRoot)
                try await Task.detached(priority: .userInitiated) {
                    try manager.install(artifact, modelsRoot: root)
                }.value
                state.setDownloadStatus(.verified, for: artifact.id)
                installed = true
            } catch is CancellationError {
                // Paused mid-stream: the partial stays on disk for resume, and
                // the artifacts after it wait too.
                state.setDownloadStatus(.running(progress: nil), for: artifact.id)
                return DownloadRunResult(verified: false, error: nil)
            } catch {
                state.setDownloadStatus(.failed(describe(error)), for: artifact.id)
                lastError = error
            }
        }
        let verified = !artifacts.isEmpty
            && artifacts.allSatisfy { state.downloadStatuses[$0.id] == .verified }
        return DownloadRunResult(verified: verified, error: lastError)
    }

    private func describe(_ error: any Error) -> String {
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

    // MARK: Installed scan

    /// The download step's installed-model scan has been kicked for this
    /// controller. The step view asks instead of latching itself: its
    /// onAppear fires again on every render pass (ImageRenderer's warm-up
    /// included) and @State does not survive those passes.
    private var installedScanDone = false

    /// Whether the step should kick its installed-model scan; true the
    /// first time, false afterwards.
    public func shouldRunInstalledScan() -> Bool {
        if installedScanDone { return false }
        installedScanDone = true
        return true
    }

    /// Which of `artifacts` are already installed (a single-file destination
    /// whose SHA-256 matches, or an archive whose extracted directory holds
    /// files). The hashing runs off the main actor — a 3.2 GB file takes
    /// seconds — and `progress` reports `(artifactID, fraction)` while it
    /// does. Results are cached per artifact keyed by the destination's
    /// size+mtime.
    public func checkInstalled(
        _ artifacts: [ModelArtifact],
        progress: @escaping @Sendable (String, Double) -> Void
    ) async -> [String: Bool] {
        var results: [String: Bool] = [:]
        for artifact in artifacts {
            let dest = manager.installedURL(artifact, modelsRoot: modelsRoot)
            let attributes = try? FileManager.default.attributesOfItem(atPath: dest.path)
            let size = (attributes?[.size] as? Int64) ?? -1
            let mtime = (attributes?[.modificationDate] as? Date).map { Int64($0.timeIntervalSince1970) } ?? -1
            if let cached = installedCache[artifact.id],
               cached.size == size, cached.mtime == mtime {
                results[artifact.id] = cached.installed
                continue
            }
            let installed: Bool
            if artifact.archive != nil {
                // Archives are installed when their extracted directory holds
                // files; no hashing needed.
                installed = manager.isPresent(artifact, modelsRoot: modelsRoot)
            } else {
                let artifactCopy = artifact
                let destCopy = dest
                installed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    Task.detached(priority: .userInitiated) {
                        let sha = DownloadManager.sha256OfFile(destCopy) { fraction in
                            progress(artifactCopy.id, fraction)
                        }
                        continuation.resume(returning: sha == artifactCopy.sha256)
                    }
                }
            }
            installedCache[artifact.id] = InstalledCacheEntry(size: size, mtime: mtime, installed: installed)
            results[artifact.id] = installed
        }
        return results
    }

    // MARK: Prepare

    /// Run the warm-up prepare (load + one decide) off the main actor.
    public func prepare(
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> ModelPreparer.Result {
        try await preparer.prepare(modelsRoot: modelsRoot, progress: progress)
    }

    // MARK: Remove models (Settings)

    /// Delete a package's files; returns the freed bytes. Refused (0) while a
    /// download runs.
    @discardableResult
    public func remove(_ package: ModelPackage) -> Int64 {
        guard !state.isDownloading else { return 0 }
        let freed = removeFiles(of: package.artifacts)
        modelsRemoved?()
        return freed
    }

    /// Delete every downloaded artifact; returns the freed space label.
    public func removeDownloadedModels() -> String {
        let freed = removeFiles(of: lock.artifacts)
        if freed >= 1_000_000_000 {
            return String(format: "%.1f GB freed", Double(freed) / 1_000_000_000)
        }
        return String(format: "%.0f MB freed", Double(freed) / 1_000_000)
    }

    /// Each artifact's real paths: the installed file, or the directory its
    /// archive extracted (inside `dest`, never `dest` itself: Parakeet's
    /// `dest` is the shared `voice/` folder), plus any staged/partial file.
    /// An archive's `dest` folder is removed afterwards only if empty.
    private func removeFiles(of artifacts: [ModelArtifact]) -> Int64 {
        var freed: Int64 = 0
        let fileManager = FileManager.default
        let root = modelsRoot
        for artifact in artifacts {
            var targets = [
                manager.installedURL(artifact, modelsRoot: root),
                manager.stagedURL(for: artifact, modelsRoot: root),
            ]
            if artifact.group == "model" {
                // What the runtime compiled from the model, over 1 GB; it is
                // named after the file's date, so a new download never uses it.
                targets.append(root.appendingPathComponent("litert-cache"))
                state.setPrepareDone(false)
            }
            installedCache[artifact.id] = nil
            state.setDownloadStatus(.pending, for: artifact.id)
            for target in targets {
                guard fileManager.fileExists(atPath: target.path) else { continue }
                let isDirectory = (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDirectory {
                    freed += directorySize(at: target)
                    try? fileManager.removeItem(at: target)
                } else {
                    let size = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
                    freed += size
                    try? fileManager.removeItem(at: target)
                }
            }
        }
        // Archive `dest` folders left empty (e.g. voice/sherpa-onnx, then
        // voice/ itself once its last artifact is gone), deepest first.
        let archiveDests = artifacts.filter { $0.archive != nil }
            .map { manager.destination($0, modelsRoot: root) }
        let candidates = Set(archiveDests + archiveDests.map { $0.deletingLastPathComponent() })
            .filter { $0.standardizedFileURL != root.standardizedFileURL }
            .sorted { $0.pathComponents.count > $1.pathComponents.count }
        for directory in candidates {
            if let entries = try? fileManager.contentsOfDirectory(atPath: directory.path), entries.isEmpty {
                try? fileManager.removeItem(at: directory)
            }
        }
        return freed
    }

    private func directorySize(at url: URL) -> Int64 {
        var total: Int64 = 0
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey],
            options: [], errorHandler: nil
        ) else { return 0 }
        for case let fileURL as URL in enumerator {
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }
}
