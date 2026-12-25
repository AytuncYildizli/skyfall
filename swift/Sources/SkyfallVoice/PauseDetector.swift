import Foundation

// ---------------------------------------------------------------------------
// PauseDetector — the moment the speaker falls silent
//
// The voice activity detector closes a sentence only after 300 ms of silence.
// The sentence is over at the start of that silence, and a transcript made
// then is nearly always the final one: the level shows it 200 ms earlier.
// Quiet means back at the level of the background. When that is nearly as loud
// as the voice nothing is reported, and the detector decides alone, as before.
// ---------------------------------------------------------------------------

public struct PauseDetector {
    /// 20 ms at 16 kHz.
    private static let slice = 320
    /// This much quiet is a pause; the gaps inside words are shorter.
    private static let quietSlices = 5
    /// Quiet, compared with the loudest part of the sentence.
    private static let quietShare: Float = 0.12
    /// How far the background's level varies, and how much louder than it the
    /// voice must have been.
    private static let backgroundRange: Float = 1.5
    private static let voiceOverBackground: Float = 4
    /// Below this nothing was said yet.
    private static let audible: Float = 0.003

    private var rest = [Float]()
    private var loudest: Float = 0
    /// Follows the quietest sound quickly and rises slowly, so that words
    /// hardly move it.
    private var background: Float = .infinity
    private var quiet = 0
    private var reported = false

    public init() {}

    /// Feed all audio, so that the background is known; true once for each pause.
    public mutating func accept(_ samples: some Collection<Float>) -> Bool {
        rest.append(contentsOf: samples)
        var paused = false
        var offset = 0
        while offset + Self.slice <= rest.count {
            var sum: Float = 0
            for sample in rest[offset..<offset + Self.slice] { sum += sample * sample }
            offset += Self.slice
            let level = (sum / Float(Self.slice)).squareRoot()
            loudest = max(loudest, level)
            // No room is perfectly silent: zeros come from a microphone that
            // is still starting, and nothing rises from a background of 0.
            if background == .infinity {
                if level > 0 { background = level }
            } else if level > 0 {
                // Down within 60 ms, up over seconds.
                background = level < background ? background + (level - background) * 0.3 : background * 1.003
            }
            let isQuiet = level < loudest * Self.quietShare || (
                level < background * Self.backgroundRange
                    && loudest > background * Self.voiceOverBackground
            )
            guard loudest > Self.audible, isQuiet else {
                quiet = 0
                reported = false
                paused = false
                continue
            }
            quiet += 1
            if quiet >= Self.quietSlices, !reported {
                reported = true
                paused = true
            }
        }
        rest.removeFirst(offset)
        return paused
    }

    /// The next sentence may be quieter. The background stays.
    public mutating func sentenceEnded() {
        loudest = 0
        quiet = 0
        reported = false
    }
}
