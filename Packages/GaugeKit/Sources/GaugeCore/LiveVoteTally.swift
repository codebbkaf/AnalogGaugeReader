import Foundation

/// One gauge value a frame produced, as the live vote needs it.
public struct GaugeVoteCandidate: Sendable, Equatable {
    public var value: Double
    public var unit: String
    /// The scale's minimum and maximum for this reading; `nil` when unknown.
    public var scaleMin: Double?
    public var scaleMax: Double?
    /// 0...1. A low value still counts as one vote.
    public var confidence: Double

    public init(value: Double, unit: String, scaleMin: Double? = nil, scaleMax: Double? = nil, confidence: Double) {
        self.value = value
        self.unit = unit
        self.scaleMin = scaleMin
        self.scaleMax = scaleMax
        self.confidence = confidence
    }

    /// `scaleMax - scaleMin` when both are known and they differ.
    public var fullScale: Double? {
        guard let scaleMin, let scaleMax, scaleMax != scaleMin else { return nil }
        return abs(scaleMax - scaleMin)
    }
}

/// What one live frame produced.
public enum LiveFrameResult: Sendable, Equatable {
    /// A gauge reading. Estimated (needle-estimated) and out-of-range values are passed like any
    /// other. With an unclear head/tail, pass `[A, B]`: only the FIRST candidate votes.
    /// An empty list counts as a frame with no value.
    case gauge([GaugeVoteCandidate])
    /// The seven-segment reading's main-line text (e.g. `-0.02365`). Empty text counts as no value.
    case sevenSegment(text: String, confidence: Double)
    /// The frame gave no value.
    case nothing
}

/// One row of the live ranking.
public struct LiveVoteRow: Sendable, Equatable, Identifiable {
    /// The group key: unit + rounded value for gauges, the exact text for seven-segment displays.
    public let id: String
    /// Value for display, with the unit when there is one (e.g. `120 bar`, `-0.02365`).
    public let display: String
    /// The grouped value (gauge: rounded; seven-segment: the text parsed as a number, if it is one).
    public let value: Double?
    public let unit: String
    public let votes: Int
    /// Share of all votes, in percent (0...100).
    public let percent: Double
    /// Mean confidence of the votes in this row (0...1).
    public let meanConfidence: Double
}

/// Counts live recognition results frame by frame and ranks the values. Pure logic, shared by the
/// gauge and seven-segment live modes.
///
/// Rules:
/// - Every frame with a value is ONE vote, whatever its confidence.
/// - A frame with no value only increases `unreadFrames`.
/// - Gauges group by unit + the value rounded to `gaugeStep(fullScale:)`
///   (10^floor(log10(fullScale / 100))); without a full scale, to 3 significant digits.
/// - Seven-segment displays group by identical main-line text.
/// - Ranking: more votes, then higher mean confidence, then first seen.
public struct LiveVoteTally: Sendable {
    private struct Group: Sendable {
        let display: String
        let value: Double?
        let unit: String
        let order: Int
        var votes: Int
        var confidenceSum: Double
    }

    private var groups: [String: Group] = [:]

    /// Frames recorded since the last reset, with or without a value.
    public private(set) var frames = 0
    /// Frames that gave no value.
    public private(set) var unreadFrames = 0
    /// Votes cast (frames with a value).
    public private(set) var totalVotes = 0

    public init() {}

    public mutating func record(_ result: LiveFrameResult) {
        frames += 1
        switch result {
        case .gauge(let candidates):
            guard let first = candidates.first, first.value.isFinite else { return unread() }
            let (value, display) = Self.roundedGaugeValue(first)
            let unit = first.unit.trimmingCharacters(in: .whitespaces)
            let shown = unit.isEmpty ? display : "\(display) \(unit)"
            vote(key: "gauge|\(unit)|\(display)", display: shown, value: value, unit: unit,
                 confidence: first.confidence)
        case .sevenSegment(let text, let confidence):
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return unread() }
            vote(key: "sevenseg|\(text)", display: text, value: Double(text), unit: "", confidence: confidence)
        case .nothing:
            unread()
        }
    }

    /// Clears every vote and count.
    public mutating func reset() {
        self = LiveVoteTally()
    }

    /// The full ranking, best first.
    public var ranking: [LiveVoteRow] {
        groups
            .sorted { lhs, rhs in
                let a = lhs.value, b = rhs.value
                if a.votes != b.votes { return a.votes > b.votes }
                let meanA = a.confidenceSum / Double(a.votes), meanB = b.confidenceSum / Double(b.votes)
                if meanA != meanB { return meanA > meanB }
                return a.order < b.order
            }
            .map { key, group in
                LiveVoteRow(
                    id: key, display: group.display, value: group.value, unit: group.unit,
                    votes: group.votes,
                    percent: totalVotes > 0 ? Double(group.votes) / Double(totalVotes) * 100 : 0,
                    meanConfidence: group.confidenceSum / Double(group.votes)
                )
            }
    }

    /// The grouping step for a gauge with this full scale: 10^floor(log10(fullScale / 100)).
    /// 1000 -> 10, 1 -> 0.01, 25 -> 0.1.
    public static func gaugeStepExponent(fullScale: Double) -> Int {
        Int((log10(fullScale / 100)).rounded(.down))
    }

    public static func gaugeStep(fullScale: Double) -> Double {
        pow(10, Double(gaugeStepExponent(fullScale: fullScale)))
    }

    // MARK: - Private

    private mutating func unread() {
        unreadFrames += 1
    }

    private mutating func vote(key: String, display: String, value: Double?, unit: String, confidence: Double) {
        totalVotes += 1
        let confidence = confidence.isFinite ? min(max(confidence, 0), 1) : 0
        if var group = groups[key] {
            group.votes += 1
            group.confidenceSum += confidence
            groups[key] = group
        } else {
            groups[key] = Group(display: display, value: value, unit: unit, order: groups.count,
                                votes: 1, confidenceSum: confidence)
        }
    }

    /// Rounds to the full-scale step (or 3 significant digits) and formats with exactly the
    /// decimals that step needs, so equal rounded values give equal text.
    private static func roundedGaugeValue(_ candidate: GaugeVoteCandidate) -> (Double, String) {
        let value = candidate.value
        let exponent: Int
        if let fullScale = candidate.fullScale {
            exponent = gaugeStepExponent(fullScale: fullScale)
        } else if value == 0 {
            return (0, "0")
        } else {
            exponent = Int(log10(abs(value)).rounded(.down)) - 2
        }
        let step = pow(10, Double(exponent))
        let count = (value / step).rounded()
        if count == 0 { return (0, "0") }
        let rounded = count * step
        let decimals = max(0, -exponent)
        return (rounded, String(format: "%.\(decimals)f", rounded))
    }
}
