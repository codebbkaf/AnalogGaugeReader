import Foundation

public enum GaugeUnit {
    /// Returns the project's spelling of a common unit. An unknown unit keeps its
    /// original text apart from surrounding whitespace.
    public static func normalized(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Look-alikes of the degree sign must go first: compatibility mapping turns
        // them into other characters.
        let key = trimmed
            .replacingOccurrences(of: "\u{BA}", with: "°")
            .replacingOccurrences(of: "\u{2DA}", with: "°")
            // Maps "℃" to "°C", "²" to "2", "㎫" to "MPa", "％" to "%".
            .precomposedStringWithCompatibilityMapping
            .lowercased()
            .filter { !$0.isWhitespace && $0 != "^" }
        return spellings[key] ?? trimmed
    }

    /// The project's spellings of the units it knows.
    static let known = Set(spellings.values)

    /// - Parameter unit: Must be normalized.
    public static func isKnown(_ unit: String) -> Bool { known.contains(unit) }

    /// Keys are lowercase, without spaces or "^".
    private static let spellings: [String: String] = [
        "bar": "bar", "bars": "bar",
        "mpa": "MPa",
        "kpa": "kPa",
        "psi": "psi", "lbf/in2": "psi", "lb/in2": "psi",
        // Dials often print "kg/cm²" for the same unit.
        "kgf/cm2": "kgf/cm²", "kg/cm2": "kgf/cm²",
        "°c": "°C", "c": "°C", "degc": "°C", "celsius": "°C",
        "°f": "°F", "f": "°F", "degf": "°F", "fahrenheit": "°F",
        "v": "V", "volt": "V", "volts": "V",
        "a": "A", "amp": "A", "amps": "A", "ampere": "A", "amperes": "A",
        "%": "%", "percent": "%",
    ]
}
