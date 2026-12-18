import Foundation

public enum DialObservationError: Error, Equatable, Sendable {
    /// The response has no JSON object at all.
    case noJSON
    /// The JSON ends before it is complete, for example at the token limit.
    case truncatedJSON
    /// There is something like a JSON object, but its syntax is wrong.
    case malformedJSON
    /// The JSON is valid but has nothing usable about a dial.
    case noDialData
}

extension DialObservationError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .noJSON: "The model's response contains no JSON object."
        case .truncatedJSON: "The model's JSON response was cut off."
        case .malformedJSON: "The model's JSON response is malformed."
        case .noDialData: "The model's JSON response contains no usable dial data."
        }
    }
}

/// Turns a vision model's response into a `DialObservation`.
///
/// Expected JSON, which may be surrounded by other text or a Markdown code fence:
///
///     {"dial": [x1, y1, x2, y2], "unit": "bar", "min": 0, "max": 10,
///      "labels": [{"value": 0, "point_2d": [x, y]}]}
///
/// A label may have a box under `bbox_2d` instead of a point; its centre is used.
public enum DialObservationParser {
    /// Qwen3-VL gives positions from 0 to 1000 on both axes, whatever the image size.
    public static let coordinateScale = 1000.0

    public static func parse(_ response: String) throws(DialObservationError) -> DialObservation {
        let text = Array(response.unicodeScalars)
        var failure = DialObservationError.noJSON
        // Trying every "{" skips braces in prose and finds an object inside a wrapper.
        for start in text.indices where text[start] == "{" {
            do throws(LenientJSON.Failure) {
                let json = try LenientJSON.value(in: text, at: start)
                if case .object(let members) = json, let dial = observation(from: members) {
                    return dial
                }
                if failure == .noJSON { failure = .noDialData }
            } catch {
                // A broken brace in prose may hide a later problem, but a truncated or
                // unusable object is not overridden by the objects nested in it.
                guard failure == .noJSON || failure == .malformedJSON else { continue }
                failure = error == .truncated ? .truncatedJSON : .malformedJSON
            }
        }
        throw failure
    }

    /// `nil` if nothing in the object is usable.
    private static func observation(from members: [String: LenientJSON]) -> DialObservation? {
        var result = DialObservation()
        result.bounds = members["dial"].flatMap(rect)
        if case .string(let text)? = members["unit"] {
            let unit = GaugeUnit.normalized(text)
            result.unit = unit.isEmpty ? nil : unit
        }
        result.minimum = members["min"].flatMap(finiteNumber)
        result.maximum = members["max"].flatMap(finiteNumber)
        if let low = result.minimum, let high = result.maximum, low >= high {
            // There is no telling which of the two is wrong.
            result.minimum = nil
            result.maximum = nil
        }
        if case .array(let entries)? = members["labels"] {
            // A number is printed once on a dial, so a repeated value is a duplicate
            // even at another position. The first one is kept.
            var seen: Set<Double> = []
            result.labels = entries.compactMap(label).filter { seen.insert($0.value).inserted }
        }
        return result == DialObservation() ? nil : result
    }

    private static func label(from json: LenientJSON) -> ScaleLabel? {
        guard case .object(let members) = json,
            let value = members["value"].flatMap(finiteNumber),
            let place = (members["point_2d"] ?? members["bbox_2d"]).flatMap(coordinates)
        else { return nil }
        switch place.count {
        case 2:
            return ScaleLabel(value: value, position: NormalizedPoint(x: place[0], y: place[1]))
        case 4:
            let center = NormalizedPoint(
                x: (place[0] + place[2]) / 2, y: (place[1] + place[3]) / 2)
            return ScaleLabel(value: value, position: center)
        default:
            return nil
        }
    }

    private static func rect(from json: LenientJSON) -> NormalizedRect? {
        guard let edges = coordinates(from: json), edges.count == 4,
            edges[0] < edges[2], edges[1] < edges[3]
        else { return nil }
        return NormalizedRect(minX: edges[0], minY: edges[1], maxX: edges[2], maxY: edges[3])
    }

    /// Normalized coordinates, or `nil` if any of them is outside the image.
    private static func coordinates(from json: LenientJSON) -> [Double]? {
        guard case .array(let elements) = json else { return nil }
        var result: [Double] = []
        for element in elements {
            guard let number = finiteNumber(from: element),
                (0...coordinateScale).contains(number)
            else { return nil }
            result.append(number / coordinateScale)
        }
        return result
    }

    /// Accepts numbers written as strings, since models sometimes quote them.
    private static func finiteNumber(from json: LenientJSON) -> Double? {
        let number: Double?
        switch json {
        case .number(let value):
            number = value
        case .string(let text):
            number = Double(
                text.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "\u{2212}", with: "-"))
        default:
            number = nil
        }
        guard let number, number.isFinite else { return nil }
        return number == 0 ? 0 : number  // Avoids showing "-0".
    }
}
