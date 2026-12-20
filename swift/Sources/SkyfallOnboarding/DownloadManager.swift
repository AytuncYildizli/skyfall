import CryptoKit
import Foundation
import SkyfallCore
import Synchronization

// ---------------------------------------------------------------------------
// DownloadManager — the first-run model download.
//
// Two stages, both resume-aware:
//
//   fetch()    streams the artifact from Hugging Face into a staging file,
//              honouring Range: bytes=<size>- when a partial exists, verifying
//              the SHA-256 streaming (and re-hashing the partial first, so a
//              resumed download verifies the whole file), then checks free
//              disk space before starting.
//   install()  moves the verified staged file to its destination — or extracts
//              the tar-bz2 archive. A destination that already exists is only
//              ever replaced by replaceItemAt (after the checksum matched),
//              never written in place: it may be a hard link to a developer
//              copy, and a failed or cancelled download must leave it alone.
//
// Pause cancels the task and keeps the partial; the next fetch resumes it.
// ---------------------------------------------------------------------------

public protocol VolumeSpaceProviding: Sendable {
    func freeBytes(at url: URL) throws -> Int64
}

/// Real free space: the volume's important-usage capacity, falling back to
/// statfs when the resource value is unavailable.
public struct FilesystemVolumeSpace: VolumeSpaceProviding {
    public init() {}

    public func freeBytes(at url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values.volumeAvailableCapacityForImportantUsage { return free }
        var stats = statfs()
        guard statfs(url.path, &stats) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: nil)
        }
        return Int64(stats.f_bavail) * Int64(stats.f_bsize)
    }
}

public struct DownloadProgress: Sendable {
    public var artifactID: String
    public var received: Int64
    public var total: Int64?
    public var bytesPerSecond: Double
    public var timeRemaining: TimeInterval?

    public var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return Double(received) / Double(total)
    }
}

public enum DownloadPhase: Equatable, Sendable {
    case checkingSpace
    case downloading
    case verifying
    case installing
    case done
    case failed(String)
}

public final class DownloadManager: @unchecked Sendable {
    public enum ManagerError: Error, Equatable {
        case insufficientSpace(free: Int64, required: Int64)
        case checksumMismatch(expected: String, actual: String)
        case unexpectedStatus(Int)
        case extractionFailed(Int32)
    }

    private let session: URLSession
    private let cancelRequested = Mutex(false)
    private let activeTask = Mutex(URLSessionDataTask?.none)

    /// Throttled progress callbacks (at most one per 100 ms).
    public var onProgress: ((DownloadProgress) -> Void)?
    /// Phase changes, for the step's status line.
    public var onPhase: ((DownloadPhase) -> Void)?

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: Staging

    /// The staging file for an artifact (staging and the model root share
    /// the volume, so install is a rename).
    public func stagedURL(for artifact: ModelArtifact, modelsRoot: URL) -> URL {
        modelsRoot
            .deletingLastPathComponent()
            .appendingPathComponent("staging")
            .appendingPathComponent(artifact.id)
    }

    /// Free space needed: staging plus the installed copy, both on the model
    /// volume, plus a 10% margin.
    private func requiredBytes(for artifact: ModelArtifact) -> Int64 {
        artifact.bytes * 2 + artifact.bytes / 10
    }

    // MARK: Installed check

    /// The destination of an artifact: the single file it lands on, or the
    /// directory its archive is extracted into (both relative to the model
    /// root).
    public func destination(_ artifact: ModelArtifact, modelsRoot: URL) -> URL {
        modelsRoot.appendingPathComponent(artifact.dest)
    }

    /// Where an artifact's content lives once installed: the single file, or
    /// the archive's top-level directory inside `dest` (archives carry one
    /// top-level directory named after the archive).
    ///
    /// `dest` alone says nothing for an archive: the Parakeet archive
    /// extracts into the shared `voice/` folder, which also holds the VAD
    /// model and the runtime. Checking `dest` marked Parakeet installed
    /// before it was ever downloaded.
    public func installedURL(_ artifact: ModelArtifact, modelsRoot: URL) -> URL {
        let dest = destination(artifact, modelsRoot: modelsRoot)
        guard let archive = artifact.archive else { return dest }
        return dest.appendingPathComponent(Self.archiveStem(archive))
    }

