import CoreGraphics
import CoreImage
import Foundation
import MLX
import MLXLMCommon
import MLXVLM

/// Why a local model folder cannot be used.
public enum VisionModelError: LocalizedError, Equatable {
    case modelDirectoryNotFound(URL)
    /// Names of the files that are absent or empty.
    case missingModelFiles([String])
    case imageScalingFailed

    public var errorDescription: String? {
        switch self {
        case .modelDirectoryNotFound(let url):
            "Model folder not found: \(url.path)"
        case .missingModelFiles(let names):
            "Model files missing or empty: \(names.joined(separator: ", "))"
        case .imageScalingFailed:
            "The image could not be scaled for the model."
        }
    }
}

/// Runs a vision model, such as Qwen3-VL, from a local folder. It never downloads anything.
///
/// Does not work in the iOS Simulator, which lacks the Metal features MLX needs.
public actor VisionModelService {
    public struct Configuration: Sendable {
        /// Longest image side, in pixels, given to the model. Larger images are scaled down.
        ///
        /// mlx-swift-lm separately limits an image to about 1.3 megapixels, so raising this
        /// above the default has little effect on images that are close to square.
        public var maxImageSide: Int
        /// Value for `MLX.Memory.cacheLimit`, in bytes. MLX has one limit for the whole process.
        public var cacheLimit: Int

        public init(maxImageSide: Int = 1024, cacheLimit: Int = 20 * 1024 * 1024) {
            precondition(maxImageSide > 0 && cacheLimit >= 0)
            self.maxImageSide = maxImageSide
            self.cacheLimit = cacheLimit
        }
    }

    public struct Response: Sendable, Equatable {
        public let text: String
        /// Tokens in the prompt, including those that represent the image.
        public let promptTokenCount: Int
        public let generatedTokenCount: Int
        /// `true` when the answer was cut off at `maxTokens`.
        public let reachedTokenLimit: Bool
    }

    /// Every file that loading needs, as downloaded by `scripts/download_model.sh`.
    static let requiredFiles = [
        "config.json", "model.safetensors", "preprocessor_config.json", "tokenizer.json",
        "tokenizer_config.json",
    ]

    private let modelDirectory: URL
    private let configuration: Configuration
    /// Holds the model once finished. Callers share it, so the model is loaded only once.
    private var loading: Task<ModelContainer, any Error>?
    /// Running requests, so that `unload()` can cancel them and wait until they stop.
    private var requests: [UUID: RunningRequest] = [:]

    private struct RunningRequest: Sendable {
        let cancel: @Sendable () -> Void
        let wait: @Sendable () async -> Void
    }

    public init(modelDirectory: URL, configuration: Configuration = .init()) {
        self.modelDirectory = modelDirectory
        self.configuration = configuration
    }

    /// Loads the model if it is not loaded yet. `respond` also does this when needed.
    public func load() async throws {
        _ = try await container()
    }

    /// Answers `prompt` about `image`, always choosing the likeliest token (temperature 0).
    ///
    /// `image` must already be upright. `maxImageSide` can lower the configured limit: fewer
    /// pixels are read faster. Throws `CancellationError` if the calling task is
    /// cancelled or `unload()` is called; a step already running on the GPU finishes first.
    public func respond(
        to prompt: String, image: CGImage, maxTokens: Int = 512, maxImageSide: Int = .max
    ) async throws -> Response {
        try Task.checkCancellation()
        let image = try image.scaledDown(toFit: min(maxImageSide, configuration.maxImageSide))
        return try await perform { context in
            try await Self.generate(prompt: prompt, image: image, maxTokens: maxTokens, in: context)
        }
    }

    /// Runs `action` with the loaded model (loading it first if needed), as one request that
    /// `unload()` cancels and waits for, like `respond`. For other kinds of prompts, such as
    /// `MLXToolCallingModel`'s text-only conversations.
    func perform<R: Sendable>(
        _ action: @escaping @Sendable (ModelContext) async throws -> R
    ) async throws -> R {
        try Task.checkCancellation()
        let id = UUID()
        let request = Task {
            let container = try await self.container()
            try Task.checkCancellation()
            return try await container.perform { context in try await action(context) }
        }
        requests[id] = RunningRequest(cancel: { request.cancel() }, wait: { _ = await request.result })
        defer { requests[id] = nil }
        return try await withTaskCancellationHandler {
            try await request.value
        } onCancel: {
            request.cancel()
        }
    }

    /// Cancels running requests, waits for them to stop, and frees the model's memory.
    /// The next `load` or `respond` loads the model again.
    public func unload() async {
        let loading = self.loading
        self.loading = nil
        let requests = Array(self.requests.values)
        for request in requests { request.cancel() }
        for request in requests { await request.wait() }
        await Self.waitUntilLoaded(loading)
        MLX.Memory.clearCache()
    }

    /// A separate function so that the model is not kept alive by its result in `unload()`.
    private static func waitUntilLoaded(_ loading: consuming Task<ModelContainer, any Error>?) async {
        _ = await loading?.result
    }

    private func container() async throws -> ModelContainer {
        if let loading { return try await loading.value }

        try Self.checkFiles(in: modelDirectory)
        MLX.Memory.cacheLimit = configuration.cacheLimit
        let task = Task { [modelDirectory] in
            try await VLMModelFactory.shared.loadContainer(
                from: modelDirectory, using: LocalTokenizerLoader())
        }
        loading = task
        do {
            return try await task.value
        } catch {
            // Let the next call try again, unless another load has already started.
            if loading == task { loading = nil }
            throw error
        }
    }

    private static func checkFiles(in directory: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { throw VisionModelError.modelDirectoryNotFound(directory) }

        let missing = requiredFiles.filter { name in
            // Resolve links first: the size of a symbolic link is not the size of its target.
            let path = directory.appending(path: name).resolvingSymlinksInPath().path
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            return (attributes?[.size] as? Int ?? 0) == 0
        }
        guard missing.isEmpty else { throw VisionModelError.missingModelFiles(missing) }
    }

    private static func generate(
        prompt: String, image: CGImage, maxTokens: Int, in context: ModelContext
    ) async throws -> Response {
        do {
            let input = try await context.processor.prepare(
                input: UserInput(prompt: prompt, images: [.ciImage(CIImage(cgImage: image))]))
            try Task.checkCancellation()

            let (stream, generation) = try generateTokensTask(
                input: input,
                parameters: GenerateParameters(maxTokens: maxTokens, temperature: 0),
                context: context)
            var tokens: [Int] = []
            var info: GenerateCompletionInfo?
            for await event in stream {
                switch event {
                case .token(let token): tokens.append(token)
                case .info(let completion): info = completion
                }
            }
            // Cancelling ends the stream at once, while the GPU may still be using the model.
            await generation.value
            try Task.checkCancellation()

            return Response(
                text: context.tokenizer.decode(tokenIds: tokens, skipSpecialTokens: true),
                promptTokenCount: input.text.tokens.size,
                generatedTokenCount: tokens.count,
                reachedTokenLimit: info?.stopReason == .length)
        }
    }
}

extension CGImage {
    /// The image itself if its longest side is at most `maxSide`, otherwise a smaller sRGB copy
    /// with the same proportions. Transparent areas of a copy become white.
    func scaledDown(toFit maxSide: Int) throws -> CGImage {
        max(width, height) > maxSide ? try scaled(toLongestSide: maxSide) : self
    }

    /// The image itself if its longest side is at least `minSide`, otherwise a larger copy
    /// like those of `scaledDown`.
    func scaledUp(toReach minSide: Int) throws -> CGImage {
        max(width, height) < minSide ? try scaled(toLongestSide: minSide) : self
    }

    private func scaled(toLongestSide side: Int) throws -> CGImage {
        let scale = Double(side) / Double(max(width, height))
        let size = CGSize(
            width: max(1, (Double(width) * scale).rounded()),
            height: max(1, (Double(height) * scale).rounded()))
        guard
            let context = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height),
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw VisionModelError.imageScalingFailed }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.draw(self, in: CGRect(origin: .zero, size: size))
        guard let result = context.makeImage() else { throw VisionModelError.imageScalingFailed }
        return result
    }
}
