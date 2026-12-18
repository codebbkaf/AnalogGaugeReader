import Foundation

/// A JSON value read from text written by a language model.
///
/// Foundation's parsers are not used because they cannot tell truncated text from
/// malformed text, and reject a whole document for one `NaN` or `1e999`. Here such a
/// number is read as a non-finite `Double`, so the caller can drop just that entry.
enum LenientJSON: Equatable {
    case object([String: LenientJSON])
    case array([LenientJSON])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    enum Failure: Error {
        case truncated
        case malformed
    }

    /// Reads the value that starts at `start`, ignoring whatever follows it.
    static func value(in text: [Unicode.Scalar], at start: Int) throws(Failure) -> LenientJSON {
        var reader = Reader(text: text, index: start)
        return try reader.value(depth: 0)
    }
}

private struct Reader {
    /// Keeps hostile nesting from overflowing the stack.
    static let maximumDepth = 32

    let text: [Unicode.Scalar]
    var index: Int

    mutating func value(depth: Int) throws(LenientJSON.Failure) -> LenientJSON {
        guard depth < Self.maximumDepth else { throw .malformed }
        switch try nextToken() {
        case "{": return try object(depth: depth)
        case "[": return try array(depth: depth)
        case "\"": return .string(try string())
        default: return try word()
        }
    }

    /// Skips whitespace and returns the next character without consuming it.
    private mutating func nextToken() throws(LenientJSON.Failure) -> Unicode.Scalar {
        while index < text.count, text[index].properties.isWhitespace { index += 1 }
        return try current()
    }

    private func current() throws(LenientJSON.Failure) -> Unicode.Scalar {
        guard index < text.count else { throw .truncated }
        return text[index]
    }

    private mutating func object(depth: Int) throws(LenientJSON.Failure) -> LenientJSON {
        index += 1
        var members: [String: LenientJSON] = [:]
        if try nextToken() == "}" {
            index += 1
            return .object(members)
        }
        while true {
            guard try nextToken() == "\"" else { throw .malformed }
            let key = try string()
            guard try nextToken() == ":" else { throw .malformed }
            index += 1
            members[key] = try value(depth: depth + 1)
            if try endsList(with: "}") { return .object(members) }
        }
    }

    private mutating func array(depth: Int) throws(LenientJSON.Failure) -> LenientJSON {
        index += 1
        var elements: [LenientJSON] = []
        if try nextToken() == "]" {
            index += 1
            return .array(elements)
        }
        while true {
            elements.append(try value(depth: depth + 1))
            if try endsList(with: "]") { return .array(elements) }
        }
    }

    /// Consumes the separator after an element; `true` if it was the closing bracket.
    private mutating func endsList(
        with close: Unicode.Scalar
    ) throws(LenientJSON.Failure) -> Bool {
        let separator = try nextToken()
        guard separator == close || separator == "," else { throw .malformed }
        index += 1
        return separator == close
    }

    private mutating func string() throws(LenientJSON.Failure) -> String {
        index += 1
        // UTF-16, because JSON escapes characters beyond U+FFFF as surrogate pairs.
        var units: [UInt16] = []
        while true {
            let scalar = try current()
            index += 1
            switch scalar {
            case "\"": return String(decoding: units, as: UTF16.self)
            case "\\": units.append(try escape())
            default: units.append(contentsOf: String(scalar).utf16)
            }
        }
    }

    private mutating func escape() throws(LenientJSON.Failure) -> UInt16 {
        let scalar = try current()
        index += 1
        switch scalar {
        case "\"", "\\", "/": return UInt16(scalar.value)
        case "b": return 0x08
        case "f": return 0x0C
        case "n": return 0x0A
        case "r": return 0x0D
        case "t": return 0x09
        case "u":
            var unit: UInt16 = 0
            for _ in 0..<4 {
                guard let digit = Character(try current()).hexDigitValue else { throw .malformed }
                unit = unit << 4 | UInt16(digit)
                index += 1
            }
            return unit
        default: throw .malformed
        }
    }

    /// Reads a number, `true`, `false`, `null`, or a non-finite number literal.
    private mutating func word() throws(LenientJSON.Failure) -> LenientJSON {
        let start = index
        while index < text.count, Self.isWordCharacter(text[index]) { index += 1 }
        // A word at the very end may be cut short, and its container certainly is.
        guard index < text.count else { throw .truncated }
        var word = String.UnicodeScalarView()
        word.append(contentsOf: text[start..<index])
        switch String(word) {
        case "true": return .bool(true)
        case "false": return .bool(false)
        case "null": return .null
        case let word:
            // `Double` also understands "NaN" and "Infinity", and reads "1e999" as infinite.
            guard let number = Double(word) else { throw .malformed }
            return .number(number)
        }
    }

    private static func isWordCharacter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "+", "-", ".": true
        default: false
        }
    }
}
