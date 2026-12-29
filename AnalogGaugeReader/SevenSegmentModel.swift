import CoreGraphics
import Foundation
import GaugeCore
import Observation

/// The self-trained seven-segment model, described the same way as `ReadingMethod`.
enum SevenSegmentModelInfo {
    static let name = "七段顯示器偵測（自訓練）"
    static let detail = "單階段物件偵測（Core ML）：小型卷積網路找出每個字元（0–9、小數點、負號）的位置，再依位置組成數值"
    /// Peak memory of the whole test process while loading the model and reading a 3072-pixel
    /// photo, measured on a Mac (`SevenSegmentMeasurementTests.measuresMemory()`: 103 MB), and
    /// the size of the compiled model in the app (5.0 MB).
    static let resources = "記憶體約 0.1 GB · 模型 5.0 MB"
    /// Below this, the result screen asks the user to check the value. On the 14 task photos,
    /// correct readings were mostly above 0.9 and the clearly wrong "66." scored 0.36.
    static let lowConfidence = 0.6
    /// The 「參與辨識的模型」 line of live reading. 2,580,440 is the PyTorch parameter count of
    /// the trained network (`scripts/sevenseg/README.md`); US-002's fine-tuned model did NOT
    /// replace the app's model, so this is the original one.
    static let liveModelLine = "七段顯示器偵測（自訓練，CenterNet 式）— 2,580,440 參數"
    /// The seven-segment photo the simulator sends instead of camera frames (reads `-0.4`).
    static let liveTestImages = ["sevenseg-06.jpg"]

    /// Live reading: every frame goes through `SevenSegmentReader.read`; the main line's text
    /// votes. Nothing is loaded until the first frame is read.
    static func liveRecognizer() -> LiveRecognizer {
        let detector = SevenSegmentDetector(
            modelURL: Bundle.main.bundleURL.appending(path: "SevenSegmentDetector.mlmodelc"))
        let reader = SevenSegmentReader(detector: detector)
        return LiveRecognizer(
            title: "即時辨識：七段顯示器", models: [liveModelLine], testImages: liveTestImages,
            read: { image in try await reader.read(image).liveResult },
            release: { Task { await detector.unload() } })
    }
}

/// Reads seven-segment displays in the app. Keeps the model loaded while the screen is open.
@MainActor @Observable final class SevenSegmentModel {
    enum State {
        case idle
        case reading
        case finished(SevenSegmentReading, duration: Duration)
        case failed(any Error)
    }

    private(set) var state = State.idle
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let detector = SevenSegmentDetector(
        modelURL: Bundle.main.bundleURL.appending(path: "SevenSegmentDetector.mlmodelc"))

    /// - Parameter image: Upright pixels.
    func read(_ image: CGImage) {
        task?.cancel()
        state = .reading
        let reader = SevenSegmentReader(detector: detector)
        task = Task {
            let clock = ContinuousClock()
            let start = clock.now
            do {
                let reading = try await reader.read(image)
                guard !Task.isCancelled else { return }
                state = .finished(reading, duration: clock.now - start)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(error)
            }
        }
    }

    /// Stops reading and frees the model's memory.
    func release() {
        task?.cancel()
        task = nil
        let detector = detector
        Task { await detector.unload() }
    }
}
