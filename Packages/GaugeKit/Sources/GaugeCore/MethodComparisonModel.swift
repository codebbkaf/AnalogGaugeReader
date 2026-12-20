import CoreGraphics
import Observation
import os

/// Reads one photo with several methods, one after the other, and publishes each result.
///
/// Only one method is in memory at a time, because several vision models would not fit.
@MainActor @Observable
public final class MethodComparisonModel {
    public enum State: Sendable {
        case waiting
        case preparing
        case reading
        /// The time for reading does not include the time for loading.
        case finished(MethodOutcome, loading: Duration, reading: Duration)
        case failed(any Error)
    }

    /// Has an entry for each method of the current run.
    public private(set) var states: [String: State] = [:]
    public private(set) var isRunning = false

    @ObservationIgnored private var task: Task<Void, Never>?
    /// Identifies the run whose results may still be shown.
    @ObservationIgnored private var current = 0

    public init() {}

    /// Replaces any earlier run, and starts working once that has really stopped.
    ///
    /// - Parameters:
    ///   - image: Must already be upright.
    ///   - methods: In this order. The identifiers must be unique.
    public func start(_ image: CGImage, _ methods: [(id: String, method: any GaugeReadingMethod)]) {
        cancel()
        let id = current
        let previous = task
        states = Dictionary(uniqueKeysWithValues: methods.map { ($0.id, .waiting) })
        isRunning = true
        task = Task {
            await previous?.value
            for (name, method) in methods {
                guard id == current else { return }
                await run(name, method, image, in: id)
            }
            if id == current { isRunning = false }
        }
    }

    /// Stops after the step that is running. Results that are already there stay.
    public func cancel() {
        current += 1
        task?.cancel()
        isRunning = false
        for (name, state) in states {
            switch state {
            case .waiting, .preparing, .reading: states[name] = nil
            case .finished, .failed: break
            }
        }
    }

    private func run(
        _ name: String, _ method: any GaugeReadingMethod, _ image: CGImage, in id: Int
    ) async {
        let clock = ContinuousClock()
        let result: State
        do {
            states[name] = .preparing
            let start = clock.now
            try await method.prepare()
            try Task.checkCancellation()
            if id == current { states[name] = .reading }
            let loaded = clock.now
            let outcome = try await method.read(image)
            result = .finished(outcome, loading: loaded - start, reading: clock.now - loaded)
        } catch {
            result = .failed(error)
        }
        await method.release()
        guard id == current else { return }
        states[name] = result
        Self.logger.notice("""
            Gauge \(image.width)x\(image.height) \(name, privacy: .public): \
            \(String(describing: result), privacy: .public)
            """)
    }

    private static let logger = Logger(subsystem: "GaugeKit", category: "comparison")
}
