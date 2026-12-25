import Foundation
import Testing
@testable import SkyfallVoice

@Suite struct PauseDetectorTests {
    private func tone(_ ms: Int, _ level: Float) -> [Float] {
        (0..<ms * 16).map { level * sin(Float($0) * 0.3) }
    }

    private func hears(_ samples: [Float], _ detector: inout PauseDetector) -> Bool {
        detector.accept(samples)
    }

    @Test("A pause is reported once, and again after more speech")
    func oncePerPause() {
        var detector = PauseDetector()
        var heard: Bool
        heard = hears(tone(500, 0.2), &detector)
        #expect(heard == false)
        heard = hears(tone(60, 0.001), &detector)
        #expect(heard == false)
        heard = hears(tone(60, 0.001), &detector)
        #expect(heard == true)
        heard = hears(tone(200, 0.001), &detector)
        #expect(heard == false)
        heard = hears(tone(300, 0.2), &detector)
        #expect(heard == false)
        heard = hears(tone(100, 0.001), &detector)
        #expect(heard == true)
    }

    @Test("Silence before speech, and noise as loud as speech, are no pause")
    func noPause() {
        var detector = PauseDetector()
        var heard: Bool
        heard = hears(tone(1000, 0.0005), &detector)
        #expect(heard == false)
        heard = hears(tone(500, 0.2), &detector)
        #expect(heard == false)
        heard = hears(tone(500, 0.08), &detector)
        #expect(heard == false)
    }

    @Test("A pause is heard over background noise")
    func overNoise() {
        var detector = PauseDetector()
        var heard: Bool
        heard = hears(tone(500, 0.04), &detector)
        #expect(heard == false)
        heard = hears(tone(500, 0.2), &detector)
        #expect(heard == false)
        heard = hears(tone(200, 0.04), &detector)
        #expect(heard == true)
    }

    @Test("Zeros from a starting microphone are not the background")
    func startingMicrophone() {
        var detector = PauseDetector()
        var heard: Bool
        heard = hears([Float](repeating: 0, count: 3200) + tone(500, 0.04), &detector)
        #expect(heard == false)
        heard = hears(tone(500, 0.2), &detector)
        #expect(heard == false)
        heard = hears(tone(200, 0.04), &detector)
        #expect(heard == true)
    }

    @Test("A pause that ends within the same chunk is none")
    func speechResumed() {
        var detector = PauseDetector()
        var heard: Bool
        heard = hears(tone(500, 0.2) + tone(200, 0.001) + tone(100, 0.2), &detector)
        #expect(heard == false)
    }
}
