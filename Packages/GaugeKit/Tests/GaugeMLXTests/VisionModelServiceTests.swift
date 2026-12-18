import CoreGraphics
import Foundation
import GaugeFixtures
import MLX
import Testing

@testable import GaugeMLX

/// Tests that need no model.
@Suite struct VisionModelFilesTests {
    private let image = GaugeFixture(GaugeTestSet.standard[0]).cgImage

    @Test func missingFolderIsReported() async {
        let folder = URL(filePath: "/nonexistent-model")
        let service = VisionModelService(modelDirectory: folder)
        await #expect(throws: VisionModelError.modelDirectoryNotFound(folder)) {
            try await service.load()
        }
        await #expect(throws: VisionModelError.modelDirectoryNotFound(folder)) {
            try await service.respond(to: "Hi", image: image)
        }
    }

    @Test func missingAndEmptyFilesAreReportedByName() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in VisionModelService.requiredFiles where name != "tokenizer.json" {
            let content = name == "model.safetensors" ? Data() : Data("{}".utf8)
            try content.write(to: folder.appending(path: name))
        }

        let service = VisionModelService(modelDirectory: folder)
        let error = VisionModelError.missingModelFiles(["model.safetensors", "tokenizer.json"])
        await #expect(throws: error) { try await service.load() }
        #expect(error.localizedDescription.contains("model.safetensors, tokenizer.json"))
    }

    @Test(arguments: [
        (3000, 1500, 1024, 1024, 512),
        (1500, 3000, 1024, 512, 1024),
        (1024, 768, 1024, 1024, 768),
        (200, 100, 1024, 200, 100),
        (200, 100, 50, 50, 25),
        (3000, 1, 100, 100, 1),
    ])
    func imagesAreOnlyScaledDown(
        width: Int, height: Int, limit: Int, expectedWidth: Int, expectedHeight: Int
    ) throws {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let scaled = try #require(context.makeImage()).scaledDown(toFit: limit)
        #expect(scaled.width == expectedWidth)
        #expect(scaled.height == expectedHeight)
    }

    @Test func defaultLimitIs1024Pixels() {
        #expect(VisionModelService.Configuration().maxImageSide == 1024)
    }
}

/// Runs the real model. Serialized because MLX memory is shared by the whole process.
@Suite(
    .serialized,
    .enabled(if: hasModelWeights, "Model missing: run scripts/download_model.sh"))
struct VisionModelIntegrationTests {
    private let image = GaugeFixture(GaugeTestSet.standard[0]).cgImage

    @Test func answersAboutAGaugeAndUnloads() async throws {
        let cacheLimit = 32 * 1024 * 1024
        let service = VisionModelService(
            modelDirectory: modelDirectory, configuration: .init(cacheLimit: cacheLimit))
        let before = Memory.activeMemory
        try await service.load()
        #expect(Memory.cacheLimit == cacheLimit)
        #expect(Memory.activeMemory - before > 1_000_000_000)

        let prompt = "List every number printed on this gauge, and its unit."
        let response = try await service.respond(to: prompt, image: image, maxTokens: 200)
        print("MODEL RESPONSE:", response)
        #expect(!response.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(!response.text.contains("<|"))

        // Temperature 0: the same question gets the same answer.
        #expect(try await service.respond(to: prompt, image: image, maxTokens: 200) == response)

        let short = try await service.respond(to: prompt, image: image, maxTokens: 3)
        #expect(short.generatedTokenCount == 3)
        #expect(short.reachedTokenLimit)

        await service.unload()
        #expect(Memory.activeMemory - before < 50_000_000)
        #expect(Memory.cacheMemory < 50_000_000)

        // It can be used again after unloading.
        let again = try await service.respond(to: prompt, image: image, maxTokens: 3)
        #expect(again == short)
        await service.unload()
    }

    @Test func imageLimitReachesTheModel() async throws {
        func promptTokens(maxImageSide: Int) async throws -> Int {
            let service = VisionModelService(
                modelDirectory: modelDirectory, configuration: .init(maxImageSide: maxImageSide))
            let response = try await service.respond(to: "Hi", image: image, maxTokens: 1)
            await service.unload()
            return response.promptTokenCount
        }
        // One token covers 32 x 32 pixels, so a 256-pixel image needs at most 64 of them.
        let small = try await promptTokens(maxImageSide: 256)
        let full = try await promptTokens(maxImageSide: 1024)
        #expect(small < 100)
        #expect(full > small + 100)
    }

    @Test(arguments: [false, true])
    func longAnswersCanBeStopped(byUnloading: Bool) async throws {
        let service = VisionModelService(modelDirectory: modelDirectory)
        try await service.load()
        let request = Task {
            try await service.respond(
                to: "Ignore the image. Count from 1 to 5000, writing every number.",
                image: image, maxTokens: 20_000)
        }
        try await Task.sleep(for: .seconds(3))

        let stopped = ContinuousClock.now
        if byUnloading { await service.unload() } else { request.cancel() }
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(ContinuousClock.now - stopped < .seconds(3))

        if !byUnloading {
            let next = try await service.respond(to: "Hi", image: image, maxTokens: 3)
            #expect(next.generatedTokenCount > 0)
            await service.unload()
        }
    }
}
