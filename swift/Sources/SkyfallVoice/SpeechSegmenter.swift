import Foundation

// ---------------------------------------------------------------------------
// SpeechSegmenter — the voice activity detector behind a microphone
//
// The detector places the start of a segment a fixed distance before the end
// of the chunk in which it noticed speech. A microphone tap delivers 100 ms
// at a time (whatever buffer size was asked for), so that start could land
// after the first word and the transcript lost it: "Go to Appearance" became
// "to Appearance". Two measures keep the word:
//
// - chunks are split, so the start does not depend on the tap's buffer size;
// - a segment gets a little of the audio before its start (the lead-in).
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
    /// Audio kept from before a segment's start: 200 ms at 16 kHz.
    public static let leadInSamples = 3200
    /// Audio kept while nobody speaks. The detector notices speech well
    /// within this second, so the lead-in is still there when it does.
    static let idleHistorySamples = 16000

    private let detector: any SegmentDetector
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
            detector.accept(slice)
            while detector.hasSegment, let segment = detector.popSegment() {
                closed.append(withLeadIn(segment))
            }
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
        history.removeAll()
        historyStart = 0
        previousEnd = 0
    }

    private func withLeadIn(_ segment: (start: Int, samples: [Float])) -> SpeechSegment {
        let end = segment.start + segment.samples.count
        let from = max(segment.start - Self.leadInSamples, previousEnd, historyStart)
        let to = min(segment.start, historyStart + history.count)
        let leadIn = from < to ? history[(from - historyStart)..<(to - historyStart)] : []
        previousEnd = end
        return SpeechSegment(start: segment.start, end: end, samples: leadIn + segment.samples)
    }

    private func trimHistory() {
        let extra = history.count - Self.idleHistorySamples
        guard extra > 0 else { return }
        history.removeFirst(extra)
        historyStart += extra
    }
}
