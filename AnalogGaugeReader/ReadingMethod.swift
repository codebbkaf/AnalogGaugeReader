import CoreGraphics
import Foundation
import GaugeCore
import GaugeMLX

/// The ways of reading a gauge that the user can choose from, in the order in which they run.
enum ReadingMethod: String, CaseIterable, Identifiable {
    case qwen3VL, qwen35, smolVLM2, gaugelens, mv2npp, builtIn

    var id: String { rawValue }

    var name: String {
        switch self {
        case .qwen3VL: "Qwen3-VL 2B"
        case .qwen35: "Qwen3.5 0.8B"
        case .smolVLM2: "SmolVLM2 500M"
        case .gaugelens: "gaugelens"
        case .mv2npp: "mv2npp-gauge-pose"
        case .builtIn: "內建演算法（對照組）"
        }
    }

    var detail: String {
        switch self {
        case .qwen3VL, .qwen35, .smolVLM2: "MLX · 視覺語言模型直接回答讀值"
        case .gaugelens, .mv2npp: "Core ML · 模型找指針，Apple Vision 讀刻度"
        case .builtIn: "影像處理找指針，Apple Vision 讀刻度，Qwen3-VL 補缺"
        }
    }

    /// Peak memory while reading a 3072-pixel photo, measured on a Mac with everything that the
    /// method loads, and the size of its model files.
    var resources: String {
        switch self {
        case .qwen3VL: "記憶體約 3.2 GB · 模型 1.8 GB"
        case .qwen35: "記憶體約 2.2 GB · 模型 650 MB"
        case .smolVLM2: "記憶體約 2.1 GB · 模型 1.0 GB"
        case .gaugelens: "記憶體約 0.3 GB · 模型 31 MB"
        case .mv2npp: "記憶體約 0.4 GB · 模型 39 MB"
        case .builtIn: "記憶體約 2.9 GB · 與 Qwen3-VL 共用 1.8 GB 模型"
        }
    }

    /// MLX cannot run in the simulator, so these methods only show invented answers there.
    var isDemo: Bool {
        #if targetEnvironment(simulator)
        switch self {
        case .qwen3VL, .qwen35, .smolVLM2: true
        case .gaugelens, .mv2npp, .builtIn: false
        }
        #else
        false
        #endif
    }

    /// Nothing is loaded until the method is used.
    func make() -> any GaugeReadingMethod {
        switch self {
        case .qwen3VL: Self.directReading("Qwen3-VL-2B-Instruct-4bit")
        case .qwen35: Self.directReading("Qwen3.5-0.8B-4bit")
        case .smolVLM2: Self.directReading("SmolVLM2-500M-Video-Instruct-mlx")
        case .gaugelens: Self.needleModel(.gaugelens, "GaugelensPoints")
        case .mv2npp: Self.needleModel(.pose, "GaugePose")
        case .builtIn: Self.builtInMethod()
        }
    }

    // Not `url(forResource:)`: if a file is missing, loading reports that itself.
    private static func resource(_ path: String) -> URL {
        Bundle.main.bundleURL.appending(path: path)
    }

    private static func needleModel(
        _ kind: NeedleModel.Kind, _ file: String
    ) -> any GaugeReadingMethod {
        PipelineMethod(needleModel: NeedleModel(
            kind, modelURL: resource("NeedleModels/\(file).mlmodelc")))
    }

    #if targetEnvironment(simulator)
    private static func directReading(_ folder: String) -> any GaugeReadingMethod {
        StubMethod()
    }

    private static func builtInMethod() -> any GaugeReadingMethod {
        let reader = PrintedScaleReader(withoutModel: NeedleDetector())
        return PipelineMethod(
            GaugeReadingPipeline(reader: reader), prepare: { await TextFinder.warmUp() },
            release: {})
    }
    #else
    private static func directReading(_ folder: String) -> any GaugeReadingMethod {
        DirectReadingMethod(service: VisionModelService(modelDirectory: resource(folder)))
    }

    private static func builtInMethod() -> any GaugeReadingMethod {
        let service = VisionModelService(modelDirectory: resource("Qwen3-VL-2B-Instruct-4bit"))
        return PipelineMethod(
            GaugeReadingPipeline(
                reader: PrintedScaleReader(model: MLXDialReader(service: service))),
            prepare: {
                await TextFinder.warmUp()
                try await service.load()
                await service.warmUp()
            },
            release: { await service.unload() })
    }
    #endif
}

#if targetEnvironment(simulator)
/// Invents an answer without looking at the photo. Set the environment variable `GAUGE_STUB` to
/// `error` or `unclear` to see how failures are shown.
nonisolated private struct StubMethod: GaugeReadingMethod {
    func prepare() async throws { try await Task.sleep(for: .seconds(1)) }

    func read(_ image: CGImage) async throws -> MethodOutcome {
        try await Task.sleep(for: .seconds(1))
        switch ProcessInfo.processInfo.environment["GAUGE_STUB"] {
        case "error": throw VisionModelError.missingModelFiles(["model.safetensors"])
        case "unclear": return .unclearAnswer("I cannot read this gauge.")
        default: return .value(5, unit: "bar", confidence: nil, isOutOfRange: false)
        }
    }

    func release() async {}
}
#endif
