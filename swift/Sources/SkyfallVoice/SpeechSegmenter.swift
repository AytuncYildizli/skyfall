import Foundation

// ---------------------------------------------------------------------------
// SpeechSegmenter — the voice activity detector behind a microphone
//
// The detector places the start of a segment a fixed distance before the end
// of the chunk in which it noticed speech. A microphone tap delivers 100 ms
// at a time (whatever buffer size was asked for), so that start could land
// after the first word and the transcript lost it: "Go to Appearance" became
// "to Appearance". And the detector carries a memory that dulls it: after a few
// seconds of quiet, or a finished sentence, it notices the next one late or not
// at all. Three measures keep the word:
//
// - chunks are split, so the start does not depend on the tap's buffer size;
// - a segment gets a little of the audio before its start (the lead-in);
// - while nobody speaks, the detector is started afresh again and again.
// ---------------------------------------------------------------------------

/// What the segmenter needs from a detector; `SherpaVad` in the app.
public protocol SegmentDetector: AnyObject {
    func accept(_ samples: [Float])
    var hasSegment: Bool { get }
    var isSpeaking: Bool { get }
    /// The next closed segment; `start` counts samples since the last reset.
    func popSegment() -> (start: Int, samples: [Float])?
    func flush() -> (start: Int, samples: [Float])?
    func reset()
}

extension SherpaVad: SegmentDetector {}

public struct SpeechSegment: Equatable, Sendable {
    /// Where the detector heard speech start and end, in samples since the
    /// last reset. The lead-in is not part of this range.
    public var start: Int
    public var end: Int
    /// The audio to transcribe, lead-in included.
    public var samples: [Float]
}

/// Not thread-safe: one owner at a time, like the detector it wraps.
public final class SpeechSegmenter {
    /// The most the detector is given at once: 20 ms at 16 kHz.
    public static let sliceSamples = 320
    /// Audio kept from before a segment's start: 500 ms at 16 kHz. Cropped
    /// closer, the recognizer mishears the first words.
    public static let leadInSamples = 8000
    /// Audio kept while nobody speaks. The detector notices speech well
    /// within this second, so the lead-in is still there when it does.
    static let idleHistorySamples = 16000

    /// How long the detector may run on without speech: 1 s at 16 kHz.
    static let renewSamples = 16000
    /// Audio a fresh detector is given again, in case a word had just begun.
    static let renewReplaySamples = 4800

    private let detector: any SegmentDetector
    /// Samples accepted since `reset`, and where the detector's count began.
    private var position = 0
    private var detectorStart = 0
    private var sinceRenewal = 0
    /// Recent audio; `historyStart` is the position of its first sample.
    private var history = [Float]()
    private var historyStart = 0
    /// Where the previous segment ended: a lead-in never repeats its words.
    private var previousEnd = 0

    public init(detector: any SegmentDetector) {
        self.detector = detector
    }

    public var isSpeaking: Bool { detector.isSpeaking }

    /// Feed audio of any length; returns the segments it closed.
    public func accept(_ samples: [Float]) -> [SpeechSegment] {
        var closed = [SpeechSegment]()
        var offset = 0
        while offset < samples.count {
            let slice = Array(samples[offset..<min(offset + Self.sliceSamples, samples.count)])
            offset += slice.count
            history.append(contentsOf: slice)
            position += slice.count
            sinceRenewal += slice.count
            detector.accept(slice)
            var ended = false
            while detector.hasSegment, let segment = detector.popSegment() {
                closed.append(withLeadIn(segment))
                ended = true
            }
            if !detector.isSpeaking, ended || sinceRenewal >= Self.renewSamples { renewDetector() }
        }
        if !detector.isSpeaking { trimHistory() }
        return closed
    }

    /// Close the speech in progress, if any.
    public func flush() -> SpeechSegment? {
        detector.flush().map(withLeadIn)
    }

    public func reset() {
        detector.reset()
        position = 0
        detectorStart = 0
        sinceRenewal = 0
        history.removeAll()
        historyStart = 0
        previousEnd = 0
    }

    private func renewDetector() {
        detector.reset()
        sinceRenewal = 0
        // Never the end of the finished sentence: it would be heard twice.
        detectorStart = max(position - Self.renewReplaySamples, previousEnd, historyStart)
        var offset = detectorStart - historyStart
        while offset < history.count {
            let next = min(offset + Self.sliceSamples, history.count)
            detector.accept(Array(history[offset..<next]))
            offset = next
        }
    }

    private func withLeadIn(_ segment: (start: Int, samples: [Float])) -> SpeechSegment {
        let start = detectorStart + segment.start
        let end = start + segment.samples.count
        let from = max(start - Self.leadInSamples, previousEnd, historyStart)
        let to = min(start, historyStart + history.count)
        let leadIn = from < to ? history[(from - historyStart)..<(to - historyStart)] : []
        previousEnd = end
        return SpeechSegment(start: start, end: end, samples: leadIn + segment.samples)
    }

    private func trimHistory() {
        let extra = history.count - Self.idleHistorySamples
        guard extra > 0 else { return }
        history.removeFirst(extra)
        historyStart += extra
    }
}
