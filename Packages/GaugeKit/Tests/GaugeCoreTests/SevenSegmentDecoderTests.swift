import CoreGraphics
import Testing

@testable import GaugeCore

@Suite struct SevenSegmentDecoderTests {
    // A display in image pixels: digit cells 20 wide, 40 tall, 30 apart, the row's top at `top`.
    private static func digit(_ value: Int, at cell: Int, top: CGFloat = 100, size: CGFloat = 1, confidence: Double = 0.9)
        -> SevenSegmentCharacter
    {
        SevenSegmentCharacter(
            symbol: .digit(value),
            box: CGRect(x: 10 + CGFloat(cell) * 30 * size, y: top, width: 20 * size, height: 40 * size),
            confidence: confidence)
    }

    /// A dot in the gap after `cell`, on the baseline.
    private static func dot(after cell: Int, top: CGFloat = 100, confidence: Double = 0.9) -> SevenSegmentCharacter {
        SevenSegmentCharacter(
            symbol: .dot, box: CGRect(x: 10 + CGFloat(cell) * 30 + 21, y: top + 35, width: 6, height: 6),
            confidence: confidence)
    }

    /// A minus in `cell`, at mid height.
    private static func minus(at cell: Int, top: CGFloat = 100, confidence: Double = 0.9) -> SevenSegmentCharacter {
        SevenSegmentCharacter(
            symbol: .minus, box: CGRect(x: 10 + CGFloat(cell) * 30, y: top + 17, width: 20, height: 6),
            confidence: confidence)
    }

    private let decoder = SevenSegmentDecoder()

    @Test func emptyInputGivesEmptyReading() {
        let reading = decoder.decode([])
        #expect(reading == .empty)
        #expect(reading.text == "")
        #expect(reading.value == nil)
        #expect(reading.confidence == 0)
        #expect(reading.lines.isEmpty)
    }

    @Test func onlyMarksWithoutDigitsGiveEmptyReading() {
        #expect(decoder.decode([Self.minus(at: 0), Self.dot(after: 1)]) == .empty)
    }

    @Test func negativeDecimalInAnyInputOrder() {
        let characters = [
            Self.digit(5, at: 3), Self.minus(at: 0), Self.digit(0, at: 4), Self.dot(after: 2),
            Self.digit(2, at: 2), Self.digit(1, at: 1),
        ]
        let reading = decoder.decode(characters.reversed())
        #expect(reading.text == "-12.50")
        #expect(reading.value == -12.5)
        #expect(reading.lines.count == 1)
        #expect(abs(reading.confidence - 0.9) < 1e-9, "nothing was dropped")
    }

    @Test func dotInLowerRightCornerOfDigitBox() {
        // A slanted display: the dot's box lies inside the lower-right corner of the 3.
        let three = Self.digit(3, at: 0)
        let dot = SevenSegmentCharacter(
            symbol: .dot, box: CGRect(x: three.box.maxX - 6, y: three.box.maxY - 6, width: 5, height: 5),
            confidence: 0.7)
        let reading = decoder.decode([three, dot, Self.digit(7, at: 1)])
        #expect(reading.text == "3.7")
        #expect(reading.value == 3.7)
    }

    @Test func twoDotsKeepTheMoreConfidentOne() {
        let characters = [
            Self.digit(1, at: 0), Self.dot(after: 0, confidence: 0.4), Self.digit(2, at: 1),
            Self.dot(after: 1, confidence: 0.8), Self.digit(3, at: 2),
        ]
        let reading = decoder.decode(characters)
        #expect(reading.text == "12.3")
        #expect(reading.value == 12.3)
        #expect(reading.confidence < decoder.decode([Self.digit(1, at: 0), Self.digit(2, at: 1)]).confidence)
    }

    @Test func dotNotAfterDigitIsDropped() {
        // A leading dot and a dot right after another dot.
        let leading = SevenSegmentCharacter(
            symbol: .dot, box: CGRect(x: 0, y: 135, width: 6, height: 6), confidence: 0.9)
        let second = SevenSegmentCharacter(
            symbol: .dot, box: CGRect(x: 10 + 30 + 26, y: 135, width: 3, height: 6), confidence: 0.3)
        let reading = decoder.decode([leading, Self.digit(4, at: 0), Self.digit(2, at: 1), Self.dot(after: 1), second])
        #expect(reading.text == "42.")
        #expect(reading.value == 42)
        #expect(abs(reading.confidence - 0.9 * 0.8 * 0.8) < 1e-9)
    }

    @Test func minusInTheMiddleIsDroppedWithLowerConfidence() {
        let reading = decoder.decode([Self.digit(1, at: 0), Self.minus(at: 1), Self.digit(2, at: 2)])
        #expect(reading.text == "12")
        #expect(reading.value == 12)
        #expect(abs(reading.confidence - 0.9 * 0.8) < 1e-9)
    }

