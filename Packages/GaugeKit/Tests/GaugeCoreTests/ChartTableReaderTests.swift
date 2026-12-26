import CoreGraphics
import Foundation
import Testing

@testable import GaugeCore

@Suite struct ChartTableReaderTests {
    private static let folder = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../AnalogGaugeReader/SimulationImages").standardized

    /// A word centred at (x, y), 20 px high, 10 px per character.
    private func word(_ text: String, _ x: Double, _ y: Double, height: Double = 20) -> ChartText {
        let width = Double(max(text.count, 1)) * height / 2
        return ChartText(text: text, box: CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height))
    }

    private func pairs(_ words: [ChartText], table: ChartLayout.Table? = nil) -> [String: Double] {
        let result = ChartLayout.analyse(words: words, table: table)
        return Dictionary(result.pairs.map { ($0.label, $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Numbers

    @Test func parsesNumbersInBothStyles() {
        #expect(ChartNumber.parse("4.898,98", decimalComma: true) == 4898.98)
        #expect(ChartNumber.parse("18,00 %", decimalComma: true) == 18)
        #expect(ChartNumber.parse("2.449", decimalComma: true) == 2449)
        #expect(ChartNumber.parse("1,234.5", decimalComma: false) == 1234.5)
        #expect(ChartNumber.parse("1,234", decimalComma: false) == 1234)
        #expect(ChartNumber.parse("12.02", decimalComma: false) == 12.02)
        #expect(ChartNumber.parse("−3", decimalComma: false) == -3)
        #expect(ChartNumber.parse("-10,00", decimalComma: true) == -10)
        #expect(ChartNumber.parse("43.", decimalComma: false) == 43)
        #expect(ChartNumber.parse("1.000.000", decimalComma: false) == 1_000_000)
        #expect(ChartNumber.parse("一月", decimalComma: false) == nil)
        #expect(ChartNumber.parse("A線", decimalComma: false) == nil)
        #expect(ChartNumber.parse("30 5m", decimalComma: false) == nil)
        #expect(ChartNumber.parse("1.23.4", decimalComma: false) == nil)
    }

    @Test func detectsDecimalCommaAndXYLabels() {
        #expect(ChartNumber.usesDecimalComma(["20,00", "x"]))
        #expect(ChartNumber.usesDecimalComma(["2.449,49"]))
        #expect(!ChartNumber.usesDecimalComma(["5,25", "4,16", "1,1"]))
        #expect(ChartNumber.xyPair("5,25", decimalComma: false)! == ("5", 25))
        #expect(ChartNumber.xyPair("3, 9", decimalComma: true)! == ("3", 9))
        #expect(ChartNumber.xyPair("5,25", decimalComma: true) == nil)
        #expect(ChartNumber.xyPair("1,000", decimalComma: false) == nil)
        #expect(ChartNumber.xyPair("12", decimalComma: false) == nil)
    }

    // MARK: Layout

    @Test func pairsVerticalBarsByX() {
        let words = [
            word("每月產量", 400, 30),
            word("200", 60, 100), word("100", 60, 300), word("0", 66, 500),  // value axis
            word("120", 150, 280), word("95", 300, 330), word("143", 450, 250),
            word("一月", 150, 540), word("二月", 300, 540), word("三月", 450, 540),
        ]
        #expect(pairs(words) == ["一月": 120, "二月": 95, "三月": 143])
    }

    @Test func joinsCategoryLabelsOnSeveralLines() {
        let words = [
            word("19.3", 70, 165, height: 10), word("30.8", 147, 93, height: 10),
            word("Princess", 71, 288, height: 10), word("Spirited", 135, 289, height: 10),
            word("Away", 168, 289, height: 10),
            word("Mononoke", 71, 302, height: 10),
            word("1997", 71, 326, height: 10), word("2001", 147, 326, height: 10),
        ]
        #expect(pairs(words) == ["Princess Mononoke 1997": 19.3, "Spirited Away 2001": 30.8])
    }

    @Test func pairsHorizontalBarsByY() {
        let words = [
            word("North", 60, 100), word("South", 60, 200), word("West", 60, 300),
            word("42", 300, 100), word("17", 180, 200), word("88", 420, 301),
            word("0", 100, 360), word("50", 260, 360), word("100", 420, 360),
        ]
        #expect(pairs(words) == ["North": 42, "South": 17, "West": 88])
    }

    @Test func readsSpreadsheetColumnsAsTable() {
        let words = [
            word("x", 60, 57), word("y=x2", 136, 52),
            word("1", 61, 86), word("1", 136, 85),
            word("2", 60, 118), word("4", 135, 117),
            word("3", 61, 148), word("9", 135, 148),
            word("4", 61, 179), word("16", 136, 178),
        ]
        let result = ChartLayout.analyse(words: words, table: nil)
        #expect(result.table == [["x", "y=x2"], ["1", "1"], ["2", "4"], ["3", "9"], ["4", "16"]])
        #expect(pairs(words) == ["1": 1, "2": 4, "3": 9, "4": 16])
    }

    @Test func usesVisionTableAndIgnoresTextsInsideIt() {
        let table = ChartLayout.Table(
            cells: [["產線日報表"], ["產線", "今日產量（件）"], ["A線", "412"], ["B線", "389"]],
            box: CGRect(x: 100, y: 100, width: 800, height: 300))
        let words = [
            word("A線", 300, 230), word("412", 700, 230), word("B線", 300, 310), word("389", 700, 310),
        ]
        let result = ChartLayout.analyse(words: words, table: table)
        #expect(result.table?.count == 4)
        #expect(result.pairs.map(\.label) == ["A線", "B線"])
        #expect(result.pairs.map(\.value) == [412, 389])
    }

    @Test func pairsXYDataLabels() {
        let words = [word("1,1", 330, 300), word("2,4", 390, 270), word("5,25", 560, 128)]
        #expect(pairs(words) == ["1": 1, "2": 4, "5": 25])
    }

    @Test func pairsMarkedPointsAboveTheirXPosition() {
        // Line chart: the value label sits above the label of its x position.
        let words = [
            word("Zinssatz", 500, 30),
            word("20,00", 140, 286), word("10,00", 140, 533), word("0,00", 143, 781),  // axis
            word("8,00%", 361, 308), word("50,00%", 360, 512),
            word("2,00%", 863, 456), word("80,00 %", 863, 507),
        ]
        #expect(pairs(words) == ["50,00%": 8, "80,00 %": 2])
    }

    @Test func removesValueAxisTicks() {
        let words = [word("100", 95, 105), word("90", 100, 150), word("80", 100, 195)]
        #expect(ChartLayout.removingTicks(words.map {
            ChartLayout.Word(text: $0.text, box: $0.box, number: Double($0.text), xy: nil, isVertical: false)
        }).isEmpty)
        #expect(pairs(words).isEmpty)
    }

    // MARK: Real images

    /// Pair accuracy on the chart and table images of `SimulationImages` (US-001).
    @Test func readsTaskCharts() async throws {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        let catalog = try SimulationCatalog.load(from: Self.folder)
        let reader = ChartTableReader()
        var allCorrect = 0
        var itemsFound = 0
        var itemsTotal = 0
        var report = ""
        let charts = catalog.images.filter { $0.kind == .chart }
        for image in charts {
            let data = try Data(contentsOf: Self.folder.appending(path: image.file))
            let start = ContinuousClock.now
            let reading = try await reader.read(photo: data)
            let elapsed = ContinuousClock.now - start
            let items = image.answers.items ?? []
            let score = ChartPairScore(items: items, pairs: reading.pairs)
            itemsFound += score.found
            itemsTotal += items.count
            if score.allCorrect { allCorrect += 1 }
            report += "\(image.id): \(score.found)/\(items.count) found, \(score.contradicting) wrong, "
                + "\(reading.pairs.count) pairs, table \(reading.table?.count ?? 0) rows, "
                + "\(elapsed.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2))))"
                + (score.allCorrect ? " ALL CORRECT" : "") + "\n"
            for pair in reading.pairs { report += "    \(pair.label) -> \(pair.value) (\(pair.valueText))\n" }
        }
        report += "Images with all pairs correct: \(allCorrect)/\(charts.count); items \(itemsFound)/\(itemsTotal)\n"
        print(report)
        if let path = ProcessInfo.processInfo.environment["GAUGE_CHART_REPORT"] {
            try report.write(toFile: path, atomically: true, encoding: .utf8)
        }
        #expect(allCorrect * 2 >= charts.count, "\(report)")
    }

    @Test func scoringMatchesLabelsByTextOrNumber() {
        let items = [
            SimulationAnswer.Item(label: "Eigenkapitalrendite bei 50 % Fremdkapital", value: 18),
            SimulationAnswer.Item(label: "A 線", value: 412),
            SimulationAnswer.Item(label: "Princess Mononoke", value: 19.3),
        ]
        let good = ChartPairScore(items: items, pairs: [
            ChartPair(label: "50,00%", value: 18, valueText: "18,00 %"),
            ChartPair(label: "A線", value: 412, valueText: "412"),
            ChartPair(label: "Princess Mononoke 1997", value: 19.3, valueText: "19.3"),
        ])
        #expect(good.allCorrect)
        let bad = ChartPairScore(items: items, pairs: [
            ChartPair(label: "A線", value: 420, valueText: "420"),
            ChartPair(label: "51,00%", value: 18, valueText: "18"),
        ])
        #expect(bad.found == 0)
        #expect(bad.contradicting == 1)
        #expect(!bad.allCorrect)
    }
}

