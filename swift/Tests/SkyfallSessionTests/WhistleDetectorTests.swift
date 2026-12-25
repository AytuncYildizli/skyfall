import Foundation
import Testing
@testable import SkyfallSession

@Suite struct WhistleDetectorTests {
    private let sampleRate: Double = 16_000

    private func sineWave(freqHz: Double, durationSec: Double, amplitude: Float = 0.25) -> [Float] {
        let count = Int(sampleRate * durationSec)
        return (0..<count).map { i in
            amplitude * sinf(Float(2.0 * Double.pi * freqHz * Double(i) / sampleRate))
        }
    }

    private func glideWave(startHz: Double, endHz: Double, durationSec: Double, amplitude: Float = 0.25) -> [Float] {
        let count = Int(sampleRate * durationSec)
        var phase = 0.0
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / Double(max(1, count - 1))
            let freq = startHz + (endHz - startHz) * t
            phase += 2.0 * Double.pi * freq / sampleRate
            out[i] = amplitude * sinf(Float(phase))
        }
        return out
    }

    /// Deterministic PRNG so tests never flake.
    private func whiteNoise(durationSec: Double, amplitude: Float = 0.25, seed: UInt64 = 0x5EED_1234) -> [Float] {
        let count = Int(sampleRate * durationSec)
        var state = seed
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let u = Float((state >> 33) & 0x7FFF_FFFF) / Float(0x7FFF_FFFF)
            out[i] = (u * 2.0 - 1.0) * amplitude
        }
        return out
    }

    @Test("Sustained 1.8 kHz and 2.4 kHz synthetic whistles trigger")
    func sustainedWhistlesTrigger() {
        for freq in [1800.0, 2100.0, 2400.0] {
            let detector = WhistleDetector()
            let audio = sineWave(freqHz: freq, durationSec: 0.40, amplitude: 0.2)
            var fired = false
            // Feed in realistic 320-sample (20 ms) chunks
            for start in stride(from: 0, to: audio.count, by: 320) {
                let end = min(start + 320, audio.count)
                if detector.process(Array(audio[start..<end])) {
                    fired = true
                }
            }
            #expect(fired, "Expected \(freq) Hz whistle to trigger")
        }
    }

    @Test("Gliding whistle (1.8 kHz -> 2.3 kHz) triggers")
    func glidingWhistleTriggers() {
        let detector = WhistleDetector()
        let audio = glideWave(startHz: 1800, endHz: 2300, durationSec: 0.40, amplitude: 0.2)
        #expect(detector.process(audio))
    }

    @Test("Cooldown prevents double-triggering and resets after 1.2s")
    func cooldownWorks() {
        let detector = WhistleDetector()
        let whistle = sineWave(freqHz: 2000, durationSec: 0.40, amplitude: 0.2)
        let silenceShort = [Float](repeating: 0, count: Int(sampleRate * 0.4))
        let silenceLong = [Float](repeating: 0, count: Int(sampleRate * 1.3))

        #expect(detector.process(whistle) == true)
        // Still inside 1.2s cooldown
        #expect(detector.process(silenceShort) == false)
        #expect(detector.process(whistle) == false)
        // After cooldown elapses, next whistle triggers again
        #expect(detector.process(silenceLong) == false)
        #expect(detector.process(whistle) == true)
    }

    @Test("Broadband white noise does not trigger")
    func broadbandNoiseDoesNotTrigger() {
        let detector = WhistleDetector()
        let noise = whiteNoise(durationSec: 1.5, amplitude: 0.3)
        #expect(detector.process(noise) == false)
    }

    @Test("Low-frequency hum (120 Hz + 240 Hz) does not trigger")
    func lowFrequencyHumDoesNotTrigger() {
        let detector = WhistleDetector()
        let count = Int(sampleRate * 1.0)
        let hum: [Float] = (0..<count).map { i in
            let t = Double(i) / sampleRate
            return 0.25 * sinf(Float(2 * Double.pi * 120 * t))
                 + 0.15 * sinf(Float(2 * Double.pi * 240 * t))
        }
        #expect(detector.process(hum) == false)
    }

    @Test("Short transient click and brief 80ms burst do not trigger")
    func shortTransientsDoNotTrigger() {
        let detector = WhistleDetector()
        // Impulse click
        var click = [Float](repeating: 0, count: Int(sampleRate * 0.5))
        click[1000] = 0.9
        click[1001] = -0.8
        #expect(detector.process(click) == false)

        // Short 80 ms 2 kHz burst surrounded by silence
        let silence = [Float](repeating: 0, count: Int(sampleRate * 0.3))
        let shortBurst = sineWave(freqHz: 2000, durationSec: 0.08, amplitude: 0.3)
        #expect(detector.process(silence + shortBurst + silence) == false)
    }

    @Test("Multi-formant speech-like signal does not trigger")
    func speechLikeSignalDoesNotTrigger() {
        let detector = WhistleDetector()
        let count = Int(sampleRate * 1.0)
        let speech: [Float] = (0..<count).map { i in
            let t = Double(i) / sampleRate
            // Fundamental 150 Hz + harmonics + formants at 500 Hz, 1500 Hz, 2500 Hz
            return 0.20 * sinf(Float(2 * Double.pi * 150 * t))
                 + 0.18 * sinf(Float(2 * Double.pi * 300 * t))
                 + 0.15 * sinf(Float(2 * Double.pi * 500 * t))
                 + 0.12 * sinf(Float(2 * Double.pi * 1500 * t))
                 + 0.10 * sinf(Float(2 * Double.pi * 2500 * t))
        }
        #expect(detector.process(speech) == false)
    }
}
