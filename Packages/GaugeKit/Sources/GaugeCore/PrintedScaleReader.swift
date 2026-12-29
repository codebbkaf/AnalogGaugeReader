import CoreGraphics
import Foundation

/// What can be said about a scale of which some numbers are already known.
public struct ScaleDescription: Sendable, Hashable {
    public var unit: String?
    public var minimum: Double?
    public var maximum: Double?

    public init(unit: String? = nil, minimum: Double? = nil, maximum: Double? = nil) {
        self.unit = unit
        self.minimum = minimum
        self.maximum = maximum
    }
}

/// Answers short questions about a dial. `MLXDialReader` does so with the vision model.
public protocol ScaleDescribing: Sendable {
    /// - Parameters:
    ///   - numbers: Some numbers of the scale in question, lowest first.
    ///   - needsMaximum: The highest number matters most; otherwise the unit and the lowest do.
    func describeScale(
        with numbers: [Double], needsMaximum: Bool, in image: CGImage
    ) async throws -> ScaleDescription
}

/// Reads a dial from the positions of its printed numbers, which takes a fraction of a second.
///
/// The vision model is asked only for what is still missing, with a short question, and reads
/// the whole dial, which is slow, only if too few numbers were found.
public struct PrintedScaleReader: DialReading {
    public typealias Model = DialReading & ScaleDescribing

    private let model: any Model
    private let needleFinder: any NeedleFinding
    private let findWords: @Sendable (CGImage) async throws -> [PrintedText]

    public init(model: any Model) {
        self.init(model: model, findWords: TextFinder.words)
    }

    /// Reads only what is printed clearly: what needs the vision model stays unknown.
    ///
    /// - Parameter needleFinder: Should be the one that the pipeline uses, because where the
    ///   needle is decides which end of the scale matters.
    public init(withoutModel needleFinder: any NeedleFinding) {
        self.init(model: NoModel(), needleFinder: needleFinder, findWords: TextFinder.words)
    }

    /// For tests, with any source of text.
    init(
        model: any Model, needleFinder: any NeedleFinding = NeedleDetector(),
        findWords: @escaping @Sendable (CGImage) async throws -> [PrintedText]
    ) {
        self.model = model
        self.needleFinder = needleFinder
        self.findWords = findWords
    }

