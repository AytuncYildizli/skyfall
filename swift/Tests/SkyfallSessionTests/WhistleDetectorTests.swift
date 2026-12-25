import AppKit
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

@Suite struct WhistleBandTests {
    private let sampleRate: Double = 16_000

    private func sineWave(freqHz: Double, durationSec: Double, amplitude: Float = 0.25) -> [Float] {
        let count = Int(sampleRate * durationSec)
        return (0..<count).map { i in
            amplitude * sinf(Float(2.0 * Double.pi * freqHz * Double(i) / sampleRate))
        }
    }

    private func detectAll(_ audio: [Float], detector: WhistleDetector = WhistleDetector()) -> [WhistleEvent] {
        var events: [WhistleEvent] = []
        for start in stride(from: 0, to: audio.count, by: 320) {
            let end = min(start + 320, audio.count)
            if let event = detector.detect(Array(audio[start..<end])) { events.append(event) }
        }
        return events
    }

    @Test("1300 Hz is low, 1850 Hz is mid, 2600 Hz is high")
    func bandsByFrequency() {
        let cases: [(Double, WhistleBand)] = [(1300, .low), (1850, .mid), (2600, .high)]
        for (freq, band) in cases {
            let events = detectAll(sineWave(freqHz: freq, durationSec: 0.40, amplitude: 0.2))
            #expect(events.count == 1, "Expected one whistle at \(freq) Hz, got \(events)")
            #expect(events.first?.band == band, "\(freq) Hz classified as \(String(describing: events.first?.band))")
            if let peak = events.first?.peakHz {
                #expect(abs(peak - freq) <= 40, "\(freq) Hz reported peak \(peak)")
            }
        }
    }

    @Test("Band edges: 1550 Hz starts mid, 2150 Hz starts high")
    func bandEdges() {
        #expect(WhistleBand.classify(peakHz: 1000) == .low)
        #expect(WhistleBand.classify(peakHz: 1549) == .low)
        #expect(WhistleBand.classify(peakHz: 1550) == .mid)
        #expect(WhistleBand.classify(peakHz: 2149) == .mid)
        #expect(WhistleBand.classify(peakHz: 2150) == .high)
        #expect(WhistleBand.classify(peakHz: 3200) == .high)
    }

    @Test("Cooldown still applies to band events")
    func cooldownApplies() {
        let detector = WhistleDetector()
        let whistle = sineWave(freqHz: 1300, durationSec: 0.40, amplitude: 0.2)
        #expect(detectAll(whistle, detector: detector).count == 1)
        #expect(detectAll(whistle, detector: detector).count == 0)
        #expect(detectAll([Float](repeating: 0, count: Int(sampleRate * 1.3)), detector: detector).isEmpty)
        #expect(detectAll(whistle, detector: detector).count == 1)
    }

    private func freshDefaults() -> UserDefaults {
        let suite = "yondu.whistle.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("Default band actions: low stops, mid wakes, high confirms")
    func defaultActions() {
        let settings = VoiceSettings(defaults: freshDefaults())
        #expect(settings.whistleAction(for: .low) == .stop)
        #expect(settings.whistleAction(for: .mid) == .wake)
        #expect(settings.whistleAction(for: .high) == .confirm)
    }

    @Test("Band actions and custom commands persist per band")
    func actionsPersistPerBand() {
        let defaults = freshDefaults()
        var settings = VoiceSettings(defaults: defaults)
        settings.setWhistleAction(.command, for: .low)
        settings.setWhistleCommand("Safari'yi aç", for: .low)
        settings.setWhistleAction(.none, for: .high)

        let reloaded = VoiceSettings(defaults: defaults)
        #expect(reloaded.whistleAction(for: .low) == .command)
        #expect(reloaded.whistleCommand(for: .low) == "Safari'yi aç")
        #expect(reloaded.whistleAction(for: .high) == .none)
        #expect(reloaded.whistleAction(for: .mid) == .wake)
        #expect(reloaded.whistleCommand(for: .mid) == "")
        _ = settings
    }
}

@Suite struct WhistleDispatchTests {
    private func makeDriver() -> (SkyfallSession, RealSession, EventCollector) {
        _ = NSApplication.shared
        let suiteName = NSTemporaryDirectory() + "yondu.whistle.dispatch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let live = LiveSettings(defaults: defaults)
        live.policy = .showOnly
        let logDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yondu-whistle-log-\(UUID().uuidString)")
        let driver = RealSession(micEnabled: false, liveSettings: live, actionLog: ActionLog(directory: logDir))
        driver.voiceSettings = VoiceSettings(defaults: defaults)
        let session = SkyfallSession(driver: driver)
        let collector = startCollecting(session)
        return (session, driver, collector)
    }

    private func statuses(_ collector: EventCollector) -> [String] {
        collector.all.compactMap { if case let .statusText(text) = $0 { return text } else { return nil } }
    }

    @Test("Default bands dispatch: mid wakes, low stops, high reports nothing to confirm")
    func defaultDispatch() async throws {
        let (_, driver, collector) = makeDriver()
        driver.handleWhistle(WhistleEvent(peakHz: 1850))
        driver.handleWhistle(WhistleEvent(peakHz: 1300))
        driver.handleWhistle(WhistleEvent(peakHz: 2600))
        try await Task.sleep(for: .milliseconds(300))
        let seen = statuses(collector)
        #expect(seen.contains("Whistle → listening"), "\(seen)")
        #expect(seen.contains("Whistle → stopped"), "\(seen)")
        #expect(seen.contains("Whistle → nothing to confirm"), "\(seen)")
    }

    @Test("A band set to a custom command submits that command; none does nothing")
    func commandAndNoneDispatch() async throws {
        let (_, driver, collector) = makeDriver()
        driver.voiceSettings.setWhistleAction(.command, for: .high)
        driver.voiceSettings.setWhistleCommand("Safari'yi aç", for: .high)
        driver.voiceSettings.setWhistleAction(.none, for: .low)
        driver.handleWhistle(WhistleEvent(peakHz: 2600))
        driver.handleWhistle(WhistleEvent(peakHz: 1300))
        try await Task.sleep(for: .milliseconds(300))
        let seen = statuses(collector)
        #expect(seen.contains("Whistle → Safari'yi aç"), "\(seen)")
        #expect(!seen.contains("Whistle → stopped"), "\(seen)")
        let requests = collector.all.compactMap { event -> String? in
            if case let .requestStarted(_, text) = event { return text } else { return nil }
        }
        #expect(requests.contains("Safari'yi aç"), "events: \(collector.all)")
    }
}
