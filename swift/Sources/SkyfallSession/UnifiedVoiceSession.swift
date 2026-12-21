import AVFoundation
import Foundation
import SkyfallVoice

// ---------------------------------------------------------------------------
// UnifiedVoiceSession — @MainActor voice session that abstracts both
// Parakeet (Sherpa) and Apple (SpeechAnalyzer) engines.
//
// Architecture adapted from AuralKit (github.com/rryam/AuralKit):
//   - @MainActor for simplified concurrency (no locks needed)
//   - AsyncStream-based results
//   - SpeechDetector for native VAD on the Apple path
//
// Provides the Sherpa VAD + recognizer interface that RealSession expects,
// simulating it on the Apple path using SpeechDetector results.
// ---------------------------------------------------------------------------

/// A speech segment produced by the voice engine.
public struct VoiceSegment: Sendable {
    public let start: Int
    public let samples: [Float]
    public var text: String?

    public init(start: Int, samples: [Float], text: String? = nil) {
        self.start = start
        self.samples = samples
        self.text = text
    }
}

/// A transcription result (partial or final).
public struct VoiceTranscript: Sendable {
    public let text: String
    public let isFinal: Bool

    public init(text: String, isFinal: Bool) {
        self.text = text
        self.isFinal = isFinal
    }
}

/// Voice activity state.
public enum VoiceActivity: Sendable {
    case speech
    case nonSpeech
}

/// Errors from the unified voice session.
public enum UnifiedVoiceSessionError: Error {
    case parakeetUnavailable(String)
    case appleUnavailable(String)
    case notStarted
}

/// @MainActor voice session abstracting both Parakeet and Apple engines.
@MainActor
public final class UnifiedVoiceSession {
    public let kind: VoiceEngineKind

    // Parakeet state (Sherpa)
    private var parakeetEngine: VoiceEngine?

    // Apple state (SpeechAnalyzer)
    private var appleEngine: AppleSpeechEngine?

    // Segment simulation state (Apple path)
    private var pendingSamples: [Float] = []
    private var nextSegmentStart = 0
    private var queuedSegments: [VoiceSegment] = []
    private var lastFinalTranscript = ""
    private var lastPartialTranscript = ""
    private var speaking = false
    private var speechStartSample = 0

    // Result streams
    private var transcriptContinuation: AsyncThrowingStream<VoiceTranscript, Error>.Continuation?
    private var activityContinuation: AsyncThrowingStream<VoiceActivity, Error>.Continuation?
    private var consumersTask: Task<Void, Never>?

    /// Stream of transcription results.
    public var transcripts: AsyncThrowingStream<VoiceTranscript, Error> {
        AsyncThrowingStream { continuation in
            self.transcriptContinuation = continuation
        }
    }

    /// Stream of voice activity results.
    public var activities: AsyncThrowingStream<VoiceActivity, Error> {
        AsyncThrowingStream { continuation in
            self.activityContinuation = continuation
        }
    }

    public init(kind: VoiceEngineKind) {
        self.kind = kind
    }

    /// Start the session. For Parakeet, loads the Sherpa models.
    /// For Apple, installs speech assets if needed.
    public func start(modelsRoot: URL? = nil, silenceMs: Double = 300) async throws {
        switch kind {
        case .parakeet:
            guard let modelsRoot else {
                throw UnifiedVoiceSessionError.parakeetUnavailable("modelsRoot required for Parakeet")
            }
            do {
                parakeetEngine = try VoiceEngine(modelsRoot: modelsRoot, silenceMs: silenceMs)
            } catch {
                throw UnifiedVoiceSessionError.parakeetUnavailable("\(error)")
            }

        case .appleSpeechAnalyzer:
            appleEngine = AppleSpeechEngine()
            try await appleEngine?.start()
            startAppleConsumers()
        }
    }

    // MARK: - Parakeet path

    /// Feed raw audio samples to the engine.
    public func acceptAudio(_ samples: [Float]) {
        switch kind {
        case .parakeet:
            parakeetEngine?.vad.accept(samples)
        case .appleSpeechAnalyzer:
            acceptAppleAudio(samples)
        }
    }

    /// True when a completed speech segment is queued.
    public var hasSegment: Bool {
        switch kind {
        case .parakeet:
            return parakeetEngine?.vad.hasSegment ?? false
        case .appleSpeechAnalyzer:
            return !queuedSegments.isEmpty
        }
    }

    /// True while inside a speech segment.
    public var isSpeaking: Bool {
        switch kind {
        case .parakeet:
            return parakeetEngine?.vad.isSpeaking ?? false
        case .appleSpeechAnalyzer:
            return speaking
        }
    }

