import Foundation

/// A printed number and where it is, in pixels.
struct PrintedNumber: Sendable, Hashable {
    var value: Double
    var x: Double
    var y: Double
}

/// Numbers that lie on one circle, at angles proportional to their values: a dial's scale.
///
/// This alone gives the centre of the dial, so nothing else needs to find it first.
struct CircularScale: Sendable {
    /// Centre and radius of the circle through the numbers, in pixels.
    var x: Double
    var y: Double
    var radius: Double
    /// Angle of the value 0, and degrees per unit, in the `GaugeAngle` convention.
    var zero: Double
    var slope: Double
    /// One for each value, lowest first.
    var numbers: [PrintedNumber]
    /// Typical distance of a number from where it should be, as a fraction of the radius.
    var deviation: Double

    /// Difference between neighbouring printed values.
    var step: Double {
        zip(numbers, numbers.dropFirst()).map { $1.value - $0.value }.min() ?? 0
    }

    /// Fraction of the values from lowest to highest that were found.
    var completeness: Double {
        guard step > 0, let first = numbers.first, let last = numbers.last else { return 0 }
        return Double(numbers.count) / ((last.value - first.value) / step + 1)
    }

    func angle(of value: Double) -> Double { zero + slope * value }

    // MARK: Search

    /// Four numbers give eight equations for five unknowns, so a chance match is unlikely.
    static let minimumCount = 4
    private static let tolerance = 0.12
    private static let maximumSweep = 345.0

    /// All scales, best first. A dial with two units has two.
    static func find(
        in numbers: [PrintedNumber], width: Double, height: Double
    ) -> [CircularScale] {
        var remaining = numbers
        var found: [CircularScale] = []
        while found.count < 3,
              let scale = best(in: remaining, width: width, height: height) {
            found.append(scale)
            let used = Set(scale.numbers)
            remaining.removeAll { number in
                used.contains { $0.value == number.value
                    && hypot($0.x - number.x, $0.y - number.y) < scale.radius * tolerance }
            }
        }
        return found
    }

    private static func best(
        in numbers: [PrintedNumber], width: Double, height: Double
    ) -> CircularScale? {
        var best: (scale: CircularScale, score: Double)?
        for (index, a) in numbers.enumerated() {
            for b in numbers[(index + 1)...] where a.value != b.value {
                let (low, high) = a.value < b.value ? (a, b) : (b, a)
                // Two positions and the angle between them determine the circle.
                for degrees in stride(from: 15.0, through: 330, by: 3) {
                    guard let start = CircularScale(low, high, apart: degrees),
                          start.isPlausible(width: width, height: height),
                          let scale = start.fitted(to: numbers),
                          scale.isPlausible(width: width, height: height)
                    else { continue }
                    let score = scale.score
                    if score > best?.score ?? 0 { best = (scale, score) }
                }
            }
        }
        return best?.scale
    }

    private var score: Double {
        Double(numbers.count) * min(1, completeness + 0.2) * (1 - deviation / Self.tolerance / 2)
    }

    private func isPlausible(width: Double, height: Double) -> Bool {
        let side = min(width, height)
        return radius > 0.08 * side && radius < 0.75 * side
            && x > 0 && x < width && y > 0 && y < height
    }

    private init?(_ low: PrintedNumber, _ high: PrintedNumber, apart degrees: Double) {
        let slope = degrees / (high.value - low.value)
        self.init([low, high], slope: slope)
    }

    /// For a given slope, centre, radius and zero angle follow from linear least squares:
    /// with complex numbers, position = centre + z * exp(i * slope * value).
    private init?(_ numbers: [PrintedNumber], slope: Double) {
        let count = Double(numbers.count)
        let turns = numbers.map { number in
            let angle = slope * number.value * .pi / 180
            return (x: sin(angle), y: -cos(angle))
        }
        let mean = (
            x: numbers.reduce(0) { $0 + $1.x } / count, y: numbers.reduce(0) { $0 + $1.y } / count)
        let turn = (
            x: turns.reduce(0) { $0 + $1.x } / count, y: turns.reduce(0) { $0 + $1.y } / count)
        var (real, imaginary, total) = (0.0, 0.0, 0.0)
        for (number, w) in zip(numbers, turns) {
            let (px, py) = (number.x - mean.x, number.y - mean.y)
            let (wx, wy) = (w.x - turn.x, w.y - turn.y)
            real += px * wx + py * wy
            imaginary += py * wx - px * wy
            total += wx * wx + wy * wy
        }
        guard total > 1e-9 else { return nil }
        (real, imaginary) = (real / total, imaginary / total)
        x = mean.x - (real * turn.x - imaginary * turn.y)
        y = mean.y - (real * turn.y + imaginary * turn.x)
        radius = hypot(real, imaginary)
        zero = atan2(imaginary, real) * 180 / .pi
        self.slope = slope
        self.numbers = numbers
        deviation = 0
    }

    private func distance(of number: PrintedNumber) -> Double {
        let angle = angle(of: number.value) * .pi / 180
        return hypot(number.x - x - radius * sin(angle), number.y - y + radius * cos(angle)) / radius
    }

    /// Takes in every number that fits and improves the fit, or `nil` if too few do.
    private func fitted(to all: [PrintedNumber]) -> CircularScale? {
        var scale = self
        for _ in 0..<4 {
            var chosen: [Double: (number: PrintedNumber, distance: Double)] = [:]
            for number in all {
                let distance = scale.distance(of: number)
                if distance < Self.tolerance, distance < chosen[number.value]?.distance ?? .infinity {
                    chosen[number.value] = (number, distance)
                }
            }
            guard chosen.count >= Self.minimumCount else { return nil }
            let numbers = chosen.values.map(\.number).sorted { $0.value < $1.value }
            let range = numbers[numbers.count - 1].value - numbers[0].value
            guard scale.slope * range <= Self.maximumSweep,
                  let refined = scale.refined(with: numbers) else { return nil }
            let isSettled = refined.numbers == scale.numbers
            scale = refined
            if isSettled { break }
        }
        return scale.withoutMisreadNumber()
    }

    /// A misread digit gives a value such as 258 among 50, 100, 150 and 200, and pulls the whole
    /// scale out of place. A real end such as 21 after 18 and 20 does not.
    private func withoutMisreadNumber() -> CircularScale {
        guard numbers.count > Self.minimumCount, deviation > 0.01 else { return self }
        for index in numbers.indices {
            var others = numbers
            let suspect = others.remove(at: index)
            let step = zip(others, others.dropFirst()).map { $1.value - $0.value }.min() ?? 0
            let position = (suspect.value - others[0].value) / step
            guard abs(position - position.rounded()) > 0.01, let better = refined(with: others),
                  better.deviation < deviation / 2 else { continue }
            return better
        }
        return self
    }

    /// Searches for the slope with the smallest error, which is smooth in this narrow range.
    private func refined(with numbers: [PrintedNumber]) -> CircularScale? {
        func fit(_ slope: Double) -> CircularScale? {
            guard var scale = CircularScale(numbers, slope: slope) else { return nil }
            let squares = numbers.reduce(0) { $0 + pow(scale.distance(of: $1), 2) }
            scale.deviation = (squares / Double(numbers.count)).squareRoot()
            return scale
        }
        guard var best = fit(slope) else { return nil }
        var change = 0.05 * slope
        while change > 1e-4 * slope {
            let options = [fit(best.slope - change), fit(best.slope + change)].compactMap { $0 }
            if let better = options.min(by: { $0.deviation < $1.deviation }),
               better.deviation < best.deviation {
                best = better
            } else {
                change /= 2
            }
        }
        return best
    }
}
