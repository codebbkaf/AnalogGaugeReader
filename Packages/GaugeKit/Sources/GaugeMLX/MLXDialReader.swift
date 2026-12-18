import CoreGraphics
import GaugeCore

/// Reads a dial with the vision model.
public struct MLXDialReader: DialReading {
    /// Must ask for exactly the JSON that `DialObservationParser` expects.
    static let prompt = """
        This image shows one analog gauge. Report what is printed on its dial.
        Output only one JSON object in this format, with no other text:
        {"dial": [x1, y1, x2, y2], "unit": "...", "min": number, "max": number, \
        "labels": [{"value": number, "bbox_2d": [x1, y1, x2, y2]}]}
        - "dial": bounding box of the round dial.
        - "unit": the unit printed on the dial.
        - "min" and "max": the smallest and largest numbers printed on the scale.
        - "labels": every number printed on the scale, each once, in clockwise order, with the \
        bounding box of the printed number.
        Ignore the needle. Do not report the value it points to.
        Write the JSON on one line.
        """

    /// The model always gives the same answer to the same prompt, so a retry has to differ.
    static func retryPrompt(after error: DialObservationError) -> String {
        let problem = switch error {
        case .noJSON: "contained no JSON object"
        case .truncatedJSON: "was too long and was cut off"
        case .malformedJSON: "was not valid JSON"
        case .noDialData: "did not use the requested keys"
        }
        return """
            \(prompt)
            A previous answer \(problem). Write compact, complete, valid JSON and list each \
            number only once.
            """
    }

    /// Leaves room for a dial with many numbers: each takes up to about 60 tokens.
    static let maxTokens = 1024

    /// Smaller images are enlarged to this longest side, because the model places the numbers
    /// more accurately when they cover more pixels. `VisionModelService` limits larger ones.
    static let minImageSide = 1024

    private let load: @Sendable () async throws -> Void
    private let respond: @Sendable (_ prompt: String, _ image: CGImage) async throws -> String

    public init(service: VisionModelService) {
        self.init(load: { try await service.load() }) { prompt, image in
            try await service.respond(to: prompt, image: image, maxTokens: Self.maxTokens).text
        }
    }

    /// For tests, with any source of responses.
    init(
        load: @escaping @Sendable () async throws -> Void = {},
        respond: @escaping @Sendable (String, CGImage) async throws -> String
    ) {
        self.load = load
        self.respond = respond
    }

    /// Loads the model if it is not loaded yet.
    public func prepare() async throws {
        try await load()
    }

    /// Asks once more if the response cannot be parsed, then throws the second
    /// `DialObservationError`. Errors from the model itself are not retried.
    public func readDial(in image: CGImage) async throws -> DialObservation {
        let image = try image.scaledUp(toReach: Self.minImageSide)
        let response = try await respond(Self.prompt, image)
        do {
            return try DialObservationParser.parse(response)
        } catch {
            try Task.checkCancellation()
            let second = try await respond(Self.retryPrompt(after: error), image)
            return try DialObservationParser.parse(second)
        }
    }
}
