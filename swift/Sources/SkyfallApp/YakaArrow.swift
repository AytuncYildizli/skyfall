import AppKit
import AVFoundation
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// Yondu's Yaka arrow: when Yondu acts on screen, a glowing red arrow flies
// from the HUD orb to the target along a curved path, leaves a fading streak
// and pulses where it lands. An app open has no point on screen, so the arrow
// zips out of the orb instead. A synthesized whistle and whoosh go with it.
// The overlay ignores mouse events and never takes focus.
// ---------------------------------------------------------------------------

enum YakaEffects {
    static let key = "skyfall.yakaEffects"

    static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

// MARK: - Geometry

struct YakaFlight: Equatable {
    /// Seconds from launch to arrival.
    static let flightSeconds = 0.45
    /// Seconds the impact pulse and the fading streak stay after arrival.
    static let fadeSeconds = 0.3
    static var totalSeconds: Double { flightSeconds + fadeSeconds }
    /// How far the launch pulse flies out of the orb, in points.
    static let launchDistance: CGFloat = 170

    var start: CGPoint
    var end: CGPoint
    /// The bend of the arc, as a share of the distance, to the left of travel.
    var bow: CGFloat = 0.18

    var control: CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = max(hypot(dx, dy), 1)
        return CGPoint(
            x: (start.x + end.x) / 2 - dy / length * length * bow,
            y: (start.y + end.y) / 2 + dx / length * length * bow
        )
    }

    /// Fast launch, soft arrival.
    static func eased(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        return 1 - pow(1 - t, 3)
    }

    func point(at t: Double) -> CGPoint { curve(CGFloat(Self.eased(t))) }

    private func curve(_ s: CGFloat) -> CGPoint {
        let u = 1 - s
        let c = control
        return CGPoint(
            x: u * u * start.x + 2 * u * s * c.x + s * s * end.x,
            y: u * u * start.y + 2 * u * s * c.y + s * s * end.y
        )
    }

    /// Direction of travel in radians, y down as on the overlay.
    func angle(at t: Double) -> Double {
        let s = CGFloat(Self.eased(t)), u = 1 - s
        let c = control
        let dx = 2 * u * (c.x - start.x) + 2 * s * (end.x - c.x)
        let dy = 2 * u * (c.y - start.y) + 2 * s * (end.y - c.y)
        return Double(atan2(dy, dx))
    }

    /// Points along the path behind the arrow, oldest first.
    func trail(at t: Double, length: Double = 0.35, samples: Int = 18) -> [CGPoint] {
        let head = Self.eased(t)
        let from = max(0, head - length)
        guard head > from else { return [] }
        return (0...samples).map { curve(CGFloat(from + (head - from) * Double($0) / Double(samples))) }
    }

    /// A short flight up and out of the orb, for actions without a point.
    static func launch(from orb: CGPoint, canvas: CGSize) -> YakaFlight {
        let up: CGFloat = orb.y - launchDistance > 0 ? -1 : 1
        let side: CGFloat = orb.x + launchDistance * 0.6 < canvas.width ? 1 : -1
        let end = CGPoint(x: orb.x + side * launchDistance * 0.6, y: orb.y + up * launchDistance)
        return YakaFlight(start: orb, end: end, bow: 0.25 * side)
    }
}

// MARK: - Overlay

struct YakaShot: Identifiable, Equatable {
    let id = UUID()
    let flight: YakaFlight
    let started: Date
    /// A launch pulse fades out in flight; a flight to a target pulses there.
    let launchOnly: Bool
}

@MainActor
final class YakaStore: ObservableObject {
    @Published var shots: [YakaShot] = []

    func fire(_ flight: YakaFlight, launchOnly: Bool) {
        let shot = YakaShot(flight: flight, started: Date(), launchOnly: launchOnly)
        shots.append(shot)
        DispatchQueue.main.asyncAfter(deadline: .now() + YakaFlight.totalSeconds + 0.05) { [weak self] in
            self?.shots.removeAll { $0.id == shot.id }
        }
    }
}

