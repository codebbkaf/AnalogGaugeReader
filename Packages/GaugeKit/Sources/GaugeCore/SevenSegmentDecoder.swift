import CoreGraphics
import Foundation

/// One character the seven-segment detector found.
///
/// `box` is in image pixels with the origin at the TOP-left (y grows downwards), as the model
/// outputs it. The class indices are the model's: 0-9 are the digits, 10 is `.` and 11 is `-`.
public struct SevenSegmentCharacter: Sendable, Equatable {
    public enum Symbol: Sendable, Equatable, Hashable {
        case digit(Int)
        case dot
        case minus

        /// The model's class index (0-9 digits, 10 `.`, 11 `-`); `nil` for any other index.
        public init?(classIndex: Int) {
            switch classIndex {
            case 0...9: self = .digit(classIndex)
            case 10: self = .dot
            case 11: self = .minus
            default: return nil
            }
        }

        public var character: Character {
            switch self {
            case .digit(let value): Character(String(value))
            case .dot: "."
            case .minus: "-"
            }
        }

        var isDigit: Bool {
            if case .digit = self { true } else { false }
        }
    }

    public var symbol: Symbol
    public var box: CGRect
    public var confidence: Double

    public init(symbol: Symbol, box: CGRect, confidence: Double) {
        self.symbol = symbol
        self.box = box
        self.confidence = confidence
    }

    /// `nil` when `classIndex` is not one of the model's 12 classes.
    public init?(classIndex: Int, box: CGRect, confidence: Double) {
        guard let symbol = Symbol(classIndex: classIndex) else { return nil }
        self.init(symbol: symbol, box: box, confidence: confidence)
    }
}

/// What a seven-segment display shows.
public struct SevenSegmentReading: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        /// The characters as displayed, for example `"-12.50"`.
        public var text: String
        /// `text` as a number; `nil` when it has no digit.
        public var value: Double?
        /// 0...1: mean confidence of the kept characters, lowered for every dropped character.
        public var confidence: Double
        /// The kept characters, left to right.
        public var characters: [SevenSegmentCharacter]
        /// The union of the kept characters' boxes.
        public var box: CGRect
    }

    /// The lines from top to bottom, joined with `"\n"`; empty when nothing was found.
    public var text: String
    /// The value of the main line (see `mainLineIndex`).
    public var value: Double?
    /// 0...1 over all lines; 0 when nothing was found.
    public var confidence: Double
    /// Top to bottom.
    public var lines: [Line]
    /// The line with the tallest digits (the display's main number); `nil` when there is no line.
    public var mainLineIndex: Int?

    public static let empty = SevenSegmentReading(
        text: "", value: nil, confidence: 0, lines: [], mainLineIndex: nil)
}

/// Turns the detector's character boxes into text and a number.
///
/// Rules, in order:
/// 1. Overlapping boxes keep the more confident one. A `.` only competes with other dots, because a
///    dot legitimately sits inside the lower-right corner of its digit's box.
/// 2. Digits are grouped into lines by their vertical extent; `-` and `.` join the line whose
///    vertical extent holds their centre. Lines go top to bottom, characters left to right.
/// 3. A `-` is kept only before the first digit of a line, at most once.
/// 4. A `.` is kept only right after a digit, at most one per line (the most confident).
/// 5. Every character dropped by rules 2-4 multiplies the confidence by `misplacedPenalty`.
public struct SevenSegmentDecoder: Sendable {
    /// Characters below this confidence are ignored.
    public var minimumConfidence: Double
    /// Two boxes overlap when their intersection over union exceeds this, or when the centre of
    /// one lies inside the other.
    public var overlapIoU: Double
    /// Confidence factor for every misplaced character that was dropped.
    public var misplacedPenalty: Double

    public init(minimumConfidence: Double = 0, overlapIoU: Double = 0.3, misplacedPenalty: Double = 0.8) {
        self.minimumConfidence = minimumConfidence
        self.overlapIoU = overlapIoU
        self.misplacedPenalty = misplacedPenalty
    }

    public func decode(_ characters: [SevenSegmentCharacter]) -> SevenSegmentReading {
        let valid = characters.filter {
            $0.confidence >= minimumConfidence && $0.confidence.isFinite
                && !$0.box.isNull && !$0.box.isInfinite
                && $0.box.width > 0 && $0.box.height > 0
                && [$0.box.minX, $0.box.minY, $0.box.maxX, $0.box.maxY].allSatisfy(\.isFinite)
        }
        let kept = removeOverlaps(valid)

        let (rows, droppedOutsideRows) = groupIntoRows(kept)
        var dropped = droppedOutsideRows
        var lines: [SevenSegmentReading.Line] = []
        for row in rows {
            let (line, misplaced) = makeLine(row)
            dropped += misplaced
            lines.append(line)
        }

        guard !lines.isEmpty else { return .empty }

        let all = lines.flatMap(\.characters)
        let mean = all.map(\.confidence).reduce(0, +) / Double(all.count)
        let confidence = min(1, max(0, mean * pow(misplacedPenalty, Double(dropped))))
        let main = lines.indices.max { lhs, rhs in
            let a = digitHeight(lines[lhs]), b = digitHeight(lines[rhs])
            return a != b ? a < b : lhs > rhs  // ties: the upper line
        }
        return SevenSegmentReading(
            text: lines.map(\.text).joined(separator: "\n"),
            value: main.flatMap { lines[$0].value },
            confidence: confidence,
            lines: lines,
            mainLineIndex: main)
    }

