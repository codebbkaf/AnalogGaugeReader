import Foundation
import GaugeCore
import GaugeFixtures
import Testing

@Suite struct NeedleDetectorTests {
    private let detector = NeedleDetector()

    @Test func accuracyOnStandardSet() async {
        let statistics = await measure(offsets: [(0, 0)], label: "exact centre")
        #expect(statistics.withinTwoDegrees >= 0.95)
        #expect(statistics.reversed == 0)
        #expect(statistics.confident >= 0.95)
    }

    /// The centre is wrong by 3% of the radius, in four directions per image.
    @Test func accuracyWithCenterOffByThreePercent() async {
        let d = 0.03 * 0.5.squareRoot()
        let statistics = await measure(
            offsets: [(d, d), (-d, d), (d, -d), (-d, -d)], label: "centre off by 3% of radius")
        #expect(statistics.withinTwoDegrees >= 0.95)
        #expect(statistics.reversed == 0)
    }

    /// The same dials as the standard set, with everything but the needle.
    @Test func dialsWithoutNeedleAreNotConfident() throws {
        var highest = 0.0
        for var gauge in GaugeTestSet.standard {
            gauge.needleFraction = nil
            let detection = try detect(GaugeFixture(gauge))
            highest = max(highest, detection?.confidence ?? 0)
        }
        print("NeedleDetector, no needle: highest confidence \(highest)")
        #expect(highest < 0.5)
    }

    @Test(arguments: [0.0, 45, 90, 179.5, 180, 270, 359.8])
    func longTailIsNotTheTip(angle: Double) throws {
        var gauge = GaugeParameters()
        gauge.needleFraction = (angle - gauge.startAngle) / gauge.sweep
        gauge.needleTail = 0.35
        gauge.needleWidth = 0.07
        let detection = try #require(try detect(GaugeFixture(gauge)))
        #expect(abs(difference(detection.angle, angle)) < 0.5)
        #expect((0..<360).contains(detection.angle))
        #expect(detection.confidence >= 0.5)
    }

