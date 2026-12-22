import Testing

@testable import SkyfallVoice

/// Places a segment's start like the real detector: a fixed distance before
/// the end of the chunk in which it noticed speech. Loud samples are speech.
private final class ChunkedDetector: SegmentDetector {
    static let lookBack = 1000
    private var heard = [Float]()
    private var start: Int?
    private var segments = [(start: Int, samples: [Float])]()
    private(set) var largestChunk = 0

    func accept(_ samples: [Float]) {
        largestChunk = max(largestChunk, samples.count)
        heard += samples
        let loud = samples.contains { $0 >= 1 }
        if loud, start == nil {
            start = max(0, heard.count - Self.lookBack)
        } else if !loud {
            close()
        }
    }

    private func close() {
        guard let from = start else { return }
        segments.append((from, Array(heard[from...])))
        start = nil
    }

    var hasSegment: Bool { !segments.isEmpty }
    var isSpeaking: Bool { start != nil }
    func popSegment() -> (start: Int, samples: [Float])? {
        segments.isEmpty ? nil : segments.removeFirst()
    }
    func flush() -> (start: Int, samples: [Float])? {
        close()
        return popSegment()
    }
    func reset() {
        heard = []
        start = nil
        segments = []
    }
}

/// Every sample tells its position (below 1 is silence, from 1 on speech), so
/// a test can read which audio a segment carries.
private func audio(silence: Int, speech: Int, tail: Int = 0) -> [Float] {
    (0..<silence).map { Float($0) / 1_000_000 }
        + (0..<speech).map { 1 + Float($0) }
        + [Float](repeating: 0, count: tail)
}

private func feed(_ samples: [Float], chunk: Int, to segmenter: SpeechSegmenter) -> [SpeechSegment] {
    stride(from: 0, to: samples.count, by: chunk).flatMap {
        segmenter.accept(Array(samples[$0..<min($0 + chunk, samples.count)]))
    }
}

struct SpeechSegmenterTests {
    /// The bug: with 100 ms microphone chunks the first word was cut off
    /// whenever speech began early in a chunk.
    @Test(arguments: [0, 320, 640, 960, 1280])
    func microphoneChunksKeepTheFirstWord(offset: Int) throws {
        let detector = ChunkedDetector()
        let segmenter = SpeechSegmenter(detector: detector)
        let samples = audio(silence: 16000 + offset, speech: 8000, tail: 1600)
        let segment = try #require(feed(samples, chunk: 1600, to: segmenter).first)
        #expect(segment.samples.contains(1), "the first sample of speech is missing")
        #expect(detector.largestChunk <= SpeechSegmenter.sliceSamples)
    }

    @Test func startDoesNotDependOnTheChunkSize() {
        let samples = audio(silence: 16320, speech: 8000, tail: 1600)
        let small = feed(samples, chunk: 320, to: SpeechSegmenter(detector: ChunkedDetector()))
        let large = feed(samples, chunk: 1600, to: SpeechSegmenter(detector: ChunkedDetector()))
        #expect(small.count == 1)
        #expect(small == large)
    }

    /// The lead-in is the audio right before the start, also after a silence
    /// longer than the history, and it is not counted in the range.
    @Test func leadInComesFromRightBeforeTheStart() throws {
        let segmenter = SpeechSegmenter(detector: ChunkedDetector())
        let samples = audio(silence: 160_000, speech: 8000, tail: 1600)
        let segment = try #require(feed(samples, chunk: 1600, to: segmenter).first)
        let from = segment.start - SpeechSegmenter.leadInSamples
        #expect(segment.samples == Array(samples[from..<segment.end]))
    }

    @Test func leadInNeverRepeatsThePreviousSegment() throws {
        let segmenter = SpeechSegmenter(detector: ChunkedDetector())
        let samples = audio(silence: 16000, speech: 3200, tail: 1600) + audio(silence: 0, speech: 3200, tail: 1600)
        let segments = feed(samples, chunk: 1600, to: segmenter)
        try #require(segments.count == 2)
        #expect(segments[1].end - segments[1].samples.count >= segments[0].end)
    }

    @Test func flushAndResetKeepPositionsRight() throws {
        let segmenter = SpeechSegmenter(detector: ChunkedDetector())
        let samples = audio(silence: 16000, speech: 8000)
        #expect(feed(samples, chunk: 1600, to: segmenter).isEmpty)
        #expect(segmenter.isSpeaking)
        let first = try #require(segmenter.flush())
        #expect(first.samples.contains(1))
        segmenter.reset()
        #expect(!segmenter.isSpeaking)
        _ = feed(samples, chunk: 1600, to: segmenter)
        #expect(segmenter.flush() == first)
    }
}
