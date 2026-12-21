import Foundation

// ---------------------------------------------------------------------------
// MicLevel — the `inputLevel` event carries the microphone's raw RMS. Speech
// sits around 0.01–0.1 and room noise far below, so a linear meter barely
// moves. `display(rms:)` maps the level through a decibel window onto 0...1
// for the animated mark: room noise reads as silence, normal speech lands
// mid-scale, loud speech near the top.
// ---------------------------------------------------------------------------

public enum MicLevel {
    /// Levels at or below this read as silence (room noise is ~-65 dB).
    public static let floorDb = -55.0
    /// Levels at or above this read as full scale.
    public static let ceilingDb = -12.0

    /// The display level (0...1) for a raw RMS value.
    public static func display(rms: Double) -> Double {
        guard rms.isFinite, rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        let t = (db - floorDb) / (ceilingDb - floorDb)
        return min(1, max(0, t))
    }
}
