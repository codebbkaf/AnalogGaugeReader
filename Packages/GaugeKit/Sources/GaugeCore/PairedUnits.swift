import Foundation

/// Finds out which unit belongs to which scale of a dial that has two.
///
/// Both scales are read by the same needle, so degrees per unit have the same ratio as the units
/// themselves: on a dial with psi and kgf/cm², one kgf/cm² takes 14.22 times as many degrees.
enum PairedUnits {
    /// Size of one unit in kPa.
    private static let pressures: [(unit: String, size: Double)] = [
        ("bar", 100), ("MPa", 1000), ("kPa", 1), ("psi", 6.894757), ("kgf/cm²", 98.0665),
    ]
    /// bar and kgf/cm² differ by only 2%, so a larger error would make the choice arbitrary
    /// even between units that were both printed.
    private static let tolerance = 0.05

    /// The unit of `scale`, or `nil` if the two scales do not fit any pair of which at least
    /// one unit is printed on the dial.
    static func unit(
        of scale: CircularScale, besides other: CircularScale, printed: Set<String>
    ) -> String? {
        // Pressure is zero at the same place in every unit.
        guard abs((scale.zero - other.zero).remainder(dividingBy: 360)) < 12,
              scale.slope * other.slope > 0 else { return nil }
        let ratio = scale.slope / other.slope
        var best: (unit: String, isPrinted: Int, error: Double)?
        for a in pressures {
            for b in pressures where a.unit != b.unit {
                let error = abs(log(ratio / (a.size / b.size)))
                let count = [a.unit, b.unit].filter(printed.contains).count
                guard error < tolerance, count > 0 else { continue }
                if let current = best,
                   (current.isPrinted, -current.error) >= (count, -error) { continue }
                best = (a.unit, count, error)
            }
        }
        return best?.unit
    }
}