    /// Strong shading from side to side, as from a lamp beside the gauge.
    @Test func unevenLightingIsTolerated() throws {
        for isDark in [false, true] {
            for hasNeedle in [false, true] {
                var gauge = GaugeParameters()
                gauge.isDark = isDark
                gauge.needleColor = .red
                gauge.needleFraction = hasNeedle ? 0.3 : nil
                let fixture = GaugeFixture(gauge)
                var pixels = fixture.pixels
                for index in pixels.indices where index % 4 != 3 {
                    let x = Double(index / 4 % gauge.width) / Double(gauge.width)
                    pixels[index] = UInt8(Double(pixels[index]) * (0.3 + 0.7 * x))
                }
                let image = try #require(
                    GaugeImage(width: gauge.width, height: gauge.height, pixels: pixels))
                let detection = detector.detect(
                    in: image, center: gauge.center, radius: gauge.radius)
                if let angle = fixture.needleAngle {
                    let found = try #require(detection)
                    #expect(abs(difference(found.angle, angle)) < 1)
                    #expect(found.confidence >= 0.5)
                } else {
                    #expect((detection?.confidence ?? 0) < 0.5)
                }
            }
        }
    }

    /// Photos have far more pixels than the fixtures.
    @Test func largeImageGivesTheSameAnswer() throws {
        var gauge = GaugeParameters()
        (gauge.width, gauge.height) = (1600, 1200)
        gauge.radius = 0.3
        gauge.needleFraction = 0.37
        let fixture = GaugeFixture(gauge)
        let detection = try #require(try detect(fixture))
        #expect(abs(difference(detection.angle, try #require(fixture.needleAngle))) < 0.5)
        #expect(detection.confidence >= 0.5)
    }

    @Test func blankImageHasNoNeedle() throws {
        let image = try #require(
            GaugeImage(width: 100, height: 100, pixels: Array(repeating: 128, count: 40_000)))
        let center = NormalizedPoint(x: 0.5, y: 0.5)
        #expect(detector.detect(in: image, center: center, radius: 0.4) == nil)
    }

    @Test func unusableDialPositionGivesNil() throws {
        let image = try #require(GaugeImage(GaugeFixture(GaugeParameters()).cgImage))
        let center = NormalizedPoint(x: 0.5, y: 0.5)
        for radius in [0, -0.4, 0.001, 50, .nan, .infinity] {
            #expect(detector.detect(in: image, center: center, radius: radius) == nil)
        }
        for x in [-1, 2, Double.nan, .infinity] {
            let outside = NormalizedPoint(x: x, y: 0.5)
            #expect(detector.detect(in: image, center: outside, radius: 0.4) == nil)
        }
        // A dial that is partly outside the image must not crash.
        _ = detector.detect(in: image, center: NormalizedPoint(x: 1, y: 0), radius: 0.42)
    }

    @Test func imageRejectsWrongSizeAndKeepsPixels() throws {
        #expect(GaugeImage(width: 2, height: 2, pixels: [0, 0, 0]) == nil)
        #expect(GaugeImage(width: 0, height: 0, pixels: []) == nil)
        #expect(GaugeImage(width: -1, height: -1, pixels: [0, 0, 0, 0]) == nil)
        let fixture = GaugeFixture(GaugeParameters())
        let image = try #require(GaugeImage(fixture.cgImage))
        #expect((image.width, image.height) == (fixture.width, fixture.height))
        #expect(image.pixels == fixture.pixels)
    }

    // MARK: Helpers

    private struct Statistics {
        /// Fractions of all cases. A missing detection counts as a failure.
        var withinTwoDegrees, confident: Double
        /// Cases that point more than 90° away, such as at the tail.
        var reversed: Int
    }

    private struct Case: Sendable {
        var error, confidence: Double
        var index: Int
    }

    /// Runs the standard set and prints the errors. `offsets` are in dial radii.
    private func measure(offsets: [(x: Double, y: Double)], label: String) async -> Statistics {
        // In parallel, because unoptimized test builds take most of a second per detection.
        var errors = await withTaskGroup(of: [Case].self) { group in
            for (index, gauge) in GaugeTestSet.standard.enumerated() {
                group.addTask { cases(gauge, index: index, offsets: offsets) }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
        errors.sort { $0.error < $1.error }
        let count = Double(errors.count)
        let statistics = Statistics(
            withinTwoDegrees: Double(errors.count { $0.error <= 2 }) / count,
            confident: Double(errors.count { $0.confidence >= 0.5 }) / count,
            reversed: errors.count { $0.error > 90 })
        let mean = errors.reduce(0) { $0 + $1.error } / count
        print("""
            NeedleDetector, \(label): \(errors.count) cases, \
            within 2° \(statistics.withinTwoDegrees * 100)%, mean \(mean)°, \
            median \(errors[errors.count / 2].error)°, p95 \(errors[errors.count * 95 / 100].error)°, \
            max \(errors.last!.error)°, confident \(statistics.confident * 100)%, \
            lowest confidence \(errors.map(\.confidence).min()!)
            """)
        print("  worst:", errors.suffix(4).map { "#\($0.index) \($0.error)° (\($0.confidence))" })
        return statistics
    }

    private func cases(
        _ gauge: GaugeParameters, index: Int, offsets: [(x: Double, y: Double)]
    ) -> [Case] {
        let image = GaugeImage(
            width: gauge.width, height: gauge.height, pixels: GaugeFixture(gauge).pixels)!
        return offsets.map { offset in
            var center = gauge.center
            center.x += offset.x * gauge.radius
            center.y += offset.y * gauge.radius * Double(gauge.width) / Double(gauge.height)
            let found = detector.detect(in: image, center: center, radius: gauge.radius)
            return Case(
                error: found.map { abs(difference($0.angle, gauge.needleAngle!)) } ?? 180,
                confidence: found?.confidence ?? 0, index: index)
        }
    }

    private func detect(_ fixture: GaugeFixture) throws -> NeedleDetection? {
        let image = try #require(GaugeImage(fixture.cgImage))
        return detector.detect(
            in: image, center: fixture.calibration.center, radius: fixture.calibration.radius)
    }

    private func difference(_ a: Double, _ b: Double) -> Double {
        (a - b).remainder(dividingBy: 360)
    }
}
