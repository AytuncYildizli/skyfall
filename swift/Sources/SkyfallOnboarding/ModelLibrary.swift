import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// ModelLibrary — what Settings › Models shows and does: one package per
// section of models.lock (the language model; everything Parakeet needs),
// its status read from the disk, and download, pause and remove. Downloads
// go through the controller's own loop, so setup and Settings share one
// state and never run two at once.
// ---------------------------------------------------------------------------

/// Files that are downloaded and removed together.
public struct ModelPackage: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case language, voice }

    public var kind: Kind
    public var artifacts: [ModelArtifact]

    public var id: String { kind.rawValue }
    public var bytes: Int64 { artifacts.reduce(0) { $0 + $1.bytes } }
}

public enum ModelPackageStatus: Equatable, Sendable {
    case notInstalled
    /// Starts when the running download ends.
    case queued
    case downloading(received: Int64)
    /// Every byte is here; the checksum or the unpacking is running.
    case finishing
    /// Some of it is on disk: paused, or the app quit during the download.
    case partial(received: Int64)
    case failed(String)
    case installed
}

extension OnboardingController {
    public var packages: [ModelPackage] {
        [
            ModelPackage(kind: .language, artifacts: lock.model),
            ModelPackage(kind: .voice, artifacts: lock.voice),
        ].filter { !$0.artifacts.isEmpty }
    }

    /// The files decide, not the recorded status: they can be removed by hand.
    public func status(of package: ModelPackage) -> ModelPackageStatus {
        let missing = package.artifacts.filter { !manager.isPresent($0, modelsRoot: modelsRoot) }
        if package.artifacts.contains(where: { state.downloading.contains($0.id) }) {
            switch state.downloadPhase {
            case .verifying, .installing: return .finishing
            default: return .downloading(received: received(package))
            }
        }
        if missing.isEmpty { return .installed }
        if state.queued.contains(package) { return .queued }
        for artifact in missing {
            if case .failed(let message) = state.downloadStatuses[artifact.id] { return .failed(message) }
        }
        let received = received(package)
        return received > 0 ? .partial(received: received) : .notInstalled
    }

    private func received(_ package: ModelPackage) -> Int64 {
        package.artifacts.reduce(0) { sum, artifact in
            if manager.isPresent(artifact, modelsRoot: modelsRoot) { return sum + artifact.bytes }
            let staged = manager.stagedURL(for: artifact, modelsRoot: modelsRoot)
            let size = (try? FileManager.default.attributesOfItem(atPath: staged.path)[.size] as? Int64) ?? nil
            return sum + min(size ?? 0, artifact.bytes)
        }
    }

    /// Download, resume or retry; `state` carries the progress. Waits its
    /// turn while another download runs.
    public func startDownload(_ package: ModelPackage) {
        guard !state.isDownloading else {
            if !state.queued.contains(package) { state.queued.append(package) }
            return
        }
        let token = package.artifacts.contains(where: \.gated) ? HFTokenStore.read() : nil
        Task { await runDownloads(artifacts: package.artifacts, token: token) }
    }

    public func cancelQueued(_ package: ModelPackage) {
        state.queued.removeAll { $0 == package }
    }

    func startNextQueued() {
        guard !state.isDownloading, !state.queued.isEmpty else { return }
        startDownload(state.queued.removeFirst())
    }

    /// A recorded "verified" whose files are gone goes back to pending, so
    /// setup offers the download again instead of saying "Installed".
    public func reconcileStatuses() {
        guard !state.isDownloading else { return }
        for artifact in lock.artifacts where state.downloadStatuses[artifact.id] == .verified {
            if !manager.isPresent(artifact, modelsRoot: modelsRoot) {
                state.setDownloadStatus(.pending, for: artifact.id)
            }
        }
    }
}
