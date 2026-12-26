import CoreGraphics
import Foundation

/// A piece of text in a chart or table image. `box` is in image pixels, origin at the TOP left.
public struct ChartText: Sendable, Hashable, Codable {
    public var text: String
    public var box: CGRect

    public init(text: String, box: CGRect) {
        self.text = text
        self.box = box
    }
}

/// One item of a chart or table: a category label and its number.
public struct ChartPair: Sendable, Hashable, Codable {
    public var label: String
    public var value: Double
    /// The number as printed, e.g. "18,00 %".
    public var valueText: String

    public init(label: String, value: Double, valueText: String) {
        self.label = label
        self.value = value
        self.valueText = valueText
    }
}

/// Everything read from a chart or table image.
public struct ChartTableReading: Sendable, Hashable, Codable {
    /// Cells row by row, when a table was found (Vision's document reader, or aligned columns
    /// of text such as a spreadsheet).
    public var table: [[String]]?
    /// Label and value pairs from the table and from the chart's data labels.
    public var pairs: [ChartPair]
    /// Every recognized line of text, unprocessed, for a language model.
    public var texts: [ChartText]

    public init(table: [[String]]?, pairs: [ChartPair], texts: [ChartText]) {
        self.table = table
        self.pairs = pairs
        self.texts = texts
    }
}

/// Numbers as printed in charts: "1.234,5" (decimal comma), "1,234.5", "18,00 %", "−3".
public enum ChartNumber {
    /// - Parameter decimalComma: Whether the image writes decimals with a comma. A lone comma
    ///   followed by exactly three digits is a thousands separator unless this is true.
    public static func parse(_ text: String, decimalComma: Bool) -> Double? {
        let similar: [Character: Character] = ["−": "-", "–": "-", "—": "-", "，": ",", "．": "."]
        var cleaned = String(text.map { similar[$0] ?? $0 }.filter { !$0.isWhitespace })
        while let last = cleaned.last, "%‰.,".contains(last) { cleaned.removeLast() }
        guard cleaned.wholeMatch(of: #/[+\-]?[0-9][0-9.,]*/#) != nil else { return nil }
        let negative = cleaned.hasPrefix("-")
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "+-"))

        let separators = cleaned.filter { $0 == "." || $0 == "," }
        var plain: String
        if Set(separators).count == 2 {
            // The last separator is the decimal one.
            let decimal = cleaned.last { $0 == "." || $0 == "," }!
            let grouping: Character = decimal == "." ? "," : "."
            plain = cleaned.filter { $0 != grouping }
            plain = plain.replacingOccurrences(of: String(decimal), with: ".")
        } else if let separator = separators.first {
            let parts = cleaned.split(separator: separator, omittingEmptySubsequences: false)
            let isGrouping: Bool
            if parts.count > 2 {
                isGrouping = true
            } else if separator == "," {
                isGrouping = !decimalComma && parts[1].count == 3
            } else {
                isGrouping = decimalComma && parts[1].count == 3
            }
            if isGrouping {
                guard parts.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
                plain = parts.joined()
            } else {
                plain = parts.joined(separator: ".")
            }
        } else {
            plain = cleaned
        }
        guard let value = Double(plain) else { return nil }
        return negative ? -value : value
    }

    /// A data label such as "3, 9" (x, y) in a chart without decimal commas.
    static func xyPair(_ text: String, decimalComma: Bool) -> (x: String, y: Double)? {
        let cleaned = text.replacingOccurrences(of: "，", with: ",")
        guard let match = cleaned.wholeMatch(
            of: #/\s*(-?[0-9]+(?:\.[0-9]+)?)\s*([,;])(\s*)(-?[0-9]+(?:\.[0-9]+)?)\s*/#)
        else { return nil }
        let hasSpace = !match.output.3.isEmpty
        let yText = String(match.output.4)
        if match.output.2 == "," && !hasSpace {
            // Otherwise "5,25" is a number.
            guard !decimalComma, yText.count != 3 else { return nil }
        }
        guard let y = Double(yText) else { return nil }
        return (String(match.output.1), y)
    }

    /// Charts made with decimal commas nearly always show "…,00" or "1.234,5" somewhere.
    static func usesDecimalComma(_ texts: [String]) -> Bool {
        texts.contains { text in
            let t = text.filter { !$0.isWhitespace }.replacingOccurrences(of: "，", with: ",")
            return t.contains(/[0-9],00(?![0-9])/) || t.contains(/[0-9]\.[0-9]{3},[0-9]/)
        }
    }
}

