import Foundation
import Testing
import GaugeCore

@Suite struct LiveGaugeVoteTests {
    private func value(_ v: Double, _ unit: String = "bar", _ c: ReadingConfidence? = .medium,
                       outOfRange: Bool = false) -> MethodOutcome {
        .value(v, unit: unit, confidence: c, isOutOfRange: outOfRange)
    }

    private func candidates(_ result: LiveFrameResult) -> [GaugeVoteCandidate] {
        if case .gauge(let list) = result { return list }
        return []
    }

    @Test func singleMethodValueVotesEvenOutOfRangeOrLowConfidence() {
        #expect(candidates(LiveGaugeVote.result(value(3.2, "bar", .low, outOfRange: true)))
            .map(\.value) == [3.2])
        #expect(candidates(LiveGaugeVote.result(value(3.2, "bar", .low))).first?.confidence == 0.3)
        #expect(candidates(LiveGaugeVote.result(value(3.2, "bar", nil))).first?.confidence == 0.5)
    }

    @Test func noValueIsNothing() {
        #expect(LiveGaugeVote.result(.noReading(.needleNotFound)) == .nothing)
        #expect(LiveGaugeVote.result(.unclearAnswer("?")) == .nothing)
        #expect(LiveGaugeVote.result(value(.nan)) == .nothing)
    }

    @Test func agreeingMethodsGiveOneMoreConfidentCandidate() {
        let list = candidates(LiveGaugeVote.crossChecked(value(10.0, "bar", .medium), value(10.1, "BAR", .high)))
        #expect(list.count == 1)
        #expect(list[0].value == 10.1)
        #expect(abs(list[0].confidence - 1.0) < 1e-9)
    }

    @Test func disagreeingMethodsGiveTwoCandidatesAndOnlyTheFirstVotes() {
        let result = LiveGaugeVote.crossChecked(value(2, "bar", .medium), value(8, "bar", .high))
        let list = candidates(result)
        #expect(list.map(\.value) == [8, 2])
        #expect(abs(list[0].confidence - 0.45) < 1e-9)
        var tally = LiveVoteTally()
        tally.record(result)
        #expect(tally.ranking.map(\.value) == [8])
        #expect(tally.totalVotes == 1)
    }

    @Test func differentUnitsDisagree() {
        #expect(candidates(LiveGaugeVote.crossChecked(value(5, "bar"), value(5, "psi"))).count == 2)
    }

    @Test func tieInConfidenceKeepsTheFirstMethod() {
        #expect(candidates(LiveGaugeVote.crossChecked(value(1), value(9))).first?.value == 1)
    }

    @Test func oneMethodWithoutValueLeavesTheOther() {
        #expect(candidates(LiveGaugeVote.crossChecked(.noReading(.tooFewMarks), value(4)))
            .map(\.value) == [4])
        #expect(candidates(LiveGaugeVote.crossChecked(value(4), .unclearAnswer("x")))
            .map(\.value) == [4])
        #expect(LiveGaugeVote.crossChecked(.noReading(.tooFewMarks), .noReading(.dialNotFound)) == .nothing)
    }
}
