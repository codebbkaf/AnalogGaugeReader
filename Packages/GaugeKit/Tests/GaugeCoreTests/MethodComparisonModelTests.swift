import CoreGraphics
import Foundation
import GaugeFixtures
import Testing

@testable import GaugeCore

/// What the methods did, in order.
private actor Journal {
    private(set) var entries: [String] = []
    private var isOpen = true
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func add(_ entry: String) { entries.append(entry) }
    func close() { isOpen = false }
    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
    func pass() async {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }
}

/// Ignores cancellation, like work that is already running on the GPU.
private struct FakeMethod: GaugeReadingMethod {
    struct Failure: Error {}
    let name: String
    let journal: Journal
    var fails = false

    func prepare() async throws {
        await journal.add("\(name) prepare")
        if fails { throw Failure() }
    }
    func read(_ image: CGImage) async throws -> MethodOutcome {
        await journal.add("\(name) read")
        await journal.pass()
        return .value(1, unit: name, confidence: nil, isOutOfRange: false)
    }
    func release() async { await journal.add("\(name) release") }
}

@MainActor @Suite(.timeLimit(.minutes(5))) struct MethodComparisonModelTests {
    private let image = GaugeFixture(GaugeParameters()).cgImage

    private func wait(_ condition: () async -> Bool) async throws {
        while !(await condition()) { try await Task.sleep(for: .milliseconds(2)) }
    }

    @Test func runsOneAfterTheOtherAndGoesOnAfterAFailure() async throws {
        let journal = Journal()
        let model = MethodComparisonModel()
        model.start(image, [
            ("a", FakeMethod(name: "a", journal: journal)),
            ("b", FakeMethod(name: "b", journal: journal, fails: true)),
            ("c", FakeMethod(name: "c", journal: journal)),
        ])
        #expect(model.isRunning)
        #expect(model.states.count == 3)
        try await wait { !model.isRunning }
        #expect(await journal.entries == [
            "a prepare", "a read", "a release", "b prepare", "b release",
            "c prepare", "c read", "c release",
        ])
        for name in ["a", "c"] {
            guard case .finished(let outcome, _, _) = model.states[name] else {
                Issue.record("\(name): \(String(describing: model.states[name]))")
                continue
            }
            #expect(outcome == .value(1, unit: name, confidence: nil, isOutOfRange: false))
        }
        guard case .failed(let error) = model.states["b"] else {
            Issue.record("\(String(describing: model.states["b"]))")
            return
        }
        #expect(error is FakeMethod.Failure)
    }

    @Test func cancellingStopsTheRestAndANewRunWaitsForTheOld() async throws {
        let journal = Journal()
        await journal.close()
        let model = MethodComparisonModel()
        model.start(image, [
            ("a", FakeMethod(name: "a", journal: journal)),
            ("b", FakeMethod(name: "b", journal: journal)),
        ])
        try await wait { await journal.entries.last == "a read" }
        model.cancel()
        #expect(!model.isRunning)
        #expect(model.states.isEmpty)

        model.start(image, [("c", FakeMethod(name: "c", journal: journal))])
        try await Task.sleep(for: .milliseconds(50))
        #expect(await journal.entries == ["a prepare", "a read"])
        await journal.open()
        try await wait { !model.isRunning }
        #expect(await journal.entries == [
            "a prepare", "a read", "a release", "c prepare", "c read", "c release",
        ])
        #expect(Set(model.states.keys) == ["c"])
    }
}