    public func readDial(in image: CGImage) async throws -> DialObservation {
        let words = try await findWords(image)
        try Task.checkCancellation()
        let numbers = words.flatMap { word in
            word.numbers.map { PrintedNumber(value: $0, x: word.x, y: word.y) }
        }
        let scales = CircularScale.find(
            in: numbers, width: Double(image.width), height: Double(image.height))
        let (width, height) = (Double(image.width), Double(image.height))
        guard let circle = scales.first, let first = circle.numbers.first,
              let last = circle.numbers.last
        else {
            if let dial = try await dialFromScalePoints(in: image, numbers: numbers, words: words) {
                return dial
            }
            return try await model.readDial(in: image)
        }

        var center = DialCenter.find(in: image, near: circle) ?? (circle.x, circle.y)
        // Numbers are usually printed at about 70% of the dial's radius.
        var radius = circle.radius * 1.4
        var isAtPivot = false
        let needle = try await needleFinder.findNeedle(
            in: image, center: NormalizedPoint(x: center.x / width, y: center.y / height),
            radius: radius / width)
        // The circle through the numbers is not always centred on the needle: on a dial whose
        // numbers cover only a short arc, its centre is far off. A pivot that a model saw is
        // better, however unsure the model was, unless it belongs to something else.
        if let pivot = needle?.pivot,
           case let point = (x: pivot.x * width, y: pivot.y * height),
           (0...width).contains(point.x), (0...height).contains(point.y),
           hypot(point.x - center.x, point.y - center.y) < radius {
            center = point
            isAtPivot = true
            let distances = circle.numbers.map { hypot($0.x - point.x, $0.y - point.y) }.sorted()
            radius = distances[distances.count / 2] * 1.4
        }
        // The needle's angle is seen from the centre, so the numbers' angles must be too, and
        // values that were not printed go where the numbers put them as seen from there.
        let scale = isAtPivot ? circle.seen(from: center) : circle
        var dial = DialObservation(
            bounds: NormalizedRect(
                minX: (center.x - radius) / width, minY: (center.y - radius) / height,
                maxX: (center.x + radius) / width, maxY: (center.y + radius) / height),
            labels: scale.numbers.map {
                ScaleLabel(value: $0.value, position: NormalizedPoint(x: $0.x / width, y: $0.y / height))
            })

        let printed = Self.units(in: words)
        let others = scales.dropFirst()
        dial.unit = Self.graduation(in: words) ?? others.lazy
            .compactMap { PairedUnits.unit(of: circle, besides: $0, printed: printed) }.first
            ?? (printed.count == 1 && others.isEmpty ? printed.first : nil)

        // A needle beyond the numbers that were found needs to know where the scale ends.
        var beyond = needle.flatMap { scale.stepsBeyondNumbers(ofNeedleAt: $0.angle) }
        if let needle, let end = scale.fullTurn {
            // There is no end to look for, only numbers missing between the last and the first.
            dial.labels = scale.closed(at: end, around: needle.angle)
                .map { scale.label($0.value, at: $0.angle, width, height) }
            beyond = nil
        }
        let side = beyond?.side
        // A needle at rest is often a little outside the scale. Further out, it is more likely
        // that a number was missed, so then an end has to be a number beyond the needle.
        let isAtRest = (beyond?.steps ?? 0) < 0.25
        // Nearly every scale that can start at 0 does, and the model is less sure of that.
        if side == .below, first.value == 0, isAtRest {
            dial.minimum = 0
        } else if let beyond, side == .below, first.value > 0, scale.canEnd(at: 0),
                  beyond.steps < first.value / scale.step + 0.25 {
            dial.minimum = 0
            dial.labels.insert(scale.label(0, width, height), at: 0)
        }
        guard dial.unit == nil || side != nil && dial.minimum == nil else { return dial }

        let answer: ScaleDescription
        do {
            answer = try await model.describeScale(
                with: scale.numbers.map(\.value), needsMaximum: side == .above, in: image)
        } catch {
            try Task.checkCancellation()
            // The numbers are still good for a reading, or for calibrating by hand.
            return dial
        }
        // The model makes up a unit such as "mph" if none is printed, so be strict.
        if dial.unit == nil, let unit = answer.unit, GaugeUnit.known.contains(unit),
           printed.isEmpty || printed.contains(unit) {
            dial.unit = unit
        }
        if side == .below, dial.minimum == nil, let value = answer.minimum, scale.canEnd(at: value),
           value < first.value || isAtRest {
            dial.minimum = value
            if value < first.value { dial.labels.insert(scale.label(value, width, height), at: 0) }
        }
        if side == .above, let value = answer.maximum, scale.canEnd(at: value),
           value > last.value || isAtRest {
            dial.maximum = value
            if value > last.value { dial.labels.append(scale.label(value, width, height)) }
        }
        // Some scales go on for a few divisions after their last number. Even spacing gives the
        // value there, whether or not a number was missed.
        if let beyond, beyond.side == .above, dial.maximum == nil, beyond.steps < 0.6 {
            let next = last.value + scale.step
            if abs(scale.slope) * (next - first.value) < ReadingThresholds.maximumSweep {
                dial.labels.append(scale.label(next, width, height))
            }
        }
        return dial
    }

