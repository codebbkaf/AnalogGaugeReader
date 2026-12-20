import CoreGraphics
import Foundation

/// A reading and everything it was derived from.
public struct GaugeAnalysis: Codable, Sendable, Hashable {
    public var reading: GaugeReading
    public var confidence: ReadingConfidence
    /// Contains only the marks that were used.
    public var calibration: GaugeCalibration
    public var needle: NeedleDetection
    /// What the dial reader saw, including rejected labels; `nil` if a calibration was given.
    public var dial: DialObservation?

    public init(
        reading: GaugeReading, confidence: ReadingConfidence, calibration: GaugeCalibration,
        needle: NeedleDetection, dial: DialObservation?
    ) {
        self.reading = reading
        self.confidence = confidence
        self.calibration = calibration
        self.needle = needle
        self.dial = dial
    }
}

/// What is known when there is too little for a reading. It is a starting point for
/// calibrating by hand, and nothing in it was made up to fill a hole.
public struct PartialGaugeAnalysis: Codable, Sendable, Hashable {
    public enum Reason: String, Codable, Sendable, Hashable, CaseIterable {
        /// The dial reader gave no usable box around the dial.
        case dialNotFound
        /// Too few labels were found, or too few of them agree with each other.
        case tooFewMarks
        case needleNotFound
        /// The needle is beyond the last usable mark, but the printed scale continues there.
        case needleBeyondMarks
    }

    public var reason: Reason
    /// `nil` if the dial was not found. May have fewer than two marks. If they are too few to
    /// agree, it has a mark for every label, right or wrong; otherwise only those that agree.
    public var calibration: GaugeCalibration?
    /// May have a confidence under 0.5, which means that the needle is only a guess.
    public var needle: NeedleDetection?
    /// What the dial reader saw; `nil` if a calibration was given.
    public var dial: DialObservation?

    public init(
        reason: Reason, calibration: GaugeCalibration? = nil, needle: NeedleDetection? = nil,
        dial: DialObservation? = nil
    ) {
        self.reason = reason
        self.calibration = calibration
        self.needle = needle
        self.dial = dial
    }
}

public enum GaugeReadingOutcome: Codable, Sendable, Hashable {
    case reading(GaugeAnalysis)
    case needsCalibration(PartialGaugeAnalysis)
}

public enum GaugeReadingError: Error, Equatable, Sendable {
    /// The image has no pixels that can be read.
    case unreadableImage
}

/// The steps of an analysis, in order.
public enum GaugeReadingStage: Int, Sendable, Hashable, CaseIterable, Comparable {
    case loadingModel, readingDial, findingNeedle

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Reads a gauge: dial, calibration, needle, value.
public struct GaugeReadingPipeline: Sendable {
    private let reader: any DialReading
    private let needleFinder: any NeedleFinding
    private let minimumNeedle: Double

    /// - Parameter acceptsUnclearNeedle: Gives a reading with low confidence where there would
    ///   otherwise be none, which is useful for comparing needle finders.
    public init(
        reader: any DialReading, needleFinder: any NeedleFinding = NeedleDetector(),
        acceptsUnclearNeedle: Bool = false
    ) {
        self.reader = reader
        self.needleFinder = needleFinder
        minimumNeedle = acceptsUnclearNeedle ? 0.1 : ReadingThresholds.minimumNeedle
    }