    /// The archive's file name without its archive extension — the name of
    /// the single top-level directory it extracts.
    public static func archiveStem(_ name: String) -> String {
        for suffix in [".tar.bz2", ".tbz2", ".tar.gz", ".tgz", ".tar"] where name.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    /// A cheap presence check (no hashing): the archive's extracted directory
    /// holds files, or the single file exists at its expected size. Used to
    /// notice a recorded "verified" status whose files have since gone.
    public func isPresent(_ artifact: ModelArtifact, modelsRoot: URL) -> Bool {
        let url = installedURL(artifact, modelsRoot: modelsRoot)
        if artifact.archive != nil {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            return !entries.isEmpty
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil
        return size == artifact.bytes
    }

    /// Already installed: a single-file artifact whose destination exists with
    /// a matching SHA-256, or an archive whose extracted directory holds
    /// files. Re-onboarding — or a model copied in by hand — must not
    /// re-download.
    public func isInstalled(_ artifact: ModelArtifact, modelsRoot: URL) -> Bool {
        if artifact.archive != nil {
            return isPresent(artifact, modelsRoot: modelsRoot)
        }
        let dest = destination(artifact, modelsRoot: modelsRoot)
        guard FileManager.default.fileExists(atPath: dest.path) else { return false }
        return Self.sha256OfFile(dest) == artifact.sha256
    }

    // MARK: Controls

    /// Cancel the in-flight task; the partial stays on disk for resume.
    public func pause() {
        cancelRequested.withLock { $0 = true }
        activeTask.withLock { $0 }?.cancel()
    }

    // MARK: Fetch

    /// Stream the artifact into staging, resuming any partial, verifying the
    /// SHA-256. Throws `CancellationError` when paused mid-download.
    public func fetch(
        _ artifact: ModelArtifact, modelsRoot: URL,
        token: String? = nil,
        space: VolumeSpaceProviding = FilesystemVolumeSpace()
    ) async throws {
        cancelRequested.withLock { $0 = false }

        // Already installed: nothing to stream; the step's status goes
        // straight to verified.
        if isInstalled(artifact, modelsRoot: modelsRoot) {
            emitPhase(.done)
            return
        }

        let modelsDir = modelsRoot
        let staging = stagedURL(for: artifact, modelsRoot: modelsRoot)
        try FileManager.default.createDirectory(
            at: staging.deletingLastPathComponent(), withIntermediateDirectories: true
        )

        let partialSize = (try? FileManager.default.attributesOfItem(atPath: staging.path)[.size] as? Int64) ?? 0
        var startOffset = partialSize ?? 0

        emitPhase(.checkingSpace)
        let free = try space.freeBytes(at: modelsDir)
        let required = requiredBytes(for: artifact)
        guard free >= required else {
            throw ManagerError.insufficientSpace(free: free, required: required)
        }

        guard let sourceURL = URL(string: artifact.url) else {
            throw ManagerError.unexpectedStatus(-1)
        }
        var request = URLRequest(url: sourceURL)
        if startOffset > 0 {
            request.setValue("bytes=\(startOffset)-", forHTTPHeaderField: "Range")
        }
        if artifact.gated, let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        if startOffset == 0 {
            try? FileManager.default.removeItem(at: staging)
            try FileManager.default.createFile(atPath: staging.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: staging)
        defer { try? handle.close() }
        if startOffset > 0 {
            try handle.seekToEnd()
        }

        let delegate = DownloadTaskDelegate(
            artifactID: artifact.id, handle: handle,
            startOffset: startOffset, total: artifact.bytes,
            isCancelled: { [weak self] in
                self?.cancelRequested.withLock { $0 } ?? false
            },
            onProgress: { [weak self] progress in self?.onProgress?(progress) }
        )

        emitPhase(.downloading)
        let task = session.dataTask(with: request)
        delegate.attach(to: task)
        activeTask.withLock { $0 = task }

        // Install the continuation before resuming: a cached or very fast
        // response can complete on the delegate queue immediately.
        try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    delegate.completion = continuation
                    task.resume()
                }
            },
            onCancel: {
                self.pause()
            }
        )

        let cancelled = cancelRequested.withLock { $0 }
        if cancelled {
            // Paused mid-stream: the partial stays for resume.
            throw CancellationError()
        }

        // Verify the whole file (the streamed digest plus the partial hash
        // would do the same; re-hashing from disk keeps one code path).
        emitPhase(.verifying)
        let actual = Self.sha256OfFile(staging) ?? ""
        guard actual == artifact.sha256 else {
            // Delete the partial so a retry starts clean.
            try? FileManager.default.removeItem(at: staging)
            emitPhase(
                .failed(
                    "checksum mismatch (expected \(artifact.sha256.prefix(12))…, got \(actual.prefix(12))…)"
                )
            )
            throw ManagerError.checksumMismatch(expected: artifact.sha256, actual: actual)
        }
    }

    /// SHA-256 of a file, streamed in 1 MB chunks. `progress` reports the
    /// hashed fraction (0...1) at ~1% steps, for the installed-model check
    /// (a 3.2 GB hash takes seconds and must not block the main actor).
    public static func sha256OfFile(
        _ url: URL, progress: ((Double) -> Void)? = nil
    ) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let total = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        var hashed: Int64 = 0
        var lastProgress: Double = -1
        var digest = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            digest.update(data: chunk)
            hashed += Int64(chunk.count)
            if let progress {
                let fraction = Double(hashed) / Double(max(total, 1))
                if fraction - lastProgress >= 0.01 || fraction >= 1 {
                    lastProgress = fraction
                    progress(min(fraction, 1))
                }
            }
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func emitPhase(_ phase: DownloadPhase) {
        onPhase?(phase)
    }