/// How a reading's pairs compare with a catalog answer.
///
/// A pair matches an answer item when the values agree within 0.5% and the labels match:
/// equal or one contains the other (case and spaces ignored), or the pair's label is a number
/// that appears in the answer's label (a line chart's x position, e.g. "50,00%" for
/// "Eigenkapitalrendite bei 50 % Fremdkapital"). An image is all correct when every item has a
/// matching pair and no pair with a matching label has a different value.
struct ChartPairScore {
    var found = 0
    var contradicting = 0
    var itemCount = 0
    var allCorrect: Bool { found == itemCount && contradicting == 0 }

    init(items: [SimulationAnswer.Item], pairs: [ChartPair]) {
        itemCount = items.count
        for item in items {
            let labelled = pairs.filter { Self.labelsMatch(item.label, $0.label) }
            if labelled.contains(where: { Self.valuesMatch(item.value, $0.value) }) {
                found += 1
            } else if !labelled.isEmpty {
                contradicting += 1
            }
        }
    }

    static func valuesMatch(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) <= 0.005 * max(1, abs(a))
    }

    static func labelsMatch(_ answer: String, _ label: String) -> Bool {
        let a = ChartLayout.normalized(answer), l = ChartLayout.normalized(label)
        guard !l.isEmpty else { return false }
        if a == l { return true }
        let isNumber = ChartNumber.parse(label, decimalComma: label.contains(",")) != nil
        if !isNumber, min(a.count, l.count) >= 2, a.contains(l) || l.contains(a) { return true }
        guard let number = ChartNumber.parse(label, decimalComma: label.contains(",")) else { return false }
        let numbers = answer.matches(of: #/[0-9]+(?:[.,][0-9]+)?/#).compactMap {
            Double($0.output.replacingOccurrences(of: ",", with: "."))
        }
        return numbers.contains(number)
    }
}
