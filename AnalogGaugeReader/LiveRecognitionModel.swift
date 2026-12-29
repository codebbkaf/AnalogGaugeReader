import CoreGraphics
import CoreImage
import Foundation
import GaugeCore
import Observation

/// What the live screen reads every frame with. The gauge and seven-segment modes differ only
/// in this.
nonisolated struct LiveRecognizer {
    let title: String
    /// One line per model taking part: name, architecture, parameters.
    let models: [String]
    /// Files in `SimulationImages` that the simulator sends instead of camera frames.
    let testImages: [String]
    /// Reads one upright frame. Thrown errors count as a frame without a value.
    let read: @concurrent @Sendable (CGImage) async throws -> LiveFrameResult
    /// Frees the models when the screen closes.
    let release: @MainActor () -> Void
}

/// Reads camera frames one at a time and counts the votes.
@Observable final class LiveRecognitionModel {
    enum Phase { case running, stopped }

    private(set) var phase = Phase.stopped
    private(set) var tally = LiveVoteTally()
    /// How long the newest frame took, from pixels to result.
    private(set) var lastDuration: Duration?
    /// The test image last sent, shown instead of the camera picture in the simulator.
    private(set) var testFrame: CGImage?
    /// The row the user picked after stopping.
    var selected: LiveVoteRow?
    /// The test frames are used only in the simulator; real devices always use the camera.
    let usesTestFrames: Bool = {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }()

    @ObservationIgnored let frames = LatestFrame()
    @ObservationIgnored private(set) lazy var camera = CameraModel(frames: frames)
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    func start(_ recognizer: LiveRecognizer) {
        guard phase == .stopped else { return }
        phase = .running
        selected = nil
        frames.open()
        let read = recognizer.read
        tasks.append(Task {
            while let frame = await frames.next() {
                let clock = ContinuousClock()
                let start = clock.now
                guard let result = await Self.recognize(frame, read: read),
                      !Task.isCancelled
                else { return }
                lastDuration = clock.now - start
                tally.record(result)
            }
        })
        if usesTestFrames {
            let files = recognizer.testImages
            tasks.append(Task {
                let images = await TestFrameSource.load(files)
                await TestFrameSource.run(images, into: frames) { testFrame = $0 }
            })
        } else {
            let camera = camera
            tasks.append(Task {
                await camera.start()
                // Stopped while the camera was starting.
                if Task.isCancelled { camera.stop() }
            })
        }
    }

    /// Stops the camera and the reading; the votes stay.
    func stop() {
        guard phase == .running else { return }
        phase = .stopped
        tasks.forEach { $0.cancel() }
        tasks = []
        frames.close()
        if !usesTestFrames { camera.stop() }
    }

    /// Clears the votes and reads again.
    func restart(_ recognizer: LiveRecognizer) {
        stop()
        tally.reset()
        lastDuration = nil
        start(recognizer)
    }

    /// Nil when cancelled.
    @concurrent private nonisolated static func recognize(
        _ frame: CIImage, read: @concurrent @Sendable (CGImage) async throws -> LiveFrameResult
    ) async -> LiveFrameResult? {
        guard let image = LatestFrame.cgImage(frame) else { return .nothing }
        do {
            return try await read(image)
        } catch is CancellationError {
            return nil
        } catch {
            return Task.isCancelled ? nil : .nothing
        }
    }
}
