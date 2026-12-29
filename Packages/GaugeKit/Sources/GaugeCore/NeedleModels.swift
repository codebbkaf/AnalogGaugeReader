import CoreGraphics
import CoreML
import Foundation

/// Finds needles with a Core ML model made by `scripts/convert_needle_models.sh`.
public actor NeedleModel: NeedleFinding {
    public enum Kind: Sendable {
        /// `GaugelensPoints`: heatmaps of the needle's pivot and tip in a crop of the dial.
        case gaugelens
        /// `GaugePose`: a YOLO11 pose model that finds the gauge in the whole photo by itself.
        case pose

        /// Pixels along each side of the model's square input.
        fileprivate var side: Int {
            switch self {
            case .gaugelens: 256
            case .pose: 640
            }
        }

        private var computeUnits: MLComputeUnits {
            #if targetEnvironment(simulator)
            .cpuOnly
            #else
            switch self {
            case .gaugelens: .all
            // On an iPhone, compiling it for the GPU ends the app: "MLIR pass manager failed" in
            // MPSGraph, which cannot be caught. The Neural Engine has no 32-bit numbers.
            case .pose: .cpuOnly
            }
            #endif
        }

        fileprivate var configuration: MLModelConfiguration {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = computeUnits
            return configuration
        }
    }

    private let kind: Kind
    private let modelURL: URL
    private var model: MLModel?
    private var last: (image: CGImage, area: CGRect, output: [Float])?

    /// - Parameter modelURL: The compiled model, an `.mlmodelc` folder.
    public init(_ kind: Kind, modelURL: URL) {
        self.kind = kind
        self.modelURL = modelURL
    }

    /// Also runs the model once, because the first run takes much longer than the others.
    public func prepare() async throws {
        guard model == nil else { return }
        let shape = [1, 3, kind.side, kind.side]
        _ = try predict(MLShapedArray(repeating: 0, shape: shape))
    }

    /// Frees the model's memory. It is loaded again when needed.
    public func unload() {
        model = nil
        last = nil
    }

    public func findNeedle(
        in image: CGImage, center: NormalizedPoint, radius: Double
    ) async throws -> NeedleDetection? {
        let (width, height) = (Double(image.width), Double(image.height))
        let area: CGRect
        switch kind {
        case .gaugelens:
            // The model was trained on crops of 1.3 times the size of the dial.
            let half = 1.3 * radius * width
            area = CGRect(
                x: center.x * width - half, y: center.y * height - half,
                width: 2 * half, height: 2 * half)
        case .pose:
            let side = max(width, height)
            area = CGRect(
                x: (width - side) / 2, y: (height - side) / 2, width: side, height: side)
        }
        guard area.width >= 1, area.width.isFinite else { return nil }
        let output: [Float]
        if let last, last.image === image, last.area == area {
            output = last.output
        } else {
            guard let input = Self.input(image, area: area, kind) else { return nil }
            output = try predict(input)
            // The pose model sees the whole photo whatever centre it is given, and the reader asks
            // it about the same photo more than once.
            last = (image, area, output)
        }
        let points = switch kind {
        case .gaugelens: Self.heatmapPoints(output)
        case .pose: Self.posePoints(output)
        }
        guard let points else { return nil }
        let (dx, dy) = (points.tip.x - points.pivot.x, points.tip.y - points.pivot.y)
        guard hypot(dx, dy) > 1e-6 else { return nil }
        var needle = NeedleDetection(
            angle: GaugeAngle.normalized(atan2(dx, -dy) * 180 / .pi),
            confidence: min(1, max(0, points.confidence)))
        // Only the pose model sees the whole photo, so only its pivot can correct the centre.
        guard kind == .pose else { return needle }

        let outputSide = Double(kind.side)
        func placed(_ point: CGPoint) -> NormalizedPoint {
            NormalizedPoint(
                x: (area.minX + point.x / outputSide * area.width) / width,
                y: (area.minY + point.y / outputSide * area.height) / height)
        }
        let pivot = placed(points.pivot)
        needle.pivot = pivot
        needle.tip = placed(points.tip)
        needle.scalePoints = points.scale?.map(placed)
        return needle
    }

    /// Not `async`, so that the model cannot be unloaded halfway.
    private func predict(_ input: MLShapedArray<Float>) throws -> [Float] {
        let features = try MLDictionaryFeatureProvider(
            dictionary: ["image": MLFeatureValue(shapedArray: input)])
        let result = try loadedModel().prediction(from: features)
        return result.featureValue(for: "output")?.shapedArrayValue(of: Float.self)?.scalars ?? []
    }

    private func loadedModel() throws -> MLModel {
        if let model { return model }
        let loaded = try MLModel(contentsOf: modelURL, configuration: kind.configuration)
        model = loaded
        return loaded
    }

    // MARK: Input

    /// A square part of the image, which may extend beyond it, in the model's size and colours.
    private static func input(
        _ image: CGImage, area: CGRect, _ kind: Kind
    ) -> MLShapedArray<Float>? {
        let side = kind.side
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            // As in training: black around a crop, gray beside a photo that is not square.
            let gray: CGFloat = kind == .pose ? 114.0 / 255 : 0
            context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.interpolationQuality = .high
            let scale = Double(side) / area.width
            // Core Graphics has its origin at the bottom.
            context.draw(image, in: CGRect(
                x: -area.minX * scale, y: Double(side) - (Double(image.height) - area.minY) * scale,
                width: Double(image.width) * scale, height: Double(image.height) * scale))
            return true
        }
        guard isDrawn else { return nil }

        let (mean, deviation): ([Float], [Float]) = kind == .gaugelens
            ? ([0.485, 0.456, 0.406], [0.229, 0.224, 0.225]) : ([0, 0, 0], [1, 1, 1])
        var scalars = [Float](repeating: 0, count: 3 * side * side)
        for channel in 0..<3 {
            for index in 0..<side * side {
                let value = Float(pixels[4 * index + channel]) / 255
                scalars[channel * side * side + index] = (value - mean[channel]) / deviation[channel]
            }
        }
        return MLShapedArray(scalars: scalars, shape: [1, 3, side, side])
    }

    // MARK: Output

    struct Points: Equatable {
        var pivot: CGPoint
        var tip: CGPoint
        var confidence: Double
        /// 0, 25, 50, 75 and 100% of the scale; `nil` if the model was unsure of any.
        var scale: [CGPoint]? = nil
    }

    /// Four 64 × 64 maps: pivot, tip, and both ends of the scale, which are not used.
    static func heatmapPoints(_ scalars: [Float], side: Int = 64) -> Points? {
        guard scalars.count == 4 * side * side else { return nil }
        func peak(_ map: Int) -> (point: CGPoint, height: Double) {
            let values = scalars[map * side * side..<(map + 1) * side * side]
            let top = values.indices.max { values[$0] < values[$1] }! - values.startIndex
            // The centre of mass around the peak is more exact than the peak itself.
            var (x, y, total) = (0.0, 0.0, 0.0)
            for row in max(0, top / side - 2)...min(side - 1, top / side + 2) {
                for column in max(0, top % side - 2)...min(side - 1, top % side + 2) {
                    let weight = max(0, Double(values[values.startIndex + row * side + column]))
                    x += weight * Double(column)
                    y += weight * Double(row)
                    total += weight
                }
            }
            guard total > 0 else { return (CGPoint(x: top % side, y: top / side), 0) }
            return (
                CGPoint(x: x / total, y: y / total), Double(values[values.startIndex + top]))
        }
        let (pivot, tip) = (peak(0), peak(1))
        return Points(
            pivot: pivot.point, tip: tip.point, confidence: min(pivot.height, tip.height))
    }

    /// For each candidate: box (4), its score, then x, y and score of seven points: the pivot,
    /// the tip, the scale's minimum and maximum, and the scale at 25, 50 and 75%, as the model card
    /// lists them. All candidates' values of one kind come first.
    static func posePoints(_ scalars: [Float]) -> Points? {
        let rows = 26
        let count = scalars.count / rows
        guard count > 0, scalars.count == rows * count else { return nil }
        let best = (0..<count).max { scalars[4 * count + $0] < scalars[4 * count + $1] }!
        func value(_ row: Int) -> Double { Double(scalars[row * count + best]) }
        func point(_ index: Int) -> CGPoint { CGPoint(x: value(5 + 3 * index), y: value(6 + 3 * index)) }
        // Minimum, 25%, 50%, 75%, maximum.
        let order = [2, 4, 5, 6, 3]
        let isSure = order.allSatisfy { value(7 + 3 * $0) >= minimumScalePoint }
        return Points(
            pivot: point(0), tip: point(1), confidence: min(value(4), value(7), value(10)),
            scale: isSure ? order.map(point) : nil)
    }

    /// Lowest score of a scale point that is used.
    static let minimumScalePoint = 0.5
}
