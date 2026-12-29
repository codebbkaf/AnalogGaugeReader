import Foundation

/// Turns `GaugeReadingMethod` results into live votes (`LiveFrameResult`).
public enum LiveGaugeVote {
    /// Two readings agree when they have the same unit and differ by at most this share of the
    /// larger magnitude.
    public static let agreement = 0.02

    /// `ReadingConfidence` as 0...1; a method that cannot judge itself gets 0.5.
    public static func confidence(_ confidence: ReadingConfidence?) -> Double {
        switch confidence {
        case .high: 0.9
        case .medium: 0.6
        case .low: 0.3
        case nil: 0.5
        }
    }

    /// The candidate a `.value` outcome gives; other outcomes give none.
    public static func candidate(_ outcome: MethodOutcome) -> GaugeVoteCandidate? {
        guard case .value(let value, let unit, let level, _) = outcome, value.isFinite else {
            return nil
        }
        return GaugeVoteCandidate(value: value, unit: unit, confidence: confidence(level))
    }

    /// One method's frame: its value, or nothing.
    public static func result(_ outcome: MethodOutcome) -> LiveFrameResult {
        candidate(outcome).map { .gauge([$0]) } ?? .nothing
    }

    /// Two methods checking each other (互相檢查):
    /// - both read and agree: ONE candidate, the more confident one's value, confidence raised
    ///   by 0.2 (at most 1);
    /// - both read but disagree: `[more confident (halved confidence), other]`, so only the more
    ///   confident one votes (ties: `first`);
    /// - only one reads: that one;
    /// - neither: nothing.
    public static func crossChecked(_ first: MethodOutcome, _ second: MethodOutcome)
        -> LiveFrameResult
    {
        switch (candidate(first), candidate(second)) {
        case (nil, nil): return .nothing
        case (let only?, nil), (nil, let only?): return .gauge([only])
        case (let a?, let b?):
            var (best, other) = b.confidence > a.confidence ? (b, a) : (a, b)
            if agree(a, b) {
                best.confidence = min(1, best.confidence + 0.2)
                return .gauge([best])
            }
            best.confidence /= 2
            return .gauge([best, other])
        }
    }

    static func agree(_ a: GaugeVoteCandidate, _ b: GaugeVoteCandidate) -> Bool {
        guard GaugeUnit.normalized(a.unit) == GaugeUnit.normalized(b.unit) else { return false }
        return abs(a.value - b.value) <= agreement * max(abs(a.value), abs(b.value))
    }
}
