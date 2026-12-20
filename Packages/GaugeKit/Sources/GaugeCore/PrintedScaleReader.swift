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
    private let findWords: @Sendable (CGImage) async throws -> [PrintedText]

    public init(model: any Model) {
        self.init(model: model, findWords: TextFinder.words)
    }

    /// For tests, with any source of text.
    init(model: any Model, findWords: @escaping @Sendable (CGImage) async throws -> [PrintedText]) {
        self.model = model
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
        guard let scale = scales.first, let first = scale.numbers.first,
              let last = scale.numbers.last, let pixels = GaugeImage(image)
        else { return try await model.readDial(in: image) }

        let center = DialCenter.find(in: image, near: scale) ?? (scale.x, scale.y)
        // Numbers are usually printed at about 70% of the dial's radius.
        let radius = scale.radius * 1.4
        let (width, height) = (Double(image.width), Double(image.height))
        var dial = DialObservation(
            bounds: NormalizedRect(
                minX: (center.x - radius) / width, minY: (center.y - radius) / height,
                maxX: (center.x + radius) / width, maxY: (center.y + radius) / height),
            labels: scale.numbers.map {
                ScaleLabel(value: $0.value, position: NormalizedPoint(x: $0.x / width, y: $0.y / height))
            })

        let printed = Self.units(in: words)
        let others = scales.dropFirst()
        dial.unit = others.lazy
            .compactMap { PairedUnits.unit(of: scale, besides: $0, printed: printed) }.first
            ?? (printed.count == 1 && others.isEmpty ? printed.first : nil)

        // A needle beyond the numbers that were found needs to know where the scale ends.
        let needle = NeedleDetector().detect(
            in: pixels, center: NormalizedPoint(x: center.x / width, y: center.y / height),
            radius: radius / width)
        let beyond = needle.flatMap { scale.stepsBeyondNumbers(ofNeedleAt: $0.angle) }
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
        return dial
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

extension CircularScale {
    fileprivate enum Side { case below, above }

    /// How far the needle is outside the numbers that were found, in steps between numbers.
    /// `nil` if it is between the lowest and the highest.
    fileprivate func stepsBeyondNumbers(
        ofNeedleAt angle: Double
    ) -> (side: Side, steps: Double)? {
        guard let first = numbers.first, let last = numbers.last else { return nil }
        let direction = slope < 0 ? -1.0 : 1.0
        let start = self.angle(of: first.value)
        let sweep = direction * (self.angle(of: last.value) - start)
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

    fileprivate func label(_ value: Double, _ width: Double, _ height: Double) -> ScaleLabel {
        let radians = angle(of: value) * .pi / 180
        return ScaleLabel(
            value: value,
            position: NormalizedPoint(
                x: (x + radius * sin(radians)) / width, y: (y - radius * cos(radians)) / height))
    }
}
