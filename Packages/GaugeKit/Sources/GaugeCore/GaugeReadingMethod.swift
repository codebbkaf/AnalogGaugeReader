import CoreGraphics

/// What one way of reading a gauge has to say about a photo.
public enum MethodOutcome: Sendable, Hashable {
    /// `confidence` is `nil` if the method cannot judge itself.
    case value(Double, unit: String, confidence: ReadingConfidence?, isOutOfRange: Bool)
    case noReading(PartialGaugeAnalysis.Reason)
    /// The model answered, but not with a value. Contains the answer.
    case unclearAnswer(String)
}

/// One complete way of reading a gauge, from photo to value.
public protocol GaugeReadingMethod: Sendable {
    /// Loads what is needed, so that `read` can be timed without it.
    func prepare() async throws
    /// `image` must already be upright.
    func read(_ image: CGImage) async throws -> MethodOutcome
    /// Frees the memory. The method can be used again afterwards.
    func release() async
}

/// Reads the printed scale and the needle separately and computes the value from both.
public struct PipelineMethod: GaugeReadingMethod {
    private let pipeline: GaugeReadingPipeline
    private let load: @Sendable () async throws -> Void
    private let unload: @Sendable () async -> Void

    public init(
        _ pipeline: GaugeReadingPipeline, prepare: @escaping @Sendable () async throws -> Void,
        release: @escaping @Sendable () async -> Void
    ) {
        self.pipeline = pipeline
        load = prepare
        unload = release
    }

    /// The needle comes from the model, the scale from the printed numbers.
    public init(needleModel: NeedleModel) {
        self.init(
            GaugeReadingPipeline(
                reader: PrintedScaleReader(withoutModel: needleModel), needleFinder: needleModel,
                acceptsUnclearNeedle: true),
            prepare: {
                await TextFinder.warmUp()
                try await needleModel.prepare()
            },
            release: { await needleModel.unload() })
    }

    public func prepare() async throws { try await load() }

    public func read(_ image: CGImage) async throws -> MethodOutcome {
        switch try await pipeline.read(image) {
        case .reading(let analysis):
            .value(
                analysis.reading.value, unit: analysis.reading.unit,
                confidence: analysis.confidence, isOutOfRange: analysis.reading.isOutOfRange)
        case .needsCalibration(let partial): .noReading(partial.reason)
        }
    }

    public func release() async { await unload() }
}
