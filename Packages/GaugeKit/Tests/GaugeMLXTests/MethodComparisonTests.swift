import Foundation
import GaugeCore
import Testing

@testable import GaugeMLX

extension VisionModelIntegrationTests {
    /// Prints what each method reads from the photos in the `reference` folder. It requires no
    /// good numbers, only that every method works. Needs `TEST_RUNNER_GAUGE_COMPARISON=1`.
    @Test func comparesMethodsOnReferencePhotos() async throws {
        guard ProcessInfo.processInfo.environment["GAUGE_COMPARISON"] != nil else { return }
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../..").standardized
        let photos = root.appending(path: "reference")
        let models = root.appending(path: "ModelAssets")
        func service(_ name: String) -> VisionModelService {
            VisionModelService(modelDirectory: models.appending(path: name))
        }
        func needle(_ kind: NeedleModel.Kind, _ name: String) -> PipelineMethod {
            PipelineMethod(needleModel: NeedleModel(
                kind, modelURL: models.appending(path: "NeedleModels/\(name).mlmodelc")))
        }
        let methods: [(String, any GaugeReadingMethod)] = [
            ("Qwen3-VL", DirectReadingMethod(service: service("Qwen3-VL-2B-Instruct-4bit"))),
            ("Qwen3.5", DirectReadingMethod(service: service("Qwen3.5-0.8B-4bit"))),
            ("SmolVLM2", DirectReadingMethod(
                service: service("SmolVLM2-500M-Video-Instruct-mlx"))),
            ("gaugelens", needle(.gaugelens, "GaugelensPoints")),
            ("mv2npp", needle(.pose, "GaugePose")),
        ]
        let files = try FileManager.default.contentsOfDirectory(atPath: photos.path).sorted()
        for (name, method) in methods {
            let start = ContinuousClock.now
            try await method.prepare()
            print("COMPARED \(name) loaded in \(ContinuousClock.now - start)")
            for file in files where file.hasSuffix(".png") {
                let image = try UprightImage.decode(Data(contentsOf: photos.appending(path: file)))
                // A screenshot of a line, not a photo.
                guard min(image.width, image.height) > 32 else { continue }
                let start = ContinuousClock.now
                let outcome = try await method.read(image)
                print("COMPARED \(name) \(file.dropFirst(15).prefix(8)): \(outcome), \(ContinuousClock.now - start)")
            }
            await method.release()
        }
    }
}