/// Finds label/value pairs from where texts lie. Pure geometry, no Vision.
///
/// Rules, in order:
/// 1. A table (from Vision, or two aligned text columns whose right one holds numbers in at
///    least three rows) gives one pair per row: first cell -> last number. Its texts are used up.
/// 2. Value-axis ticks are removed: a column of numbers with aligned right edges decreasing
///    downwards (then only vertical bars are tried), else a row of evenly spaced numbers
///    increasing to the right (then only horizontal bars are tried).
/// 3. "x, y" data labels give the pair (x, y).
/// 4. Vertical bars: every row of >= 2 texts is tried as the category row; numbers above it
///    pair with the category nearest in x (within half the category spacing). Horizontal bars:
///    the same with columns, numbers to the right and y alignment. The candidate with the most
///    pairs wins (ties: vertical, then the lowest row / leftmost column). Category labels on
///    several lines (e.g. "Princess" / "Mononoke" above "1997") are joined.
/// 5. Numbers left over that sit vertically above one another at the same x (a marked point
///    with its value above its x position) pair as (lower text, upper value).
enum ChartLayout {
    struct Word {
        var text: String
        var box: CGRect
        var number: Double?
        var xy: (x: String, y: Double)?
        var isVertical: Bool
        var height: Double { box.height }
        var midX: Double { box.midX }
        var midY: Double { box.midY }
    }

    struct Table {
        var cells: [[String]]
        /// Pixels, top left origin. Texts inside belong to the table.
        var box: CGRect?
    }

    static func analyse(words texts: [ChartText], table visionTable: Table?) -> (
        table: [[String]]?, pairs: [ChartPair]
    ) {
        let decimalComma = ChartNumber.usesDecimalComma(texts.map(\.text))
        var words = mergingPhrases(texts).map { text -> Word in
            let vertical = text.box.height > 2.5 * text.box.width && text.text.count > 2
            return Word(
                text: text.text, box: text.box,
                number: ChartNumber.parse(text.text, decimalComma: decimalComma),
                xy: ChartNumber.xyPair(text.text, decimalComma: decimalComma),
                isVertical: vertical)
        }.filter { !$0.isVertical && $0.box.width > 0 && $0.box.height > 0 }

        var pairs: [ChartPair] = []
        var tableCells: [[String]]?

        if let visionTable, visionTable.cells.count >= 2 {
            tableCells = visionTable.cells
            pairs += tablePairs(visionTable.cells, decimalComma: decimalComma)
            if let box = visionTable.box {
                words.removeAll { box.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            }
        } else if let found = textTable(words) {
            tableCells = found.cells
            pairs += tablePairs(found.cells, decimalComma: decimalComma)
            let used = found.used
            words = words.enumerated().filter { !used.contains($0.offset) }.map(\.element)
        }

        // Which way the bars go follows from where the value axis is.
        var orientations = [true, false]
        let verticalTicks = valueAxisTicks(words)
        if !verticalTicks.isEmpty {
            words = removing(verticalTicks, from: words)
            orientations = [true]
        } else {
            let horizontalTicks = horizontalAxisTicks(words)
            if !horizontalTicks.isEmpty {
                words = removing(horizontalTicks, from: words)
                orientations = [false]
            }
        }

        for word in words {
            if let xy = word.xy { pairs.append(ChartPair(label: xy.x, value: xy.y, valueText: word.text)) }
        }
        words.removeAll { $0.xy != nil }

        let categoryResult = categoryPairs(words, orientations: orientations)
        pairs += categoryResult.pairs
        words = words.enumerated().filter { !categoryResult.used.contains($0.offset) }.map(\.element)

        pairs += stackedPairs(words)

        var seen = Set<String>()
        pairs = pairs.filter { seen.insert("\(normalized($0.label))|\($0.value)").inserted }
        return (tableCells, pairs)
    }

    /// Joins words that are only a space apart ("Anteil Fremdkapital in %", "Spirited Away"),
    /// so that a phrase counts as one label. Labels of different categories are further apart.
    static func mergingPhrases(_ texts: [ChartText]) -> [ChartText] {
        var result: [ChartText] = []
        for text in texts.sorted(by: { $0.box.minX < $1.box.minX }) {
            let h = text.box.height
            let target = result.indices.last { i in
                let other = result[i].box
                let minH = min(other.height, h), maxH = max(other.height, h)
                let gap = text.box.minX - other.maxX
                return maxH <= 1.5 * minH && abs(other.midY - text.box.midY) <= 0.35 * minH
                    && gap >= -0.2 * minH && gap <= 0.6 * minH
            }
            if let target {
                result[target] = ChartText(
                    text: result[target].text + " " + text.text, box: result[target].box.union(text.box))
            } else {
                result.append(text)
            }
        }
        return result
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }
    }