    /// For a dial with too few clear numbers to make a scale, such as one with flags over some
    /// of them: a needle model that marks the scale itself needs only two numbers.
    private func dialFromScalePoints(
        in image: CGImage, numbers: [PrintedNumber], words: [PrintedText]
    ) async throws -> DialObservation? {
        let (width, height) = (Double(image.width), Double(image.height))
        guard let needle = try await needleFinder.findNeedle(
                  in: image, center: NormalizedPoint(x: 0.5, y: 0.5),
                  radius: 0.45 * min(width, height) / width),
              let pivot = needle.pivot, let points = needle.scalePoints,
              (0...1).contains(pivot.x), (0...1).contains(pivot.y)
        else { return nil }
        try Task.checkCancellation()
        func pixels(_ point: NormalizedPoint) -> (x: Double, y: Double) {
            (point.x * width, point.y * height)
        }
        let center = pixels(pivot)
        guard let scale = ScalePointScale(
            pivot: center, points: points.map(pixels), numbers: numbers)
        else { return nil }
        let printed = Self.units(in: words)
        return DialObservation(
            bounds: NormalizedRect(
                minX: (center.x - scale.radius) / width, minY: (center.y - scale.radius) / height,
                maxX: (center.x + scale.radius) / width, maxY: (center.y + scale.radius) / height),
            unit: Self.graduation(in: words) ?? (printed.count == 1 ? printed.first : nil),
            minimum: scale.minimum, maximum: scale.maximum,
            labels: scale.labels.map {
                ScaleLabel(value: $0.value, position: NormalizedPoint(x: $0.x / width, y: $0.y / height))
            })
    }

    /// The value of one division, such as "0.01 mm" on a dial indicator. Its numbers count
    /// divisions, so taking "mm" for their unit would be wrong by a factor of 100.
    private static func graduation(in words: [PrintedText]) -> String? {
        words.lazy.compactMap { word in
            word.text.replacing(",", with: ".").wholeMatch(of: /(0\.0*[125])\s*mm/.ignoresCase())
                .map { "× \($0.1) mm" }
        }.first
    }

    /// Units that are certainly printed on the dial.
    private static func units(in words: [PrintedText]) -> Set<String> {
        Set(words.compactMap { word in
            let text = word.text.trimmingCharacters(in: CharacterSet(charactersIn: "()[].,:;"))
            // The "cm²" after the slash is small and often misread.
            if text.lowercased().hasPrefix("kg/") || text.lowercased().hasPrefix("kgf") {
                return "kgf/cm²"
            }
            // Single letters other than units in degrees are too often something else.
            guard text.count > 1 || text == "%" else { return nil }
            let unit = GaugeUnit.normalized(text)
            return GaugeUnit.known.contains(unit) ? unit : nil
        })
    }
}

private struct NoModel: DialReading, ScaleDescribing {
    func readDial(in image: CGImage) async throws -> DialObservation { DialObservation() }

    func describeScale(
        with numbers: [Double], needsMaximum: Bool, in image: CGImage
    ) async throws -> ScaleDescription { ScaleDescription() }
}

extension CircularScale {
    fileprivate enum Side { case below, above }

    /// The same numbers seen from another point, such as a pivot that a model found: their
    /// angles from there, extended in proportion to the values, on a circle at their typical
    /// distance. The fit's deviation is kept.
    fileprivate func seen(from center: (x: Double, y: Double)) -> CircularScale {
        guard center != (x, y), numbers.count >= 2 else { return self }
        var angles: [Double] = []
        for number in numbers {
            let angle = atan2(number.x - center.x, center.y - number.y) * 180 / .pi
            // Neighbouring numbers are less than half a turn apart.
            angles.append(angles.last.map { $0 + (angle - $0).remainder(dividingBy: 360) } ?? angle)
        }
        let values = numbers.map(\.value)
        let count = Double(values.count)
        let (meanValue, meanAngle) = (values.reduce(0, +) / count, angles.reduce(0, +) / count)
        var (covariance, variance) = (0.0, 0.0)
        for (value, angle) in zip(values, angles) {
            covariance += (value - meanValue) * (angle - meanAngle)
            variance += (value - meanValue) * (value - meanValue)
        }
        guard variance > 0 else { return self }
        var seen = self
        (seen.x, seen.y) = center
        seen.slope = covariance / variance
        seen.zero = meanAngle - seen.slope * meanValue
        let distances = numbers.map { hypot($0.x - center.x, $0.y - center.y) }.sorted()
        seen.radius = distances[distances.count / 2]
        return seen
    }

