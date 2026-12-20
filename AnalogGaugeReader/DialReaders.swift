import CoreGraphics
import Foundation
import GaugeCore
import GaugeMLX

enum DialReaders {
    #if targetEnvironment(simulator)
    static let isDemo = true
    static func make() -> any DialReading { StubDialReader() }
    static func warmUpModel() async {}
    #else
    static let isDemo = false
    // Not `url(forResource:)`: if the folder is missing, the service reports that itself.
    private static let service = VisionModelService(
        modelDirectory: Bundle.main.bundleURL.appending(path: "Qwen3-VL-2B-Instruct-4bit"))

    static func make() -> any DialReading {
        PrintedScaleReader(model: MLXDialReader(service: service))
    }

    /// Called as soon as there is a photo, so that the model is ready if it is needed.
    static func warmUpModel() async { await service.warmUp() }
    #endif
}

#if targetEnvironment(simulator)
/// Stands in for the model, because MLX cannot run in the simulator.
///
/// It does not look at the photo. It always claims a 0–10 bar dial over 270°, centred, with a
/// radius of 42% of the photo's width; only the needle is really detected. Set the environment
/// variable `GAUGE_STUB` to `error` or `empty` to see the failure screens.
nonisolated struct StubDialReader: DialReading {
    func prepare() async throws {
        try await Task.sleep(for: .seconds(2))
    }

    func readDial(in image: CGImage) async throws -> DialObservation {
        try await Task.sleep(for: .seconds(2))
        switch ProcessInfo.processInfo.environment["GAUGE_STUB"] {
        case "error": throw DialObservationError.noJSON
        case "empty": return DialObservation()
        default: break
        }
        let radius = 0.42
        let aspect = Double(image.width) / Double(image.height)
        return DialObservation(
            bounds: NormalizedRect(
                minX: 0.5 - radius, minY: 0.5 - radius * aspect,
                maxX: 0.5 + radius, maxY: 0.5 + radius * aspect),
            unit: "bar", minimum: 0, maximum: 10,
            labels: (0...10).map { value in
                let angle = (225 + 27 * Double(value)) * .pi / 180
                return ScaleLabel(
                    value: Double(value),
                    position: NormalizedPoint(
                        x: 0.5 + 0.7 * radius * sin(angle),
                        y: 0.5 - 0.7 * radius * cos(angle) * aspect))
            })
    }
}
#endif
