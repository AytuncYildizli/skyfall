import AVFoundation
import CoreMedia
import Foundation
import Speech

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
// Requires macOS 27.0+.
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
    private var resultsStream: AsyncThrowingStream<AppleTranscriptionResult, Error>?
    private var vadStream: AsyncThrowingStream<AppleVoiceActivity, Error>?
    private var inputConverter: AnalyzerInputConverter?

    private let sourceFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false
    )!

    /// Lock-guarded access. NSLock's lock/unlock are unavailable from async
    /// contexts, so every critical section goes through this helper.
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Stream of transcription results (partial and final). Created in `start()`.
    public var results: AsyncThrowingStream<AppleTranscriptionResult, Error> {
        withLock {
            if let resultsStream { return resultsStream }
            let stream = AsyncThrowingStream<AppleTranscriptionResult, Error> { continuation in
                self.resultsContinuation = continuation
            }
            resultsStream = stream
            return stream
        }
    }

    /// Stream of voice activity results (speech / non-speech). Created in `start()`.
    public var voiceActivity: AsyncThrowingStream<AppleVoiceActivity, Error> {
        withLock {
            if let vadStream { return vadStream }
            let stream = AsyncThrowingStream<AppleVoiceActivity, Error> { continuation in
                self.vadContinuation = continuation
            }
            vadStream = stream
            return stream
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
        let detector = SpeechDetector(
            detectionOptions: .init(sensitivityLevel: .medium),
            reportResults: true
        )
        withLock {
            self.transcriber = transcriber
            self.speechDetector = detector
        }
        return Date().timeIntervalSince(started)
    }

    /// Start the analyzer. Call `analyze(samples:)` to feed 16 kHz mono audio.
    public func start() async throws {
        stop()
        // Recreate result streams for this run so a previous stop cannot
        // leave a finished continuation in place.
        withLock {
            resultsStream = nil
            vadStream = nil
            resultsContinuation = nil
            vadContinuation = nil
        }
        _ = results
        _ = voiceActivity

        if withLock({ transcriber }) == nil {
            _ = try await prepareAssets()
        }
        guard let transcriber = withLock({ self.transcriber }),
              let speechDetector = withLock({ self.speechDetector }) else {
            throw AppleSpeechEngineError.notAvailable("Speech modules could not be created")
        }

        let modules: [any SpeechModule] = [speechDetector, transcriber]
        let analyzer = SpeechAnalyzer(modules: modules)
        let inputConverter = try await AnalyzerInputConverter.converter(compatibleWith: modules)
        withLock {
            self.analyzer = analyzer
            self.inputConverter = inputConverter
        }

        let (sequence, builder) = AsyncStream<AnalyzerInput>.makeStream()
        withLock {
            self.inputSequence = sequence
            self.inputBuilder = builder
        }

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

        let analyzerTask = Task {
            try await analyzer.analyzeSequence(sequence)
        }
        withLock { self.analyzerTask = analyzerTask }
    }

    /// Feed 16 kHz mono float samples to the analyzer.
    public func analyze(samples: [Float]) {
        guard !samples.isEmpty else { return }
        guard let source = makeSourceBuffer(samples) else { return }
        do {
            for input in try makeInputs(from: source) {
                withLock { self.inputBuilder }?.yield(input)
            }
        } catch {
            // Drop a chunk the converter cannot handle rather than stalling
            // the mic path.
        }
    }

    /// Feed an audio buffer to the analyzer. Prefer `analyze(samples:)`.
    public func analyze(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?.pointee else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        analyze(samples: Array(UnsafeBufferPointer(start: channel, count: count)))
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
            self.resultsStream = nil
            self.vadStream = nil
            self.analyzer = nil
            self.transcriber = nil
            self.speechDetector = nil
            self.inputSequence = nil
            self.inputConverter = nil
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

    private func makeSourceBuffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(samples.count)
        ) else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let channel = buffer.floatChannelData?.pointee {
            samples.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                channel.update(from: base, count: samples.count)
            }
        }
        return buffer
    }

    private func makeInputs(from buffer: AVAudioPCMBuffer) throws -> [AnalyzerInput] {
        guard let inputConverter = withLock({ self.inputConverter }) else { return [] }
        return try inputConverter.convert(buffer, at: nil)
    }
}
