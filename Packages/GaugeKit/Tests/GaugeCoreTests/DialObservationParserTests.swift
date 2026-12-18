import Foundation
import Testing

@testable import GaugeCore

@Suite struct DialObservationParserTests {
    static let json = """
        {"dial": [100, 200, 900, 800], "unit": "Bar", "min": 0, "max": 10,
         "labels": [{"value": 0, "point_2d": [250, 750]},
                    {"value": 10, "bbox_2d": [700, 740, 800, 760]}]}
        """
    static let expected = DialObservation(
        bounds: NormalizedRect(minX: 0.1, minY: 0.2, maxX: 0.9, maxY: 0.8),
        unit: "bar", minimum: 0, maximum: 10,
        labels: [
            ScaleLabel(value: 0, position: NormalizedPoint(x: 0.25, y: 0.75)),
            ScaleLabel(value: 10, position: NormalizedPoint(x: 0.75, y: 0.75)),
        ])

    private func labels(_ entries: String) throws -> [ScaleLabel] {
        try DialObservationParser.parse(#"{"unit": "bar", "labels": [\#(entries)]}"#).labels
    }

    @Test(arguments: [
        json,
        "```json\n\(json)\n```",
        "```\r\n\(json)\r\n```",
        "Here is the dial {as asked}:\n\(json)\nLet me know {if} you need more.",
        "Sure!\n```json\n\(json)\n```\nDone.",
        "[\(json)]",
        #"{"result": \#(json)}"#,
    ])
    func acceptsSurroundingText(response: String) throws {
        #expect(try DialObservationParser.parse(response) == Self.expected)
    }

    @Test func dropsLabelsOutsideTheImage() throws {
        let result = try labels(
            """
            {"value": 1, "point_2d": [-1, 500]}, {"value": 2, "point_2d": [500, 1001]},
            {"value": 3, "bbox_2d": [950, 500, 1040, 520]},
            {"value": 4, "point_2d": [0, 1000]}
            """)
        #expect(result == [ScaleLabel(value: 4, position: NormalizedPoint(x: 0, y: 1))])
    }

    @Test(arguments: ["NaN", "Infinity", "-Infinity", "1e999", "\"nan\"", "\"inf\"", "null", "true"])
    func dropsOnlyTheLabelWithoutAFiniteValue(value: String) throws {
        let result = try labels(
            """
            {"value": \(value), "point_2d": [1, 1]}, {"value": 5, "point_2d": [\(value), 1]},
            {"value": 6, "point_2d": [500, 500]}
            """)
        #expect(result.map(\.value) == [6])
    }

    @Test func keepsTheFirstOfDuplicateValues() throws {
        let result = try labels(
            """
            {"value": 2, "point_2d": [100, 100]}, {"value": 2, "point_2d": [100, 100]},
            {"value": 2.0, "point_2d": [900, 900]}, {"value": 4, "point_2d": [300, 300]}
            """)
        #expect(result.map(\.value) == [2, 4])
        #expect(result.first?.position == NormalizedPoint(x: 0.1, y: 0.1))
    }

    @Test func dropsLabelsWithTheWrongShape() throws {
        let result = try labels(
            """
            7, "8", [], {}, {"value": 1}, {"point_2d": [1, 1]}, {"value": 2, "point_2d": [1]},
            {"value": 3, "point_2d": [1, 2, 3]}, {"value": 4, "point_2d": 5}
            """)
        #expect(result.isEmpty)
    }

    @Test func readsNumbersWrittenAsStrings() throws {
        let result = try labels(
            """
            {"value": "\u{2212}1", "point_2d": ["500", "250"]}, {"value": " 0.5 ", "point_2d": [1, 1]}
            """)
        #expect(result.map(\.value) == [-1, 0.5])
        #expect(result.first?.position == NormalizedPoint(x: 0.5, y: 0.25))
    }

    @Test func negativeZeroBecomesZero() throws {
        #expect(try labels(#"{"value": -0.0, "point_2d": [1, 1]}"#).first?.value.sign == .plus)
    }

    @Test(arguments: [
        "[900, 200, 100, 800]", "[100, 200, 100, 800]", "[100, 200, 900]",
        "[100, 200, 1500, 800]", "[NaN, 200, 900, 800]", "null",
    ])
    func dropsAnUnusableDialBox(box: String) throws {
        let result = try DialObservationParser.parse(#"{"dial": \#(box), "unit": "V"}"#)
        #expect(result == DialObservation(unit: "V"))
    }

    @Test func keepsPartialData() throws {
        #expect(
            try DialObservationParser.parse(#"{"dial": null, "unit": " ", "max": 6}"#)
                == DialObservation(maximum: 6))
    }

    @Test func dropsAnImpossibleRange() throws {
        #expect(
            try DialObservationParser.parse(#"{"unit": "A", "min": 10, "max": 0}"#)
                == DialObservation(unit: "A"))
    }

    @Test func decodesStringEscapes() throws {
        let response = #"{"unit": "kgf\/cm\u00b2", "labels": []}"#
        #expect(try DialObservationParser.parse(response).unit == "kgf/cm²")
        #expect(
            try DialObservationParser.parse(#"{"unit": "\"\ud83d\ude00\n\\x"}"#).unit
                == "\"😀\n\\x")
    }

    @Test(arguments: [
        ("", DialObservationError.noJSON),
        ("I cannot see a gauge.", .noJSON),
        ("[1, 2, 3]", .noJSON),
        ("{}", .noDialData),
        (#"{"answer": 42}"#, .noDialData),
        (#"{"dial": "left", "labels": "none"}"#, .noDialData),
        ("{dial: [1, 2, 3, 4]}", .malformedJSON),
        (#"{"unit": "bar" "min": 0}"#, .malformedJSON),
        (#"{"unit": "\x"}"#, .malformedJSON),
        (#"{"min": 1.2.3}"#, .malformedJSON),
        // A label inside a broken object must not be taken for the answer.
        (#"{"unit" "bar", "labels": [{"value": 1, "point_2d": [1, 1]}]}"#, .malformedJSON),
    ])
    func reportsInvalidResponses(response: String, error: DialObservationError) {
        #expect(throws: error) { try DialObservationParser.parse(response) }
    }

    /// Cutting the response anywhere must be reported, never crash or give partial data.
    @Test func reportsTruncationAtEveryLength() {
        for length in 1..<Self.json.count {
            #expect(throws: DialObservationError.truncatedJSON, "length \(length)") {
                try DialObservationParser.parse("```json\n" + Self.json.prefix(length))
            }
        }
    }

    @Test func survivesDeepNesting() {
        let nested = String(repeating: #"{"a":["#, count: 20_000)
        #expect(throws: DialObservationError.self) { try DialObservationParser.parse(nested) }
    }

    @Test func observationSurvivesCoding() throws {
        let data = try JSONEncoder().encode(Self.expected)
        #expect(try JSONDecoder().decode(DialObservation.self, from: data) == Self.expected)
    }
}

@Suite struct GaugeUnitTests {
    @Test(arguments: [
        ("bar", ["bar", "BAR", " Bar\n"]),
        ("MPa", ["MPa", "mpa", "㎫"]),
        ("kPa", ["kPa", "KPA", "k Pa"]),
        ("psi", ["psi", "PSI", "lbf/in²"]),
        ("kgf/cm²", ["kgf/cm²", "kgf/cm2", "kgf/cm^2", "kg/cm²", "Kgf / cm²"]),
        ("°C", ["°C", "℃", "ºC", "˚C", "° c", "C", "Celsius"]),
        ("°F", ["°F", "℉", "F", "ºf"]),
        ("V", ["V", "v", "Volts"]),
        ("A", ["A", "a", "Amperes"]),
        ("%", ["%", "％", "percent"]),
    ])
    func normalizesKnownUnits(expected: String, spellings: [String]) {
        for spelling in spellings {
            #expect(GaugeUnit.normalized(spelling) == expected, "\(spelling)")
        }
    }

    @Test(arguments: ["mA", "kV", "mbar", "L/min", "x100 r/min", "m³/h", "公斤"])
    func keepsUnknownUnits(unit: String) {
        #expect(GaugeUnit.normalized(" \(unit) ") == unit)
    }
}
