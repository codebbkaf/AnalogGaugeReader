import CoreGraphics
import Foundation
import GaugeFixtures
import Testing

@testable import GaugeCore

/// Gives a prepared answer and counts how often it was asked.
private final class FakeDialReader: DialReading, @unchecked Sendable {
    private let lock = NSLock()
    private let answer: @Sendable () async throws -> DialObservation
    private var count = 0
    var calls: Int { lock.withLock { count } }

    init(_ answer: @escaping @Sendable () async throws -> DialObservation) {
        self.answer = answer
    }

    func readDial(in image: CGImage) async throws -> DialObservation {
        lock.withLock { count += 1 }
        return try await answer()
    }
}

@Suite struct GaugeReadingPipelineTests {
    /// 0–10 bar over 270°. Not square and off centre, so mixed-up axes are noticed.
    private static let gauge: GaugeParameters = {
        var gauge = GaugeParameters()
        (gauge.width, gauge.height, gauge.radius) = (640, 480, 0.3)
        gauge.center = NormalizedPoint(x: 0.45, y: 0.52)
        gauge.needleFraction = 0.63
        return gauge
    }()

    private static func position(_ angle: Double, in gauge: GaugeParameters) -> NormalizedPoint {
        let radians = angle * .pi / 180
        let distance = 0.68 * gauge.radius
        return NormalizedPoint(
            x: gauge.center.x + distance * sin(radians),
            y: gauge.center.y - distance * cos(radians) * Double(gauge.width) / Double(gauge.height))
    }

    /// What a perfect dial reader would report, except that the labels with the given values are
    /// placed at other angles.
    private static func dial(
        of gauge: GaugeParameters, misplaced: [Double: Double] = [:]
    ) -> DialObservation {
        let height = gauge.radius * Double(gauge.width) / Double(gauge.height)
        return DialObservation(
            bounds: NormalizedRect(
                minX: gauge.center.x - gauge.radius, minY: gauge.center.y - height,
                maxX: gauge.center.x + gauge.radius, maxY: gauge.center.y + height),
            unit: gauge.scale.unit, minimum: gauge.scale.minimum, maximum: gauge.scale.maximum,
            labels: gauge.marks.map {
                ScaleLabel(
                    value: $0.value, position: position(misplaced[$0.value] ?? $0.angle, in: gauge))
            })
    }

    private func read(
        _ dial: DialObservation, of gauge: GaugeParameters = gauge
    ) async throws -> GaugeReadingOutcome {
        try await GaugeReadingPipeline(reader: FakeDialReader { dial })
            .read(GaugeFixture(gauge).cgImage)
    }

    private func analysis(_ outcome: GaugeReadingOutcome) throws -> GaugeAnalysis {
        guard case .reading(let analysis) = outcome else {
            Issue.record("\(outcome)")
            throw CancellationError()
        }
        return analysis
    }

    private func partial(_ outcome: GaugeReadingOutcome) throws -> PartialGaugeAnalysis {
        guard case .needsCalibration(let partial) = outcome else {
            Issue.record("\(outcome)")
            throw CancellationError()
        }
        return partial
    }

    // MARK: Success

    @Test func goodDialGivesACorrectReading() async throws {
        let dial = Self.dial(of: Self.gauge)
        let result = try analysis(await read(dial))
        #expect(abs(result.reading.value - 6.3) < 0.05)
        #expect(result.reading.unit == "bar" && !result.reading.isOutOfRange)
        #expect(result.confidence == .high)
        #expect(result.dial == dial)
        #expect(abs(result.calibration.center.x - 0.45) < 1e-9)
        #expect(abs(result.calibration.center.y - 0.52) < 1e-9)
        #expect(abs(result.calibration.radius - 0.3) < 1e-9)
        #expect(result.calibration.marks.count == 11)
        for (mark, expected) in zip(result.calibration.marks, Self.gauge.marks) {
            #expect(mark.value == expected.value && abs(mark.angle - expected.angle) < 1e-6)
        }
    }

    @Test func misplacedLabelsAreRejectedAndLowerTheConfidence() async throws {
        let dial = Self.dial(of: Self.gauge, misplaced: [2: 60, 7: 250, 10: 0])
        let result = try analysis(await read(dial))
        #expect(result.calibration.marks.map(\.value) == [0, 1, 3, 4, 5, 6, 8, 9])
        #expect(abs(result.reading.value - 6.3) < 0.05)
        #expect(result.confidence == .medium)
        #expect(result.dial?.labels.count == 11)
    }

    /// Without 4 to 7, the space between the marks is larger than the real gap of the dial.
    @Test func wideHoleInTheMarksIsNotTakenForTheGap() async throws {
        var dial = Self.dial(of: Self.gauge)
        dial.labels.removeAll { (4...7).contains($0.value) }
        let result = try analysis(await read(dial))
        #expect(abs(result.reading.value - 6.3) < 0.05)
    }

