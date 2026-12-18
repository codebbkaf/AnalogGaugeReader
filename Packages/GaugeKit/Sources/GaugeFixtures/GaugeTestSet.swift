import GaugeCore

public enum GaugeTestSet {
    /// The fixed set that accuracy is measured on. Do not change it to improve a result:
    /// numbers recorded in `progress.txt` and `docs/evaluation.md` refer to these images.
    public static let standard = make(count: 72, seed: 20_261_218)

    /// Varied, in-range gauges. Every option of every property is used about equally often.
    public static func make(count: Int, seed: UInt64) -> [GaugeParameters] {
        var generator = SeededGenerator(seed: seed)

        /// The options repeated to `count` items, in random order.
        func deck<Option>(_ options: [Option]) -> [Option] {
            (0..<count).map { options[$0 % options.count] }.shuffled(using: &generator)
        }
        /// Random numbers spread evenly over the range, in random order.
        func spread(_ range: ClosedRange<Double>) -> [Double] {
            (0..<count).map { index in
                let position = (Double(index) + .random(in: 0..<1, using: &generator)) / Double(count)
                return range.lowerBound + (range.upperBound - range.lowerBound) * position
            }.shuffled(using: &generator)
        }

        let scales = deck(self.scales)
        let sizes = deck([(512, 512), (640, 480), (480, 640), (768, 768)])
        let radii = spread(0.33...0.44)
        let offsetsX = spread(-1...1)
        let offsetsY = spread(-1...1)
        let sweeps = deck([180.0, 220, 270, 270, 290])
        let tilts = spread(-5...5)
        let needles = spread(0...1)
        let needleColors = deck([0, 1, 2, 3])
        let needleWidths = spread(0.025...0.07)
        let tails = deck([0, 0.15, 0.25, 0.35])
        let dark = deck([false, true])
        let backgrounds = spread(0.2...0.9)
        let noises = deck([0, 0.02, 0.04, 0.07])
        let brightnesses = spread(0.5...1.25)
        let blurs = deck([0, 0.8, 1.5, 2.2])

        return (0..<count).map { index in
            var gauge = GaugeParameters()
            (gauge.width, gauge.height) = sizes[index]
            let (width, height) = (Double(gauge.width), Double(gauge.height))
            let radius = radii[index] * min(width, height)
            gauge.radius = radius / width
            // Keep the whole bezel, 1.08 radii, inside the image.
            gauge.center = NormalizedPoint(
                x: 0.5 + offsetsX[index] * (0.5 - 1.08 * radius / width),
                y: 0.5 + offsetsY[index] * (0.5 - 1.08 * radius / height))
            gauge.scale = scales[index]
            gauge.sweep = sweeps[index]
            // The gap is at the bottom, give or take a slightly tilted dial.
            gauge.startAngle = GaugeAngle.normalized(360 - gauge.sweep / 2 + tilts[index])
            gauge.needleFraction = needles[index]
            gauge.isDark = dark[index]
            let colors: [GaugeColor] = gauge.isDark
                ? [.white, .red, .orange, .yellow] : [.black, .red, .orange, .blue]
            gauge.needleColor = colors[needleColors[index]]
            gauge.needleWidth = needleWidths[index]
            gauge.needleTail = tails[index]
            gauge.background = backgrounds[index]
            gauge.noise = noises[index]
            gauge.brightness = brightnesses[index]
            gauge.blur = blurs[index]
            gauge.seed = generator.next()
            return gauge
        }
    }

    private static let scales: [GaugeScale] = [
        scale(0, 10, 10, 5, "bar"), scale(-1, 5, 6, 5, "bar"), scale(0, 6, 6, 5, "bar"),
        scale(0, 1, 5, 4, "MPa"), scale(0, 1.6, 8, 4, "MPa"), scale(0, 250, 5, 5, "kPa"),
        scale(0, 160, 8, 4, "psi"), scale(0, 60, 6, 5, "psi"), scale(0, 100, 10, 5, "°C"),
        scale(-20, 120, 7, 4, "°C"), scale(-30, 50, 8, 5, "°C"), scale(0, 400, 8, 5, "V"),
    ]

    private static func scale(
        _ minimum: Double, _ maximum: Double, _ major: Int, _ minor: Int, _ unit: String
    ) -> GaugeScale {
        GaugeScale(
            minimum: minimum, maximum: maximum, majorDivisions: major, minorDivisions: minor,
            unit: unit)
    }
}
