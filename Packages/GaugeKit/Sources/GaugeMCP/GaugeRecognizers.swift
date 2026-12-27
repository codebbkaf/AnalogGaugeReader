import CoreGraphics
import Foundation
import GaugeCore

/// The Core ML needle methods that `read_analog_gauge` may use. The MLX methods are left out on
/// purpose: the language model that calls the tools already fills the memory.
public enum NeedleMethodID: String, CaseIterable, Sendable {
    /// gaugelens first; mv2npp only if gaugelens gives no value. The default.
    case gaugelensMv2npp = "gaugelens_mv2npp"
    case gaugelens
    case mv2npp

    public static let `default` = NeedleMethodID.gaugelensMv2npp
}

/// What the tools use to read a photo. Tests may replace it.
public protocol GaugeRecognizing: Sendable {
    /// `image` is upright.
    func readGauge(_ image: CGImage, method: NeedleMethodID) async throws -> GaugeToolReading
    func readSevenSegment(_ image: CGImage) async throws -> SevenSegmentReading
    func readChartOrTable(_ image: CGImage) async throws -> ChartTableReading
}

/// The result of `read_analog_gauge`.
public struct GaugeToolReading: Sendable, Equatable {
    public var outcome: MethodOutcome
    /// The method that produced `outcome` (for `gaugelens_mv2npp`, the one that was used last).
    public var method: NeedleMethodID

    public init(outcome: MethodOutcome, method: NeedleMethodID) {
        self.outcome = outcome
        self.method = method
    }
}

public enum GaugeRecognizerError: Error, Equatable, Sendable, CustomStringConvertible {
    case chartReaderUnavailable

    public var description: String {
        switch self {
        case .chartReaderUnavailable:
            "讀表格與圖表需要 iOS 26 / macOS 26。Reading charts and tables needs iOS 26 or macOS 26."
        }
    }
}

/// The real readers: Core ML needle models, the seven-segment detector and Vision.
///
/// Models load on first use. The seven-segment detector stays loaded (5 MB); each needle model is
/// released after its reading, like in the app's method comparison.
public actor CoreMLGaugeRecognizers: GaugeRecognizing {
    private let needleModelFolder: URL
    private let sevenSegmentDetector: SevenSegmentDetector

    /// - Parameters:
    ///   - needleModelFolder: Contains `GaugelensPoints.mlmodelc` and `GaugePose.mlmodelc`.
    ///   - sevenSegmentModel: The compiled `SevenSegmentDetector.mlmodelc`.
    public init(needleModelFolder: URL, sevenSegmentModel: URL) {
        self.needleModelFolder = needleModelFolder
        sevenSegmentDetector = SevenSegmentDetector(modelURL: sevenSegmentModel)
    }

    public func readGauge(_ image: CGImage, method: NeedleMethodID) async throws -> GaugeToolReading {
        switch method {
        case .gaugelens, .mv2npp:
            return GaugeToolReading(outcome: try await read(image, with: method), method: method)
        case .gaugelensMv2npp:
            let first = try await read(image, with: .gaugelens)
            if case .value = first { return GaugeToolReading(outcome: first, method: .gaugelens) }
            return GaugeToolReading(outcome: try await read(image, with: .mv2npp), method: .mv2npp)
        }
    }

    private func read(_ image: CGImage, with method: NeedleMethodID) async throws -> MethodOutcome {
        let model: NeedleModel
        switch method {
        case .gaugelens, .gaugelensMv2npp:
            model = NeedleModel(
                .gaugelens, modelURL: needleModelFolder.appending(path: "GaugelensPoints.mlmodelc"))
        case .mv2npp:
            model = NeedleModel(.pose, modelURL: needleModelFolder.appending(path: "GaugePose.mlmodelc"))
        }
        let reading = PipelineMethod(needleModel: model)
        do {
            try await reading.prepare()
            let outcome = try await reading.read(image)
            await reading.release()
            return outcome
        } catch {
            await reading.release()
            throw error
        }
    }

    public func readSevenSegment(_ image: CGImage) async throws -> SevenSegmentReading {
        try await SevenSegmentReader(detector: sevenSegmentDetector).read(image)
    }

    public func readChartOrTable(_ image: CGImage) async throws -> ChartTableReading {
        guard #available(iOS 26, macOS 26, *) else {
            throw GaugeRecognizerError.chartReaderUnavailable
        }
        return try await ChartTableReader().read(image)
    }

    /// Frees the seven-segment model. It loads again when needed.
    public func unload() async {
        await sevenSegmentDetector.unload()
    }
}
