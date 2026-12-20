import CoreGraphics
import Foundation
import GaugeCore

/// Simply asks a vision model which value the needle points to.
public struct DirectReadingMethod: GaugeReadingMethod {
    static let prompt = """
        This photo shows an analog gauge. Read the value the needle points to on its scale. \
        Reply with only one JSON object: {"value": the number, "unit": "the printed unit"}
        """

    /// All photos are given to the model in this size, so that the results can be compared.
    static let imageSide = 1024

    private let load: @Sendable () async throws -> Void
    private let respond: @Sendable (_ prompt: String, _ image: CGImage) async throws -> String
    private let unload: @Sendable () async -> Void

    public init(service: VisionModelService) {
        self.init(
            load: {
                try await service.load()
                await service.warmUp()
            },
            respond: { prompt, image in
                try await service.respond(to: prompt, image: image, maxTokens: 64).text
            },
            unload: { await service.unload() })
    }

    /// For tests, with any source of responses.
    init(
        load: @escaping @Sendable () async throws -> Void = {},
        respond: @escaping @Sendable (String, CGImage) async throws -> String,
        unload: @escaping @Sendable () async -> Void = {}
    ) {
        self.load = load
        self.respond = respond
        self.unload = unload
    }

    public func prepare() async throws { try await load() }

    public func read(_ image: CGImage) async throws -> MethodOutcome {
        Self.outcome(of: try await respond(Self.prompt, try image.scaledUp(toReach: Self.imageSide)))
    }

    public func release() async { await unload() }

    /// Small models often ignore the requested format, so any answer with one number will do.
    static func outcome(of answer: String) -> MethodOutcome {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing("\u{2212}", with: "-")
        let number = /-?[0-9]+(?:\.[0-9]+)?/
        let field = text.firstMatch(of: /"value"\s*:\s*"?\s*(-?[0-9]+(?:\.[0-9]+)?)/)
        // Digits behind a letter belong to a unit, as in "kgm2".
        let numbers = text.matches(of: number).filter {
            !(text[..<$0.range.lowerBound].last?.isLetter ?? false)
        }
        guard let digits = field?.1 ?? (numbers.count == 1 ? numbers[0].0 : nil),
              let value = Double(digits)
        else { return .unclearAnswer(text) }

        var unit = ""
        if let field = text.firstMatch(of: /"unit"\s*:\s*"([^"]*)"/) {
            unit = GaugeUnit.normalized(String(field.1))
            // A number is certainly not the unit.
            if Double(unit) != nil { unit = "" }
        } else if field == nil {
            // Such as "The needle points to 85 psi."
            let rest = text[digits.endIndex...].prefix { !$0.isNewline }
            let word = rest.split(separator: " ").first.map {
                GaugeUnit.normalized($0.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!\"")))
            }
            if let word, GaugeUnit.isKnown(word) { unit = word }
        }
        return .value(value, unit: unit, confidence: nil, isOutOfRange: false)
    }
}
