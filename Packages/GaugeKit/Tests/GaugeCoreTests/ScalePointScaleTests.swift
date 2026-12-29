import Foundation
import Testing

@testable import GaugeCore

@Suite struct ScalePointScaleTests {
    /// A dial around (500, 500) whose scale goes clockwise from 225° to 135° (270°), points at
    /// radius 300 and numbers at radius 240.
    private static let pivot = (x: 500.0, y: 500.0)

    private static func position(_ fraction: Double, radius: Double) -> (x: Double, y: Double) {
        let radians = (225 + 270 * fraction) * .pi / 180
        return (pivot.x + radius * sin(radians), pivot.y - radius * cos(radians))
    }

    private static let points = ScalePointScale.fractions.map { position($0, radius: 300) }

    private static func number(_ value: Double, at fraction: Double) -> PrintedNumber {
        let place = position(fraction, radius: 240)
        return PrintedNumber(value: value, x: place.x, y: place.y)
    }

    @Test func twoNumbersAndRoundEndsGiveTheScale() throws {
        // As on a 0-1 MPa gauge whose 0.2 and 0.4 are hidden by flags.
        let numbers = [Self.number(0.6, at: 0.6), Self.number(0.8, at: 0.8)]
        let scale = try #require(
            ScalePointScale(pivot: Self.pivot, points: Self.points, numbers: numbers))
        #expect(scale.minimum == 0 && scale.maximum == 1)
        #expect(scale.labels.map(\.value) == [0, 0.6, 0.8, 1])
        #expect(abs(scale.radius - 300) < 1e-6)
    }

    @Test func numbersThatDoNotFitAreLeftOut() throws {
        let numbers = [
            Self.number(0, at: 0), Self.number(400, at: 0.4), Self.number(1000, at: 1),
            // Misread, and other text far from the scale.
            Self.number(6, at: 0.55), PrintedNumber(value: 100, x: 500, y: 520),
        ]
        let scale = try #require(
            ScalePointScale(pivot: Self.pivot, points: Self.points, numbers: numbers))
        #expect(scale.labels.map(\.value) == [0, 400, 1000])
    }

    @Test func twoNumbersWithoutRoundEndsAreNotTrusted() {
        // 437 and 521 fit any scale, and the ends they give are not round.
        let numbers = [Self.number(437, at: 0.3), Self.number(521, at: 0.7)]
        #expect(ScalePointScale(pivot: Self.pivot, points: Self.points, numbers: numbers) == nil)
    }

    @Test func pointsThatDoNotGoClockwiseAreRejected() {
        let numbers = [Self.number(0, at: 0), Self.number(5, at: 0.5), Self.number(10, at: 1)]
        #expect(ScalePointScale(
            pivot: Self.pivot, points: Self.points.reversed(), numbers: numbers) == nil)
    }
}
