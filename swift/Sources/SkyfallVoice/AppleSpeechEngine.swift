import AVFoundation
import Foundation
import Speech

// ---------------------------------------------------------------------------
// AppleSpeechEngine — on-device speech recognition via Apple's SpeechAnalyzer
// and SpeechTranscriber.
//
// The SpeechAnalyzer API is stream-based: create an AsyncStream of
// AnalyzerInput, start the analyzer with that stream, yield audio inputs,
// then finalize. Results arrive via transcriber.results.
//
// NOTE: VAD is not yet integrated. The SpeechDetector module's results API
// differs from the documentation in the current SDK. Transcription works
// but speech segmentation must be handled externally (e.g., by the caller
// buffering audio until silence is detected).
// ---------------------------------------------------------------------------

/// A speech recognition result from the Apple engine.
public struct AppleTranscriptionResult: Sendable {
    public let text: String
    public let isFinal: Bool

    public init(text: String, isFinal: Bool) {
        self.text = text
        self.isFinal = isFinal
    }
}

/// Errors specific to the Apple speech engine.
public enum AppleSpeechEngineError: Error {
    case notAvailable(String)
    case installationFailed(String)
}

/// The Apple SpeechAnalyzer-based voice engine.
public final class AppleSpeechEngine: @unchecked Sendable {
    public let name = "apple-speech-analyzer"

    private let locale = Locale(identifier: "en_US")
    private let lock = NSLock()
    private var transcriber: SpeechTranscriber?
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var resultsContinuation: AsyncThrowingStream<AppleTranscriptionResult, Error>.Continuation?
    private var analyzerTask: Task<Void, Never>?

    /// Lock-guarded access. NSLock's lock/unlock are unavailable from async
    /// contexts, so every critical section goes through this helper.
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Stream of transcription results (partial and final).
    public var results: AsyncThrowingStream<AppleTranscriptionResult, Error> {
        AsyncThrowingStream { continuation in
            withLock { self.resultsContinuation = continuation }
        }
    }

    public init() {}

    /// Install speech assets if needed. Returns the time spent in seconds.
    public func prepareAssets() async throws -> TimeInterval {
        let started = Date()
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        _ = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        withLock { self.transcriber = transcriber }
        return Date().timeIntervalSince(started)
    }

    /// Start the analyzer. Call `analyze(_:)` to feed audio buffers.
    public func start() async throws {
        if withLock({ transcriber }) == nil {
            try await prepareAssets()
        }
        guard let transcriber = withLock({ self.transcriber }) else {
            throw AppleSpeechEngineError.notAvailable("SpeechTranscriber could not be created")
        }

        let analyzer = SpeechAnalyzer(
            modules: [transcriber],
            options: SpeechAnalyzer.Options(
                priority: .userInitiated,
                modelRetention: .processLifetime
            )
        )
        withLock { self.analyzer = analyzer }

        // Create the input stream the analyzer consumes.
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(
            bufferingPolicy: .unbounded
        )
        withLock { self.inputContinuation = continuation }

        // Consume transcription results in the background.
        let resultsTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    withLock { self.resultsContinuation }?.yield(
                        AppleTranscriptionResult(text: text, isFinal: result.isFinal)
                    )
                }
                withLock { self.resultsContinuation }?.finish()
            } catch {
                withLock { self.resultsContinuation }?.finish(throwing: error)
            }
        }
        withLock { self.resultsTask = resultsTask }

        // Start the analyzer with the input stream (blocking async call).
        let analyzerTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await analyzer.start(inputSequence: stream)
            } catch {
                // Analyzer stopped or errored.
            }
        }
        withLock { self.analyzerTask = analyzerTask }
    }

    /// Feed an audio buffer to the analyzer.
    ///
    /// The buffer must be in a format compatible with the transcriber
    /// (typically 16 kHz mono float32). The system handles resampling.
    public func analyze(_ buffer: AVAudioPCMBuffer) {
        guard let continuation = withLock({ self.inputContinuation }) else { return }
        continuation.yield(AnalyzerInput(buffer: buffer, bufferStartTime: .zero))
    }

    /// Finish feeding input and wait for the analyzer to complete.
    public func finish() async {
        let (continuation, analyzer, analyzerTask) = withLock { () -> (
            AsyncStream<AnalyzerInput>.Continuation?,
            SpeechAnalyzer?,
            Task<Void, Never>?
        ) in
            let result = (self.inputContinuation, self.analyzer, self.analyzerTask)
            self.inputContinuation = nil
            self.analyzerTask = nil
            return result
        }
        continuation?.finish()
        if let analyzer {
            _ = try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        analyzerTask?.cancel()
    }

    /// Stop the analyzer immediately.
    public func stop() {
        let (continuation, analyzerTask, resultsTask, resultsCont) = withLock { () -> (
            AsyncStream<AnalyzerInput>.Continuation?,
            Task<Void, Never>?,
            Task<Void, Never>?,
            AsyncThrowingStream<AppleTranscriptionResult, Error>.Continuation?
        ) in
            let result = (
                self.inputContinuation, self.analyzerTask,
                self.resultsTask, self.resultsContinuation
            )
            self.inputContinuation = nil
            self.analyzerTask = nil
            self.resultsTask = nil
            self.resultsContinuation = nil
            self.analyzer = nil
            self.transcriber = nil
            return result
        }
        continuation?.finish()
        analyzerTask?.cancel()
        resultsTask?.cancel()
        resultsCont?.finish()
    }

    deinit {
        stop()
    }
}