    /// - Parameters:
    ///   - image: Must already be upright.
    ///   - calibration: If given, it is used as it is and the dial reader is not called.
    ///   - onStage: Called at the start of each step. A given calibration skips the first two.
    /// - Throws: The dial reader's error, `GaugeCalibrationError` if the given calibration is
    ///   invalid, `GaugeReadingError`, or `CancellationError`.
    public func read(
        _ image: CGImage, calibration: GaugeCalibration? = nil,
        onStage: @Sendable (GaugeReadingStage) -> Void = { _ in }
    ) async throws -> GaugeReadingOutcome {
        try Task.checkCancellation()
        if let calibration {
            _ = try calibration.marksClockwiseFromGap()
            onStage(.findingNeedle)
            let needle = try await findNeedle(in: image, calibration)
            guard let needle, needle.confidence >= minimumNeedle else {
                return .needsCalibration(PartialGaugeAnalysis(
                    reason: .needleNotFound, calibration: calibration, needle: needle))
            }
            return .reading(GaugeAnalysis(
                reading: try calibration.reading(atAngle: needle.angle),
                confidence: ReadingThresholds.confidence(needle: needle.confidence),
                calibration: calibration, needle: needle, dial: nil))
        }

        onStage(.loadingModel)
        try await reader.prepare()
        try Task.checkCancellation()
        onStage(.readingDial)
        let dial = try await reader.readDial(in: image)
        try Task.checkCancellation()
        onStage(.findingNeedle)
        guard var calibration = GaugeCalibration(
            dial, imageWidth: Double(image.width), imageHeight: Double(image.height))
        else {
            return .needsCalibration(PartialGaugeAnalysis(reason: .dialNotFound, dial: dial))
        }
        let needle = try await findNeedle(in: image, calibration)
        func partial(_ reason: PartialGaugeAnalysis.Reason) -> GaugeReadingOutcome {
            .needsCalibration(PartialGaugeAnalysis(
                reason: reason, calibration: calibration, needle: needle, dial: dial))
        }

        guard let fit = ScaleFit(calibration.marks) else { return partial(.tooFewMarks) }
        let agreement = Double(fit.marks.count) / Double(dial.labels.count)
        guard fit.marks.count >= ReadingThresholds.minimumMarks,
              agreement > ReadingThresholds.minimumAgreement
        else { return partial(.tooFewMarks) }
        calibration.marks = fit.marks
        calibration.gapAngle = fit.gapAngle

        guard let needle, needle.confidence >= minimumNeedle else {
            return partial(.needleNotFound)
        }
        let reading = try calibration.reading(atAngle: needle.angle)
        // The nearest mark is the end of the scale only if no printed number lies beyond it.
        if reading.isOutOfRange, !dial.isEndOfScale(reading.value) {
            return partial(.needleBeyondMarks)
        }
        return .reading(GaugeAnalysis(
            reading: reading,
            confidence: ReadingThresholds.confidence(
                needle: needle.confidence, marks: fit.marks.count, agreement: agreement,
                deviation: fit.deviation),
            calibration: calibration, needle: needle, dial: dial))
    }

    private func findNeedle(
        in image: CGImage, _ calibration: GaugeCalibration
    ) async throws -> NeedleDetection? {
        let needle = try await needleFinder.findNeedle(
            in: image, center: calibration.center, radius: calibration.radius)
        try Task.checkCancellation()
        return needle
    }
}

extension GaugeCalibration {
    /// The dial's box gives the centre and radius, and every label a mark, right or wrong.
    /// The unit is empty if it was not read. `nil` without a usable box.
    fileprivate init?(_ dial: DialObservation, imageWidth: Double, imageHeight: Double) {
        guard let box = dial.bounds else { return nil }
        let width = (box.maxX - box.minX) * imageWidth
        let height = (box.maxY - box.minY) * imageHeight
        guard width > 0, height > 0, width.isFinite, height.isFinite else { return nil }
        let center = NormalizedPoint(
            x: (box.minX + box.maxX) / 2, y: (box.minY + box.maxY) / 2)
        self.init(
            center: center, radius: (width + height) / 4 / imageWidth, unit: dial.unit ?? "",
            marks: dial.labels.map { label in
                // Pixels, because normalized coordinates are distorted unless the image is square.
                let x = (label.position.x - center.x) * imageWidth
                let y = (label.position.y - center.y) * imageHeight
                return ScaleMark(
                    value: label.value,
                    angle: GaugeAngle.normalized(atan2(x, -y) * 180 / .pi))
            })
    }
}

extension DialObservation {
    /// Whether the scale is known to stop at this value, on one side or the other.
    fileprivate func isEndOfScale(_ value: Double) -> Bool {
        let values = labels.map(\.value) + [minimum, maximum].compactMap { $0 }
        return minimum != nil && value == values.min() || maximum != nil && value == values.max()
    }
}