    @Test func twoMinusesAtTheStartKeepOne() {
        let reading = decoder.decode([Self.minus(at: 0), Self.minus(at: 1), Self.digit(7, at: 2)])
        #expect(reading.text == "-7")
        #expect(reading.value == -7)
    }

    @Test func overlappingBoxesKeepTheMoreConfidentOne() {
        // An unclear digit: the model guessed both 8 and 0 at the same place.
        let eight = Self.digit(8, at: 1, confidence: 0.85)
        var zero = Self.digit(0, at: 1, confidence: 0.4)
        zero.box = zero.box.offsetBy(dx: 2, dy: 1)
        let reading = decoder.decode([Self.digit(1, at: 0), zero, eight])
        #expect(reading.text == "18")
        #expect(reading.lines[0].characters.count == 2)
        // A minus found on the 8's middle segment is an overlap too.
        let withMinus = decoder.decode([Self.digit(1, at: 0), eight, Self.minus(at: 1, confidence: 0.5)])
        #expect(withMinus.text == "18")
    }

    @Test func twoLineDisplay() {
        // Upper line big ("23.6"), lower line small ("45") — like a thermometer with humidity.
        let upper = [Self.digit(2, at: 0), Self.digit(3, at: 1), Self.dot(after: 1), Self.digit(6, at: 2)]
        let lower = [
            Self.digit(4, at: 0, top: 160, size: 0.6), Self.digit(5, at: 1, top: 160, size: 0.6),
        ]
        let reading = decoder.decode((lower + upper).shuffled())
        #expect(reading.lines.map(\.text) == ["23.6", "45"])
        #expect(reading.lines.map(\.value) == [23.6, 45])
        #expect(reading.text == "23.6\n45")
        #expect(reading.mainLineIndex == 0)
        #expect(reading.value == 23.6)
    }

    @Test func mainLineIsTheOneWithTallestDigits() {
        let small = [Self.digit(8, at: 0, top: 20, size: 0.5), Self.digit(9, at: 1, top: 20, size: 0.5)]
        let big = [Self.minus(at: 0), Self.digit(4, at: 1), Self.dot(after: 1), Self.digit(2, at: 2)]
        let reading = decoder.decode(small + big)
        #expect(reading.text == "89\n-4.2")
        #expect(reading.mainLineIndex == 1)
        #expect(reading.value == -4.2)
    }

    @Test func slightlyTiltedRowStaysOneLine() {
        let characters = (0..<5).map { Self.digit($0, at: $0, top: 100 + CGFloat($0) * 4) }
        let reading = decoder.decode(characters)
        #expect(reading.lines.count == 1)
        #expect(reading.text == "01234")
        #expect(reading.value == 1234)
    }

    @Test func markOutsideEveryLineIsDropped() {
        let stray = SevenSegmentCharacter(
            symbol: .minus, box: CGRect(x: 0, y: 400, width: 20, height: 6), confidence: 0.9)
        let reading = decoder.decode([Self.digit(9, at: 0), stray])
        #expect(reading.text == "9")
        #expect(abs(reading.confidence - 0.9 * 0.8) < 1e-9)
    }

    @Test func ignoresInvalidAndWeakCharacters() {
        let empty = SevenSegmentCharacter(symbol: .digit(5), box: .zero, confidence: 0.9)
        let nan = SevenSegmentCharacter(symbol: .digit(6), box: CGRect(x: 100, y: 100, width: 20, height: 40), confidence: .nan)
        let weak = Self.digit(7, at: 2, confidence: 0.1)
        let reading = SevenSegmentDecoder(minimumConfidence: 0.3).decode([Self.digit(1, at: 0), empty, nan, weak])
        #expect(reading.text == "1")
    }

    @Test func classIndicesMatchTheModel() {
        #expect((0...9).map { SevenSegmentCharacter.Symbol(classIndex: $0) } == (0...9).map { SevenSegmentCharacter.Symbol.digit($0) as SevenSegmentCharacter.Symbol? })
        #expect(SevenSegmentCharacter.Symbol(classIndex: 10) == .dot)
        #expect(SevenSegmentCharacter.Symbol(classIndex: 11) == .minus)
        #expect(SevenSegmentCharacter.Symbol(classIndex: 12) == nil)
        #expect(SevenSegmentCharacter(classIndex: -1, box: .zero, confidence: 1) == nil)
    }

    @Test func numberParsing() {
        #expect(SevenSegmentDecoder.number(from: "-12.50") == -12.5)
        #expect(SevenSegmentDecoder.number(from: "12345678.") == 12_345_678)
        #expect(SevenSegmentDecoder.number(from: "007") == 7)
        #expect(SevenSegmentDecoder.number(from: "-") == nil)
        #expect(SevenSegmentDecoder.number(from: "") == nil)
    }
}