    // MARK: Install

    /// Move the verified staged file to its destination, or extract the
    /// tar-bz2 archive. Throws when staging is missing (fetch didn't run).
    public func install(_ artifact: ModelArtifact, modelsRoot: URL) throws {
        emitPhase(.installing)
        let staging = stagedURL(for: artifact, modelsRoot: modelsRoot)
        guard FileManager.default.fileExists(atPath: staging.path) else {
            // Nothing was staged: fetch took the installed fast path (the
            // artifact is already at its destination), so there is nothing
            // to move or extract.
            guard isInstalled(artifact, modelsRoot: modelsRoot) else {
                throw ManagerError.extractionFailed(-1)
            }
            emitPhase(.done)
            return
        }
        let fileManager = FileManager.default

        if let archive = artifact.archive {
            // Archives carry a single top-level directory; `dest` is the
            // directory it is extracted into, relative to the model root.
            let destDirectory = modelsRoot.appendingPathComponent(artifact.dest)
            try fileManager.createDirectory(at: destDirectory, withIntermediateDirectories: true)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-xjf", staging.path, "-C", destDirectory.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw ManagerError.extractionFailed(process.terminationStatus)
            }
            try? fileManager.removeItem(at: staging)
        } else {
            let dest = modelsRoot.appendingPathComponent(artifact.dest)
            try fileManager.createDirectory(
                at: dest.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            if fileManager.fileExists(atPath: dest.path) {
                // Replace the directory entry only — the staged file already
                // passed its checksum, and the existing destination may be a
                // hard link to a developer copy whose other name must survive.
                // removeItem would unlink that name with it.
                try fileManager.replaceItemAt(dest, withItemAt: staging)
            } else {
                try fileManager.moveItem(at: staging, to: dest)
            }
        }
        emitPhase(.done)
    }
}

// ---------------------------------------------------------------------------
// The per-download delegate: writes chunks to the staging file, updates the
// SHA-256 streaming, throttles progress, resumes from the partial's offset.
// ---------------------------------------------------------------------------

private final class DownloadTaskDelegate: NSObject, URLSessionDataDelegate {
    private let artifactID: String
    private let handle: FileHandle
    private var received: Int64
    private var startOffset: Int64
    private let total: Int64
    private let isCancelled: () -> Bool
    private let onProgress: (DownloadProgress) -> Void

    private var startedAt = Date()
    private var lastEmit = Date.distantPast
    var completion: CheckedContinuation<Void, Error>?

    init(
        artifactID: String, handle: FileHandle,
        startOffset: Int64, total: Int64,
        isCancelled: @escaping () -> Bool,
        onProgress: @escaping (DownloadProgress) -> Void
    ) {
        self.artifactID = artifactID
        self.handle = handle
        self.startOffset = startOffset
        self.received = startOffset
        self.total = total
        self.isCancelled = isCancelled
        self.onProgress = onProgress
    }

    func attach(to task: URLSessionDataTask) {
        task.delegate = self
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        willTransitionTo state: URLSessionTask.State, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        completionHandler(
            state == .canceling ? .cancel : .allow
        )
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        let resumed = startOffset > 0
        if resumed && http.statusCode != 206 {
            // The server ignored the Range: restart from zero.
            startOffset = 0
            received = 0
            try? handle.truncate(atOffset: 0)
        }
        if !resumed && http.statusCode == 206 {
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle.write(contentsOf: data)
            received += Int64(data.count)
        } catch {
            finish(with: error)
            dataTask.cancel()
            return
        }
        if isCancelled() {
            dataTask.cancel()
            return
        }
        let now = Date()
        if now.timeIntervalSince(lastEmit) >= 0.1 {
            lastEmit = now
            emitProgress()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle.synchronize()
        guard let completion else { return }
        self.completion = nil
        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                // Paused: the partial stays for resume; fetch() notices the
                // cancel flag and throws CancellationError.
                completion.resume()
                return
            }
            completion.resume(throwing: error)
            return
        }
        completion.resume()
    }

    private func finish(with error: Error) {
        try? handle.synchronize()
        guard let completion else { return }
        self.completion = nil
        completion.resume(throwing: error)
    }

    private func emitProgress() {
        let elapsed = Date().timeIntervalSince(startedAt)
        let delta = Double(received - startOffset)
        let rate = elapsed > 0 ? delta / elapsed : 0
        let remaining = rate > 0 ? Double(total - received) / rate : nil
        onProgress(
            DownloadProgress(
                artifactID: artifactID, received: received, total: total,
                bytesPerSecond: rate, timeRemaining: remaining
            )
        )
    }
}
