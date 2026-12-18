import CoreGraphics
import Foundation
import GaugeCore
import GaugeFixtures
import Testing

@testable import GaugeMLX

/// Tests that need no model.
@Suite struct MLXDialReaderTests {
    private static let good = #"{"unit": "bar", "min": 0, "max": 10}"#
    private static let dial = DialObservation(unit: "bar", minimum: 0, maximum: 10)
    private let image = GaugeFixture(GaugeTestSet.standard[0]).cgImage

    /// Gives the responses in order and records the prompts.
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var responses: [Result<String, any Error>]
        private var asked: [String] = []
        var prompts: [String] { lock.withLock { asked } }

        init(_ responses: [Result<String, any Error>]) { self.responses = responses }

        func next(_ prompt: String) throws -> String {
            try lock.withLock {
                asked.append(prompt)
                return try responses.removeFirst().get()
            }
        }
    }

    private func read(_ script: Script) async throws -> DialObservation {
        let reader: any DialReading = MLXDialReader { prompt, _ in try script.next(prompt) }
        return try await reader.readDial(in: image)
    }

    @Test func goodResponseIsNotRetried() async throws {
        let script = Script([.success(Self.good)])
        #expect(try await read(script) == Self.dial)
        #expect(script.prompts == [MLXDialReader.prompt])
    }

    @Test(arguments: [
        ("No gauge.", DialObservationError.noJSON), (#"{"unit": "bar""#, .truncatedJSON),
        (#"{"unit" "bar"}"#, .malformedJSON), (#"{"reading": 3}"#, .noDialData),
    ])
    func unusableResponseIsRetriedOnce(bad: String, error: DialObservationError) async throws {
        let recovering = Script([.success(bad), .success(Self.good)])
        #expect(try await read(recovering) == Self.dial)
        #expect(recovering.prompts == [MLXDialReader.prompt, MLXDialReader.retryPrompt(after: error)])
        #expect(MLXDialReader.retryPrompt(after: error) != MLXDialReader.prompt)

        let failing = Script([.success("Nothing."), .success(bad), .success(Self.good)])
        await #expect(throws: error) { try await read(failing) }
        #expect(failing.prompts.count == 2)
    }

    @Test func modelErrorsAreNotRetried() async {
        let script = Script([.failure(VisionModelError.imageScalingFailed), .success(Self.good)])
        await #expect(throws: VisionModelError.imageScalingFailed) { try await read(script) }
        #expect(script.prompts.count == 1)
    }

    @Test func cancellingPreventsTheRetry() async {
        let script = Script([.success("Nothing."), .success(Self.good)])
        let image = image
        let reader = MLXDialReader { prompt, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return try script.next(prompt)
        }
        await #expect(throws: CancellationError.self) {
            try await Task { try await reader.readDial(in: image) }.value
        }
        #expect(script.prompts.count == 1)
    }

    @Test(arguments: [(512, 384, 1024, 768), (384, 512, 768, 1024), (2000, 1000, 2000, 1000)])
    func onlySmallImagesAreEnlarged(
        width: Int, height: Int, expectedWidth: Int, expectedHeight: Int
    ) async throws {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let reader = MLXDialReader { _, image in
            #expect(image.width == expectedWidth)
            #expect(image.height == expectedHeight)
            return Self.good
        }
        #expect(try await reader.readDial(in: #require(context.makeImage())) == Self.dial)
    }

    @Test func promptShowsTheFormatTheParserReads() throws {
        let filled = MLXDialReader.prompt
            .replacingOccurrences(of: "\"dial\": [x1, y1, x2, y2]", with: "\"dial\": [100, 100, 900, 900]")
            .replacingOccurrences(of: "[x1, y1, x2, y2]", with: "[200, 700, 300, 800]")
            .replacingOccurrences(of: #""unit": "...""#, with: #""unit": "bar""#)
            .replacingOccurrences(of: #""max": number"#, with: #""max": 10"#)
            .replacingOccurrences(of: "number,", with: "0,")
        let expected = DialObservation(
            bounds: NormalizedRect(minX: 0.1, minY: 0.1, maxX: 0.9, maxY: 0.9),
            unit: "bar", minimum: 0, maximum: 10,
            labels: [ScaleLabel(value: 0, position: NormalizedPoint(x: 0.25, y: 0.75))])
        #expect(try DialObservationParser.parse(filled) == expected)
    }
}

private final class TextLog: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    var all: [String] { lock.withLock { texts } }
    func append(_ text: String) { lock.withLock { texts.append(text) } }
}

/// Compares what the model read with what the fixture really shows.
struct DialAccuracy {
    var images = 0
    var parsed = 0
    var retried = 0
    var correctUnits = 0
    var correctRanges = 0
    var printedNumbers = 0
    var foundNumbers = 0
    /// Labels whose value is not printed on the dial.
    var inventedNumbers = 0
    /// Degrees, seen from the true centre of the dial.
    var angleErrors: [Double] = []
    /// Degrees, seen from the centre of the box the model gave, as the app has to do.
    var angleErrorsFromBox: [Double] = []
    /// Distance between the centres of the box and the dial, as a fraction of the radius.
    var centerErrors: [Double] = []

    /// `dial` is `nil` if reading failed, which counts as wrong for everything.
    mutating func add(_ dial: DialObservation?, for gauge: GaugeParameters, retried: Bool) {
        images += 1
        if retried { self.retried += 1 }
        printedNumbers += gauge.marks.count
        guard let dial else { return }
        parsed += 1
        if dial.unit == gauge.scale.unit { correctUnits += 1 }
        if let low = dial.minimum, let high = dial.maximum,
            Self.same(low, gauge.scale.minimum), Self.same(high, gauge.scale.maximum) {
            correctRanges += 1
        }
        let boxCenter = dial.bounds.map {
            NormalizedPoint(x: ($0.minX + $0.maxX) / 2, y: ($0.minY + $0.maxY) / 2)
        }
        if let boxCenter {
            let dx = (boxCenter.x - gauge.center.x) * Double(gauge.width)
            let dy = (boxCenter.y - gauge.center.y) * Double(gauge.height)
            centerErrors.append(hypot(dx, dy) / (gauge.radius * Double(gauge.width)))
        }
        for label in dial.labels {
            guard let mark = gauge.marks.first(where: { Self.same($0.value, label.value) }) else {
                inventedNumbers += 1
                continue
            }
            foundNumbers += 1
            func error(from center: NormalizedPoint) -> Double {
                let angle = Self.angle(of: label.position, from: center, in: gauge)
                let difference = GaugeAngle.normalized(angle - mark.angle)
                return min(difference, 360 - difference)
            }
            angleErrors.append(error(from: gauge.center))
            if let boxCenter { angleErrorsFromBox.append(error(from: boxCenter)) }
        }
    }

    /// Pixels, not normalized units: those are distorted if the image is not square.
    static func angle(
        of point: NormalizedPoint, from center: NormalizedPoint, in gauge: GaugeParameters
    ) -> Double {
        let dx = (point.x - center.x) * Double(gauge.width)
        let dy = (point.y - center.y) * Double(gauge.height)
        return GaugeAngle.normalized(atan2(dx, -dy) * 180 / .pi)
    }

    private static func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }

    var summary: String {
        func rate(_ count: Int, of total: Int) -> String {
            let percent = total == 0 ? 0 : 100 * Double(count) / Double(total)
            return "\(count)/\(total) (" + String(format: "%.1f", percent) + "%)"
        }
        func spread(_ values: [Double], _ unit: String) -> String {
            guard !values.isEmpty else { return "no data" }
            let sorted = values.sorted()
            let middle = sorted.count / 2
            let median = sorted.count.isMultiple(of: 2)
                ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
            let p90 = sorted[Int((0.9 * Double(sorted.count)).rounded(.up)) - 1]
            return String(
                format: "median %.3f, p90 %.3f, max %.3f ", median, p90, sorted[sorted.count - 1])
                + unit + " (n=\(values.count))"
        }
        return """
            JSON success: \(rate(parsed, of: images)), retried: \(retried)
            Unit correct: \(rate(correctUnits, of: images))
            Range correct: \(rate(correctRanges, of: images))
            Printed numbers found: \(rate(foundNumbers, of: printedNumbers)), \
            invented: \(inventedNumbers)
            Label angle error, true centre: \(spread(angleErrors, "degrees"))
            Label angle error, centre of model's box: \(spread(angleErrorsFromBox, "degrees"))
            Centre error: \(spread(centerErrors, "radii"))
            """
    }
}

