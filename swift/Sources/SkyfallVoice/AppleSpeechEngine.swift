import AVFoundation
import Foundation
import Speech

// SpeechDetector gained native SpeechModule and Sendable conformances in
// Xcode 26.2. Keep this shim for older SDKs while avoiding duplicate
// conformances in newer SDKs (adapted from AuralKit).
#if compiler(<6.3)
extension SpeechDetector: @retroactive SpeechModule, @unchecked @retroactive Sendable {}
#endif

// ---------------------------------------------------------------------------
// AppleSpeechEngine — on-device speech recognition via Apple's SpeechAnalyzer,
// SpeechTranscriber, and SpeechDetector.
//
// API adapted from AuralKit (github.com/rryam/AuralKit):
//   - SpeechDetector(detectionOptions:reportResults:) for native VAD
//   - detector.results for voice activity results
//   - analyzer.analyzeSequence(inputSequence) for the audio pipeline
//   - analyzer.finalizeAndFinish(through:) for completion
//
// Thread-safe via NSLock (not @MainActor) so it can be used from any context.
// Requires macOS 26.0+.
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

/// Voice activity state from the Apple SpeechDetector.
public enum AppleVoiceActivity: Sendable {
    case speech
    case nonSpeech
}

/// Errors specific to the Apple speech engine.
public enum AppleSpeechEngineError: Error {
    case notAvailable(String)
    case installationFailed(String)
}

/// The Apple SpeechAnalyzer-based voice engine with native VAD.
public final class AppleSpeechEngine: @unchecked Sendable {
    public let name = "apple-speech-analyzer"

    private let locale = Locale(identifier: "en_US")
    private let lock = NSLock()
    private var transcriber: SpeechTranscriber?
    private var speechDetector: SpeechDetector?
    private var analyzer: SpeechAnalyzer?
    private var inputSequence: AsyncStream<AnalyzerInput>?
    private var inputBuilder: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzerTask: Task<CMTime?, Error>?
    private var resultsTask: Task<Void, Never>?
    private var resultsContinuation: AsyncThrowingStream<AppleTranscriptionResult, Error>.Continuation?
    private var vadTask: Task<Void, Never>?
    private var vadContinuation: AsyncThrowingStream<AppleVoiceActivity, Error>.Continuation?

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

    /// Stream of voice activity results (speech / non-speech).
    public var voiceActivity: AsyncThrowingStream<AppleVoiceActivity, Error> {
        AsyncThrowingStream { continuation in
            withLock { self.vadContinuation = continuation }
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
        withLock {
            self.transcriber = transcriber
            self.speechDetector = SpeechDetector(
                detectionOptions: .init(sensitivityLevel: .medium),
                reportResults: true
            )
        }
        return Date().timeIntervalSince(started)
    }

    /// Start the analyzer. Call `analyze(_:)` to feed audio buffers.
    public func start() async throws {
        if withLock({ transcriber }) == nil {
            try await prepareAssets()
        }
        guard let transcriber = withLock({ self.transcriber }),
              let speechDetector = withLock({ self.speechDetector }) else {
            throw AppleSpeechEngineError.notAvailable("Speech modules could not be created")
        }

        // Both modules share one analyzer session.
        let modules: [any SpeechModule] = [speechDetector, transcriber]
        let analyzer = SpeechAnalyzer(modules: modules)
        withLock { self.analyzer = analyzer }

        // Create the input stream the analyzer consumes.
        let (sequence, builder) = AsyncStream<AnalyzerInput>.makeStream()
        withLock {
            self.inputSequence = sequence
            self.inputBuilder = builder
        }
        guard let sequence = withLock({ self.inputSequence }) else {
            throw AppleSpeechEngineError.notAvailable("Could not create input stream")
        }

        // Consume transcription results.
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

        // Consume voice activity results.
        let vadTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await result in speechDetector.results {
                    let activity: AppleVoiceActivity = result.speechDetected ? .speech : .nonSpeech
                    withLock { self.vadContinuation }?.yield(activity)
                }
                withLock { self.vadContinuation }?.finish()
            } catch {
                withLock { self.vadContinuation }?.finish(throwing: error)
            }
        }
        withLock { self.vadTask = vadTask }

        // Start the analyzer (blocking async call).
        let analyzerTask = Task {
            do {
                return try await analyzer.analyzeSequence(sequence)
            } catch {
                throw error
            }
        }
        withLock { self.analyzerTask = analyzerTask }
    }

    /// Feed an audio buffer to the analyzer.
    public func analyze(_ buffer: AVAudioPCMBuffer) {
        guard let builder = withLock({ self.inputBuilder }) else { return }
        builder.yield(AnalyzerInput(buffer: buffer, bufferStartTime: .zero))
    }

    /// Finish feeding input and wait for the analyzer to complete.
    public func finish() async {
        let (builder, analyzer, analyzerTask) = withLock { () -> (
            AsyncStream<AnalyzerInput>.Continuation?,
            SpeechAnalyzer?,
            Task<CMTime?, Error>?
        ) in
            let result = (self.inputBuilder, self.analyzer, self.analyzerTask)
            self.inputBuilder = nil
            self.analyzerTask = nil
            return result
        }
        builder?.finish()
        if let analyzer, let analyzerTask {
            if let endTime = try? await analyzerTask.value {
                _ = try? await analyzer.finalizeAndFinish(through: endTime)
            }
        }
        analyzerTask?.cancel()
    }

    /// Stop the analyzer immediately.
    public func stop() {
        let (builder, analyzerTask, resultsTask, vadTask, resultsCont, vadCont) = withLock { () -> (
            AsyncStream<AnalyzerInput>.Continuation?,
            Task<CMTime?, Error>?,
            Task<Void, Never>?,
            Task<Void, Never>?,
            AsyncThrowingStream<AppleTranscriptionResult, Error>.Continuation?,
            AsyncThrowingStream<AppleVoiceActivity, Error>.Continuation?
        ) in
            let result = (
                self.inputBuilder, self.analyzerTask,
                self.resultsTask, self.vadTask,
                self.resultsContinuation, self.vadContinuation
            )
            self.inputBuilder = nil
            self.analyzerTask = nil
            self.resultsTask = nil
            self.vadTask = nil
            self.resultsContinuation = nil
            self.vadContinuation = nil
            self.analyzer = nil
            self.transcriber = nil
            self.speechDetector = nil
            self.inputSequence = nil
            return result
        }
        builder?.finish()
        analyzerTask?.cancel()
        resultsTask?.cancel()
        vadTask?.cancel()
        resultsCont?.finish()
        vadCont?.finish()
    }

    deinit {
        inputBuilder?.finish()
        analyzerTask?.cancel()
        resultsTask?.cancel()
        vadTask?.cancel()
    }
}