    @Test func missingUnitIsLeftEmpty() async throws {
        var dial = Self.dial(of: Self.gauge)
        dial.unit = nil
        #expect(try analysis(await read(dial)).reading.unit == "")
    }

    @Test func needleInTheGapIsOutOfRange() async throws {
        var gauge = Self.gauge
        gauge.needleFraction = 1.1
        let result = try analysis(await read(Self.dial(of: gauge), of: gauge))
        #expect(result.reading.value == 10 && result.reading.isOutOfRange)
    }

    // MARK: Partial data

    @Test(arguments: [0, 1, 2])
    func tooFewLabelsNeedCalibration(count: Int) async throws {
        var dial = Self.dial(of: Self.gauge)
        dial.labels = Array(dial.labels.prefix(count))
        let result = try partial(await read(dial))
        #expect(result.reason == .tooFewMarks)
        #expect(result.dial == dial)
        #expect(result.calibration?.marks.count == count)
        #expect(result.calibration?.unit == "bar")
        let needle = try #require(result.needle)
        #expect(abs(needle.angle - Self.gauge.needleAngle!) < 1)
    }

    @Test func labelsThatDisagreeNeedCalibration() async throws {
        let angles: [Double: Double] = [
            1: 100, 2: 10, 3: 200, 5: 120, 6: 300, 7: 220, 9: 340, 10: 30,
        ]
        let result = try partial(await read(Self.dial(of: Self.gauge, misplaced: angles)))
        #expect(result.reason == .tooFewMarks)
        // All of them, for the user to correct.
        #expect(result.calibration?.marks.count == 11)
    }

    @Test func missingOrEmptyBoxNeedsCalibration() async throws {
        var dial = Self.dial(of: Self.gauge)
        for box in [nil, NormalizedRect(minX: 0.5, minY: 0.2, maxX: 0.5, maxY: 0.8)] {
            dial.bounds = box
            let result = try partial(await read(dial))
            #expect(result == PartialGaugeAnalysis(reason: .dialNotFound, dial: dial))
        }
    }

    @Test func dialWithoutNeedleNeedsCalibration() async throws {
        var gauge = Self.gauge
        gauge.needleFraction = nil
        let result = try partial(await read(Self.dial(of: gauge), of: gauge))
        #expect(result.reason == .needleNotFound)
        #expect(result.calibration?.marks.count == 11)
    }

    /// The needle is at 9.5, but 9 and 10 are unusable. The nearest mark, 8, would be wrong.
    @Test func needleBeyondTheUsableMarksNeedsCalibration() async throws {
        var gauge = Self.gauge
        gauge.needleFraction = 0.95
        var dial = Self.dial(of: gauge, misplaced: [9: 300, 10: 200])
        #expect(try partial(await read(dial, of: gauge)).reason == .needleBeyondMarks)

        // The labels are missing altogether, but the range says that the scale continues.
        dial = Self.dial(of: gauge)
        dial.labels.removeLast(2)
        let result = try partial(await read(dial, of: gauge))
        #expect(result.reason == .needleBeyondMarks)
        #expect(result.calibration?.marks.count == 9)
    }

    // MARK: Errors and cancellation

