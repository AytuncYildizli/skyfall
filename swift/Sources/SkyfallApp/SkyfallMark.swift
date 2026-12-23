import SwiftUI
import SkyfallSession

// ---------------------------------------------------------------------------
// SkyfallMark — the app icon's mark (assets/app_icon_mark.svg), drawn live:
// a dark orb with a gradient rim, a cyan and a purple sound ribbon, and the
// four-point star. The ribbons are the voice meter: their amplitude follows
// the microphone (MicLevel's decibel mapping, fast attack, slow release) and
// they drift faster while the user speaks or a request is working; the star
// swells with the voice.
//
// Muted: flat ribbons, desaturated, no animation. Idle: the full-color mark,
// still. Reduce Motion keeps the level response but drops the drift.
// ---------------------------------------------------------------------------

struct SkyfallMarkView: View {
    enum Activity: Equatable {
        /// Mic live: the ribbons follow the voice.
        case listening
        /// A request is running: a steady, quicker drift.
        case working
        /// Mic off: flat and desaturated.
        case muted
        /// Brand use (collapsed orb, banner): full color, still.
        case idle
    }

    var activity: Activity
    /// Raw microphone RMS (the `inputLevel` event).
    var rms: Double = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = MarkMotion()

    private var animates: Bool {
        activity == .listening || activity == .working
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animates)) { timeline in
            let frame = motion.step(
                to: timeline.date,
                target: activity == .listening ? MicLevel.display(rms: rms) : 0,
                activity: activity,
                drift: !reduceMotion
            )
            Canvas { context, size in
                MarkRenderer.draw(frame, in: &context, size: size)
            }
        }
        .saturation(activity == .muted ? 0.12 : 1)
        .opacity(activity == .muted ? 0.75 : 1)
        .animation(.easeOut(duration: 0.25), value: activity == .muted)
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// One frame's parameters.
struct MarkFrame {
    /// Smoothed display level, 0...1.
    var level: Double
    /// Ribbon phase, radians.
    var phase: Double
    /// Ribbon amplitude as a fraction of the orb radius.
    var amplitude: Double

    static let still = MarkFrame(level: 0, phase: 0.9, amplitude: 0.2)
}

/// Level smoothing and phase accumulation across frames. A reference type
/// held in @State: updating it does not invalidate the view; the timeline
/// drives the redraws.
@MainActor
final class MarkMotion {
    private var level = 0.0
    private var phase = MarkFrame.still.phase
    private var breath = 0.0
    private var last: Date?

    func step(to date: Date, target: Double, activity: SkyfallMarkView.Activity, drift: Bool) -> MarkFrame {
        switch activity {
        case .idle:
            last = nil
            level = 0
            return .still
        case .muted:
            last = nil
            level = 0
            return MarkFrame(level: 0, phase: MarkFrame.still.phase, amplitude: 0.05)
        case .listening, .working:
            break
        }
        let dt = last.map { min(0.1, max(0, date.timeIntervalSince($0))) } ?? 0
        last = date
        // Fast attack, slow release: syllables pop, pauses settle.
        let rate = target > level ? 22.0 : 5.0
        level += (target - level) * (1 - exp(-rate * dt))
        breath += dt
        if drift {
            let speed = activity == .working ? 3.2 : 1.1 + 5.5 * level
            phase = (phase + dt * speed).truncatingRemainder(dividingBy: 2 * .pi)
        }
        let amplitude: Double
        if activity == .working {
            amplitude = 0.2 + 0.05 * sin(breath * 2.4)
        } else {
            amplitude = 0.11 + 0.36 * level
        }
        return MarkFrame(level: level, phase: phase, amplitude: amplitude)
    }
}

enum MarkRenderer {
    // The SVG's palette.
    private static let rim = Gradient(colors: [
        Color(hex: 0x24C9FF), Color(hex: 0x526CFF), Color(hex: 0xB33CFF),
    ])
    private static let cyanRibbon = Gradient(colors: [
        Color(hex: 0x16D9FF), Color(hex: 0x398DFF), Color(hex: 0x8D5CFF),
    ])
    private static let purpleRibbon = Gradient(colors: [
        Color(hex: 0x367DFF), Color(hex: 0x8B5CFF), Color(hex: 0xED5BFF),
    ])
    private static let orbFill = Gradient(stops: [
        .init(color: Color(hex: 0x174B9A), location: 0),
        .init(color: Color(hex: 0x111D65), location: 0.55),
        .init(color: Color(hex: 0x29105F), location: 1),
    ])

