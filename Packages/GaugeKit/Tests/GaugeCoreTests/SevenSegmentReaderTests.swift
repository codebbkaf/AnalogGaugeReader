import CoreGraphics
import CoreML
import Foundation
import Testing

@testable import GaugeCore

/// Returns the same characters (in image pixels) for every area, keeping those whose centre lies
/// in the area, and records the areas asked for.
private actor FakeDetector: SevenSegmentDetecting {
    nonisolated let inputSide = 320
    let characters: [SevenSegmentCharacter]
    private(set) var areas: [(CGRect, SevenSegmentInputFilter)] = []

    init(_ characters: [SevenSegmentCharacter]) {
        self.characters = characters
    }

    func characters(
        in image: CGImage, area: CGRect, filter: SevenSegmentInputFilter
    ) -> [SevenSegmentCharacter]? {
        areas.append((area, filter))
        guard filter == .none else { return nil }
        return characters.filter { area.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) }
    }
}

/// The committed model, compiled once per test process.
private actor CompiledSevenSegmentModel {
    static let shared = CompiledSevenSegmentModel()
    static let package = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../ModelAssets/SevenSegment/SevenSegmentDetector.mlpackage").standardized
    private var url: URL?

    func compiled() async throws -> URL {
        if let url { return url }
        let compiled = try await MLModel.compileModel(at: Self.package)
        url = compiled
        return compiled
    }
}

@Suite struct SevenSegmentReaderTests {
    static let photos = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../AnalogGaugeReader/SimulationImages").standardized

    private static func digit(_ value: Int, x: CGFloat, y: CGFloat = 100, height: CGFloat = 40, confidence: Double = 0.9)
        -> SevenSegmentCharacter
    {
        SevenSegmentCharacter(
            symbol: .digit(value), box: CGRect(x: x, y: y, width: height / 2, height: height),
            confidence: confidence)
    }

    private static func blankImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    // MARK: Search areas

    @Test func smallImagesAreSearchedWhole() {
        let areas = SevenSegmentReader.searchAreas(width: 320, height: 200)
        #expect(areas == [CGRect(x: 0, y: -60, width: 320, height: 320)])
    }

    @Test func largeImagesAreAlsoSearchedInOverlappingTiles() {
        let areas = SevenSegmentReader.searchAreas(width: 1200, height: 1600)
        #expect(areas.first == CGRect(x: -200, y: 0, width: 1600, height: 1600))
        let tiles = areas.dropFirst()
        #expect(tiles.allSatisfy { $0.width == 640 && $0.height == 640 })
        // x: 0, 320, 560; y: 0, 320, 640, 960.
        #expect(tiles.count == 12)
        #expect(tiles.allSatisfy { $0.minX >= 0 && $0.maxX <= 1200 && $0.minY >= 0 && $0.maxY <= 1600 })
        #expect(Set(tiles.map(\.minX)) == [0, 320, 560])
        #expect(Set(tiles.map(\.minY)) == [0, 320, 640, 960])
        // Photos at the size limit get relatively the same tiles.
        #expect(SevenSegmentReader.tileSide(forLongerSide: 3072) == 0.4 * 3072)
    }

