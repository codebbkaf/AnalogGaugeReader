import GaugeCore

public struct GaugeColor: Codable, Sendable, Hashable {
    /// sRGB components in `0...1`.
    public var red, green, blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let black = GaugeColor(red: 0.08, green: 0.08, blue: 0.08)
    public static let white = GaugeColor(red: 0.95, green: 0.95, blue: 0.95)
    public static let red = GaugeColor(red: 0.82, green: 0.1, blue: 0.1)
    public static let blue = GaugeColor(red: 0.1, green: 0.25, blue: 0.75)
    public static let orange = GaugeColor(red: 0.95, green: 0.5, blue: 0.08)
    public static let yellow = GaugeColor(red: 0.95, green: 0.85, blue: 0.15)
}

/// The numbers printed on a dial.
public struct GaugeScale: Codable, Sendable, Hashable {
    public var minimum: Double
    public var maximum: Double
    /// Number of equal intervals between numbered marks.
    public var majorDivisions: Int
    /// Number of small intervals inside each numbered interval.
    public var minorDivisions: Int
    public var unit: String

    public init(
        minimum: Double, maximum: Double, majorDivisions: Int, minorDivisions: Int, unit: String
    ) {
        self.minimum = minimum
        self.maximum = maximum
        self.majorDivisions = majorDivisions
        self.minorDivisions = minorDivisions
        self.unit = unit
    }
}

/// Everything that determines a synthetic gauge image. Equal parameters give equal pixels.
public struct GaugeParameters: Codable, Sendable, Hashable {
    /// Image size in pixels.
    public var width = 512
    public var height = 512
    /// Centre of the dial.
    public var center = NormalizedPoint(x: 0.5, y: 0.5)
    /// Radius of the dial face, inside the bezel, as a fraction of the image width.
    public var radius = 0.42

    public var scale = GaugeScale(
        minimum: 0, maximum: 10, majorDivisions: 10, minorDivisions: 5, unit: "bar")
    /// Angle of the minimum value, in the `GaugeAngle` convention.
    public var startAngle = 225.0
    /// Degrees travelled clockwise from the minimum to the maximum value.
    public var sweep = 270.0

    /// Needle position: 0 is the minimum, 1 the maximum, anything else is off the scale.
    /// `nil` draws a dial without needle or hub.
    public var needleFraction: Double? = 0.5
    public var needleColor = GaugeColor.black
    /// Width of the needle at the hub, as a fraction of the dial radius.
    public var needleWidth = 0.04
    /// Length of the tail opposite the tip, as a fraction of the dial radius; 0 for none.
    public var needleTail = 0.0

    public var isDark = false
    /// Grey level of the wall behind the gauge, in `0...1`.
    public var background = 0.6

    /// Standard deviation of the sensor noise, as a fraction of full brightness.
    public var noise = 0.0
    /// Multiplies every pixel; 1 leaves the image unchanged.
    public var brightness = 1.0
    /// Gaussian blur sigma in pixels.
    public var blur = 0.0
    /// Selects the noise pattern.
    public var seed: UInt64 = 0

    public init() {}

    /// Needle direction in `[0, 360)`.
    public var needleAngle: Double? {
        needleFraction.map { GaugeAngle.normalized(startAngle + sweep * $0) }
    }

    /// The numbered marks, from minimum to maximum.
    public var marks: [ScaleMark] {
        (0...scale.majorDivisions).map { index in
            let (done, total) = (Double(index), Double(scale.majorDivisions))
            return ScaleMark(
                // Dividing last keeps a zero mark exactly 0; otherwise it can print as "-0".
                value: (scale.minimum * (total - done) + scale.maximum * done) / total,
                angle: GaugeAngle.normalized(startAngle + sweep * done / total))
        }
    }

    public var calibration: GaugeCalibration {
        GaugeCalibration(center: center, radius: radius, unit: scale.unit, marks: marks)
    }

    /// The correct reading, computed from `needleFraction` rather than by `GaugeCalibration`,
    /// so that tests can compare the two. `nil` when there is no needle.
    public var reading: GaugeReading? {
        guard let needleFraction, let needleAngle else { return nil }
        // Off the scale, the correct value is the end that is nearer around the dial.
        let turn = 360 / sweep
        var fraction = needleFraction.truncatingRemainder(dividingBy: turn)
        if fraction < 0 { fraction += turn }
        let isOutOfRange = fraction > 1
        if isOutOfRange { fraction = fraction - 1 < turn - fraction ? 1 : 0 }
        return GaugeReading(
            value: value(at: fraction), unit: scale.unit, needleAngle: needleAngle,
            isOutOfRange: isOutOfRange)
    }

    private func value(at fraction: Double) -> Double {
        scale.minimum * (1 - fraction) + scale.maximum * fraction
    }
}
