import Foundation
import Testing
import GaugeCore

@Suite struct LiveVoteTallyTests {
    private func gauge(_ value: Double, _ unit: String = "bar", min: Double? = 0, max: Double? = 10,
                       confidence: Double = 0.9) -> GaugeVoteCandidate {
        GaugeVoteCandidate(value: value, unit: unit, scaleMin: min, scaleMax: max, confidence: confidence)
    }

    @Test func lowConfidenceStillVotes() {
        var tally = LiveVoteTally()
        tally.record(.gauge([gauge(4.2, confidence: 0.05)]))
        tally.record(.sevenSegment(text: "12.5", confidence: 0.01))
        #expect(tally.totalVotes == 2)
        #expect(tally.ranking.map(\.votes) == [1, 1])
        #expect(tally.ranking.contains { $0.display == "4.2 bar" && abs($0.meanConfidence - 0.05) < 1e-9 })
    }

    @Test func estimatedAndOutOfRangeValuesVote() {
        var tally = LiveVoteTally()
        tally.record(.gauge([gauge(-0.7)]))      // below the scale
        tally.record(.gauge([gauge(11.3)]))      // above the scale
        #expect(tally.totalVotes == 2)
        #expect(Set(tally.ranking.map(\.display)) == ["-0.7 bar", "11.3 bar"])
    }

    @Test func framesWithoutValueAreNotRanked() {
        var tally = LiveVoteTally()
        tally.record(.nothing)
        tally.record(.gauge([]))
        tally.record(.sevenSegment(text: "", confidence: 0.9))
        tally.record(.sevenSegment(text: "  \n", confidence: 0.9))
        tally.record(.gauge([gauge(3)]))
        #expect(tally.frames == 5)
        #expect(tally.unreadFrames == 4)
        #expect(tally.totalVotes == 1)
        #expect(tally.ranking.count == 1)
        #expect(tally.ranking[0].percent == 100)
    }

    @Test func gaugeStepForFullScales() {
        #expect(LiveVoteTally.gaugeStep(fullScale: 1000) == 10)
        #expect(abs(LiveVoteTally.gaugeStep(fullScale: 1) - 0.01) < 1e-15)
        #expect(abs(LiveVoteTally.gaugeStep(fullScale: 25) - 0.1) < 1e-15)
    }

    @Test func groupsFullScale1000InStepsOf10() {
        var tally = LiveVoteTally()
        for value in [412.0, 408.1, 414.9, 416] { tally.record(.gauge([gauge(value, "kPa", min: 0, max: 1000)])) }
        let rows = tally.ranking
        #expect(rows.map(\.display) == ["410 kPa", "420 kPa"])
        #expect(rows.map(\.votes) == [3, 1])
        #expect(rows[0].value == 410)
        #expect(rows[0].percent == 75)
    }

    @Test func groupsFullScale1InStepsOfHundredths() {
        var tally = LiveVoteTally()
        for value in [0.423, 0.4249, 0.418, 0.436] { tally.record(.gauge([gauge(value, "MPa", min: 0, max: 1)])) }
        let rows = tally.ranking
        #expect(rows.map(\.display) == ["0.42 MPa", "0.44 MPa"])
        #expect(rows.map(\.votes) == [3, 1])
    }

    @Test func groupsFullScale25InStepsOfTenths() {
        var tally = LiveVoteTally()
        for value in [12.34, 12.26, 12.31, 12.39] { tally.record(.gauge([gauge(value, "psi", min: -5, max: 20)])) }
        let rows = tally.ranking
        #expect(rows.map(\.display) == ["12.3 psi", "12.4 psi"])
        #expect(rows.map(\.votes) == [3, 1])
    }

    @Test func withoutFullScaleUsesThreeSignificantDigits() {
        var tally = LiveVoteTally()
        tally.record(.gauge([gauge(1234, "", min: nil, max: nil)]))
        tally.record(.gauge([gauge(1228, "", min: nil, max: nil)]))
        tally.record(.gauge([gauge(0.004567, "", min: nil, max: nil)]))
        #expect(tally.ranking.map(\.display) == ["1230", "0.00457"])
        #expect(tally.ranking.map(\.votes) == [2, 1])
    }

    @Test func unitsAreSeparateGroups() {
        var tally = LiveVoteTally()
        tally.record(.gauge([gauge(4, "bar")]))
        tally.record(.gauge([gauge(4, "psi")]))
        #expect(tally.ranking.count == 2)
    }

    @Test func sevenSegmentGroupsByExactText() {
        var tally = LiveVoteTally()
        tally.record(.sevenSegment(text: "-0.02365", confidence: 0.8))
        tally.record(.sevenSegment(text: "-0.02365", confidence: 0.6))
        tally.record(.sevenSegment(text: "-0.0236", confidence: 0.9))
        tally.record(.sevenSegment(text: "0.02365", confidence: 0.9))
        let rows = tally.ranking
        #expect(rows.map(\.display) == ["-0.02365", "-0.0236", "0.02365"])
        #expect(rows[0].votes == 2)
        #expect(abs(rows[0].meanConfidence - 0.7) < 1e-9)
        #expect(rows[0].value == -0.02365)
        #expect(rows[0].percent == 50)
    }

    @Test func tieOrderIsConfidenceThenFirstSeen() {
        var tally = LiveVoteTally()
        tally.record(.sevenSegment(text: "1", confidence: 0.5))
        tally.record(.sevenSegment(text: "2", confidence: 0.5))
        tally.record(.sevenSegment(text: "3", confidence: 0.9))
        tally.record(.sevenSegment(text: "4", confidence: 0.2))
        tally.record(.sevenSegment(text: "4", confidence: 0.2))
        // 4 has the most votes; 3 has the higher confidence; 1 and 2 tie on both, 1 came first.
        #expect(tally.ranking.map(\.display) == ["4", "3", "1", "2"])
    }

    @Test func onlyCandidateAVotes() {
        var tally = LiveVoteTally()
        tally.record(.gauge([gauge(2), gauge(8)]))
        tally.record(.gauge([gauge(2), gauge(8)]))
        #expect(tally.totalVotes == 2)
        #expect(tally.ranking.map(\.display) == ["2.0 bar"])
        #expect(tally.ranking[0].votes == 2)
    }

    @Test func resetClearsEverything() {
        var tally = LiveVoteTally()
        tally.record(.gauge([gauge(2)]))
        tally.record(.nothing)
        tally.reset()
        #expect(tally.frames == 0)
        #expect(tally.unreadFrames == 0)
        #expect(tally.totalVotes == 0)
        #expect(tally.ranking.isEmpty)
        tally.record(.sevenSegment(text: "7", confidence: 0.4))
        #expect(tally.ranking.map(\.display) == ["7"])
    }
}
