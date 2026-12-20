import CoreGraphics
import Foundation
import GaugeFixtures
import Testing

@testable import GaugeCore

/// Answers with prepared data and records what it was asked.
private final class FakeModel: DialReading, ScaleDescribing, @unchecked Sendable {
    private let lock = NSLock()
    private let description: Result<ScaleDescription, any Error>
    private var questions: [Bool] = []
    private var fullReads = 0
    var askedForMaximum: [Bool] { lock.withLock { questions } }
    var dialReads: Int { lock.withLock { fullReads } }
    static let dial = DialObservation(unit: "from the model")

    init(_ description: Result<ScaleDescription, any Error> = .success(ScaleDescription())) {
        self.description = description
    }

    func readDial(in image: CGImage) async throws -> DialObservation {
        lock.withLock { fullReads += 1 }
        return Self.dial
    }

    func describeScale(
        with numbers: [Double], needsMaximum: Bool, in image: CGImage
    ) async throws -> ScaleDescription {
        lock.withLock { questions.append(needsMaximum) }
        return try description.get()
    }
}

@Suite struct PrintedScaleReaderTests {
    private static func gauge(_ fraction: Double?, minimum: Double = 0) -> GaugeParameters {
        var gauge = GaugeParameters()
        gauge.needleFraction = fraction
        gauge.scale.minimum = minimum
        gauge.scale.majorDivisions = Int(10 - minimum)
        return gauge
    }

    /// The numbers of a gauge, except the ones left out, and more text.
    private static func words(
        of gauge: GaugeParameters, without missing: Set<Double> = [], and more: [String] = ["bar"],
        distance: Double = 0.7
    ) -> [PrintedText] {
        let (width, height) = (Double(gauge.width), Double(gauge.height))
        let center = (x: gauge.center.x * width, y: gauge.center.y * height)
        return gauge.marks.filter { !missing.contains($0.value) }.map { mark in
            let (radians, reach) = (mark.angle * .pi / 180, distance * gauge.radius * width)
            return PrintedText(
                text: "\(Int(mark.value))", x: center.x + reach * sin(radians),
                y: center.y - reach * cos(radians))
        } + more.map { PrintedText(text: $0, x: center.x, y: center.y + 60) }
    }

    private func read(
        _ gauge: GaugeParameters, _ words: [PrintedText], _ model: FakeModel
    ) async throws -> GaugeReadingOutcome {
        try await GaugeReadingPipeline(reader: PrintedScaleReader(model: model) { _ in words })
            .read(GaugeFixture(gauge).cgImage)
    }

    private func reading(_ outcome: GaugeReadingOutcome) -> GaugeReading? {
        if case .reading(let analysis) = outcome { analysis.reading } else { nil }
    }

    @Test func readsWithoutTheModelWhenEverythingIsPrinted() async throws {
        let (gauge, model) = (Self.gauge(0.63), FakeModel())
        let result = reading(try await read(gauge, Self.words(of: gauge), model))
        #expect(abs(try #require(result).value - 6.3) < 0.05)
        #expect(result?.unit == "bar")
        #expect(model.askedForMaximum.isEmpty && model.dialReads == 0)
    }

    @Test func realTextRecognitionReadsAFixture() async throws {
        let (gauge, model) = (Self.gauge(0.63), FakeModel())
        let outcome = try await GaugeReadingPipeline(reader: PrintedScaleReader(model: model))
            .read(GaugeFixture(gauge).cgImage)
        #expect(abs(try #require(reading(outcome)).value - 6.3) < 0.1)
        #expect(model.dialReads == 0)
    }

    @Test func strayNumbersAreIgnored() async throws {
        let (gauge, model) = (Self.gauge(0.63), FakeModel())
        var words = Self.words(of: gauge)
        words += [(3, 40, 40), (7, 470, 250), (2024, 250, 300), (9, 200, 260)].map {
            PrintedText(text: "\($0.0)", x: Double($0.1), y: Double($0.2))
        }
        let result = reading(try await read(gauge, words, model))
        #expect(abs(try #require(result).value - 6.3) < 0.05)
    }

    @Test func theModelReadsTheDialWhenTooFewNumbersAreFound() async throws {
        let (gauge, model) = (Self.gauge(0.63), FakeModel())
        let words = Self.words(of: gauge, without: [0, 1, 2, 3, 4, 5, 6, 7])
        let reader = PrintedScaleReader(model: model) { _ in words }
        #expect(try await reader.readDial(in: GaugeFixture(gauge).cgImage) == FakeModel.dial)
        #expect(model.dialReads == 1)
    }

    @Test func aMissingZeroIsAddedWithoutAsking() async throws {
        let (gauge, model) = (Self.gauge(0.04), FakeModel())
        let result = reading(try await read(gauge, Self.words(of: gauge, without: [0]), model))
        #expect(abs(try #require(result).value - 0.4) < 0.1)
        #expect(result?.isOutOfRange == false)
        #expect(model.askedForMaximum.isEmpty)
    }

    @Test func aMissingMaximumComesFromTheModel() async throws {
        let (gauge, model) = (Self.gauge(0.96), FakeModel(.success(.init(maximum: 10))))
        let result = reading(try await read(gauge, Self.words(of: gauge, without: [10]), model))
        #expect(abs(try #require(result).value - 9.6) < 0.1)
        #expect(model.askedForMaximum == [true])
    }

