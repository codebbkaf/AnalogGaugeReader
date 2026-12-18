import Foundation
import Testing
import GaugeCore

@Suite struct ScaleConversionTests {
    /// Marks given as `(value, angle)`.
    private func calibration(_ marks: [(Double, Double)], unit: String = "bar") -> GaugeCalibration {
        GaugeCalibration(
            center: NormalizedPoint(x: 0.5, y: 0.5),
            radius: 0.4,
            unit: unit,
            marks: marks.map { ScaleMark(value: $0.0, angle: $0.1) }
        )
    }

    private func expectValue(
        _ expected: Double, at angle: Double, on calibration: GaugeCalibration,
        outOfRange: Bool = false, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let reading = try calibration.reading(atAngle: angle)
        #expect(abs(reading.value - expected) < 1e-9, "\(reading)", sourceLocation: sourceLocation)
        #expect(reading.isOutOfRange == outOfRange, "\(reading)", sourceLocation: sourceLocation)
        #expect(reading.unit == calibration.unit, sourceLocation: sourceLocation)
    }

    /// 0–10 bar over 270°, from 225° (lower left) across the top to 135° (lower right).
    private var zeroToTen: GaugeCalibration {
        calibration([(0, 225), (2, 279), (4, 333), (6, 27), (8, 81), (10, 135)])
    }

    @Test(arguments: [(225.0, 0.0), (252, 1), (333, 4), (0, 5), (360, 5), (-27, 4), (81, 8), (135, 10)])
    func zeroToTenBar(angle: Double, expected: Double) throws {
        try expectValue(expected, at: angle, on: zeroToTen)
    }

    @Test(arguments: [(225.0, -1.0), (247.5, -0.5), (270, 0), (0, 2), (135, 5)])
    func minusOneToFiveBar(angle: Double, expected: Double) throws {
        let gauge = calibration([(-1, 225), (0, 270), (1, 315), (2, 0), (3, 45), (4, 90), (5, 135)])
        try expectValue(expected, at: angle, on: gauge)
    }

    @Test(arguments: [(350.0, 0.0), (355, 2.5), (0, 5), (5, 7.5), (10, 10)])
    func intervalCrossingZeroDegrees(angle: Double, expected: Double) throws {
        try expectValue(expected, at: angle, on: calibration([(0, 350), (10, 10)]))
    }

    @Test(arguments: [(210.0, 0.5), (240, 2), (285, 6), (345, 30), (60, 75)])
    func unevenScale(angle: Double, expected: Double) throws {
        let gauge = calibration([(0, 200), (1, 220), (3, 260), (9, 310), (51, 20), (99, 100)])
        // Hand-computed per interval: 200–220, 220–260, 260–310, 310–20, 20–100.
        try expectValue(expected, at: angle, on: gauge)
    }

    @Test(arguments: [(135.0, 0.0), (90, 2.5), (45, 5), (0, 7.5), (315, 10)])
    func anticlockwiseIncreasingScale(angle: Double, expected: Double) throws {
        try expectValue(expected, at: angle, on: calibration([(0, 135), (5, 45), (10, 315)]))
    }

    @Test(arguments: [(136.0, 10.0), (179, 10), (181, 0), (224, 0)])
    func needleInGapReturnsNearestEnd(angle: Double, expected: Double) throws {
        try expectValue(expected, at: angle, on: zeroToTen, outOfRange: true)
    }

    @Test func roundingAtTheEndsIsNotOutOfRange() throws {
        try expectValue(0, at: 225 - 1e-9, on: zeroToTen)
        try expectValue(10, at: 135 + 1e-9, on: zeroToTen)
    }

    @Test func markOrderAndUnnormalizedAnglesDoNotMatter() throws {
        let gauge = calibration([(10, 495), (4, -27), (0, -135), (8, 81), (2, 279), (6, 387)])
        try expectValue(5, at: 0, on: gauge)
        #expect(try gauge.marksClockwiseFromGap().map(\.value) == [0, 2, 4, 6, 8, 10])
    }

    @Test func equallyLargeGapsAreResolvedByMonotonicity() throws {
        // All three gaps are 120°; only starting at 240° gives a monotonic scale.
        try expectValue(5, at: 0, on: calibration([(0, 240), (5, 0), (10, 120)]))
        // Opposite marks fit both ways, so the scale rises clockwise.
        try expectValue(5, at: 0, on: calibration([(0, 270), (10, 90)]))
        try expectValue(5, at: 180, on: calibration([(10, 270), (0, 90)]))
    }

    /// With 2, 4 and 6 missing, the space from 0 to 8 is larger than the real gap.
    @Test func knownGapOverridesTheLargestSpace() throws {
        var gauge = calibration([(0, 225), (8, 81), (10, 135)])
        #expect(throws: GaugeCalibrationError.nonMonotonicValues) { try gauge.reading(atAngle: 0) }
        gauge.gapAngle = 180
        try expectValue(5, at: 0, on: gauge)
        try expectValue(10, at: 150, on: gauge, outOfRange: true)
        gauge.gapAngle = 100
        #expect(throws: GaugeCalibrationError.nonMonotonicValues) { try gauge.reading(atAngle: 0) }
        gauge.gapAngle = .nan
        #expect(throws: GaugeCalibrationError.nonFiniteNumber) { try gauge.reading(atAngle: 0) }
    }

    @Test func tooFewMarks() {
        #expect(throws: GaugeCalibrationError.tooFewMarks(count: 0)) {
            try calibration([]).reading(atAngle: 0)
        }
        #expect(throws: GaugeCalibrationError.tooFewMarks(count: 1)) {
            try calibration([(0, 225)]).reading(atAngle: 0)
        }
    }

    @Test(arguments: [
        [(0.0, 225.0), (5, 0), (6, 360), (10, 90)],
        [(0.0, 225.0), (5, 0), (6, 360 - 1e-9), (10, 90)],
        [(0.0, 90.0), (1, 90)],
    ] as [[(Double, Double)]])
    func duplicateAngles(marks: [(Double, Double)]) {
        #expect {
            try calibration(marks).reading(atAngle: 10)
        } throws: { error in
            guard case GaugeCalibrationError.duplicateAngle = error else { return false }
            return true
        }
    }

    @Test(arguments: [
        [(0.0, 225.0), (6, 300), (4, 0), (10, 60), (12, 135)],
        [(0.0, 225.0), (5, 300), (5, 0), (10, 60), (12, 135)],
    ] as [[(Double, Double)]])
    func nonMonotonicValues(marks: [(Double, Double)]) {
        #expect(throws: GaugeCalibrationError.nonMonotonicValues) {
            try calibration(marks).reading(atAngle: 0)
        }
    }

    @Test func nonFiniteNumbers() {
        #expect(throws: GaugeCalibrationError.nonFiniteNumber) {
            try zeroToTen.reading(atAngle: .nan)
        }
        #expect(throws: GaugeCalibrationError.nonFiniteNumber) {
            try calibration([(0, 225), (.infinity, 0)]).reading(atAngle: 0)
        }
    }

    @Test func codableRoundTrip() throws {
        func roundTrip<T: Codable & Sendable & Equatable>(_ value: T) throws {
            let data = try JSONEncoder().encode(value)
            #expect(try JSONDecoder().decode(T.self, from: data) == value)
        }
        try roundTrip(ScaleMark(value: -1, angle: 225))
        try roundTrip(zeroToTen)
        try roundTrip(zeroToTen.reading(atAngle: 180))
    }
}