@Suite struct DialAccuracyTests {
    @Test func perfectAndWrongObservationsAreScored() {
        var gauge = GaugeParameters()
        (gauge.width, gauge.height, gauge.radius) = (640, 480, 0.3)
        func point(_ angle: Double) -> NormalizedPoint {
            let radians = angle * .pi / 180
            return NormalizedPoint(
                x: 0.5 + 0.2 * sin(radians), y: 0.5 - 0.2 * cos(radians) * 640 / 480)
        }
        var dial = DialObservation(
            bounds: NormalizedRect(minX: 0.2, minY: 0.1, maxX: 0.8, maxY: 0.9),
            unit: "bar", minimum: 0, maximum: 10,
            labels: gauge.marks.map { ScaleLabel(value: $0.value, position: point($0.angle)) })
        var accuracy = DialAccuracy()
        accuracy.add(dial, for: gauge, retried: false)
        #expect(accuracy.correctUnits == 1 && accuracy.correctRanges == 1)
        #expect(accuracy.foundNumbers == 11 && accuracy.inventedNumbers == 0)
        #expect(accuracy.angleErrors.allSatisfy { $0 < 1e-6 })
        #expect(accuracy.centerErrors[0] < 1e-9)

        // 225 degrees is drawn at 235; 99 is not printed on the dial.
        dial.labels = [
            ScaleLabel(value: 0, position: point(235)), ScaleLabel(value: 99, position: point(0)),
        ]
        (dial.unit, dial.maximum) = ("psi", 9)
        accuracy = DialAccuracy()
        accuracy.add(dial, for: gauge, retried: true)
        accuracy.add(nil, for: gauge, retried: true)
        #expect(accuracy.correctUnits == 0 && accuracy.correctRanges == 0)
        #expect(accuracy.images == 2 && accuracy.parsed == 1 && accuracy.retried == 2)
        #expect(accuracy.foundNumbers == 1 && accuracy.inventedNumbers == 1)
        #expect(accuracy.printedNumbers == 22)
        #expect(abs(accuracy.angleErrors[0] - 10) < 1e-6)
    }
}