    /// −2 and −1 were missed, and the model wrongly says that the scale starts at 0. Reporting 0
    /// would be a confident mistake.
    @Test func aNeedleFarBeyondTheNumbersIsNotGivenTheLastNumber() async throws {
        let gauge = Self.gauge(0.07, minimum: -2)
        let model = FakeModel(.success(.init(unit: "bar", minimum: 0)))
        let outcome = try await read(gauge, Self.words(of: gauge, without: [-2, -1]), model)
        guard case .needsCalibration(let partial) = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(partial.reason == .needleBeyondMarks)
    }

    @Test func aNeedleRestingJustBelowZeroReadsZero() async throws {
        let (gauge, model) = (Self.gauge(-0.015), FakeModel())
        let result = reading(try await read(gauge, Self.words(of: gauge), model))
        #expect(result?.value == 0 && result?.isOutOfRange == true)
        #expect(model.askedForMaximum.isEmpty)
    }

    @Test func readsDivisionsAfterTheLastNumber() async throws {
        let (gauge, model) = (Self.gauge(0.94), FakeModel(.success(.init(maximum: 9))))
        let result = reading(try await read(gauge, Self.words(of: gauge, without: [10]), model))
        #expect(abs(try #require(result).value - 9.4) < 0.1)
        #expect(result?.isOutOfRange == false)
    }

    /// A dial indicator: 0 and 100 are the same place, at the top, and some numbers were missed.
    @Test(arguments: [(85.4, [0, 90]), (96, [90]), (3, [0, 10]), (42, [0, 90])] as [(Double, Set<Double>)])
    func readsAScaleThatGoesAllTheWayRound(value: Double, missing: Set<Double>) async throws {
        var gauge = GaugeParameters()
        gauge.startAngle = 0
        gauge.sweep = 359.9
        gauge.scale = GaugeScale(
            minimum: 0, maximum: 100, majorDivisions: 10, minorDivisions: 10, unit: "")
        gauge.needleFraction = value / 100
        let model = FakeModel()
        let words = Self.words(of: gauge, without: missing.union([100]), and: ["0.01mm", "mm"])
        let result = reading(try await read(gauge, words, model))
        #expect(abs(try #require(result).value - value) < 0.5)
        #expect(result?.unit == "× 0.01 mm" && result?.isOutOfRange == false)
        #expect(model.askedForMaximum.isEmpty)
    }

    @Test(arguments: [("kPa", ["kPa", "bar"], "kPa"), ("mph", [], ""), ("V", [], "V")])
    func theModelsUnitMustBePossible(
        answer: String, printed: [String], expected: String
    ) async throws {
        let (gauge, model) = (Self.gauge(0.63), FakeModel(.success(.init(unit: answer))))
        let result = reading(try await read(gauge, Self.words(of: gauge, and: printed), model))
        #expect(result?.unit == expected)
    }

    @Test func aModelErrorDoesNotSpoilTheReading() async throws {
        let (gauge, model) = (Self.gauge(0.63), FakeModel(.failure(DialObservationError.noJSON)))
        let result = reading(try await read(gauge, Self.words(of: gauge, and: []), model))
        #expect(abs(try #require(result).value - 6.3) < 0.05)
        #expect(result?.unit == "")
    }

    /// The inner scale is in kgf/cm² and the outer one in psi, on the same dial.
    @Test func twoScalesGetTheirUnitsFromTheirRatio() async throws {
        var outer = Self.gauge(0.5)
        outer.scale = GaugeScale(
            minimum: 0, maximum: 160, majorDivisions: 8, minorDivisions: 2, unit: "psi")
        var inner = outer
        inner.scale = GaugeScale(
            minimum: 0, maximum: 10, majorDivisions: 5, minorDivisions: 2, unit: "kgf/cm²")
        inner.sweep = outer.sweep * 10 * 14.2233 / 160
        let words = Self.words(of: outer, and: ["PSI", "kg/cm²"], distance: 0.85)
            + Self.words(of: inner, and: [], distance: 0.5)
        let model = FakeModel()
        let result = reading(try await read(outer, words, model))
        #expect(abs(try #require(result).value - 80) < 1)
        #expect(result?.unit == "psi")
        #expect(model.askedForMaximum.isEmpty)
    }

    @Test(arguments: [
        ("20", [20.0]), ("-20", [20, -20]), ("--20", [20, -20]), ("_~20", [20, -20]),
        ("80-", [80]), ("O.6", [0.6]), ("10=", [10]), ("0,4", [0.4]), ("•10", [10]), ("-0", [0]),
    ])
    func numbersAreRecognized(text: String, values: [Double]) {
        #expect(PrintedText(text: text, x: 0, y: 0).numbers == values)
    }

    @Test func aMisreadNumberIsLeftOut() async throws {
        var gauge = Self.gauge(0.63)
        gauge.scale = GaugeScale(
            minimum: 0, maximum: 250, majorDivisions: 5, minorDivisions: 5, unit: "kPa")
        var words = Self.words(of: gauge, and: ["kPa"])
        words[5].text = "258"
        let result = reading(try await read(gauge, words, FakeModel(.success(.init(maximum: 250)))))
        #expect(abs(try #require(result).value - 157.5) < 1)
    }

    /// −20 was missed and the needle is at −7: adding a 0 and reporting it would be wrong.
    @Test func zeroIsNotAssumedWhenTheNeedleIsBelowIt() async throws {
        let gauge = Self.gauge(0.05, minimum: -1)
        let outcome = try await read(gauge, Self.words(of: gauge, without: [-1, 0]), FakeModel())
        #expect(reading(outcome) == nil)
    }

    @Test(arguments: ["bar", "(7)00", "0-10mm", "-", "l", "1.2.3", "EN837-1"])
    func otherTextIsNotANumber(text: String) {
        #expect(PrintedText(text: text, x: 0, y: 0).numbers.isEmpty)
    }
}
