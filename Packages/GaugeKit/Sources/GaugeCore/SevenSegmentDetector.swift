import CoreGraphics
import CoreML
import CoreVideo
import Foundation

/// How the pixels are changed before the detector sees them.
public enum SevenSegmentInputFilter: Sendable, Equatable {
    /// The pixels as they are.
    case none
    /// Darkens grey pixels and keeps strongly coloured ones. Coloured LED displays show their unlit
    /// segments in grey; without this the detector often reads every digit as an 8.
    ///
    /// Applies only when `display` (the box around the characters found so far, in image pixels)
    /// has dark background, as an LED display has and an LCD has not, and the area holds strongly
    /// coloured light.
    case dimUnsaturated(display: CGRect)
}

/// Finds the characters of seven-segment displays in a square part of an image.
public protocol SevenSegmentDetecting: Sendable {
    /// Pixels along each side of the detector's square input.
    var inputSide: Int { get }

    /// The characters in `area`, without any decoding.
    ///
    /// - Parameters:
    ///   - image: Upright pixels.
    ///   - area: A square in image pixels, origin at the TOP-left. It may reach beyond the image;
    ///     the outside is filled with the training data's letterbox grey.
    /// - Returns: Boxes in image pixels (origin top-left); `nil` when `filter` does not apply to
    ///   this area.
    func characters(
        in image: CGImage, area: CGRect, filter: SevenSegmentInputFilter
    ) async throws -> [SevenSegmentCharacter]?
}

