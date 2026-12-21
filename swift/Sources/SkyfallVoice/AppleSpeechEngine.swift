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
///
/// Uses `@MainActor` for simplified concurrency, following AuralKit's pattern.
@MainActor
public final class AppleSpeechEngine {
    public let name = "apple-speech-analyzer"

    private let locale = Locale(identifier: "en_US")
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

    /// Stream of transcription results (partial and final).
    public var results: AsyncThrowingStream<AppleTranscriptionResult, Error> {
        AsyncThrowingStream { continuation in
            self.resultsContinuation = continuation
        }
    }

    /// Stream of voice activity results (speech / non-speech).
    public var voiceActivity: AsyncThrowingStream<AppleVoiceActivity, Error> {
        AsyncThrowingStream { continuation in
            self.vadContinuation = continuation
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
        self.transcriber = transcriber
        self.speechDetector = SpeechDetector(
            detectionOptions: .init(sensitivityLevel: .medium),
            reportResults: true
        )
        return Date().timeIntervalSince(started)
    }

    /// Start the analyzer. Call `analyze(_:)` to feed audio buffers.
    public func start() async throws {
        if transcriber == nil {
            try await prepareAssets()
        }
        guard let transcriber, let speechDetector else {
            throw AppleSpeechEngineError.notAvailable("Speech modules could not be created")
        }

        // Both modules share one analyzer session.
        let modules: [any SpeechModule] = [speechDetector, transcriber]
        analyzer = SpeechAnalyzer(modules: modules)

        // Create the input stream the analyzer consumes.
        (inputSequence, inputBuilder) = AsyncStream<AnalyzerInput>.makeStream()
        guard let inputSequence else {
            throw AppleSpeechEngineError.notAvailable("Could not create input stream")
        }

        // Consume transcription results.
        resultsTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    self.resultsContinuation?.yield(
                        AppleTranscriptionResult(text: text, isFinal: result.isFinal)
                    )
                }
                self.resultsContinuation?.finish()
            } catch {
                self.resultsContinuation?.finish(throwing: error)
            }
        }

        // Consume voice activity results.
        vadTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await result in speechDetector.results {
                    let activity: AppleVoiceActivity = result.speechDetected ? .speech : .nonSpeech
                    self.vadContinuation?.yield(activity)
                }
                self.vadContinuation?.finish()
            } catch {
                self.vadContinuation?.finish(throwing: error)
            }
        }

        // Start the analyzer (blocking async call, adapted from AuralKit).
        analyzerTask = Task {
            do {
                return try await analyzer?.analyzeSequence(inputSequence)
            } catch {
                throw error
            }
        }
    }

    /// Feed an audio buffer to the analyzer.
    public func analyze(_ buffer: AVAudioPCMBuffer) {
        inputBuilder?.yield(AnalyzerInput(buffer: buffer, bufferStartTime: .zero))
    }

    /// Finish feeding input and wait for the analyzer to complete.
    public func finish() async {
        inputBuilder?.finish()
        if let analyzer, let analyzerTask {
            if let endTime = try? await analyzerTask.value {
                _ = try? await analyzer.finalizeAndFinish(through: endTime)
            }
        }
        analyzerTask?.cancel()
        analyzerTask = nil
    }

    /// Stop the analyzer immediately.
    public func stop() {
        inputBuilder?.finish()
        analyzerTask?.cancel()
        analyzerTask = nil
        resultsTask?.cancel()
        resultsTask = nil
        vadTask?.cancel()
        vadTask = nil
        resultsContinuation?.finish()
        resultsContinuation = nil
        vadContinuation?.finish()
        vadContinuation = nil
        analyzer = nil
        transcriber = nil
        speechDetector = nil
        inputSequence = nil
        inputBuilder = nil
    }

    deinit {
        inputBuilder?.finish()
        analyzerTask?.cancel()
        resultsTask?.cancel()
        vadTask?.cancel()
    }
}