    // MARK: Tables

    static func tablePairs(_ cells: [[String]], decimalComma: Bool) -> [ChartPair] {
        cells.compactMap { row in
            let row = row.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard row.count >= 2, let last = row.last,
                  let value = ChartNumber.parse(last, decimalComma: decimalComma) else { return nil }
            return ChartPair(label: row[0], value: value, valueText: last)
        }
    }

    /// Two neighbouring columns of text whose rows line up, the right one numeric in >= 3 rows.
    static func textTable(_ words: [Word]) -> (cells: [[String]], used: Set<Int>)? {
        let columns = alignedColumns(words.indices.map { $0 }, words: words, maxGapInHeights: 2.5)
            .filter { $0.count >= 3 }
        var best: (cells: [[String]], used: Set<Int>, numericRows: Int)?
        for left in columns {
            for right in columns where right != left {
                let leftMaxX = left.map { words[$0].box.maxX }.max()!
                let rightMinX = right.map { words[$0].box.minX }.min()!
                guard rightMinX > leftMaxX else { continue }
                // No other column in between.
                let between = columns.contains { column in
                    column != left && column != right
                        && column.allSatisfy { words[$0].box.minX > leftMaxX && words[$0].box.maxX < rightMinX }
                }
                guard !between else { continue }
                var rows: [(Int, Int)] = []
                for l in left {
                    let match = right.first { r in
                        abs(words[r].midY - words[l].midY)
                            <= 0.4 * max(words[r].height, words[l].height)
                    }
                    if let match { rows.append((l, match)) }
                }
                let numericRows = rows.filter { words[$0.1].number != nil }.count
                guard numericRows >= 3, numericRows > (best?.numericRows ?? 0) else { continue }
                rows.sort { words[$0.0].midY < words[$1.0].midY }
                best = (
                    rows.map { [words[$0.0].text, words[$0.1].text] },
                    Set(rows.flatMap { [$0.0, $0.1] }), numericRows
                )
            }
        }
        return best.map { ($0.cells, $0.used) }
    }

    /// Groups texts into columns: each text joins the column whose lowest text is aligned with
    /// it by left edge, centre or right edge and not too far above.
    static func alignedColumns(
        _ indices: [Int], words: [Word], maxGapInHeights: Double, edgesOnly: Bool = false
    ) -> [[Int]] {
        var columns: [[Int]] = []
        for index in indices.sorted(by: { words[$0].midY < words[$1].midY }) {
            let word = words[index]
            let target = columns.indices.first { c in
                let last = words[columns[c].last!]
                let h = max(last.height, word.height)
                let tolerance = 0.5 * h
                let aligned = abs(last.box.maxX - word.box.maxX) <= tolerance
                    || (!edgesOnly && (abs(last.midX - word.midX) <= tolerance
                        || abs(last.box.minX - word.box.minX) <= tolerance))
                let gap = word.box.minY - last.box.maxY
                return aligned && gap >= -0.3 * h && gap <= maxGapInHeights * h
            }
            if let target { columns[target].append(index) } else { columns.append([index]) }
        }
        return columns
    }

    // MARK: Axis ticks

