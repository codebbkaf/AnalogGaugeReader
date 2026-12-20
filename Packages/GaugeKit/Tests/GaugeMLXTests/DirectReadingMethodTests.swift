import GaugeCore
import GaugeFixtures
import Testing

@testable import GaugeMLX

@Suite struct DirectReadingMethodTests {
    @Test(arguments: [
        (#"{"value": 85.5, "unit": "PSI"}"#, 85.5, "psi"),
        ("```json\n{\n  \"value\": \"-10\",\n  \"unit\": \"℃\"\n}\n```", -10, "°C"),
        (#"{"value": 35, "unit": "15"}"#, 35, ""),
        (#"{"value": 40, "range": 60}"#, 40, ""),
        (#""90", "kgm2""#, 90, ""),
        ("The needle points to 12.5 bar.", 12.5, "bar"),
        ("\u{2212}5", -5, ""),
        ("40 somethings", 40, ""),
    ] as [(String, Double, String)])
    func understandsAnswers(answer: String, value: Double, unit: String) {
        #expect(
            DirectReadingMethod.outcome(of: answer)
                == .value(value, unit: unit, confidence: nil, isOutOfRange: false))
    }

    @Test(arguments: ["", "I cannot read it.", "Between 10 and 20", #"{"value": null}"#])
    func doesNotGuess(answer: String) {
        #expect(DirectReadingMethod.outcome(of: answer) == .unclearAnswer(answer))
    }

    @Test func asksAboutAnImageOfTheSameSize() async throws {
        let method = DirectReadingMethod(respond: { prompt, image in
            "\(prompt == DirectReadingMethod.prompt ? max(image.width, image.height) : 0)"
        })
        let outcome = try await method.read(GaugeFixture(GaugeParameters()).cgImage)
        guard case .value(let side, _, _, _) = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(side >= Double(DirectReadingMethod.imageSide))
    }
}
