import Foundation
import GaugeCore
import GaugeFixtures
import ImageIO
import Testing

@Suite struct GaugeFixtureTests {
    /// Reference answers worked out by hand, not derived from the generator's own formulas.
    @Test func answersForAKnownGauge() throws {
        var gauge = GaugeParameters()
        gauge.scale = GaugeScale(
            minimum: -1, maximum: 5, majorDivisions: 6, minorDivisions: 5, unit: "bar")
        gauge.needleFraction = 0.25
        let fixture = GaugeFixture(gauge)

        #expect(fixture.calibration.center == NormalizedPoint(x: 0.5, y: 0.5))
        #expect(fixture.calibration.radius == 0.42)
        #expect(fixture.calibration.unit == "bar")
        #expect(fixture.calibration.marks.map(\.angle) == [225, 270, 315, 0, 45, 90, 135])
        // Exact, because a zero mark that is slightly negative is printed as "-0".
        #expect(fixture.calibration.marks.map(\.value) == [-1, 0, 1, 2, 3, 4, 5])
        #expect(fixture.needleAngle == 292.5)
        #expect(fixture.reading
            == GaugeReading(value: 0.5, unit: "bar", needleAngle: 292.5, isOutOfRange: false))
    }

    @Test(arguments: [(1.1, 10.0), (-0.1, 0.0), (1.2, 0.0)])
    func needleOffTheScale(fraction: Double, expected: Double) throws {
        var gauge = GaugeParameters()
        gauge.needleFraction = fraction
        let reading = try #require(gauge.reading)
        #expect(reading.value == expected)
        #expect(reading.isOutOfRange)
        #expect(try gauge.calibration.reading(atAngle: reading.needleAngle) == reading)
    }

    @Test func dialWithoutNeedle() {
        var gauge = GaugeParameters()
        gauge.needleFraction = nil
        let fixture = GaugeFixture(gauge)
        #expect(fixture.needleAngle == nil)
        #expect(fixture.reading == nil)
        #expect(fixture.pixels != GaugeFixture(GaugeParameters()).pixels)
    }

    /// Finds the needle by comparing images with and without it, so a mirrored, flipped or
    /// wrongly rotated drawing cannot pass.
    @Test(arguments: GaugeTestSet.standard)
    func drawnNeedlePointsAtTheStatedAngle(gauge: GaugeParameters) throws {
        var clean = gauge
        (clean.noise, clean.blur, clean.brightness) = (0, 0, 1)
        var empty = clean
        empty.needleFraction = nil
        let with = GaugeFixture(clean)
        let without = GaugeFixture(empty)

        let radius = clean.radius * Double(clean.width)
        var (sumX, sumY) = (0.0, 0.0)
        for y in 0..<clean.height {
            for x in 0..<clean.width {
                let dx = Double(x) + 0.5 - clean.center.x * Double(clean.width)
                let dy = Double(y) + 0.5 - clean.center.y * Double(clean.height)
                // Only the tip reaches this far out; the tail ends at 0.35.
                guard dx * dx + dy * dy > pow(0.4 * radius, 2) else { continue }
                let offset = (y * clean.width + x) * 4
                let change = (0..<3).reduce(0) {
                    $0 + abs(Int(with.pixels[offset + $1]) - Int(without.pixels[offset + $1]))
                }
                sumX += dx * Double(min(change, 60))
                sumY += dy * Double(min(change, 60))
            }
        }
        #expect(hypot(sumX, sumY) > 0)
        let measured = atan2(sumX, -sumY) * 180 / .pi
        let error = (measured - (try #require(with.needleAngle))).remainder(dividingBy: 360)
        #expect(abs(error) < 0.5, "off by \(error)°")
    }

    @Test(arguments: GaugeTestSet.standard)
    func numberedTicksAreAtTheStatedAngles(gauge: GaugeParameters) {
        var clean = gauge
        (clean.noise, clean.blur, clean.brightness, clean.needleFraction) = (0, 0, 1, nil)
        let fixture = GaugeFixture(clean)

        func level(angle: Double) -> Int {
            // Only numbered ticks extend inwards to 0.845 radii.
            let distance = 0.845 * clean.radius * Double(clean.width)
            let x = clean.center.x * Double(clean.width) + distance * sin(angle * .pi / 180)
            let y = clean.center.y * Double(clean.height) - distance * cos(angle * .pi / 180)
            return Int(fixture.pixels[(Int(y) * clean.width + Int(x)) * 4])
        }
        for mark in fixture.calibration.marks {
            #expect(abs(level(angle: mark.angle) - level(angle: mark.angle + 3)) > 100)
        }
    }

    @Test func eachAppearanceSettingChangesTheImage() {
        let base = GaugeFixture(GaugeParameters()).pixels
        let changes: [(String, (inout GaugeParameters) -> Void)] = [
            ("maximum", { $0.scale.maximum = 20 }), ("sweep", { $0.sweep = 180 }),
            ("needle color", { $0.needleColor = .red }), ("needle width", { $0.needleWidth = 0.08 }),
            ("needle tail", { $0.needleTail = 0.3 }), ("dark", { $0.isDark = true }),
            ("noise", { $0.noise = 0.05 }), ("brightness", { $0.brightness = 0.6 }),
            ("blur", { $0.blur = 2 }),
        ]
        for (name, change) in changes {
            var gauge = GaugeParameters()
            change(&gauge)
            #expect(GaugeFixture(gauge).pixels != base, "\(name)")
        }
    }

    @Test func noiseBrightnessAndBlurHaveTheStatedStrength() {
        // A corner of the plain background.
        func corner(_ change: (inout GaugeParameters) -> Void) -> (mean: Double, deviation: Double) {
            var gauge = GaugeParameters()
            gauge.background = 0.5
            change(&gauge)
            let fixture = GaugeFixture(gauge)
            let values = (0..<40).flatMap { y in
                (0..<40).map { Double(fixture.pixels[(y * gauge.width + $0) * 4]) }
            }
            let mean = values.reduce(0, +) / Double(values.count)
            let variance = values.reduce(0) { $0 + pow($1 - mean, 2) } / Double(values.count)
            return (mean, variance.squareRoot())
        }
        #expect(abs(corner { _ in }.mean - 127.5) < 1)
        #expect(abs(corner { $0.brightness = 0.6 }.mean - 76.5) < 1)
        #expect(abs(corner { $0.blur = 2 }.mean - 127.5) < 1)
        #expect(abs(corner { $0.noise = 0.05 }.mean - 127.5) < 1.5)
        #expect(abs(corner { $0.noise = 0.05 }.deviation - 12.75) < 1.5)
    }
}

@Suite struct GaugeTestSetTests {
    @Test func sameSeedGivesSameParametersAndPixels() {
        let first = GaugeTestSet.make(count: 72, seed: 20_261_218)
        #expect(first == GaugeTestSet.standard)
        #expect(first != GaugeTestSet.make(count: 72, seed: 1))
        for gauge in first {
            #expect(GaugeFixture(gauge).pixels == GaugeFixture(gauge).pixels)
        }
    }

    @Test func noiseDependsOnSeed() {
        var gauge = GaugeParameters()
        gauge.noise = 0.05
        var other = gauge
        other.seed = 1
        #expect(GaugeFixture(gauge).pixels != GaugeFixture(other).pixels)
    }

    @Test func standardSetIsVaried() {
        let set = GaugeTestSet.standard
        #expect(set.count >= 60)
        #expect(Set(set).count == set.count)
        #expect(Set(set.map(\.scale)).count == 12)
        #expect(Set(set.map(\.sweep)).count == 4)
        #expect(Set(set.map(\.needleColor)).count == 6)
        #expect(Set(set.map(\.needleTail)).count == 4)
        #expect(Set(set.map(\.isDark)).count == 2)
        #expect(Set(set.map(\.noise)).count == 4)
        #expect(Set(set.map(\.blur)).count == 4)
    }

    @Test func noMarkIsPrintedAsNegativeZero() {
        for mark in GaugeTestSet.standard.flatMap(\.marks) where abs(mark.value) < 1e-3 {
            #expect(mark.value == 0 && mark.value.sign == .plus)
        }
    }

    /// The stated reading must agree with the production conversion.
    @Test(arguments: GaugeTestSet.standard)
    func readingMatchesCalibration(gauge: GaugeParameters) throws {
        let expected = try #require(gauge.reading)
        let converted = try gauge.calibration.reading(atAngle: expected.needleAngle)
        #expect(abs(converted.value - expected.value) < 1e-6)
        #expect(!expected.isOutOfRange && !converted.isOutOfRange)
    }

    /// Writes PNG files for viewing. Set `TEST_RUNNER_GAUGE_FIXTURE_OUTPUT=<directory>` when
    /// running `xcodebuild test` to keep the whole standard set.
    @Test func writesPNG() throws {
        let output = ProcessInfo.processInfo.environment["GAUGE_FIXTURE_OUTPUT"]
        let directory = output.map { URL(filePath: $0) }
            ?? FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { if output == nil { try? FileManager.default.removeItem(at: directory) } }

        for (index, gauge) in GaugeTestSet.standard.prefix(output == nil ? 1 : .max).enumerated() {
            let url = directory.appending(path: String(format: "gauge-%02d.png", index))
            try GaugeFixture(gauge).writePNG(to: url)
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == gauge.width && image.height == gauge.height)
            if let reading = gauge.reading, output != nil {
                print(url.lastPathComponent, gauge.scale.minimum, gauge.scale.maximum,
                      reading.value, reading.unit, reading.needleAngle)
            }
        }
    }
}