    /// Value-axis ticks: numbers in a column with aligned right edges that decrease downwards,
    /// either neighbours at most 6 text heights apart, or >= 3 evenly spaced.
    static func valueAxisTicks(_ words: [Word]) -> Set<Int> {
        let numeric = words.indices.filter { words[$0].number != nil }
        let columns = alignedColumns(numeric, words: words, maxGapInHeights: 15, edgesOnly: true)
        var ticks = Set<Int>()
        for column in columns where column.count >= 2 {
            let values = column.map { words[$0].number! }
            let gaps = zip(column, column.dropFirst()).map { words[$1].midY - words[$0].midY }
            let decreasing = zip(values, values.dropFirst()).allSatisfy { $0 > $1 }
            if column.count >= 3, decreasing, gaps.max()! <= 1.3 * gaps.min()! {
                ticks.formUnion(column)
                continue
            }
            for (a, b) in zip(column, column.dropFirst()) {
                let h = max(words[a].height, words[b].height)
                if words[a].number! > words[b].number!, words[b].box.minY - words[a].box.maxY <= 6 * h {
                    ticks.formUnion([a, b])
                }
            }
        }
        // Ticks misread with a neighbouring mark (the axis arrow: "90,00" + "↑" -> "90.004") are
        // out of line; every other number standing in the axis's label band goes too.
        if !ticks.isEmpty {
            let minX = ticks.map { words[$0].box.minX }.min()!
            let maxX = ticks.map { words[$0].box.maxX }.max()!
            let h = ticks.map { words[$0].height }.min()!
            for index in numeric where words[index].midX >= minX - h && words[index].midX <= maxX + h {
                ticks.insert(index)
            }
        }
        return ticks
    }

    /// The value axis of horizontal bars: a row of >= 3 evenly spaced numbers increasing to the
    /// right. (Only looked for when there is no vertical value axis, because the category row of
    /// vertical bars can look the same, e.g. episodes 1 2 3.)
    static func horizontalAxisTicks(_ words: [Word]) -> Set<Int> {
        let numeric = words.indices.filter { words[$0].number != nil }
        var best = Set<Int>()
        for row in lines(words, vertical: true) {
            let members = row.filter { numeric.contains($0) }
            guard members.count >= 3, members.count > best.count else { continue }
            let values = members.map { words[$0].number! }
            let gaps = zip(members, members.dropFirst()).map { words[$1].midX - words[$0].midX }
            guard zip(values, values.dropFirst()).allSatisfy({ $0 < $1 }),
                  gaps.min()! > 0, gaps.max()! <= 1.3 * gaps.min()! else { continue }
            best = Set(members)
        }
        return best
    }

    static func removingTicks(_ words: [Word]) -> [Word] {
        removing(valueAxisTicks(words), from: words)
    }

    static func removing(_ indices: Set<Int>, from words: [Word]) -> [Word] {
        words.enumerated().filter { !indices.contains($0.offset) }.map(\.element)
    }

    // MARK: Category labels

    private struct Candidate {
        var pairs: [ChartPair]
        var used: Set<Int>
        var vertical: Bool
        var position: Double
    }

    static func categoryPairs(_ words: [Word], orientations: [Bool] = [true, false]) -> (
        pairs: [ChartPair], used: Set<Int>
    ) {
        var candidates: [Candidate] = []
        for vertical in orientations {
            for line in lines(words, vertical: vertical) where line.count >= 2 {
                if let candidate = pair(words, categories: line, vertical: vertical) {
                    candidates.append(candidate)
                }
            }
        }
        let best = candidates.max { a, b in
            if a.pairs.count != b.pairs.count { return a.pairs.count < b.pairs.count }
            if a.vertical != b.vertical { return !a.vertical }
            // Vertical: lower row wins; horizontal: leftmost column wins.
            return a.vertical ? a.position < b.position : a.position > b.position
        }
        guard let best, !best.pairs.isEmpty else { return ([], []) }
        return (best.pairs, best.used)
    }

    /// Rows (vertical bars) or columns (horizontal bars) of texts.
    static func lines(_ words: [Word], vertical: Bool) -> [[Int]] {
        if !vertical {
            return alignedColumns(words.indices.map { $0 }, words: words, maxGapInHeights: 6)
        }
        var rows: [[Int]] = []
        for index in words.indices.sorted(by: { words[$0].midY < words[$1].midY }) {
            let word = words[index]
            if let r = rows.indices.last, let first = rows[r].first,
               abs(words[first].midY - word.midY) <= 0.5 * min(words[first].height, word.height) {
                rows[r].append(index)
            } else {
                rows.append([index])
            }
        }
        return rows.map { $0.sorted { words[$0].midX < words[$1].midX } }
    }

