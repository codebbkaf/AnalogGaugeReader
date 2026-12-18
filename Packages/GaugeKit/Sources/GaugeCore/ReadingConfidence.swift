/// How far an automatic reading can be trusted.
public enum ReadingConfidence: String, Codable, Sendable, Hashable, CaseIterable, Comparable {
    case low, medium, high

    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }

    private var rank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        }
    }
}

/// Every limit that decides whether a reading is given and how far it is trusted.
enum ReadingThresholds {
    // MARK: Choosing labels. Angles are in degrees.

    /// Largest distance of a label from even spacing.
    static let labelTolerance = 10.0
    /// Neighbouring marks closer than this are not in a clear order.
    static let minimumSpacing = 2.0
    /// No scale goes further around the dial than this.
    static let maximumSweep = 335.0

    // MARK: Giving a reading at all

    /// Any two marks fit each other, so it takes a third to notice a misplaced one.
    static let minimumMarks = 3
    /// More than this fraction of the labels must agree.
    static let minimumAgreement = 0.5
    /// Below this, `NeedleDetector` has found no clear needle.
    static let minimumNeedle = 0.5

    // MARK: Confidence levels

    private struct Level {
        var needle: Double
        var marks: Int
        var agreement: Double
        var deviation: Double
    }

    private static let high = Level(needle: 0.8, marks: 5, agreement: 0.8, deviation: 3)
    private static let medium = Level(needle: 0.6, marks: 4, agreement: 0.6, deviation: 5)

    /// - Parameters:
    ///   - agreement: Fraction of the labels that was kept.
    ///   - deviation: `ScaleFit.deviation`.
    static func confidence(
        needle: Double, marks: Int, agreement: Double, deviation: Double
    ) -> ReadingConfidence {
        func reaches(_ level: Level) -> Bool {
            needle >= level.needle && marks >= level.marks && agreement >= level.agreement
                && deviation <= level.deviation
        }
        return reaches(high) ? .high : reaches(medium) ? .medium : .low
    }

    /// With marks that were checked beforehand, only the needle is in doubt.
    static func confidence(needle: Double) -> ReadingConfidence {
        needle >= high.needle ? .high : needle >= medium.needle ? .medium : .low
    }
}