    // MARK: - Steps

    private func removeOverlaps(_ characters: [SevenSegmentCharacter]) -> [SevenSegmentCharacter] {
        var kept: [SevenSegmentCharacter] = []
        for candidate in characters.sorted(by: { $0.confidence > $1.confidence }) {
            let clashes = kept.contains { other in
                (candidate.symbol == .dot) == (other.symbol == .dot) && overlaps(candidate.box, other.box)
            }
            if !clashes { kept.append(candidate) }
        }
        return kept
    }

    private func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        if b.contains(CGPoint(x: a.midX, y: a.midY)) || a.contains(CGPoint(x: b.midX, y: b.midY)) { return true }
        let intersection = a.intersection(b)
        guard !intersection.isNull else { return false }
        let inter = intersection.width * intersection.height
        let union = a.width * a.height + b.width * b.height - inter
        return union > 0 && Double(inter / union) > overlapIoU
    }

    /// Returns the rows (unsorted characters) top to bottom and the number of characters that fit no row.
    private func groupIntoRows(_ characters: [SevenSegmentCharacter]) -> ([[SevenSegmentCharacter]], Int) {
        struct Row {
            var minY: CGFloat
            var maxY: CGFloat
            var characters: [SevenSegmentCharacter]
            var height: CGFloat { maxY - minY }
        }

        var rows: [Row] = []
        let digits = characters.filter(\.symbol.isDigit).sorted { $0.box.midY < $1.box.midY }
        for digit in digits {
            let box = digit.box
            let index = rows.indices
                .map { i -> (Int, CGFloat) in
                    let overlap = min(rows[i].maxY, box.maxY) - max(rows[i].minY, box.minY)
                    return (i, overlap / min(rows[i].height, box.height))
                }
                .filter { $0.1 >= 0.5 }
                .max { $0.1 < $1.1 }?.0
            if let index {
                rows[index].minY = min(rows[index].minY, box.minY)
                rows[index].maxY = max(rows[index].maxY, box.maxY)
                rows[index].characters.append(digit)
            } else {
                rows.append(Row(minY: box.minY, maxY: box.maxY, characters: [digit]))
            }
        }

        var dropped = 0
        for mark in characters where !mark.symbol.isDigit {
            let y = mark.box.midY
            // A dot sits on the baseline, so allow a little below the digits.
            let index = rows.indices
                .filter { i in
                    let slack = rows[i].height * (mark.symbol == .dot ? 0.25 : 0)
                    return y >= rows[i].minY && y <= rows[i].maxY + slack
                }
                .min { abs(rows[$0].minY + rows[$0].height / 2 - y) < abs(rows[$1].minY + rows[$1].height / 2 - y) }
            if let index {
                rows[index].characters.append(mark)
            } else {
                dropped += 1
            }
        }
        return (rows.sorted { $0.minY + $0.maxY < $1.minY + $1.maxY }.map(\.characters), dropped)
    }

    /// Applies the minus and dot rules to one row. Returns the line and the number of dropped characters.
    private func makeLine(_ row: [SevenSegmentCharacter]) -> (SevenSegmentReading.Line, Int) {
        let sorted = row.sorted { $0.box.midX < $1.box.midX }
        var dropped = 0

        // Minus: only before the first digit, once (the one closest to the digits).
        let firstDigit = sorted.firstIndex { $0.symbol.isDigit } ?? sorted.endIndex
        let keptMinus = sorted.indices.last { $0 < firstDigit && sorted[$0].symbol == .minus }
        var sequence: [SevenSegmentCharacter] = []
        for (i, character) in sorted.enumerated() {
            if character.symbol == .minus && i != keptMinus {
                dropped += 1
            } else {
                sequence.append(character)
            }
        }

        // Dot: only right after a digit; of those, keep the most confident one.
        let candidates = sequence.indices.filter { i in
            sequence[i].symbol == .dot && i > 0 && sequence[i - 1].symbol.isDigit
        }
        let keptDot = candidates.max { sequence[$0].confidence < sequence[$1].confidence }
        var characters: [SevenSegmentCharacter] = []
        for (i, character) in sequence.enumerated() {
            if character.symbol == .dot && i != keptDot {
                dropped += 1
            } else {
                characters.append(character)
            }
        }

        let text = String(characters.map(\.symbol.character))
        let mean = characters.map(\.confidence).reduce(0, +) / Double(characters.count)
        let box = characters.dropFirst().reduce(characters[0].box) { $0.union($1.box) }
        let line = SevenSegmentReading.Line(
            text: text,
            value: Self.number(from: text),
            confidence: min(1, max(0, mean * pow(misplacedPenalty, Double(dropped)))),
            characters: characters,
            box: box)
        return (line, dropped)
    }

    private func digitHeight(_ line: SevenSegmentReading.Line) -> CGFloat {
        let heights = line.characters.filter(\.symbol.isDigit).map(\.box.height)
        return heights.isEmpty ? 0 : heights.reduce(0, +) / CGFloat(heights.count)
    }

    /// `"-12.50"` -> -12.5, `"12."` -> 12; `nil` without a digit.
    static func number(from text: String) -> Double? {
        guard text.contains(where: \.isNumber) else { return nil }
        var text = text
        if text.hasSuffix(".") { text.removeLast() }
        return Double(text)
    }
}