struct YakaOverlayView: View {
    @ObservedObject var store: YakaStore

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 120.0, paused: store.shots.isEmpty)) { timeline in
            Canvas { context, _ in
                for shot in store.shots {
                    YakaDrawing.draw(shot, at: timeline.date, in: &context)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum YakaDrawing {
    static let crimson = Color(red: 0.86, green: 0.05, blue: 0.12)
    static let glow = Color(red: 1.0, green: 0.16, blue: 0.2)

    static func draw(_ shot: YakaShot, in context: inout GraphicsContext, elapsed: Double) {
        draw(shot, at: shot.started.addingTimeInterval(elapsed), in: &context)
    }

    static func draw(_ shot: YakaShot, at date: Date, in context: inout GraphicsContext) {
        let elapsed = date.timeIntervalSince(shot.started)
        guard elapsed >= 0, elapsed <= YakaFlight.totalSeconds else { return }
        let flight = shot.flight
        let t = min(elapsed / YakaFlight.flightSeconds, 1)
        let after = max(0, elapsed - YakaFlight.flightSeconds) / YakaFlight.fadeSeconds

        // Streak: fades as the arrow arrives and afterwards.
        let streakFade = (1 - after) * (t < 1 ? 1 : 0.85)
        let trail = flight.trail(at: t)
        if trail.count > 1, streakFade > 0 {
            for i in 1..<trail.count {
                let share = Double(i) / Double(trail.count - 1)
                var segment = Path()
                segment.move(to: trail[i - 1])
                segment.addLine(to: trail[i])
                context.stroke(
                    segment, with: .color(glow.opacity(0.35 * share * streakFade)),
                    style: StrokeStyle(lineWidth: 9 * share + 1, lineCap: .round)
                )
                context.stroke(
                    segment, with: .color(crimson.opacity(0.9 * share * streakFade)),
                    style: StrokeStyle(lineWidth: 3.2 * share + 0.4, lineCap: .round)
                )
            }
        }

        if t < 1 || shot.launchOnly {
            let fadeOut = shot.launchOnly && t >= 0.6 ? max(0, 1 - (t - 0.6) / 0.4) * (after > 0 ? 0 : 1) : 1
            if fadeOut > 0 {
                var arrow = context
                arrow.opacity = fadeOut
                arrow.translateBy(x: flight.point(at: t).x, y: flight.point(at: t).y)
                arrow.rotate(by: .radians(flight.angle(at: t)))
                drawArrow(in: &arrow)
            }
        }

        // Impact pulse at the target.
        if t >= 1, !shot.launchOnly, after < 1 {
            let radius = 8 + 26 * after
            let rect = CGRect(
                x: flight.end.x - radius, y: flight.end.y - radius, width: radius * 2, height: radius * 2
            )
            context.stroke(
                Path(ellipseIn: rect), with: .color(glow.opacity(0.9 * (1 - after))),
                style: StrokeStyle(lineWidth: 3 * (1 - after) + 0.5)
            )
            let core = 7 * (1 - after)
            context.fill(
                Path(ellipseIn: CGRect(x: flight.end.x - core, y: flight.end.y - core, width: core * 2, height: core * 2)),
                with: .color(glow.opacity(0.8 * (1 - after)))
            )
        }
    }

    /// A slim metallic dart, tip at the origin, body trailing to the left.
    static func drawArrow(in context: inout GraphicsContext) {
        var glowLayer = context
        glowLayer.addFilter(.shadow(color: glow.opacity(0.95), radius: 9))
        glowLayer.addFilter(.shadow(color: crimson.opacity(0.8), radius: 3))

        var body = Path()
        body.move(to: CGPoint(x: 0, y: 0))
        body.addLine(to: CGPoint(x: -20, y: -5.5))
        body.addLine(to: CGPoint(x: -15, y: 0))
        body.addLine(to: CGPoint(x: -20, y: 5.5))
        body.closeSubpath()

        var fins = Path()
        fins.move(to: CGPoint(x: -22, y: 0))
        fins.addLine(to: CGPoint(x: -34, y: -9))
        fins.addLine(to: CGPoint(x: -30, y: 0))
        fins.addLine(to: CGPoint(x: -34, y: 9))
        fins.closeSubpath()

        glowLayer.fill(fins, with: .color(crimson))
        glowLayer.fill(
            body,
            with: .linearGradient(
                Gradient(colors: [Color(white: 0.95), Color(white: 0.55), Color(white: 0.85)]),
                startPoint: CGPoint(x: -18, y: -6), endPoint: CGPoint(x: -18, y: 6)
            )
        )
        var core = Path()
        core.move(to: CGPoint(x: -2, y: 0))
        core.addLine(to: CGPoint(x: -15, y: 0))
        glowLayer.stroke(core, with: .color(glow), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        glowLayer.stroke(body, with: .color(crimson.opacity(0.9)), lineWidth: 0.8)
    }
}

// MARK: - Sound

/// The whistle and whoosh, synthesized: no audio assets.
enum YakaSound {
    static let sampleRate = 44100.0
    static let duration = 0.46
    static let volume = 0.35

    static func samples() -> [Float] {
        let count = Int(sampleRate * duration)
        var out = [Float](repeating: 0, count: count)
        var phase = 0.0
        var noiseState: UInt32 = 0x9E3779B9
        var lowpass = 0.0
        var bandLow = 0.0
        for i in 0..<count {
            let time = Double(i) / sampleRate
            let p = time / duration

            // Melodic whistle: rises, dips and rises again, with a light vibrato.
            let base = 1500 + 1100 * sin(.pi * min(p * 1.15, 1)) - 350 * p
            let vibrato = 1 + 0.018 * sin(2 * .pi * 11 * time)
            phase += 2 * .pi * base * vibrato / sampleRate
            let whistleEnv = min(1, time / 0.03) * pow(max(0, 1 - p), 1.4)
            let whistle = (sin(phase) + 0.22 * sin(2 * phase)) * whistleEnv * 0.55

            // Aerodynamic whoosh: noise through a moving band, loudest mid-flight.
            noiseState = noiseState &* 1_664_525 &+ 1_013_904_223
            let white = Double(noiseState >> 8) / Double(1 << 24) * 2 - 1
            let cutoff = 0.04 + 0.25 * sin(.pi * p)
            lowpass += cutoff * (white - lowpass)
            bandLow += 0.02 * (lowpass - bandLow)
            let whooshEnv = sin(.pi * p) * sin(.pi * p)
            let whoosh = (lowpass - bandLow) * whooshEnv * 0.9

            out[i] = Float((whistle + whoosh) * volume)
        }
        // Short fade at the very end to avoid a click.
        let tail = Int(sampleRate * 0.02)
        for k in 0..<tail {
            out[count - tail + k] *= Float(1 - Double(k) / Double(tail))
        }
        return out
    }

    /// 16-bit mono PCM WAV.
    static func wavData() -> Data {
        let pcm = samples()
        var data = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(pcm.count * 2)
        data.append(Data("RIFF".utf8)); u32(36 + bytes); data.append(Data("WAVE".utf8))
        data.append(Data("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate) * 2); u16(2); u16(16)
        data.append(Data("data".utf8)); u32(bytes)
        for s in pcm {
            let clamped = max(-1, min(1, s.isFinite ? s : 0))
            u16(UInt16(bitPattern: Int16(clamped * 32767)))
        }
        return data
    }
}

@MainActor
final class YakaSoundPlayer {
    private var player: AVAudioPlayer?

    init() {
        player = try? AVAudioPlayer(data: YakaSound.wavData())
        player?.prepareToPlay()
    }

    func play() {
        guard let player else { return }
        player.currentTime = 0
        player.play()
    }
}
