public enum GaugeCalibrationError: Error, Equatable, Sendable {
    /// An angle or a value is NaN or infinite.
    case nonFiniteNumber
    case tooFewMarks(count: Int)
    /// Two marks share this angle, in `[0, 360)`.
    case duplicateAngle(Double)
    /// Going clockwise from the gap, the values neither strictly rise nor strictly fall.
    case nonMonotonicValues
}

extension GaugeCalibration {
    /// Converts a needle angle to a value by interpolating linearly between neighbouring marks.
    ///
    /// Without a `gapAngle`, the largest angular space between marks is taken to be the dial's
    /// gap. Marks must then be dense enough that no interval on the scale is wider than it.
    public func reading(atAngle needleAngle: Double) throws(GaugeCalibrationError) -> GaugeReading {
        guard needleAngle.isFinite else { throw .nonFiniteNumber }
        let scale = try marksClockwiseFromGap()
        let start = scale[0]
        let end = scale[scale.count - 1]
        let angle = GaugeAngle.normalized(needleAngle)

        func result(_ value: Double, isOutOfRange: Bool = false) -> GaugeReading {
            GaugeReading(value: value, unit: unit, needleAngle: angle, isOutOfRange: isOutOfRange)
        }

        let offset = clockwiseDistance(from: start.angle, to: angle)
        for (lower, upper) in zip(scale, scale.dropFirst()) {
            let lowerOffset = clockwiseDistance(from: start.angle, to: lower.angle)
            let upperOffset = clockwiseDistance(from: start.angle, to: upper.angle)
            if offset <= upperOffset {
                let fraction = (offset - lowerOffset) / (upperOffset - lowerOffset)
                return result(lower.value * (1 - fraction) + upper.value * fraction)
            }
        }

        let pastEnd = clockwiseDistance(from: end.angle, to: angle)
        let beforeStart = clockwiseDistance(from: angle, to: start.angle)
        let nearest = pastEnd < beforeStart ? end : start
        // Rounding must not push a needle resting exactly on an end mark into the gap.
        return result(nearest.value, isOutOfRange: min(pastEnd, beforeStart) > angleTolerance)
    }

    /// Validates the marks and returns them clockwise, starting just after the dial's gap.
    /// Angles are normalized.
    public func marksClockwiseFromGap() throws(GaugeCalibrationError) -> [ScaleMark] {
        guard marks.allSatisfy({ $0.value.isFinite && $0.angle.isFinite }),
              gapAngle?.isFinite ?? true
        else {
            throw .nonFiniteNumber
        }
        guard marks.count >= 2 else { throw .tooFewMarks(count: marks.count) }

        let sorted = marks
            .map { ScaleMark(value: $0.value, angle: GaugeAngle.normalized($0.angle)) }
            .sorted { $0.angle < $1.angle }

        // gaps[i] is the space just before sorted[i].
        var gaps: [Double] = []
        for index in sorted.indices {
            let previous = sorted[(index + sorted.count - 1) % sorted.count]
            let gap = clockwiseDistance(from: previous.angle, to: sorted[index].angle)
            // A duplicate pair that rounds the wrong way shows up as almost a full turn.
            guard gap > angleTolerance, gap < 360 - angleTolerance else {
                throw .duplicateAngle(sorted[index].angle)
            }
            gaps.append(gap)
        }

        // When several gaps are equally large, only a monotonic scale makes sense; two
        // opposite marks fit both ways, so prefer the usual clockwise-increasing dial.
        let largest = gaps.max()!
        let starts = if let gapAngle {
            [sorted.indices.min {
                clockwiseDistance(from: gapAngle, to: sorted[$0].angle)
                    < clockwiseDistance(from: gapAngle, to: sorted[$1].angle)
            }!]
        } else {
            gaps.indices.filter { gaps[$0] >= largest - angleTolerance }
        }
        let candidates = starts.map { Array(sorted[$0...] + sorted[..<$0]) }
        func isOrdered(_ scale: [ScaleMark], by areInOrder: (Double, Double) -> Bool) -> Bool {
            zip(scale, scale.dropFirst()).allSatisfy { areInOrder($0.value, $1.value) }
        }
        guard let scale = candidates.first(where: { isOrdered($0, by: <) })
            ?? candidates.first(where: { isOrdered($0, by: >) })
        else { throw .nonMonotonicValues }
        return scale
    }
}

/// Angles closer than this, in degrees, are the same angle.
private let angleTolerance = 1e-6

/// Degrees travelled clockwise from one angle to another, in `[0, 360)`.
private func clockwiseDistance(from start: Double, to end: Double) -> Double {
    GaugeAngle.normalized(end - start)
}