    @Test func dropsTinyDigitsAndCharactersCutByATileEdge() {
        let area = CGRect(x: 100, y: 100, width: 640, height: 640)
        let size = CGSize(width: 1200, height: 1600)
        func usable(_ c: SevenSegmentCharacter) -> Bool {
            SevenSegmentReader.isUsable(c, area: area, imageSize: size, inputSide: 320)
        }
        #expect(usable(Self.digit(1, x: 300, y: 300, height: 40)))
        // 20 px high in the image = 10 px in the input.
        #expect(!usable(Self.digit(1, x: 300, y: 300, height: 20)))
        #expect(!usable(Self.digit(1, x: 90, y: 300, height: 40)))
        #expect(!usable(Self.digit(1, x: 300, y: 720, height: 40)))
        // A small dot is not a digit.
        #expect(usable(SevenSegmentCharacter(
            symbol: .dot, box: CGRect(x: 300, y: 300, width: 4, height: 4), confidence: 0.9)))
        // An edge of the image is not a cut.
        let corner = CGRect(x: 0, y: 0, width: 640, height: 640)
        #expect(SevenSegmentReader.isUsable(
            Self.digit(1, x: -2, y: -2, height: 40), area: corner, imageSize: size, inputSide: 320))
    }

    // MARK: Merging and clusters

    @Test func mergesDuplicatesByVoting() {
        let merged = SevenSegmentReader.merge([
            Self.digit(8, x: 100, confidence: 0.9),
            Self.digit(0, x: 101, confidence: 0.7),
            Self.digit(0, x: 99, confidence: 0.6),
            SevenSegmentCharacter(symbol: .dot, box: CGRect(x: 112, y: 132, width: 6, height: 6), confidence: 0.8),
            Self.digit(3, x: 300, confidence: 0.5),
        ])
        #expect(merged.count == 3)
        // 0 has 1.3 votes against 0.9 for the 8; its most confident box wins.
        #expect(merged.contains { $0.symbol == .digit(0) && $0.box.minX == 101 && $0.confidence == 0.7 })
        #expect(merged.contains { $0.symbol == .dot })
        #expect(merged.contains { $0.symbol == .digit(3) })
    }

    @Test func clustersSplitAtWideGapsAndDifferentSizes() {
        let characters = [
            Self.digit(1, x: 100), Self.digit(2, x: 125), Self.digit(3, x: 150),
            SevenSegmentCharacter(symbol: .dot, box: CGRect(x: 143, y: 134, width: 5, height: 5), confidence: 0.9),
            SevenSegmentCharacter(symbol: .minus, box: CGRect(x: 75, y: 117, width: 18, height: 5), confidence: 0.9),
            // Far to the right: another number.
            Self.digit(4, x: 400), Self.digit(5, x: 425),
            // Same place but much smaller: printed text.
            Self.digit(6, x: 180, y: 110, height: 15),
        ]
        let clusters = SevenSegmentReader.clusters(characters)
        #expect(clusters.count == 3)
        let decoder = SevenSegmentDecoder()
        let texts = Set(clusters.map { decoder.decode($0).text })
        #expect(texts == ["-12.3", "45", "6"])
    }

    @Test func dropsATrailingUnitSymbol() {
        let digits = [Self.digit(0, x: 100), Self.digit(4, x: 125)]
        // A lowercase c read as 6: shorter and sitting low.
        let c = SevenSegmentCharacter(
            symbol: .digit(6), box: CGRect(x: 150, y: 110, width: 18, height: 32), confidence: 0.9)
        let kept = SevenSegmentReader.withoutUnitSymbol(digits + [Self.digit(1, x: 75), c])
        #expect(!kept.contains(c))
        #expect(kept.count == 3)
        // A full-height last digit stays, and so does a short one aligned with the others.
        let full = Self.digit(6, x: 150)
        #expect(SevenSegmentReader.withoutUnitSymbol(digits + [Self.digit(1, x: 75), full]).count == 4)
        let short = SevenSegmentCharacter(
            symbol: .digit(6), box: CGRect(x: 150, y: 102, width: 18, height: 34), confidence: 0.9)
        #expect(SevenSegmentReader.withoutUnitSymbol(digits + [Self.digit(1, x: 75), short]).count == 4)
        // A 7 has no bottom segment, so its box is short and high: it stays.
        let seven = SevenSegmentCharacter(
            symbol: .digit(7), box: CGRect(x: 150, y: 100, width: 18, height: 32), confidence: 0.9)
        #expect(SevenSegmentReader.withoutUnitSymbol(digits + [Self.digit(1, x: 75), seven]).count == 4)
        // Two digits are too few to tell.
        #expect(SevenSegmentReader.withoutUnitSymbol([Self.digit(0, x: 100), c]).count == 2)
    }

    @Test func fitsTiltedRows() {
        #expect(SevenSegmentReader.fitted([(0, 10)], at: 50) == 10)
        #expect(abs(SevenSegmentReader.fitted([(0, 10), (10, 12), (20, 14)], at: 30) - 16) < 1e-9)
        // A tilted row: each digit 5 px lower than the one before; the last is in line.
        let row = (0..<4).map { Self.digit([2, 3, 5, 6][$0], x: 100 + CGFloat($0) * 25, y: 100 + CGFloat($0) * 5) }
        #expect(SevenSegmentReader.withoutUnitSymbol(row).count == 4)
    }

    @Test func evenSpacingScoresHigher() {
        let even = [Self.digit(1, x: 100), Self.digit(2, x: 125), Self.digit(3, x: 150)]
        let uneven = [Self.digit(1, x: 100), Self.digit(2, x: 105), Self.digit(3, x: 150)]
        #expect(SevenSegmentReader.regularity(even) == 1)
        #expect(SevenSegmentReader.regularity(uneven) < 0.6)
    }

    // MARK: Whole reading with a fake detector

    @Test func readsTheBestClusterAndMapsNothingElse() async throws {
        let display = [
            Self.digit(2, x: 500, y: 600, height: 60), Self.digit(6, x: 535, y: 600, height: 60),
            Self.digit(2, x: 570, y: 600, height: 60),
            SevenSegmentCharacter(symbol: .dot, box: CGRect(x: 562, y: 652, width: 8, height: 8), confidence: 0.9),
        ]
        // Printed text elsewhere: weaker and fewer.
        let noise = [Self.digit(1, x: 100, y: 100, height: 40, confidence: 0.5), Self.digit(7, x: 125, y: 100, height: 40, confidence: 0.4)]
        let detector = FakeDetector(display + noise)
        let reader = SevenSegmentReader(detector: detector)
        let reading = try await reader.read(Self.blankImage(width: 1200, height: 1600))
        #expect(reading.text == "26.2")
        #expect(reading.value == 26.2)
        let line = try #require(reading.lines.first)
        #expect(line.characters.map(\.box).contains(CGRect(x: 535, y: 600, width: 30, height: 60)))
        // Search (13 areas), then close-ups that try the colour filter first.
        let areas = await detector.areas
        #expect(areas.count > 13)
        let firstCloseUp = try #require(areas.dropFirst(13).first)
        guard case .dimUnsaturated(let display) = firstCloseUp.1 else {
            Issue.record("the close-up should try the colour filter first")
            return
        }
        #expect(display == CGRect(x: 500, y: 600, width: 100, height: 60))
    }

    @Test func emptyWhenNothingIsFound() async throws {
        let reader = SevenSegmentReader(detector: FakeDetector([]))
        #expect(try await reader.read(Self.blankImage(width: 400, height: 300)) == .empty)
        await #expect(throws: UprightImage.DecodingError.unreadableImage) {
            try await reader.read(photo: Data([1, 2, 3]))
        }
    }

    // MARK: The real model

    @Test func dimsGreyPixelsOnlyWhenThereIsColouredLight() {
        let side = 4
        // Grey everywhere: nothing to do.
        var grey = [UInt8](repeating: 128, count: side * side * 4)
        #expect(!SevenSegmentDetector.dimUnsaturated(&grey, side: side, covered: CGRect(x: 0, y: 0, width: 4, height: 4)))
        #expect(grey.allSatisfy { $0 == 128 })
        // One bright red pixel among grey ones: the grey turns black, the red stays.
        var mixed = grey
        mixed[0] = 250; mixed[1] = 40; mixed[2] = 20
        #expect(SevenSegmentDetector.dimUnsaturated(&mixed, side: side, covered: CGRect(x: 0, y: 0, width: 4, height: 4)))
        #expect(Array(mixed[0..<3]) == [250, 40, 20])
        #expect(Array(mixed[4..<7]) == [0, 0, 0])
    }

    @Test func decodesModelOutputCells() {
        let cells = 80 * 80
        var heatmap = [Float](repeating: 0, count: 12 * cells)
        var box = [Float](repeating: 0, count: 4 * cells)
        // A '7' at row 10, column 20, and a '-' below the threshold.
        let cell = 10 * 80 + 20
        heatmap[7 * cells + cell] = 0.8
        heatmap[11 * cells + cell + 5] = 0.2
        box[cell] = 0.5; box[cells + cell] = 0.25; box[2 * cells + cell] = 4; box[3 * cells + cell] = 8
        let peaks = SevenSegmentDetector.peaks(heatmap: heatmap, box: box, side: 320)
        #expect(peaks.count == 1)
        let peak = try? #require(peaks.first)
        #expect(peak?.symbol == .digit(7))
        // Centre (82, 41), size 16 x 32.
        #expect(peak?.box == CGRect(x: 74, y: 25, width: 16, height: 32))
        #expect(SevenSegmentDetector.peaks(heatmap: [1], box: [], side: 320).isEmpty)
    }

    @Test func readsModelOutputsInLogicalOrder() throws {
        // 2 x 3 Float32 values with a padded row (stride 4).
        let padded = try MLMultiArray(shape: [2, 4], dataType: .float32)
        for i in 0..<8 { padded[i] = NSNumber(value: Float(i)) }
        let strided = try MLMultiArray(
            dataPointer: padded.dataPointer, shape: [2, 3], dataType: .float32, strides: [4, 1])
        #expect(SevenSegmentDetector.floats(strided) == [0, 1, 2, 4, 5, 6])
        // Float16, as the model outputs.
        let half = try MLMultiArray(shape: [1, 2, 2], dataType: .float16)
        for (i, value) in [0.25, 0.5, 1, 2].enumerated() { half[i] = NSNumber(value: value) }
        #expect(SevenSegmentDetector.floats(half) == [0.25, 0.5, 1, 2])
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: CompiledSevenSegmentModel.package.path)))
    func readsPhotosOfDisplays() async throws {
        let detector = SevenSegmentDetector(modelURL: try await CompiledSevenSegmentModel.shared.compiled())
        try await detector.prepare()
        let reader = SevenSegmentReader(detector: detector)
        // A calculator, read from the file the same way the app does.
        let data = try Data(contentsOf: Self.photos.appending(path: "sevenseg-09.jpg"))
        let calculator = try await reader.read(photo: data)
        #expect(calculator.text == "12345678.")
        #expect(calculator.value == 12_345_678)
        // A small display in a large photo; boxes are in the photo's pixels.
        let image = try UprightImage.decode(Data(contentsOf: Self.photos.appending(path: "sevenseg-14.jpg")))
        let sign = try await reader.read(image)
        #expect(sign.value == 16.5)
        let box = try #require(sign.lines.first?.box)
        #expect(box.minX > 500 && box.maxX < 700 && box.minY > 330 && box.maxY < 450, "\(box)")
        await detector.unload()
    }
}
