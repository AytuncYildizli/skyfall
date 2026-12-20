import AppKit
import Foundation
import SkyfallCore
import SwiftUI

// ---------------------------------------------------------------------------
// OnboardingController — owns the onboarding window and the first-run
// orchestration the views call into: downloads (fetch + install, with the
// progress/phase callbacks the step renders), the prepare warm-up, and the
// practice request the Try-it step submits through the live session.
// ---------------------------------------------------------------------------

@MainActor
public final class OnboardingController {
    public let state: OnboardingState
    public let permissions = Permissions()
    public let manager = DownloadManager()
    private let preparer = ModelPreparer()

    /// The committed download manifest (bundle copy, else repo config).
    public let lock: ModelsLock

    private var window: NSWindow?
    /// The practice request is in flight (set by the Try-it step, cleared by
    /// the first responseDone while onboarding is open).
    private var practiceInFlight = false

    /// Submits a request through the live session (wired by AppDelegate).
    public var practiceSubmit: ((String) -> Void)?

    /// Opens the app's Settings window (wired by AppDelegate; the Done
    /// step links to it).
    public var openSettings: (() -> Void)?

    public init(state: OnboardingState = OnboardingState(), lock: ModelsLock? = nil) throws {
        self.state = state
        self.lock = try lock ?? ModelsLock.bundledOrRepo()
    }

    public var modelsRoot: URL { SkyfallCore.modelRoot() }

    /// The artifacts the user selected: the model always, voice optionally.
    public func artifacts(includeVoice: Bool) -> [ModelArtifact] {
        lock.model + (includeVoice ? lock.voice : [])
    }

    // MARK: Window

    /// Show the onboarding window, opening at the first incomplete step.
    public func show() {
        let starting = OnboardingStep.allCases.first { !state.completed.contains($0.rawValue) } ?? .welcome
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 680, height: 560),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered, defer: false
            )
            window.title = "Set up Skyfall"
            window.titlebarAppearsTransparent = false
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 620, height: 500)
            window.maxSize = NSSize(width: 820, height: 760)
            window.contentView = NSHostingView(
                rootView: OnboardingRootView(state: state, controller: self, startingStep: starting)
            )
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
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

    // MARK: Prepare

    /// Run the warm-up prepare (load + one decide) off the main actor.
    public func prepare(
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> ModelPreparer.Result {
        try await preparer.prepare(modelsRoot: modelsRoot, progress: progress)
    }

    // MARK: Remove models (Settings)

    /// Delete every downloaded artifact; returns the freed space label.
    public func removeDownloadedModels() -> String {
        var freed: Int64 = 0
        let fileManager = FileManager.default
        let root = modelsRoot
        for artifact in lock.artifacts {
            let targets: [URL]
            if let archive = artifact.archive {
                targets = [root.appendingPathComponent(archive)]
            } else {
                targets = [root.appendingPathComponent(artifact.dest)]
            }
            for target in targets {
                guard fileManager.fileExists(atPath: target.path) else { continue }
                if target.hasDirectoryPath {
                    freed += directorySize(at: target)
                    try? fileManager.removeItem(at: target)
                } else {
                    let size = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
                    freed += size
                    try? fileManager.removeItem(at: target)
                }
            }
        }
        let gb = Double(freed) / 1_000_000_000
        return String(format: "%.1f GB freed", gb)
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