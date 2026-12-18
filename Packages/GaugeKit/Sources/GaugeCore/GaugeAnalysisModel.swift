import CoreGraphics
import Observation

/// Runs one analysis at a time and publishes its progress for the UI.
@MainActor @Observable
public final class GaugeAnalysisModel {
    public enum State {
        case idle
        case running(GaugeReadingStage)
        case finished(GaugeReadingOutcome)
        case failed(any Error)
    }

    public private(set) var state = State.idle

    @ObservationIgnored private let pipeline: GaugeReadingPipeline
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Identifies the analysis whose progress and result may still be shown.
    @ObservationIgnored private var current = 0

    public init(reader: any DialReading) {
        pipeline = GaugeReadingPipeline(reader: reader)
    }

    /// Replaces any earlier analysis. The new one starts working only after the earlier one has
    /// really stopped, which can take a moment after it was cancelled.
    ///
    /// - Parameter image: Must already be upright.
    public func start(_ image: CGImage, calibration: GaugeCalibration? = nil) {
        cancel()
        let id = current
        let previous = task
        state = .running(calibration == nil ? .loadingModel : .findingNeedle)
        task = Task { [pipeline] in
            await previous?.value
            let result: State
            do {
                result = .finished(try await pipeline.read(image, calibration: calibration) { stage in
                    Task { @MainActor in self.advance(to: stage, in: id) }
                })
            } catch {
                result = .failed(error)
            }
            if id == current { state = result }
        }
    }

    /// Returns to `idle` at once. Whatever the cancelled analysis still delivers is dropped.
    public func cancel() {
        current += 1
        task?.cancel()
        state = .idle
    }

    /// Stages arrive in separate tasks, so one may come late; never go back or undo a result.
    private func advance(to stage: GaugeReadingStage, in id: Int) {
        guard id == current, case .running(let shown) = state, stage > shown else { return }
        state = .running(stage)
    }
}
