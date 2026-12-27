import Foundation

/// The photos used as 今日任務 questions: `AnalogGaugeReader/SimulationImages/catalog.json`.
///
/// In the app the folder is bundled as `SimulationImages/` (a folder reference), so load it with
/// `Bundle.main.url(forResource: "SimulationImages", withExtension: nil)`.
public struct SimulationCatalog: Codable, Sendable, Equatable {
    public var version: Int
    public var images: [SimulationImage]

    /// Licences a photo may have. NC and ND licences are not allowed.
    public static func isAllowedLicense(_ license: String) -> Bool {
        let value = license.trimmingCharacters(in: .whitespaces)
        if value == "Public domain" || value == "CC0" { return true }
        return value.range(of: #"^CC BY(-SA)? \d\.\d( [a-z]{2})?$"#, options: .regularExpression) != nil
    }

    /// The value of `sourceURL` for images drawn once by `scripts/simulation/make_synthetic_charts.py`.
    public static let syntheticSource = "合成"

    public static func load(from folder: URL) throws -> SimulationCatalog {
        let data = try Data(contentsOf: folder.appending(path: "catalog.json"))
        return try JSONDecoder().decode(SimulationCatalog.self, from: data)
    }
}

public struct SimulationImage: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case gauge
        case sevenSegment
        case chart
    }

    public var id: String
    public var file: String
    public var kind: Kind
    public var answers: SimulationAnswer
    public var sourceURL: String
    public var author: String
    public var license: String
    public var title: String?
    /// `false` until a person has checked the answer the agent read from the photo.
    public var verified: Bool
}

/// The correct answer of one photo: a value with a unit (gauge, seven-segment display) or
/// label → value pairs (chart, table).
public struct SimulationAnswer: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var label: String
        public var value: Double
    }

    public var value: Double?
    public var unit: String?
    /// Accepted absolute error of `value`.
    public var tolerance: Double?
    /// The characters exactly as displayed (seven-segment displays), for example `"-0.4"`.
    public var text: String?
    public var items: [Item]?
    /// The printed scale range of a gauge, in `unit`. Its span is the "full scale" of the
    /// 今日任務 rules (`TaskListService`, `TaskScorer`).
    public var scaleMin: Double?
    public var scaleMax: Double?
}