extension VisionModelIntegrationTests {
    /// Measures; it does not require good numbers. Run with
    /// `TEST_RUNNER_GAUGE_DIAL_IMAGES=all` for the whole standard set, or `=development` for
    /// other images, which are the ones to use when changing the prompt.
    @Test func readsDialsOfSyntheticGauges() async throws {
        let environment = ProcessInfo.processInfo.environment
        let standard = GaugeTestSet.standard
        let gauges: [GaugeParameters] = switch environment["GAUGE_DIAL_IMAGES"] {
        case "all": standard
        case "development": GaugeTestSet.make(count: 24, seed: 1)
        // Every sixth image, so that they are not chosen by how well they work.
        default: stride(from: 0, to: standard.count, by: 6).map { standard[$0] }
        }

        let service = VisionModelService(modelDirectory: modelDirectory)
        try await service.load()
        var accuracy = DialAccuracy()
        var report = ""
        let start = ContinuousClock.now
        for (index, gauge) in gauges.enumerated() {
            let responses = TextLog()
            let reader = MLXDialReader { prompt, image in
                let response = try await service.respond(
                    to: prompt, image: image, maxTokens: MLXDialReader.maxTokens)
                responses.append(response.text)
                return response.text
            }
            var dial: DialObservation?
            do {
                dial = try await reader.readDial(in: GaugeFixture(gauge).cgImage)
            } catch let error as DialObservationError {
                report += "\(index): failed, \(error)\n"
            }
            let all = responses.all
            accuracy.add(dial, for: gauge, retried: all.count > 1)
            report += "\(index): \(gauge.scale), \(gauge.width)x\(gauge.height)\n"
            report += all.joined(separator: "\n-- retry --\n") + "\n"
        }
        await service.unload()

        let time = (ContinuousClock.now - start) / gauges.count
        let summary = "DIAL ACCURACY, \(gauges.count) images, \(time) each\n\(accuracy.summary)"
        print(summary)
        if let path = environment["GAUGE_DIAL_REPORT"] {
            try (summary + "\n\n" + report).write(
                toFile: path, atomically: true, encoding: .utf8)
        }
        #expect(gauges.count >= 10)
        #expect(accuracy.images == gauges.count)
        #expect(accuracy.parsed > 0)
    }
}
