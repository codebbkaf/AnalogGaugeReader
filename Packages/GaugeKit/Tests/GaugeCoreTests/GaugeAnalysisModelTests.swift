import CoreGraphics
import Foundation
import GaugeFixtures
import Testing

@testable import GaugeCore

/// Stops at each step until the test lets it continue, and ignores cancellation, like work
/// that is already running on the GPU.
private actor SteppedDialReader: DialReading {
    private(set) var active = 0
    private(set) var mostActive = 0
    private(set) var preparations = 0
    private var permits = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func prepare() async throws {
        preparations += 1
        active += 1
        mostActive = max(mostActive, active)
        await step()
        active -= 1
    }

    func readDial(in image: CGImage) async throws -> DialObservation {
        dispatchPrecondition(condition: .notOnQueue(.main))
        await step()
        throw DialObservationError.noJSON
    }

    private func step() async {
        if permits > 0 { permits -= 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func proceed() {
        if waiting.isEmpty { permits += 1 } else { waiting.removeFirst().resume() }
    }
}

/// The limit only stops a hang. It is generous because the needle tests, which run at the same
/// time, can keep every CPU core busy for more than a minute.
@MainActor @Suite(.timeLimit(.minutes(5))) struct GaugeAnalysisModelTests {
    private let image = GaugeFixture(GaugeParameters()).cgImage

    private func wait(_ condition: () async -> Bool) async throws {
        while !(await condition()) { try await Task.sleep(for: .milliseconds(2)) }
    }

    private func stage(_ model: GaugeAnalysisModel) -> GaugeReadingStage? {
        if case .running(let stage) = model.state { stage } else { nil }
    }

    private func isIdle(_ model: GaugeAnalysisModel) -> Bool {
        if case .idle = model.state { true } else { false }
    }

    @Test func showsStagesThenTheError() async throws {
        let reader = SteppedDialReader()
        let model = GaugeAnalysisModel(reader: reader)
        #expect(isIdle(model))
        model.start(image)
        #expect(stage(model) == .loadingModel)
        await reader.proceed()
        try await wait { stage(model) == .readingDial }
        await reader.proceed()
        try await wait { stage(model) == nil }
        guard case .failed(let error) = model.state else {
            Issue.record("\(model.state)")
            return
        }
        #expect(error as? DialObservationError == .noJSON)
    }

    @Test func cancellingDropsWhatArrivesLate() async throws {
        let reader = SteppedDialReader()
        let model = GaugeAnalysisModel(reader: reader)
        model.start(image)
        await reader.proceed()
        try await wait { stage(model) == .readingDial }
        model.cancel()
        #expect(isIdle(model))
        await reader.proceed()
        try await Task.sleep(for: .milliseconds(100))
        #expect(isIdle(model))
    }

    @Test func aNewAnalysisWaitsForTheCancelledOne() async throws {
        let reader = SteppedDialReader()
        let model = GaugeAnalysisModel(reader: reader)
        model.start(image)
        try await wait { await reader.preparations == 1 }
        model.start(image)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await reader.preparations == 1)
        #expect(stage(model) == .loadingModel)

        await reader.proceed()
        try await wait { await reader.preparations == 2 }
        #expect(await reader.mostActive == 1)
        await reader.proceed()
        try await wait { stage(model) == .readingDial }
        await reader.proceed()
        try await wait { stage(model) == nil }
    }

    @Test func aGivenCalibrationSkipsTheReader() async throws {
        let reader = SteppedDialReader()
        let model = GaugeAnalysisModel(reader: reader)
        model.start(image, calibration: GaugeParameters().calibration)
        #expect(stage(model) == .findingNeedle)
        try await wait { stage(model) == nil }
        guard case .finished(.reading) = model.state else {
            Issue.record("\(model.state)")
            return
        }
        #expect(await reader.preparations == 0)
    }

    @Test func pipelineReportsEveryStageInOrder() async throws {
        final class Log: @unchecked Sendable {
            let lock = NSLock()
            var stages: [GaugeReadingStage] = []
        }
        struct EmptyReader: DialReading {
            func readDial(in image: CGImage) async throws -> DialObservation { DialObservation() }
        }
        let log = Log()
        _ = try await GaugeReadingPipeline(reader: EmptyReader()).read(image) { stage in
            log.lock.withLock { log.stages.append(stage) }
        }
        #expect(log.stages == [.loadingModel, .readingDial, .findingNeedle])
    }
}