    private static func pair(_ words: [Word], categories: [Int], vertical: Bool) -> Candidate? {
        let along: (Word) -> Double = vertical ? { $0.midX } : { $0.midY }
        let positions = categories.map { along(words[$0]) }.sorted()
        let spacings = zip(positions, positions.dropFirst()).map { $1 - $0 }.sorted()
        let medianHeight = categories.map { words[$0].height }.sorted()[categories.count / 2]
        guard let spacing = spacings.isEmpty ? nil : spacings[spacings.count / 2],
              spacing > medianHeight * 0.5 else { return nil }
        let tolerance = max(0.5 * spacing, medianHeight)

        let lineEdge = vertical
            ? categories.map { words[$0].box.minY }.min()!
            : categories.map { words[$0].box.maxX }.max()!
        let categorySet = Set(categories)
        var used = categorySet
        var found: [(category: Int, value: Int)] = []
        for (index, word) in words.enumerated() where !categorySet.contains(index) {
            guard word.number != nil else { continue }
            // Clearly above (right of) the categories: fragments of one rotated label do not count.
            let margin = 0.3 * medianHeight
            let beyond = vertical ? word.box.maxY <= lineEdge - margin : word.box.minX >= lineEdge + margin
            guard beyond else { continue }
            let nearest = categories.min { abs(along(words[$0]) - along(word)) < abs(along(words[$1]) - along(word)) }!
            guard abs(along(words[nearest]) - along(word)) <= tolerance else { continue }
            found.append((nearest, index))
            used.insert(index)
        }
        guard !found.isEmpty else { return nil }

        // Category labels written on several lines above the row (vertical bars only).
        var extra: [Int: [Int]] = [:]
        if vertical {
            var top = lineEdge
            var taken = used
            while true {
                let added = words.indices.filter { index in
                    let word = words[index]
                    guard !taken.contains(index), word.number == nil, word.xy == nil,
                          word.box.maxY <= top + 0.3 * word.height,
                          word.box.maxY >= top - 1.5 * medianHeight else { return false }
                    return true
                }
                var assigned: [Int] = []
                for index in added {
                    let word = words[index]
                    let nearest = categories.min { abs(words[$0].midX - word.midX) < abs(words[$1].midX - word.midX) }!
                    guard abs(words[nearest].midX - word.midX) <= tolerance else { continue }
                    extra[nearest, default: []].append(index)
                    assigned.append(index)
                }
                guard !assigned.isEmpty else { break }
                taken.formUnion(assigned)
                top = assigned.map { words[$0].box.minY }.min()!
            }
            used = taken
        }

        func label(_ category: Int) -> String {
            let parts = (extra[category] ?? []) + [category]
            return parts.sorted { a, b in
                let wa = words[a], wb = words[b]
                if abs(wa.midY - wb.midY) > 0.5 * min(wa.height, wb.height) { return wa.midY < wb.midY }
                return wa.midX < wb.midX
            }.map { words[$0].text }.joined(separator: " ")
        }

        let pairs = found.map {
            ChartPair(label: label($0.category), value: words[$0.value].number!, valueText: words[$0.value].text)
        }
        let position = vertical ? lineEdge : categories.map { words[$0].box.minX }.min()!
        return Candidate(pairs: pairs, used: used, vertical: vertical, position: position)
    }

    // MARK: Marked points

    static func stackedPairs(_ words: [Word]) -> [ChartPair] {
        let numeric = words.filter { $0.number != nil }.sorted { $0.midY < $1.midY }
        var used = Set<Int>()
        var pairs: [ChartPair] = []
        for (i, upper) in numeric.enumerated() where !used.contains(i) {
            for (j, lower) in numeric.enumerated() where j > i && !used.contains(j) {
                let h = max(upper.height, lower.height)
                guard abs(upper.midX - lower.midX) <= 0.5 * h,
                      max(upper.height, lower.height) <= 1.6 * min(upper.height, lower.height),
                      lower.box.minY > upper.box.maxY else { continue }
                pairs.append(ChartPair(label: lower.text, value: upper.number!, valueText: upper.text))
                used.formUnion([i, j])
                break
            }
        }
        return pairs
    }
}
