import Foundation

/// A scale whose positions a needle model marked: the pivot and the points at 0, 25, 50, 75 and
/// 100% of the scale. Printed numbers only have to give its values, so two are enough, where
/// `CircularScale` needs four to find the circle as well.
struct ScalePointScale: Sendable {
    /// Value at 0% and at 100%.
    var minimum: Double
    var maximum: Double
    /// The printed numbers that agree, and the ends where they are round numbers that were not
    /// read, lowest first, in pixels.
    var labels: [PrintedNumber]
    /// Mean distance of the points from the pivot, in pixels.
    var radius: Double

    static let fractions = [0, 0.25, 0.5, 0.75, 1.0]
    /// Numbers nearer the pivot or further out than this, in `radius`, are other text.
    private static let numberDistances = 0.35...1.2
    /// Largest distance of a number from its place, as a fraction of the scale's range, when
    /// pairs are tried and after the fit through all that agree.
    private static let searchTolerance = 0.08
    private static let tolerance = 0.04

    /// - Parameters:
    ///   - pivot: In pixels.
    ///   - points: In pixels, lowest value first, as `NeedleDetection.scalePoints`.
    ///   - numbers: Every number that was read, right or wrong.
    /// - Returns: `nil` if the points do not go clockwise round the pivot, or fewer than two
    ///   numbers agree on the values.
    init?(pivot: (x: Double, y: Double), points: [(x: Double, y: Double)], numbers: [PrintedNumber]) {
        guard points.count == Self.fractions.count else { return nil }
        func angle(_ x: Double, _ y: Double) -> Double {
            GaugeAngle.normalized(atan2(x - pivot.x, pivot.y - y) * 180 / .pi)
        }
        let angles = points.map { angle($0.x, $0.y) }
        // Degrees from the minimum to each point, clockwise.
        var sweeps = [0.0]
        for (a, b) in zip(angles, angles.dropFirst()) {
            let step = GaugeAngle.normalized(b - a)
            guard step > 5, step < 150 else { return nil }
            sweeps.append(sweeps[sweeps.count - 1] + step)
        }
        let sweep = sweeps[sweeps.count - 1]
        guard sweep <= ReadingThresholds.maximumSweep else { return nil }
        let radius = points.map { hypot($0.x - pivot.x, $0.y - pivot.y) }.reduce(0, +)
            / Double(points.count)
        guard radius > 0 else { return nil }

        /// Fraction of the scale at an angle, extended beyond the ends along the outer pieces.
        func fraction(at degrees: Double) -> Double {
            let offset = GaugeAngle.normalized(degrees - angles[0])
            if offset > sweep {
                // In the gap: beyond whichever end is nearer.
                let above: Double = offset - sweep
                let below: Double = 360 - offset
                let lastPiece: Double = sweep - sweeps[3]
                let firstPiece: Double = sweeps[1]
                if above < below { return 1 + 0.25 * above / lastPiece }
                return -0.25 * below / firstPiece
            }
            let piece = min(3, sweeps.lastIndex { $0 <= offset } ?? 0)
            let within = (offset - sweeps[piece]) / (sweeps[piece + 1] - sweeps[piece])
            return Self.fractions[piece] + within * 0.25
        }

        let candidates = numbers.compactMap {
            number -> (value: Double, fraction: Double, number: PrintedNumber)? in
            let distance = hypot(number.x - pivot.x, number.y - pivot.y) / radius
            guard Self.numberDistances.contains(distance) else { return nil }
            return (number.value, fraction(at: angle(number.x, number.y)), number)
        }
        // Any two numbers give the values; the pair that most others agree with wins.
        var best: (minimum: Double, range: Double, agreeing: [(value: Double, fraction: Double, number: PrintedNumber)])?
        for (index, a) in candidates.enumerated() {
            for b in candidates[(index + 1)...] where abs(a.fraction - b.fraction) > 0.1 {
                let range = (b.value - a.value) / (b.fraction - a.fraction)
                guard range > 0 else { continue }
                let minimum = a.value - range * a.fraction
                // The nearest number of each value, if it is near enough.
                var agreeing: [Double: (error: Double, fraction: Double, number: PrintedNumber)] = [:]
                for number in candidates {
                    let expected: Double = minimum + range * number.fraction
                    let error: Double = abs(expected - number.value) / range
                    if error <= Self.searchTolerance, error < agreeing[number.value]?.error ?? .infinity {
                        agreeing[number.value] = (error, number.fraction, number.number)
                    }
                }
                let count = agreeing.count
                if count > best?.agreeing.count ?? 1 {
                    best = (minimum, range, agreeing.map { ($0.key, $0.value.fraction, $0.value.number) })
                }
            }
        }
        guard let best else { return nil }

        // Least squares through all the numbers that agree, which is better than any one pair.
        let numbers = best.agreeing
        let count = Double(numbers.count)
        let meanFraction = numbers.reduce(0) { $0 + $1.fraction } / count
        let meanValue = numbers.reduce(0) { $0 + $1.value } / count
        var (covariance, variance) = (0.0, 0.0)
        for number in numbers {
            covariance += (number.fraction - meanFraction) * (number.value - meanValue)
            variance += (number.fraction - meanFraction) * (number.fraction - meanFraction)
        }
        guard variance > 0 else { return nil }
        let range = covariance / variance
        guard range > 0 else { return nil }
        let start = meanValue - range * meanFraction
        let isTight = numbers.allSatisfy {
            abs(start + range * $0.fraction - $0.value) / range <= Self.tolerance
        }
        guard isTight else { return nil }

        // Ends are round numbers; snap them if they are close to one.
        let unit = pow(10, (log10(range) - 1).rounded(.down)) * 5
        func snapped(_ value: Double) -> Double? {
            let round = (value / unit).rounded() * unit
            return abs(round - value) <= Self.tolerance * range ? round : nil
        }
        // Two numbers fit any scale. Then only round ends show that the points are right.
        if numbers.count < 3, snapped(start) == nil || snapped(start + range) == nil { return nil }
        minimum = snapped(start) ?? start
        maximum = snapped(start + range) ?? start + range
        // The printed numbers are where the values are; the model's points are only roughly
        // there. They add the ends, if those are round numbers that were not read.
        var labels = numbers.map(\.number).sorted { $0.value < $1.value }
        if let low = snapped(start), labels.first.map({ low < $0.value }) ?? true {
            labels.insert(PrintedNumber(value: low, x: points[0].x, y: points[0].y), at: 0)
        }
        if let high = snapped(start + range), labels.last.map({ high > $0.value }) ?? true {
            labels.append(PrintedNumber(value: high, x: points[4].x, y: points[4].y))
        }
        guard labels.count >= ReadingThresholds.minimumMarks else { return nil }
        self.labels = labels
        self.radius = radius
    }
}