/// The self-trained seven-segment character detector (`SevenSegmentDetector.mlpackage`, see
/// `scripts/sevenseg/README.md` for its interface).
///
/// In the app the compiled model is at
/// `Bundle.main.url(forResource: "SevenSegmentDetector", withExtension: "mlmodelc")`.
public actor SevenSegmentDetector: SevenSegmentDetecting {
    public enum DetectorError: Error, Equatable, Sendable {
        case cannotPrepareInput
        case unexpectedOutput
    }

    public nonisolated let inputSide = 320
    /// Model output cells are this many input pixels apart.
    static let stride = 4
    static let classCount = 12
    /// The letterbox grey of the training data.
    static let letterboxGrey: UInt8 = 114
    /// Peaks below this score are ignored (fixed before training was finished, see the README).
    public static let threshold: Float = 0.3

    /// `dimUnsaturated` applies when this share of the pixels is more colourful than
    /// `minimumColourfulness`.
    static let colourfulShare = 0.005
    /// Colourfulness is max(R, G, B) - min(R, G, B), 0...255.
    static let minimumColourfulness = 100
    /// Pixels are black below `dimFrom` times the area's colourfulness and unchanged above
    /// `dimFrom + dimWidth` times it.
    static let dimFrom = 0.45
    static let dimWidth = 0.2
    /// `dimUnsaturated` applies only when a quarter of the display's pixels have max(R, G, B) below
    /// this. (Lit segments can fill most of a small display's box, so not the median.)
    static let maximumDisplayBrightness: UInt8 = 120

    private let modelURL: URL
    private var model: MLModel?

    /// - Parameter modelURL: The compiled model, an `.mlmodelc` folder.
    public init(modelURL: URL) {
        self.modelURL = modelURL
    }

    /// Loads the model and runs it once, because the first run takes much longer than the others.
    public func prepare() throws {
        guard model == nil else { return }
        let side = inputSide
        let pixels = [UInt8](repeating: Self.letterboxGrey, count: side * side * 4)
        _ = try predict(pixels)
    }

    /// Frees the model's memory. It is loaded again when needed.
    public func unload() {
        model = nil
    }

    public func characters(
        in image: CGImage, area: CGRect, filter: SevenSegmentInputFilter
    ) throws -> [SevenSegmentCharacter]? {
        guard area.width >= 1, area.width.isFinite, area.minX.isFinite, area.minY.isFinite else {
            return []
        }
        let side = inputSide
        let scale = Double(side) / area.width
        guard var pixels = Self.draw(image, area: area, side: side) else {
            throw DetectorError.cannotPrepareInput
        }
        if case .dimUnsaturated(let display) = filter {
            // The part of the input covered by the image.
            let covered = CGRect(
                x: -area.minX * scale, y: -area.minY * scale,
                width: Double(image.width) * scale, height: Double(image.height) * scale
            ).intersection(CGRect(x: 0, y: 0, width: side, height: side))
            let displayInInput = CGRect(
                x: (display.minX - area.minX) * scale, y: (display.minY - area.minY) * scale,
                width: display.width * scale, height: display.height * scale
            ).intersection(covered)
            guard !covered.isNull, !displayInInput.isNull,
                  let brightness = Self.darkQuartileBrightness(pixels, side: side, in: displayInInput.integral),
                  brightness < Self.maximumDisplayBrightness,
                  Self.dimUnsaturated(&pixels, side: side, covered: covered.integral)
            else { return nil }
        }
        let (heatmap, box) = try predict(pixels)
        return Self.peaks(heatmap: heatmap, box: box, side: side).map { peak in
            SevenSegmentCharacter(
                symbol: peak.symbol,
                box: CGRect(
                    x: area.minX + peak.box.minX / scale, y: area.minY + peak.box.minY / scale,
                    width: peak.box.width / scale, height: peak.box.height / scale),
                confidence: peak.confidence)
        }
    }

    // MARK: Model

    /// Not `async`, so that the model cannot be unloaded halfway.
    private func predict(_ pixels: [UInt8]) throws -> (heatmap: [Float], box: [Float]) {
        let buffer = try Self.pixelBuffer(pixels, side: inputSide)
        let features = try MLDictionaryFeatureProvider(
            dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)])
        let result = try loadedModel().prediction(from: features)
        let cells = (inputSide / Self.stride) * (inputSide / Self.stride)
        guard let heatmapArray = result.featureValue(for: "heatmap")?.multiArrayValue,
              let boxArray = result.featureValue(for: "box")?.multiArrayValue
        else { throw DetectorError.unexpectedOutput }
        let heatmap = Self.floats(heatmapArray), box = Self.floats(boxArray)
        guard heatmap.count == Self.classCount * cells, box.count == 4 * cells
        else { throw DetectorError.unexpectedOutput }
        return (heatmap, box)
    }

    /// The values in logical order. Reads Float16 and Float32 directly, because
    /// `MLShapedArray(converting:)` takes several times longer than the prediction.
    static func floats(_ array: MLMultiArray) -> [Float] {
        let shape = array.shape.map(\.intValue), strides = array.strides.map(\.intValue)
        let count = shape.reduce(1, *)
        guard count > 0, shape.count == strides.count else { return [] }
        func read<T>(_ type: T.Type, _ convert: (T) -> Float) -> [Float] {
            array.withUnsafeBytes { raw in
                let buffer = raw.bindMemory(to: type)
                var values = [Float](repeating: 0, count: count)
                var index = [Int](repeating: 0, count: shape.count)
                for i in 0..<count {
                    var offset = 0
                    for d in shape.indices { offset += index[d] * strides[d] }
                    values[i] = convert(buffer[offset])
                    // The next logical index, last dimension fastest.
                    var d = shape.count - 1
                    while d >= 0 {
                        index[d] += 1
                        if index[d] < shape[d] { break }
                        index[d] = 0
                        d -= 1
                    }
                }
                return values
            }
        }
        switch array.dataType {
        case .float32: return read(Float.self) { $0 }
        case .double: return read(Double.self) { Float($0) }
        #if arch(arm64)
        case .float16: return read(Float16.self) { Float($0) }
        #endif
        default: return MLShapedArray<Float>(converting: array).scalars
        }
    }

    private func loadedModel() throws -> MLModel {
        if let model { return model }
        let configuration = MLModelConfiguration()
        #if targetEnvironment(simulator)
        configuration.computeUnits = .cpuOnly
        #else
        configuration.computeUnits = .all
        #endif
        let loaded = try MLModel(contentsOf: modelURL, configuration: configuration)
        model = loaded
        return loaded
    }

    // MARK: Input

    /// RGBX pixels of `area` scaled to `side`, letterbox grey outside the image.
    static func draw(_ image: CGImage, area: CGRect, side: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            let grey = CGFloat(letterboxGrey) / 255
            context.setFillColor(CGColor(srgbRed: grey, green: grey, blue: grey, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.interpolationQuality = .high
            let scale = Double(side) / area.width
            // Core Graphics has its origin at the bottom.
            context.draw(image, in: CGRect(
                x: -area.minX * scale, y: Double(side) - (Double(image.height) - area.minY) * scale,
                width: Double(image.width) * scale, height: Double(image.height) * scale))
            return true
        }
        return isDrawn ? pixels : nil
    }

    /// The first quartile of max(R, G, B) over `rect`; `nil` for an empty rect.
    static func darkQuartileBrightness(_ pixels: [UInt8], side: Int, in rect: CGRect) -> UInt8? {
        let (x0, y0) = (max(0, Int(rect.minX)), max(0, Int(rect.minY)))
        let (x1, y1) = (min(side, Int(rect.maxX)), min(side, Int(rect.maxY)))
        guard x1 > x0, y1 > y0 else { return nil }
        var values: [UInt8] = []
        values.reserveCapacity((x1 - x0) * (y1 - y0))
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * side + x) * 4
                values.append(max(pixels[i], pixels[i + 1], pixels[i + 2]))
            }
        }
        values.sort()
        return values[values.count / 4]
    }

    /// Applies `SevenSegmentInputFilter.dimUnsaturated`; `false` (pixels unchanged) when `covered`
    /// holds no strongly coloured light.
    static func dimUnsaturated(_ pixels: inout [UInt8], side: Int, covered: CGRect) -> Bool {
        let (x0, y0) = (max(0, Int(covered.minX)), max(0, Int(covered.minY)))
        let (x1, y1) = (min(side, Int(covered.maxX)), min(side, Int(covered.maxY)))
        guard x1 > x0, y1 > y0 else { return false }
        func colourfulness(_ i: Int) -> Int {
            let (r, g, b) = (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
            return max(r, g, b) - min(r, g, b)
        }
        var histogram = [Int](repeating: 0, count: 256)
        for y in y0..<y1 {
            for x in x0..<x1 { histogram[colourfulness((y * side + x) * 4)] += 1 }
        }
        // The colourfulness that only `colourfulShare` of the pixels exceed.
        let total = (x1 - x0) * (y1 - y0)
        var above = 0
        var level = 255
        while level > 0 {
            above += histogram[level]
            if Double(above) > colourfulShare * Double(total) { break }
            level -= 1
        }
        guard level > minimumColourfulness else { return false }
        let from = dimFrom * Double(level), width = dimWidth * Double(level)
        for i in Swift.stride(from: 0, to: pixels.count, by: 4) {
            let weight = min(1, max(0, (Double(colourfulness(i)) - from) / width))
            for channel in 0..<3 {
                pixels[i + channel] = UInt8((Double(pixels[i + channel]) * weight).rounded(.down))
            }
        }
        return true
    }

    private static func pixelBuffer(_ pixels: [UInt8], side: Int) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(
            kCFAllocatorDefault, side, side, kCVPixelFormatType_32BGRA, attributes, &created
        ) == kCVReturnSuccess, let buffer = created
        else { throw DetectorError.cannotPrepareInput }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            throw DetectorError.cannotPrepareInput
        }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let target = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<side {
            for x in 0..<side {
                let source = (y * side + x) * 4, destination = y * rowBytes + x * 4
                target[destination] = pixels[source + 2]
                target[destination + 1] = pixels[source + 1]
                target[destination + 2] = pixels[source]
                target[destination + 3] = 255
            }
        }
        return buffer
    }

    // MARK: Output

    /// Every heatmap cell at or above `threshold` (the model already keeps only local maxima),
    /// boxes in input pixels.
    static func peaks(heatmap: [Float], box: [Float], side: Int) -> [SevenSegmentCharacter] {
        let width = side / stride
        let cells = width * width
        guard heatmap.count == classCount * cells, box.count == 4 * cells else { return [] }
        var found: [SevenSegmentCharacter] = []
        for classIndex in 0..<classCount {
            for cell in 0..<cells {
                let score = heatmap[classIndex * cells + cell]
                guard score >= threshold, score.isFinite else { continue }
                let (row, column) = cell.quotientAndRemainder(dividingBy: width)
                let s = Double(stride)
                let x = (Double(column) + Double(box[cell])) * s
                let y = (Double(row) + Double(box[cells + cell])) * s
                let w = Double(box[2 * cells + cell]) * s, h = Double(box[3 * cells + cell]) * s
                guard w > 0, h > 0,
                      let character = SevenSegmentCharacter(
                        classIndex: classIndex,
                        box: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h),
                        confidence: Double(score))
                else { continue }
                found.append(character)
            }
        }
        return found
    }
}
