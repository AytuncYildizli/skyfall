import AppKit
import Foundation
import Testing
@testable import SkyfallApp

@MainActor @Suite struct YakaArrowTests {
    @Test("The arrow starts at the orb, lands on the target, and its tip follows the flight")
    func flightGeometry() {
        let flight = YakaFlight(start: CGPoint(x: 700, y: 1300), end: CGPoint(x: 300, y: 400))
        #expect(flight.point(at: 0) == CGPoint(x: 700, y: 1300))
        let end = flight.point(at: 1)
        #expect(abs(end.x - 300) < 0.001 && abs(end.y - 400) < 0.001)
        // Curved: the middle is off the straight line.
        let mid = flight.point(at: 0.5)
        #expect(hypot(mid.x - 500, mid.y - 850) > 20)
        // Flying up and to the left: the tip points up-left (y down, so angle in (pi/2, pi) or (-pi, -pi/2)).
        for t in stride(from: 0.0, through: 1.0, by: 0.1) {
            let a = flight.angle(at: t)
            let dx = cos(a), dy = sin(a)
            #expect(dx < 0, "tip points left at \(t)")
            #expect(dy < 0, "tip points up at \(t)")
        }
        // The angle matches the direction between two close samples.
        let t = 0.4
        let p0 = flight.point(at: t), p1 = flight.point(at: t + 0.01)
        let expected = atan2(p1.y - p0.y, p1.x - p0.x)
        #expect(abs(expected - flight.angle(at: t)) < 0.05)
    }

    @Test("The trail follows behind the arrow and grows then stays bounded")
    func trail() {
        let flight = YakaFlight(start: CGPoint(x: 0, y: 0), end: CGPoint(x: 400, y: 0))
        #expect(flight.trail(at: 0).isEmpty)
        let early = flight.trail(at: 0.2)
        let late = flight.trail(at: 1)
        #expect(early.count > 1 && late.count > 1)
        #expect(late.last == flight.point(at: 1))
        #expect(hypot(late.first!.x - late.last!.x, late.first!.y - late.last!.y) > 50)
    }

    @Test("A launch pulse leaves the orb and stays on screen")
    func launchPulse() {
        let canvas = CGSize(width: 2560, height: 1440)
        let orb = CGPoint(x: 1280, y: 1380)
        let flight = YakaFlight.launch(from: orb, canvas: canvas)
        #expect(flight.start == orb)
        #expect(flight.end.y < orb.y, "flies up out of the orb at the bottom")
        #expect(flight.end.x >= 0 && flight.end.x <= canvas.width)
        let edge = YakaFlight.launch(from: CGPoint(x: 2500, y: 1380), canvas: canvas)
        #expect(edge.end.x <= 2500, "near the right edge it flies left")
    }

    @Test("Flight is brief")
    func timing() {
        #expect(YakaFlight.flightSeconds >= 0.35 && YakaFlight.flightSeconds <= 0.55)
        #expect(YakaFlight.totalSeconds < 1)
    }

    @Test("Arrow & whistle effects are on by default and follow the Settings toggle")
    func settingsToggle() {
        let suite = NSTemporaryDirectory() + "yondu.yaka.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(YakaEffects.key == "skyfall.yakaEffects")
        #expect(YakaEffects.isOn(defaults))
        defaults.set(false, forKey: YakaEffects.key)
        #expect(!YakaEffects.isOn(defaults))
        defaults.set(true, forKey: YakaEffects.key)
        #expect(YakaEffects.isOn(defaults))
    }

    @Test("The whistle is a valid, audible, unclipped PCM WAV of the expected length")
    func whistleBuffer() {
        let samples = YakaSound.samples()
        let seconds = Double(samples.count) / YakaSound.sampleRate
        #expect(abs(seconds - YakaSound.duration) < 0.01)
        #expect(seconds > 0.3 && seconds < 0.6)
        #expect(samples.allSatisfy { $0.isFinite })
        let peak = samples.map { abs($0) }.max() ?? 0
        #expect(peak > 0.1, "audible")
        #expect(peak <= Float(YakaSound.volume) + 0.001, "never louder than the subtle volume")
        #expect(peak < 0.99, "no clipping")
        let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
        #expect(rms > 0.02)

        let wav = YakaSound.wavData()
        #expect(String(decoding: wav[0..<4], as: UTF8.self) == "RIFF")
        #expect(String(decoding: wav[8..<12], as: UTF8.self) == "WAVE")
        #expect(wav.count == 44 + samples.count * 2)
        #expect((try? AVAudioPlayerProbe.canPlay(wav)) == true)
    }
}

import AVFoundation
enum AVAudioPlayerProbe {
    static func canPlay(_ data: Data) throws -> Bool {
        let player = try AVAudioPlayer(data: data)
        return player.duration > 0.3
    }
}