    static func draw(_ frame: MarkFrame, in context: inout GraphicsContext, size: CGSize) {
        let side = min(size.width, size.height)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        // Leave room for the rim and its glow inside the frame.
        let r = side * 0.44
        let orb = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        let rect = orb.boundingRect

        // Halo: grows with the voice.
        if frame.level > 0.02 {
            var halo = context
            halo.addFilter(.blur(radius: side * 0.06))
            halo.opacity = 0.25 + 0.55 * frame.level
            halo.stroke(
                orb, with: .linearGradient(rim, startPoint: rect.origin, endPoint: CGPoint(x: rect.maxX, y: rect.maxY)),
                lineWidth: side * 0.08
            )
        }

        // Orb body.
        context.fill(orb, with: .radialGradient(
            orbFill,
            center: CGPoint(x: rect.minX + rect.width * 0.35, y: rect.minY + rect.height * 0.28),
            startRadius: 0, endRadius: r * 1.56
        ))

        // Ribbons, clipped to the orb.
        var ribbons = context
        ribbons.clip(to: orb)
        let amp = r * frame.amplitude
        let cyan = ribbonPath(center: center, r: r, amp: -amp, phase: frame.phase)
        let purple = ribbonPath(center: center, r: r, amp: amp * 0.9, phase: frame.phase + 0.7)
        let across = (CGPoint(x: rect.minX, y: center.y), CGPoint(x: rect.maxX, y: center.y))
        // The icon's ribbons are filled lenses: the area between the wave
        // and a flattened copy of it, full at the peaks and pinched where
        // the wave crosses the middle. Louder speech, fuller ribbons.
        let cyanBand = bandPath(center: center, r: r, amp: -amp, phase: frame.phase)
        let purpleBand = bandPath(center: center, r: r, amp: amp * 0.9, phase: frame.phase + 0.7)
        do {
            var glow = ribbons
            glow.addFilter(.blur(radius: side * 0.045))
            glow.opacity = 0.75
            glow.fill(cyanBand, with: .linearGradient(cyanRibbon, startPoint: across.0, endPoint: across.1))
            glow.fill(purpleBand, with: .linearGradient(purpleRibbon, startPoint: across.0, endPoint: across.1))
        }
        do {
            var bands = ribbons
            bands.addFilter(.blur(radius: max(0.4, side * 0.01)))
            bands.opacity = 0.9
            bands.fill(cyanBand, with: .linearGradient(cyanRibbon, startPoint: across.0, endPoint: across.1))
            bands.fill(purpleBand, with: .linearGradient(purpleRibbon, startPoint: across.0, endPoint: across.1))
        }
        ribbons.stroke(cyan, with: .color(Color(hex: 0x8CECFF).opacity(0.92)),
                       style: StrokeStyle(lineWidth: max(0.75, r * 0.045), lineCap: .round))
        ribbons.stroke(purple, with: .color(Color(hex: 0xD7C6FF).opacity(0.75)),
                       style: StrokeStyle(lineWidth: max(0.5, r * 0.03), lineCap: .round))

        // Rim.
        context.stroke(
            orb, with: .linearGradient(rim, startPoint: rect.origin, endPoint: CGPoint(x: rect.maxX, y: rect.maxY)),
            lineWidth: max(1, side * 0.035)
        )

        // The four-point star: swells with the voice.
        let starRadius = r * 0.31 * (1 + 0.24 * frame.level)
        let star = starPath(center: center, radius: starRadius)
        do {
            var glow = context
            glow.addFilter(.blur(radius: side * 0.05))
            glow.opacity = 0.65 + 0.35 * frame.level
            glow.fill(star, with: .color(Color(hex: 0xC9D9FF)))
        }
        context.fill(star, with: .color(.white))
    }

    /// A sound ribbon across the orb: a sine whose amplitude eases toward
    /// the rim, so the wave swells in the middle like the icon's.
    private static func ribbonPath(center: CGPoint, r: CGFloat, amp: CGFloat, phase: Double) -> Path {
        var path = Path()
        path.addLines(ribbonPoints(center: center, r: r, amp: amp, phase: phase))
        return path
    }

    /// A filled ribbon: the wave out to `amp`, back along the same wave at
    /// a fifth of it, plus a minimum thickness so a quiet ribbon stays visible.
    private static func bandPath(center: CGPoint, r: CGFloat, amp: CGFloat, phase: Double) -> Path {
        let outer = ribbonPoints(center: center, r: r, amp: amp, phase: phase)
        let minimum = r * 0.035 * (amp < 0 ? -1 : 1)
        let inner = ribbonPoints(center: center, r: r, amp: amp * 0.2, phase: phase)
            .map { CGPoint(x: $0.x, y: $0.y - minimum) }
        var path = Path()
        path.addLines(outer)
        path.addLines(inner.reversed())
        path.closeSubpath()
        return path
    }

    private static func ribbonPoints(center: CGPoint, r: CGFloat, amp: CGFloat, phase: Double) -> [CGPoint] {
        let steps = 36
        return (0...steps).map { step in
            let u = Double(step) / Double(steps) * 2 - 1 // -1...1 across the orb
            let envelope = 0.45 + 0.55 * cos(u * .pi / 2)
            let y = sin(u * .pi * 1.5 + phase) * envelope
            return CGPoint(x: center.x + CGFloat(u) * r * 1.1, y: center.y + CGFloat(y) * amp)
        }
    }

    /// The icon's concave four-point star.
    private static func starPath(center c: CGPoint, radius R: CGFloat) -> Path {
        let k = R * 0.2 // how far the curves pull toward the center
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: c.y - R))
        path.addQuadCurve(to: CGPoint(x: c.x + R, y: c.y), control: CGPoint(x: c.x + k, y: c.y - k))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + R), control: CGPoint(x: c.x + k, y: c.y + k))
        path.addQuadCurve(to: CGPoint(x: c.x - R, y: c.y), control: CGPoint(x: c.x - k, y: c.y + k))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - R), control: CGPoint(x: c.x - k, y: c.y - k))
        path.closeSubpath()
        return path
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
