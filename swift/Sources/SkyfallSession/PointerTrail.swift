import CoreGraphics
import Foundation

// ---------------------------------------------------------------------------
// PointerTrail — where the mouse was while the person spoke
//
// "Click this" is understood a moment after it was said, and by then the hand
// has often moved on. What counts is where the mouse was at the last word.
// ---------------------------------------------------------------------------

struct PointerTrail {
    private var points: [(atMs: Double, point: CGPoint)] = []
    private static let keptMs: Double = 4000

    mutating func note(_ point: CGPoint, atMs: Double) {
        // Only changes: a resting mouse adds nothing.
        if points.last?.point != point { points.append((atMs, point)) }
        // The last one before the kept span still says where the mouse was.
        while points.count > 1, points[1].atMs < atMs - Self.keptMs { points.removeFirst() }
    }

    func point(atMs: Double) -> CGPoint? {
        (points.last { $0.atMs <= atMs } ?? points.first)?.point
    }
}

/// Which requests may mean the control under the mouse.
public struct PointingSettings: Equatable, Sendable {
    /// "Click this" clicks what is under the mouse.
    public var clicks = true
    /// "What does this do?" is about what is under the mouse.
    public var answers = true

    private static let clicksKey = "skyfall.pointerClicks"
    private static let answersKey = "skyfall.pointerAnswers"

    public init(clicks: Bool = true, answers: Bool = true) {
        self.clicks = clicks
        self.answers = answers
    }

    public static func load(from defaults: UserDefaults = .standard) -> PointingSettings {
        PointingSettings(
            clicks: defaults.object(forKey: clicksKey) as? Bool ?? true,
            answers: defaults.object(forKey: answersKey) as? Bool ?? true
        )
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(clicks, forKey: Self.clicksKey)
        defaults.set(answers, forKey: Self.answersKey)
    }
}