    /// How far the needle is outside the numbers that were found, in steps between numbers.
    /// `nil` if it is between the lowest and the highest.
    fileprivate func stepsBeyondNumbers(
        ofNeedleAt angle: Double
    ) -> (side: Side, steps: Double)? {
        guard let first = numbers.first, let last = numbers.last else { return nil }
        let direction = slope < 0 ? -1.0 : 1.0
        // Where the numbers are, not where they should be, because the reading uses that too.
        let start = position(of: first)
        let sweep = GaugeAngle.normalized(direction * (position(of: last) - start))
        let offset = GaugeAngle.normalized(direction * (angle - start))
        guard offset > sweep else { return nil }
        let (above, below) = (offset - sweep, 360 - offset)
        let degreesPerStep = abs(slope) * step
        return above < below
            ? (.above, above / degreesPerStep) : (.below, below / degreesPerStep)
    }

    /// Whether the scale can end here: in step with the other numbers, at most three numbers
    /// missing, and still within one turn.
    fileprivate func canEnd(at value: Double) -> Bool {
        guard let first = numbers.first, let last = numbers.last, step > 0 else { return false }
        let missing = value < first.value ? (first.value - value) / step
            : value > last.value ? (value - last.value) / step : 0
        let isInRange = value <= first.value || value >= last.value
        let range = max(last.value, value) - min(first.value, value)
        return isInRange && missing <= 3.01 && abs(missing - missing.rounded()) < 0.01
            && abs(slope) * range <= 361
    }

    /// The value that shares its place with 0 if the scale goes all the way round, as on a dial
    /// indicator. Such a scale has 0 at the top, where others have numbers from their middle.
    fileprivate var fullTurn: Double? {
        guard let first = numbers.first, let last = numbers.last, first.value >= 0, step > 0,
              abs(zero.remainder(dividingBy: 360)) < 30 else { return nil }
        let turn = 360 / abs(slope)
        let power = pow(10, (log10(turn) - 0.1).rounded(.down))
        return [1, 2, 5, 10].map { $0 * power }.first { end in
            let steps = end / step
            return abs(turn / end - 1) < 0.06 && end > last.value
                && abs(steps - steps.rounded()) < 0.01
        }
    }

    /// The numbers of a scale that goes all the way round, with the missing ones between the
    /// last and the first put in, and cut open on the side away from the needle.
    fileprivate func closed(at end: Double, around needle: Double) -> [(value: Double, angle: Double)] {
        guard let first = numbers.first, let last = numbers.last else { return [] }
        let (start, stop) = (position(of: last), position(of: first))
        let direction = slope < 0 ? -1.0 : 1.0
        let space = GaugeAngle.normalized(direction * (stop - start))
        let range = end - last.value + first.value
        let count = Int((range / step).rounded())
        // Includes both the last number and, one turn later, the first.
        let filled = (0...count).map { index in
            let fraction = Double(index) / Double(count)
            return (value: last.value + fraction * range, angle: start + direction * fraction * space)
        }
        let known = numbers.map { (value: $0.value, angle: position(of: $0)) }

        let offset = GaugeAngle.normalized(direction * (needle - start))
        let isInUpperHalf = if offset <= space {
            last.value + offset / space * range <= end
        } else {
            GaugeAngle.normalized(direction * (needle - zero)) > 180
        }
        // A scale has to have a gap, so what is near the cut is left out.
        let reach = end * ReadingThresholds.maximumSweep / 360
        let margin = step / 2
        if isInUpperHalf {
            return known.dropLast().filter { $0.value > end - reach }
                + filled.filter { $0.value < end + margin }
        }
        return filled.map { (value: $0.value - end, angle: $0.angle) }.filter { $0.value > -margin }
            + known.dropFirst().filter { $0.value < reach }
    }

    /// Direction from the centre in which a number was found.
    private func position(of number: PrintedNumber) -> Double {
        atan2(number.x - x, y - number.y) * 180 / .pi
    }

    fileprivate func label(_ value: Double, _ width: Double, _ height: Double) -> ScaleLabel {
        label(value, at: angle(of: value), width, height)
    }

    fileprivate func label(
        _ value: Double, at angle: Double, _ width: Double, _ height: Double
    ) -> ScaleLabel {
        let radians = angle * .pi / 180
        return ScaleLabel(
            value: value,
            position: NormalizedPoint(
                x: (x + radius * sin(radians)) / width, y: (y - radius * cos(radians)) / height))
    }
}
