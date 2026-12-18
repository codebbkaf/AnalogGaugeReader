import Foundation

/// The marks that agree with each other, chosen from labels of which many may be misplaced.
///
/// Labels are kept if their angles grow evenly with their values, which is how most dials are
/// printed, and if their order around the dial matches the order of their values. A dial with
/// uneven spacing therefore loses labels here and has to be calibrated by hand.
struct ScaleFit: Sendable {
    /// Clockwise, without the rejected labels.
    let marks: [ScaleMark]
    /// The middle of the space that the kept marks leave free.
    let gapAngle: Double
    /// Root mean square distance of the kept marks from even spacing, in degrees.
    let deviation: Double

    /// Returns `nil` if no two marks fit together.
    init?(_ candidates: [ScaleMark]) {
        var best: (line: Line, members: [Member])?
        for (index, first) in candidates.enumerated() {
            for second in candidates[(index + 1)...] where first.value != second.value {
                // The labels can lie either way around the dial.
                let clockwise = GaugeAngle.normalized(second.angle - first.angle)
                for turn in [clockwise, clockwise - 360] {
                    let line = Line(
                        value: first.value, angle: first.angle,
                        slope: turn / (second.value - first.value))
                    guard line.slope != 0 else { continue }
                    let members = Self.members(of: candidates, on: line)
                    guard members.count >= 2 else { continue }
                    if let current = best?.members, members.count < current.count
                        || members.count == current.count
                        && Self.squares(members) >= Self.squares(current) { continue }
                    best = (line, members)
                }
            }
        }
        guard let members = best?.members.sorted(by: { $0.angle < $1.angle }),
              let first = members.first, let last = members.last
        else { return nil }
        marks = members.map {
            ScaleMark(value: $0.value, angle: GaugeAngle.normalized($0.angle))
        }
        gapAngle = GaugeAngle.normalized((first.angle + last.angle + 360) / 2)
        deviation = Self.deviation(members)
    }

    /// Even spacing: the angle at which each value should be.
    private struct Line {
        var value: Double
        var angle: Double
        /// Degrees clockwise per unit of value.
        var slope: Double
    }

    private struct Member {
        var value: Double
        /// Not wrapped, so that it rises or falls steadily along the scale.
        var angle: Double
        var error: Double
    }

    /// The largest group near the line that fits on one dial and is in order.
    private static func members(of candidates: [ScaleMark], on line: Line) -> [Member] {
        let near = candidates.compactMap { mark -> Member? in
            let expected = line.angle + line.slope * (mark.value - line.value)
            let error = (mark.angle - expected).remainder(dividingBy: 360)
            guard abs(error) <= ReadingThresholds.labelTolerance else { return nil }
            return Member(value: mark.value, angle: expected + error, error: error)
        }.sorted { $0.value < $1.value }

        let direction = line.slope < 0 ? -1.0 : 1.0
        var longest: [Member] = []
        // Values far outside the scale can match the line after a full turn, so every mark is
        // tried as the first one, and only marks within one turn of it can join.
        for start in near.indices {
            // chains[i] is the longest ordered group from `start` to the i-th mark.
            var chains: [[Member]] = [[near[start]]]
            for end in near.indices.dropFirst(start + 1) {
                let turn = direction * (near[end].angle - near[start].angle)
                var chain: [Member] = []
                if turn <= ReadingThresholds.maximumSweep {
                    for previous in chains where previous.count > chain.count {
                        guard let last = previous.last, last.value < near[end].value,
                              direction * (near[end].angle - last.angle)
                                >= ReadingThresholds.minimumSpacing
                        else { continue }
                        chain = previous
                    }
                    if !chain.isEmpty { chain.append(near[end]) }
                }
                chains.append(chain)
            }
            if let chain = chains.max(by: { $0.count < $1.count }), chain.count > longest.count {
                longest = chain
            }
        }
        return longest
    }

    private static func squares(_ members: [Member]) -> Double {
        members.reduce(0) { $0 + $1.error * $1.error }
    }

    /// Measured from the least-squares line, not from the line through two of the marks.
    private static func deviation(_ members: [Member]) -> Double {
        let count = Double(members.count)
        let meanValue = members.reduce(0) { $0 + $1.value } / count
        let meanAngle = members.reduce(0) { $0 + $1.angle } / count
        var (covariance, variance) = (0.0, 0.0)
        for member in members {
            covariance += (member.value - meanValue) * (member.angle - meanAngle)
            variance += (member.value - meanValue) * (member.value - meanValue)
        }
        let slope = covariance / variance
        let sum = members.reduce(0) {
            let error = $1.angle - meanAngle - slope * ($1.value - meanValue)
            return $0 + error * error
        }
        return (sum / count).squareRoot()
    }
}
