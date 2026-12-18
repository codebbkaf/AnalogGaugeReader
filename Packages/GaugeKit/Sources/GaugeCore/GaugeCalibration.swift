/// A numbered position on the dial.
public struct ScaleMark: Codable, Sendable, Hashable {
    public var value: Double
    /// Degrees, using the `GaugeAngle` convention.
    public var angle: Double

    public init(value: Double, angle: Double) {
        self.value = value
        self.angle = angle
    }
}

/// A point in normalized image coordinates: `(0, 0)` is top-left, `(1, 1)` bottom-right.
public struct NormalizedPoint: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Where the dial is in the image and how its angles map to values.
///
/// This is plain data and may be invalid while it is being edited; `reading(atAngle:)`
/// validates the marks.
public struct GaugeCalibration: Codable, Sendable, Hashable {
    public var center: NormalizedPoint
    /// Dial radius as a fraction of the image *width*, so it is unambiguous for
    /// images that are not square.
    public var radius: Double
    public var unit: String
    /// At least two marks, in any order.
    public var marks: [ScaleMark]
    /// An angle known to lie between the last and the first mark, off the scale. `nil` means
    /// that the largest space between marks is the gap, which is wrong if marks are missing.
    public var gapAngle: Double?

    public init(
        center: NormalizedPoint, radius: Double, unit: String, marks: [ScaleMark],
        gapAngle: Double? = nil
    ) {
        self.center = center
        self.radius = radius
        self.unit = unit
        self.marks = marks
        self.gapAngle = gapAngle
    }
}

/// The value indicated by a needle.
public struct GaugeReading: Codable, Sendable, Hashable {
    public var value: Double
    public var unit: String
    /// Needle direction in degrees, in `[0, 360)`.
    public var needleAngle: Double
    /// The needle is in the dial's gap, so `value` is only the nearest end of the scale.
    public var isOutOfRange: Bool

    public init(value: Double, unit: String, needleAngle: Double, isOutOfRange: Bool) {
        self.value = value
        self.unit = unit
        self.needleAngle = needleAngle
        self.isOutOfRange = isOutOfRange
    }
}