    @Test func readerErrorsArePassedOn() async {
        let reader = FakeDialReader { throw DialObservationError.noJSON }
        await #expect(throws: DialObservationError.noJSON) {
            try await GaugeReadingPipeline(reader: reader).read(GaugeFixture(Self.gauge).cgImage)
        }
        #expect(reader.calls == 1)
    }

    @Test func cancellingWhileTheDialIsRead() async {
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let reader = FakeDialReader {
            start.yield()
            try await Task.sleep(for: .seconds(60))
            return DialObservation()
        }
        let image = GaugeFixture(Self.gauge).cgImage
        let task = Task { try await GaugeReadingPipeline(reader: reader).read(image) }
        for await _ in started { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// A reader that ignores cancellation must not lead to a late result.
    @Test func cancellingIsNoticedAfterTheDialIsRead() async {
        let dial = Self.dial(of: Self.gauge)
        let reader = FakeDialReader {
            withUnsafeCurrentTask { $0?.cancel() }
            return dial
        }
        let image = GaugeFixture(Self.gauge).cgImage
        let task = Task { try await GaugeReadingPipeline(reader: reader).read(image) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(reader.calls == 1)
    }

    @Test func cancelledTaskDoesNotStart() async {
        let reader = FakeDialReader { DialObservation() }
        let image = GaugeFixture(Self.gauge).cgImage
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await GaugeReadingPipeline(reader: reader).read(image)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(reader.calls == 0)
    }

    // MARK: Given calibration

    @Test func givenCalibrationSkipsTheReader() async throws {
        let reader = FakeDialReader { throw DialObservationError.noJSON }
        let pipeline = GaugeReadingPipeline(reader: reader)
        let fixture = GaugeFixture(Self.gauge)
        // Two marks are enough if someone has checked them.
        var calibration = fixture.calibration
        calibration.marks = [calibration.marks[0], calibration.marks[10]]
        calibration.gapAngle = 180
        let result = try analysis(await pipeline.read(fixture.cgImage, calibration: calibration))
        #expect(abs(result.reading.value - 6.3) < 0.05)
        #expect(result.confidence == .high)
        #expect(result.calibration == calibration && result.dial == nil)

        var blank = Self.gauge
        blank.needleFraction = nil
        let missing = try partial(
            await pipeline.read(GaugeFixture(blank).cgImage, calibration: calibration))
        #expect(missing.reason == .needleNotFound && missing.calibration == calibration)

        calibration.marks.removeLast()
        await #expect(throws: GaugeCalibrationError.tooFewMarks(count: 1)) {
            try await pipeline.read(fixture.cgImage, calibration: calibration)
        }
        #expect(reader.calls == 0)
    }
}

@Suite struct ScaleFitTests {
    private func fit(_ marks: [(Double, Double)]) -> ScaleFit? {
        ScaleFit(marks.map { ScaleMark(value: $0.0, angle: $0.1) })
    }

    @Test func evenMarksAllFit() throws {
        let fit = try #require(fit([(0, 225), (2, 279), (4, 333), (6, 27), (8, 81), (10, 135)]))
        #expect(fit.marks.map(\.value) == [0, 2, 4, 6, 8, 10])
        #expect(fit.deviation < 1e-9)
        #expect(abs(fit.gapAngle - 180) < 1e-9)
    }

    @Test func anticlockwiseScaleFits() throws {
        let fit = try #require(fit([(0, 135), (5, 45), (7, 200), (10, 315)]))
        #expect(fit.marks.map(\.value) == [10, 5, 0])
        #expect(abs(fit.gapAngle - 225) < 1e-9)
    }

    @Test func deviationMeasuresSmallErrors() throws {
        let fit = try #require(fit([(0, 273), (1, 297), (2, 333), (3, 357)]))
        #expect(fit.marks.count == 4)
        // Offsets 0, 24, 60, 84 from a line of slope 28.8: residuals 1.2, -3.6, 3.6, -1.2.
        #expect(abs(fit.deviation - 7.2.squareRoot()) < 1e-9)
    }

    /// Both marks are within tolerance of even spacing, but they are in the wrong order.
    @Test func swappedNeighboursAreNotBothKept() throws {
        let fit = try #require(fit([(0, 0), (10, 60), (20, 120), (21, 119), (30, 180), (40, 240)]))
        #expect(fit.marks.count == 5)
        #expect(zip(fit.marks, fit.marks.dropFirst()).allSatisfy { $0.value < $1.value })
    }

    /// 100 would be 7.5 turns further on, where it happens to match the line.
    @Test func misreadValueOnAnotherTurnIsRejected() throws {
        let fit = try #require(fit([(0, 225), (2, 279), (4, 333), (6, 27), (100, 45)]))
        #expect(fit.marks.map(\.value) == [0, 2, 4, 6])
    }

    @Test func repeatedValuesAreKeptOnce() throws {
        let fit = try #require(fit([(0, 225), (2, 279), (2, 281), (4, 333)]))
        #expect(fit.marks.map(\.value) == [0, 2, 4])
    }

    @Test func nothingToFit() {
        #expect(fit([]) == nil)
        #expect(fit([(1, 10)]) == nil)
        #expect(fit([(1, 10), (1, 90)]) == nil)
        #expect(fit([(1, 10), (2, 10)]) == nil)
    }
}

@Suite struct ReadingConfidenceTests {
    @Test func everyFactorCanLowerTheLevel() {
        func level(
            needle: Double = 1, marks: Int = 8, agreement: Double = 1, deviation: Double = 1
        ) -> ReadingConfidence {
            ReadingThresholds.confidence(
                needle: needle, marks: marks, agreement: agreement, deviation: deviation)
        }
        #expect(level() == .high)
        #expect(level(needle: 0.7) == .medium && level(needle: 0.55) == .low)
        #expect(level(marks: 4) == .medium && level(marks: 3) == .low)
        #expect(level(agreement: 0.7) == .medium && level(agreement: 0.55) == .low)
        #expect(level(deviation: 4) == .medium && level(deviation: 6) == .low)
        #expect(ReadingConfidence.low < .medium && ReadingConfidence.medium < .high)
    }
}
