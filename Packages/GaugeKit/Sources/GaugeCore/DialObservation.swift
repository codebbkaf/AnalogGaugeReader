/// A rectangle in normalized image coordinates, with `min < max` on both axes.
public struct NormalizedRect: Codable, Sendable, Hashable {
    public var minX: Double
    public var minY: Double
    public var maxX: Double
    public var maxY: Double

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }
}

/// A number printed on the dial and where it is in the image.
public struct ScaleLabel: Codable, Sendable, Hashable {
    public var value: Double
    public var position: NormalizedPoint

    public init(value: Double, position: NormalizedPoint) {
        self.value = value
        self.position = position
    }
}

/// What was read from the dial face, without the needle.
///
/// Anything that was missing or unusable is `nil` or left out, never guessed.
public struct DialObservation: Codable, Sendable, Hashable {
    /// The box around the dial.
    public var bounds: NormalizedRect?
    /// Normalized with `GaugeUnit.normalized`.
    public var unit: String?
    public var minimum: Double?
    public var maximum: Double?
    /// Numbers that were seen. `PrintedScaleReader` also adds the ends of the scale when it
    /// knows their values, at the place where the other numbers put them.
    public var labels: [ScaleLabel]

    public init(
        bounds: NormalizedRect? = nil,
        unit: String? = nil,
        minimum: Double? = nil,
        maximum: Double? = nil,
        labels: [ScaleLabel] = []
    ) {
        self.bounds = bounds
        self.unit = unit
        self.minimum = minimum
        self.maximum = maximum
        self.labels = labels
    }
}