    /// Pop the next completed segment.
    public func popSegment() -> VoiceSegment? {
        switch kind {
        case .parakeet:
            guard let engine = parakeetEngine,
                  let (start, samples) = engine.vad.popSegment() else { return nil }
            return VoiceSegment(start: start, samples: samples)
        case .appleSpeechAnalyzer:
            guard !queuedSegments.isEmpty else { return nil }
            return queuedSegments.removeFirst()
        }
    }

    /// Flush buffered audio and return any remaining segment.
    public func flush() -> VoiceSegment? {
        switch kind {
        case .parakeet:
            guard let engine = parakeetEngine,
                  let (start, samples) = engine.vad.flush() else { return nil }
            return VoiceSegment(start: start, samples: samples)
        case .appleSpeechAnalyzer:
            if !pendingSamples.isEmpty {
                queueAppleSegment()
            }
            guard !queuedSegments.isEmpty else { return nil }
            return queuedSegments.removeFirst()
        }
    }

    /// Reset the engine state.
    public func reset() {
        switch kind {
        case .parakeet:
            parakeetEngine?.vad.reset()
        case .appleSpeechAnalyzer:
            pendingSamples = []
            nextSegmentStart = 0
            queuedSegments = []
            lastFinalTranscript = ""
            lastPartialTranscript = ""
            speaking = false
            speechStartSample = 0
            appleEngine?.stop()
        }
    }

    /// Transcribe the given audio samples.
    public func transcribe(_ samples: [Float]) throws -> String {
        switch kind {
        case .parakeet:
            guard let engine = parakeetEngine else {
                throw UnifiedVoiceSessionError.parakeetUnavailable("Engine not started")
            }
            return try engine.recognizer.transcribe(samples)
        case .appleSpeechAnalyzer:
            // Apple transcribes asynchronously; return the latest transcript.
            if !lastPartialTranscript.isEmpty { return lastPartialTranscript }
            return lastFinalTranscript
        }
    }

    /// Stop the session and release resources.
    public func stop() {
        consumersTask?.cancel()
        consumersTask = nil
        parakeetEngine = nil
        appleEngine?.stop()
        appleEngine = nil
        transcriptContinuation?.finish()
        transcriptContinuation = nil
        activityContinuation?.finish()
        activityContinuation = nil
    }

    deinit {
        consumersTask?.cancel()
    }

    // MARK: - Apple path internals

    private func acceptAppleAudio(_ samples: [Float]) {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let channel = buffer.floatChannelData?.pointee {
            for (i, sample) in samples.enumerated() {
                channel[i] = sample
            }
        }
        appleEngine?.analyze(buffer)
        pendingSamples.append(contentsOf: samples)
    }

    private func startAppleConsumers() {
        consumersTask = Task { [weak self] in
            guard let self, let engine = self.appleEngine else { return }
            // Consume both VAD and transcription results concurrently.
            async let vadDone: Void = consumeAppleVAD(engine: engine)
            async let transcriptDone: Void = consumeAppleTranscripts(engine: engine)
            _ = await (vadDone, transcriptDone)
        }
    }

    private func consumeAppleVAD(engine: AppleSpeechEngine) async {
        do {
            for try await activity in engine.voiceActivity {
                switch activity {
                case .speech:
                    if !speaking {
                        speaking = true
                        speechStartSample = nextSegmentStart + pendingSamples.count
                    }
                    activityContinuation?.yield(.speech)
                case .nonSpeech:
                    if speaking {
                        speaking = false
                        queueAppleSegment()
                    }
                    activityContinuation?.yield(.nonSpeech)
                }
            }
        } catch {
            // VAD stream ended.
        }
    }

    private func consumeAppleTranscripts(engine: AppleSpeechEngine) async {
        do {
            for try await result in engine.results {
                if result.isFinal {
                    lastFinalTranscript = result.text
                    // Attach final text to the most recent segment.
                    if let last = queuedSegments.last, last.text == nil {
                        queuedSegments[queuedSegments.count - 1].text = result.text
                    }
                } else {
                    lastPartialTranscript = result.text
                }
                transcriptContinuation?.yield(
                    VoiceTranscript(text: result.text, isFinal: result.isFinal)
                )
            }
        } catch {
            // Transcript stream ended.
        }
    }

    private func queueAppleSegment() {
        guard !pendingSamples.isEmpty else { return }
        let segment = VoiceSegment(
            start: speechStartSample,
            samples: pendingSamples,
            text: lastFinalTranscript.isEmpty ? nil : lastFinalTranscript
        )
        queuedSegments.append(segment)
        nextSegmentStart += pendingSamples.count
        pendingSamples = []
        lastFinalTranscript = ""
    }
}
