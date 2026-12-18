import Foundation

/// The project-wide angle convention: degrees around the dial centre, with 0° at
/// 12 o'clock, increasing clockwise, in the range `[0, 360)`.
public enum GaugeAngle {
    /// Wraps any finite angle in degrees into `[0, 360)`.
    public static func normalized(_ degrees: Double) -> Double {
        let remainder = degrees.truncatingRemainder(dividingBy: 360)
        let wrapped = remainder < 0 ? remainder + 360 : remainder
        // A tiny negative remainder rounds up to exactly 360 when wrapped.
        return wrapped == 360 ? 0 : wrapped
    }
}
