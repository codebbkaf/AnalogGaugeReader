import CoreGraphics
import Foundation
import Testing
@testable import GaugeCore

@Suite struct LiveSevenSegmentVoteTests {
    private func line(_ text: String, _ confidence: Double) -> SevenSegmentReading.Line {
        SevenSegmentReading.Line(
            text: text, value: Double(text), confidence: confidence, characters: [], box: .zero)
    }

    @Test func mainLineTextAndConfidenceVote() {
        let reading = SevenSegmentReading(
            text: "12:30\n-0.4", value: -0.4, confidence: 0.8,
            lines: [line("12:30", 0.7), line("-0.4", 0.93)], mainLineIndex: 1)
        #expect(reading.liveResult == .sevenSegment(text: "-0.4", confidence: 0.93))
    }

    @Test func noLineOrEmptyMainLineIsNothing() {
        #expect(SevenSegmentReading.empty.liveResult == .nothing)
        let blank = SevenSegmentReading(
            text: "", value: nil, confidence: 0, lines: [line(" ", 0.5)], mainLineIndex: 0)
        #expect(blank.liveResult == .nothing)
    }

    @Test func votesGroupByMainLineText() {
        var tally = LiveVoteTally()
        for text in ["-0.4", "-0.4", "-0.1"] {
            tally.record(SevenSegmentReading(
                text: "8\n" + text, value: Double(text), confidence: 0.9,
                lines: [line("8", 0.9), line(text, 0.9)], mainLineIndex: 1).liveResult)
        }
        tally.record(SevenSegmentReading.empty.liveResult)
        #expect(tally.ranking.map(\.display) == ["-0.4", "-0.1"])
        #expect(tally.ranking.first?.votes == 2)
        #expect(tally.unreadFrames == 1)
    }
}
